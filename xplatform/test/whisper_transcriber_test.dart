import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/whisper/alignment_choice.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:ink_and_echo/whisper/whisper_isolate.dart';
import 'package:ink_and_echo/whisper/whisper_transcriber.dart';

class _SpawnRecord {
  _SpawnRecord({
    required this.encoderPath,
    required this.decoderPath,
    required this.tokensPath,
    required this.pool,
  });

  final String encoderPath;
  final String decoderPath;
  final String tokensPath;
  final _FakePool pool;
}

class _FakePool implements WhisperInferencePool {
  _FakePool({
    required this.tag,
    Future<List<AudioWord>> Function()? onTranscribe,
    FutureOr<void> Function()? onDispose,
  }) : _onTranscribe = onTranscribe,
       _onDispose = onDispose;

  final String tag;
  final Future<List<AudioWord>> Function()? _onTranscribe;
  final FutureOr<void> Function()? _onDispose;

  int transcribeCalls = 0;
  bool disposed = false;

  @override
  int get size => 1;

  @override
  Future<List<AudioWord>> transcribe(
    Float32List samples,
    int sampleRate,
  ) async {
    if (disposed) {
      throw StateError('Pool $tag disposed while transcribing');
    }
    transcribeCalls++;
    if (_onTranscribe != null) {
      return _onTranscribe();
    }
    return [
      AudioWord(text: tag, startSeconds: 0.0, endSeconds: 0.5, confidence: 1),
    ];
  }

  @override
  Future<void> dispose() async {
    if (!disposed) {
      disposed = true;
      await _onDispose?.call();
    }
  }
}

class _TestFileRecognizer implements WhisperRecognizerHandle {
  _TestFileRecognizer({required this.markerDir, required this.label});

  final String markerDir;
  final String label;

  @override
  List<AudioWord> decode(Float32List samples, int sampleRate) {
    if (label == 'slow') {
      sleep(const Duration(milliseconds: 60));
    }
    return [
      AudioWord(text: label, startSeconds: 0.0, endSeconds: 0.5, confidence: 1),
    ];
  }

  @override
  void free() {
    File(
      '$markerDir/freed-$label-${DateTime.now().microsecondsSinceEpoch}.txt',
    ).writeAsStringSync(label);
  }
}

/// Top-level factory sendable across [Isolate.spawn] for testing real
/// [WhisperWorker] / [WhisperWorkerPool] shutdown and init-error paths.
///
/// Uses `decoderPath` as the marker directory and `tokensPath` as a mode:
/// - `'fail'`: always throws on init
/// - `'fail-second'`: first worker creates a claim file and succeeds, second
///   worker sees the claim file and throws so partial-spawn cleanup runs
/// - any other string: succeeds and records a file in `markerDir` on `free()`
WhisperRecognizerHandle _testRecognizerFactory({
  required String encoderPath,
  required String decoderPath,
  required String tokensPath,
  required bool useNNAPI,
  required int numThreads,
  required String provider,
}) {
  if (tokensPath == 'fail') {
    throw StateError('simulated recognizer init failure');
  }
  if (tokensPath == 'fail-second') {
    final claim = File('$decoderPath/first-worker.claim');
    try {
      claim.createSync(exclusive: true);
    } on FileSystemException {
      throw StateError('simulated second worker init failure');
    }
    return _TestFileRecognizer(markerDir: decoderPath, label: 'first');
  }
  return _TestFileRecognizer(markerDir: decoderPath, label: tokensPath);
}

class _RecordingTranscriber extends WhisperTranscriber {
  _RecordingTranscriber({required this.wordsByModel})
    : super(
        poolSpawner:
            ({
              required encoderPath,
              required decoderPath,
              required tokensPath,
              required useNNAPI,
              required count,
              required numThreadsPerWorker,
              bool preferCpuProvider = false,
              WhisperSessionOptions sessionOptions =
                  WhisperSessionOptions.defaults,
              List<String> providerConfigDirs = const [],
            }) async => _FakePool(tag: 'unused'),
      );

  final Map<TranscriptionModel, List<AudioWord>> wordsByModel;
  final List<TranscriptionModel> downloadedModels = [];
  final List<TranscriptionModel> transcribedModels = [];
  final List<TranscriptionPerformance?> transcribedPerformances = [];

  @override
  Stream<TranscribeProgress> downloadModel({
    TranscriptionModel model = TranscriptionModel.standard,
  }) async* {
    downloadedModels.add(model);
    yield const TranscribeProgress('Model ready.', fraction: 1.0);
  }

  @override
  Stream<TranscribeProgress> transcribeChunked(
    File audio, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    int chunkSeconds = 28,
    int overlapSeconds = 2,
  }) async* {
    transcribedModels.add(model);
    transcribedPerformances.add(performance);
    final words = wordsByModel[model] ?? const [];
    yield TranscribeProgress(
      'Transcribed ${words.length} words.',
      fraction: 1.0,
      words: words,
    );
  }
}

Future<String> _downloadFastInIsolate(String tempPath, String tinyRoot) =>
    Isolate.run(() async {
      final remote = WhisperTranscriber(
        config: const WhisperConfig(
          workerCount: 1,
          threadsPerWorker: 2,
          useNNAPI: false,
        ),
        applicationSupportDirectoryProvider: () async => Directory(tempPath),
        poolSpawner:
            ({
              required encoderPath,
              required decoderPath,
              required tokensPath,
              required useNNAPI,
              required count,
              required numThreadsPerWorker,
              bool preferCpuProvider = false,
              WhisperSessionOptions sessionOptions =
                  WhisperSessionOptions.defaults,
              List<String> providerConfigDirs = const [],
            }) async => _FakePool(tag: encoderPath),
        downloadRootForModel: (_) => tinyRoot,
        useWindowsCurlForDownloads: false,
      );
      final events = await remote
          .downloadModel(model: TranscriptionModel.fast)
          .toList();
      return events.last.label;
    });

void main() {
  group('WhisperTranscriber downloads', () {
    late Directory temp;
    late HttpServer server;
    late Map<String, List<int>> responses;
    late List<String> requestedPaths;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-dl-test-');
      responses = {
        '/base/base.en-encoder.int8.onnx': List<int>.filled(64, 1),
        '/base/base.en-decoder.int8.onnx': List<int>.filled(32, 2),
        '/base/base.en-tokens.txt': utf8.encode('base tokens'),
        '/tiny/tiny.en-encoder.int8.onnx': List<int>.filled(24, 3),
        '/tiny/tiny.en-decoder.int8.onnx': List<int>.filled(16, 4),
        '/tiny/tiny.en-tokens.txt': utf8.encode('tiny tokens'),
      };
      requestedPaths = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) async {
        requestedPaths.add('${request.method} ${request.uri.path}');
        final payload = responses[request.uri.path];
        if (payload == null) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentLength = payload.length;
        if (request.method != 'HEAD') {
          request.response.add(payload);
        }
        await request.response.close();
      });
    });

    tearDown(() async {
      await server.close(force: true);
      await temp.delete(recursive: true);
    });

    WhisperTranscriber makeTranscriber() => WhisperTranscriber(
      config: const WhisperConfig(
        workerCount: 1,
        threadsPerWorker: 2,
        useNNAPI: false,
      ),
      applicationSupportDirectoryProvider: () async => temp,
      poolSpawner:
          ({
            required encoderPath,
            required decoderPath,
            required tokensPath,
            required useNNAPI,
            required count,
            required numThreadsPerWorker,
            bool preferCpuProvider = false,
            WhisperSessionOptions sessionOptions =
                WhisperSessionOptions.defaults,
            List<String> providerConfigDirs = const [],
          }) async => _FakePool(tag: encoderPath),
      downloadRootForModel: (model) {
        final slug = model == TranscriptionModel.standard ? 'base' : 'tiny';
        return 'http://${server.address.address}:${server.port}/$slug';
      },
      useWindowsCurlForDownloads: false,
    );

    test(
      'downloads standard and fast into separate dirs with existing progress UI',
      () async {
        final transcriber = makeTranscriber();
        expect(
          await transcriber.isModelDownloaded(
            model: TranscriptionModel.standard,
          ),
          isFalse,
        );
        expect(
          await transcriber.isModelDownloaded(model: TranscriptionModel.fast),
          isFalse,
        );

        final fastEvents = await transcriber
            .downloadModel(model: TranscriptionModel.fast)
            .toList();
        expect(fastEvents.first.label, 'Downloading tiny.en model…');
        expect(fastEvents.first.fraction, 0.0);
        expect(
          fastEvents.any((e) => e.label.startsWith('Downloading tiny.en model… ')),
          isTrue,
        );
        expect(fastEvents.last.label, 'Model ready.');
        expect(fastEvents.last.fraction, 1.0);
        expect(
          await transcriber.isModelDownloaded(model: TranscriptionModel.fast),
          isTrue,
        );
        expect(
          await transcriber.isModelDownloaded(
            model: TranscriptionModel.standard,
          ),
          isFalse,
        );
        expect(
          File(
            '${temp.path}/sherpa_onnx_whisper_tiny_en/tiny.en-tokens.txt',
          ).readAsStringSync(),
          'tiny tokens',
        );

        // Second call short-circuits without hitting the server again.
        final countBefore = requestedPaths.length;
        final cachedEvents = await transcriber
            .downloadModel(model: TranscriptionModel.fast)
            .toList();
        expect(cachedEvents.single.label, 'Model ready.');
        expect(requestedPaths.length, countBefore);

        final stdEvents = await transcriber
            .downloadModel(model: TranscriptionModel.standard)
            .toList();
        expect(stdEvents.first.label, 'Downloading base.en model…');
        expect(
          stdEvents.any((e) => e.label.startsWith('Downloading base.en model… ')),
          isTrue,
        );
        expect(stdEvents.last.label, 'Model ready.');
        expect(
          WhisperTranscriber.downloadProgressLabel(
            TranscriptionModel.standard,
            80 * 1024 * 1024,
            161 * 1024 * 1024,
          ),
          'Downloading base.en model… 80 / 161 MB',
        );
        expect(
          WhisperTranscriber.downloadProgressLabel(
            TranscriptionModel.fast,
            52 * 1024 * 1024,
            104 * 1024 * 1024,
          ),
          'Downloading tiny.en model… 52 / 104 MB',
        );
        expect(
          File(
            '${temp.path}/sherpa_onnx_whisper_base_en/base.en-tokens.txt',
          ).readAsStringSync(),
          'base tokens',
        );
      },
    );

    test('fails cleanly and removes partial files on HTTP error', () async {
      responses.remove('/tiny/tiny.en-decoder.int8.onnx');
      final transcriber = makeTranscriber();

      await expectLater(
        transcriber.downloadModel(model: TranscriptionModel.fast).toList(),
        throwsA(isA<HttpException>()),
      );
      expect(
        await transcriber.isModelDownloaded(model: TranscriptionModel.fast),
        isFalse,
      );
      final tinyDir = Directory('${temp.path}/sherpa_onnx_whisper_tiny_en');
      final stagingEntries = tinyDir.existsSync()
          ? tinyDir
                .listSync()
                .where(
                  (e) =>
                      e.uri.pathSegments.any((s) => s.startsWith('.download-')),
                )
                .toList()
          : const <FileSystemEntity>[];
      expect(stagingEntries, isEmpty);
    });

    test(
      'rejects truncated downloads when byte count disagrees with expected length',
      () async {
        final truncServer = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => truncServer.close(force: true));
        truncServer.listen((request) async {
          if (request.method == 'HEAD') {
            request.response.statusCode = HttpStatus.ok;
            request.response.headers.contentLength = 64;
            await request.response.close();
            return;
          }
          // Chunked transfer with fewer bytes than HEAD declared.
          request.response.statusCode = HttpStatus.ok;
          request.response.add(List<int>.filled(10, 7));
          await request.response.close();
        });

        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async => _FakePool(tag: encoderPath),
          downloadRootForModel: (_) =>
              'http://${truncServer.address.address}:${truncServer.port}',
          useWindowsCurlForDownloads: false,
        );

        await expectLater(
          transcriber.downloadModel(model: TranscriptionModel.fast).toList(),
          throwsA(
            isA<HttpException>().having(
              (e) => e.message,
              'message',
              contains('Incomplete download'),
            ),
          ),
        );
        expect(
          await transcriber.isModelDownloaded(model: TranscriptionModel.fast),
          isFalse,
        );
        final tinyDir = Directory('${temp.path}/sherpa_onnx_whisper_tiny_en');
        final lingering = tinyDir
            .listSync()
            .where((e) => e.path.contains('.download-'))
            .toList();
        expect(lingering, isEmpty);
      },
    );

    test(
      'shares a single in-flight download across concurrent callers on one transcriber',
      () async {
        final transcriber = makeTranscriber();
        final results = await Future.wait([
          transcriber.downloadModel(model: TranscriptionModel.fast).toList(),
          transcriber.downloadModel(model: TranscriptionModel.fast).toList(),
        ]);

        for (final events in results) {
          expect(events.first.label, 'Downloading tiny.en model…');
          expect(events.last.label, 'Model ready.');
          expect(events.last.fraction, 1.0);
        }
        final getRequests = requestedPaths
            .where((p) => p.startsWith('GET /tiny/'))
            .toList();
        expect(getRequests, hasLength(3));
        expect(
          await transcriber.isModelDownloaded(model: TranscriptionModel.fast),
          isTrue,
        );
      },
    );

    test(
      'stages concurrent downloads across separate Dart isolates without collision',
      () async {
        final tempPath = temp.path;
        final tinyRoot = 'http://${server.address.address}:${server.port}/tiny';
        final hostTranscriber = makeTranscriber();

        final isolateFuture = _downloadFastInIsolate(tempPath, tinyRoot);

        final hostFuture = hostTranscriber
            .downloadModel(model: TranscriptionModel.fast)
            .toList();

        final hostEvents = await hostFuture;
        final isolateLastLabel = await isolateFuture;

        expect(hostEvents.last.label, 'Model ready.');
        expect(hostEvents.last.fraction, 1.0);
        expect(isolateLastLabel, 'Model ready.');

        final tinyDir = Directory('${temp.path}/sherpa_onnx_whisper_tiny_en');
        expect(
          File('${tinyDir.path}/tiny.en-encoder.int8.onnx').lengthSync(),
          24,
        );
        expect(
          File('${tinyDir.path}/tiny.en-decoder.int8.onnx').lengthSync(),
          16,
        );
        expect(
          File('${tinyDir.path}/tiny.en-tokens.txt').readAsStringSync(),
          'tiny tokens',
        );
        final lingeringStaging = tinyDir
            .listSync()
            .where((e) => e.path.contains('.download-'))
            .toList();
        expect(lingeringStaging, isEmpty);
      },
    );

    test(
      'parseFinalContentLength reads only the final 200 header block across redirects and errors',
      () {
        const redirectTo200 =
            'HTTP/1.1 302 Found\r\n'
            'Location: https://cdn.example/model.onnx\r\n'
            'Content-Length: 140\r\n'
            '\r\n'
            'HTTP/2 200\r\n'
            'content-length: 104857600\r\n'
            '\r\n';
        expect(
          WhisperTranscriber.parseFinalContentLength(redirectTo200),
          104857600,
        );

        const redirectTo200WithoutLength =
            'HTTP/1.1 302 Found\r\n'
            'Content-Length: 140\r\n'
            '\r\n'
            'HTTP/2 200\r\n'
            'content-type: application/octet-stream\r\n'
            '\r\n';
        expect(
          WhisperTranscriber.parseFinalContentLength(
            redirectTo200WithoutLength,
          ),
          0,
        );

        const redirectTo403 =
            'HTTP/1.1 302 Found\r\n'
            'Content-Length: 140\r\n'
            '\r\n'
            'HTTP/1.1 403 Forbidden\r\n'
            'Content-Length: 512\r\n'
            '\r\n';
        expect(WhisperTranscriber.parseFinalContentLength(redirectTo403), 0);

        const redirectTo404 =
            'HTTP/1.1 404 Not Found\r\n'
            'Content-Length: 256\r\n'
            '\r\n';
        expect(WhisperTranscriber.parseFinalContentLength(redirectTo404), 0);

        const proxyThenRedirectTo200 =
            'HTTP/1.1 200 Connection established\r\n'
            '\r\n'
            'HTTP/2 302\r\n'
            'Content-Length: 99\r\n'
            '\r\n'
            'HTTP/2 200\r\n'
            'Content-Length: 4096\r\n'
            '\r\n';
        expect(
          WhisperTranscriber.parseFinalContentLength(proxyThenRedirectTo200),
          4096,
        );

        const gzipped200 =
            'HTTP/2 200\r\n'
            'Content-Encoding: gzip\r\n'
            'Content-Length: 1234\r\n'
            '\r\n';
        expect(WhisperTranscriber.parseFinalContentLength(gzipped200), 0);

        expect(WhisperTranscriber.parseFinalContentLength(''), 0);
      },
    );
  });

  group('WhisperWorker graceful shutdown', () {
    late Directory temp;
    late Float32List samples;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-worker-test-');
      samples = Float32List.fromList([0.0, 0.25, -0.25]);
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    List<File> freedMarkers() => temp
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('freed-'))
        .toList();

    test(
      'frees native recognizer on dispose after idle and in-flight work',
      () async {
        final worker = await WhisperWorker.spawn(
          encoderPath: 'unused',
          decoderPath: temp.path,
          tokensPath: 'slow',
          useNNAPI: false,
          numThreads: 1,
          recognizerFactory: _testRecognizerFactory,
        );

        final words = await worker.transcribe(samples, 16000);
        expect(words.single.text, 'slow');
        expect(freedMarkers(), isEmpty);

        // Start a second decode and dispose mid-flight; worker should drain
        // the synchronous decode and still invoke free() before exiting.
        final inFlight = worker.transcribe(samples, 16000);
        final disposing = worker.dispose();
        await expectLater(inFlight, throwsA(isA<StateError>()));
        await disposing;

        expect(freedMarkers(), hasLength(1));
      },
    );

    test(
      'surfaces init failure without hanging and cleans up partial pool spawns',
      () async {
        await expectLater(
          WhisperWorker.spawn(
            encoderPath: 'unused',
            decoderPath: temp.path,
            tokensPath: 'fail',
            useNNAPI: false,
            numThreads: 1,
            recognizerFactory: _testRecognizerFactory,
          ),
          throwsA(isA<StateError>()),
        );

        await expectLater(
          WhisperWorkerPool.spawn(
            encoderPath: 'unused',
            decoderPath: temp.path,
            tokensPath: 'fail-second',
            useNNAPI: false,
            count: 2,
            numThreadsPerWorker: 1,
            recognizerFactory: _testRecognizerFactory,
          ),
          throwsA(isA<StateError>()),
        );

        // Worker 1 succeeded before worker 2 failed and must have freed its recognizer.
        expect(freedMarkers(), hasLength(1));
      },
    );
  });

  group('WhisperTranscriber worker pool lifecycle', () {
    late Directory temp;
    late List<_SpawnRecord> spawns;
    late Float32List samples;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-pool-test-');
      spawns = [];
      samples = Float32List.fromList([0.0, 0.1, -0.1]);
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    test(
      'reuses compatible pool and switches cleanly when model changes while idle',
      () async {
        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                final pool = _FakePool(tag: encoderPath);
                spawns.add(
                  _SpawnRecord(
                    encoderPath: encoderPath,
                    decoderPath: decoderPath,
                    tokensPath: tokensPath,
                    pool: pool,
                  ),
                );
                return pool;
              },
        );

        await transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.standard,
        );
        await transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.standard,
        );
        expect(spawns, hasLength(1));
        expect(
          spawns.single.encoderPath,
          endsWith('/sherpa_onnx_whisper_base_en/base.en-encoder.int8.onnx'),
        );
        expect(spawns.single.pool.transcribeCalls, 2);
        expect(spawns.single.pool.disposed, isFalse);

        // Switching to fast disposes the idle standard pool and spawns tiny.en.
        await transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.fast,
        );
        expect(spawns, hasLength(2));
        expect(spawns[0].pool.disposed, isTrue);
        expect(
          spawns[1].encoderPath,
          endsWith('/sherpa_onnx_whisper_tiny_en/tiny.en-encoder.int8.onnx'),
        );
        expect(spawns[1].pool.disposed, isFalse);

        // Subsequent fast job reuses the fast pool.
        await transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.fast,
        );
        expect(spawns, hasLength(2));
        expect(spawns[1].pool.transcribeCalls, 2);

        await transcriber.dispose();
        expect(spawns[1].pool.disposed, isTrue);
      },
    );

    test(
      'resetPool and selecting another model do not disrupt an active transcription and cap resident pools',
      () async {
        final firstStarted = Completer<void>();
        final releaseFirst = Completer<void>();
        var livePools = 0;
        var maxLivePools = 0;

        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                final isFirst = spawns.isEmpty;
                livePools++;
                if (livePools > maxLivePools) maxLivePools = livePools;
                final pool = _FakePool(
                  tag: isFirst ? 'standard-active' : 'next-pool',
                  onDispose: () => livePools--,
                  onTranscribe: isFirst
                      ? () async {
                          if (!firstStarted.isCompleted) {
                            firstStarted.complete();
                          }
                          await releaseFirst.future;
                          return const [
                            AudioWord(
                              text: 'finished-cleanly',
                              startSeconds: 0,
                              endSeconds: 1,
                              confidence: 1,
                            ),
                          ];
                        }
                      : null,
                );
                spawns.add(
                  _SpawnRecord(
                    encoderPath: encoderPath,
                    decoderPath: decoderPath,
                    tokensPath: tokensPath,
                    pool: pool,
                  ),
                );
                return pool;
              },
        );

        final activeJob = transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.standard,
        );
        await firstStarted.future;

        // Resetting the pool while active must not kill the in-flight pool.
        await transcriber.resetPool();
        expect(spawns[0].pool.disposed, isFalse);

        // Starting a fast transcription while standard is active must defer
        // spawning tiny.en until standard drains and frees so residency stays
        // capped at one pool.
        final fastJob = transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.fast,
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(spawns, hasLength(1));
        expect(spawns[0].pool.disposed, isFalse);

        // Finishing the active standard job disposes its retired pool cleanly,
        // after which the deferred fast job spawns and runs.
        releaseFirst.complete();
        final standardResult = await activeJob;
        expect(standardResult.single.text, 'finished-cleanly');

        final fastResult = await fastJob;
        expect(fastResult.single.text, 'next-pool');
        expect(spawns, hasLength(2));
        expect(spawns[0].pool.disposed, isTrue);
        expect(spawns[1].pool.disposed, isFalse);
        expect(maxLivePools, 1);

        await transcriber.dispose();
        expect(spawns[1].pool.disposed, isTrue);
        expect(livePools, 0);
      },
    );

    test(
      'same-key concurrent jobs share one resident pool without waiting',
      () async {
        final gate = Completer<void>();
        var inFlight = 0;
        var maxInFlight = 0;

        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 2,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                final pool = _FakePool(
                  tag: 'shared',
                  onTranscribe: () async {
                    inFlight++;
                    if (inFlight > maxInFlight) maxInFlight = inFlight;
                    if (inFlight == 2 && !gate.isCompleted) gate.complete();
                    await gate.future;
                    inFlight--;
                    return const [
                      AudioWord(
                        text: 'shared',
                        startSeconds: 0,
                        endSeconds: 1,
                        confidence: 1,
                      ),
                    ];
                  },
                );
                spawns.add(
                  _SpawnRecord(
                    encoderPath: encoderPath,
                    decoderPath: decoderPath,
                    tokensPath: tokensPath,
                    pool: pool,
                  ),
                );
                return pool;
              },
        );

        await Future.wait([
          transcriber.transcribeSamples(
            samples,
            16000,
            model: TranscriptionModel.standard,
          ),
          transcriber.transcribeSamples(
            samples,
            16000,
            model: TranscriptionModel.standard,
          ),
        ]);

        expect(spawns, hasLength(1));
        expect(maxInFlight, 2);
        await transcriber.dispose();
      },
    );

    test(
      'streaming cancellation and chunk errors drain submitted decodes before releasing pool with no unhandled errors',
      () async {
        final chunkBytes = 1 * 16000 * 2; // 1 second chunk
        final pcm = Uint8List(chunkBytes * 3); // 3 chunks

        // Case 1: cancel after first progress emit while chunk 1 is still running.
        final secondChunkStarted = Completer<void>();
        final releaseSecondChunk = Completer<void>();
        var callIndex = 0;
        late _FakePool cancelPool;

        final cancelTranscriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                cancelPool = _FakePool(
                  tag: 'cancel-test',
                  onTranscribe: () async {
                    final idx = callIndex++;
                    if (idx == 1) {
                      secondChunkStarted.complete();
                      await releaseSecondChunk.future;
                      throw StateError('discarded chunk failure');
                    }
                    return const [
                      AudioWord(
                        text: 'ok',
                        startSeconds: 0,
                        endSeconds: 0.5,
                        confidence: 1,
                      ),
                    ];
                  },
                );
                return cancelPool;
              },
        );

        late StreamSubscription<TranscribeProgress> sub;
        Future<void>? cancelling;
        sub = cancelTranscriber
            .transcribePcmStreamForTesting(
              Stream<List<int>>.fromIterable([pcm]),
              model: TranscriptionModel.standard,
              totalSeconds: 3,
              chunkSeconds: 1,
              overlapSeconds: 0,
            )
            .listen((_) {
              cancelling ??= sub.cancel();
            });

        await secondChunkStarted.future;
        await cancelTranscriber.resetPool();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(cancelling, isNotNull);
        // Pool must stay alive until the already-submitted chunk finishes.
        expect(cancelPool.disposed, isFalse);

        releaseSecondChunk.complete();
        await cancelling;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(cancelPool.disposed, isTrue);

        // Case 2: chunk 0 fails while chunk 1 also rejects earlier.
        var errCall = 0;
        final chunk0Fail = Completer<List<AudioWord>>();
        final chunk1Fail = Completer<List<AudioWord>>();
        late _FakePool errPool;

        final errTranscriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                errPool = _FakePool(
                  tag: 'err-test',
                  onTranscribe: () {
                    final idx = errCall++;
                    return idx == 0 ? chunk0Fail.future : chunk1Fail.future;
                  },
                );
                return errPool;
              },
        );

        final expectation = expectLater(
          errTranscriber
              .transcribePcmStreamForTesting(
                Stream<List<int>>.fromIterable([pcm]),
                model: TranscriptionModel.standard,
                totalSeconds: 3,
                chunkSeconds: 1,
                overlapSeconds: 0,
              )
              .toList(),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'chunk-0 failed',
            ),
          ),
        );

        await Future<void>.delayed(const Duration(milliseconds: 20));
        // Reject chunk 1 first, then chunk 0; chunk 1's rejection must not
        // become an unhandled async error.
        chunk1Fail.completeError(StateError('chunk-1 failed early'));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        chunk0Fail.completeError(StateError('chunk-0 failed'));

        await expectation;
        await errTranscriber.dispose();
        expect(errPool.disposed, isTrue);
      },
    );

    test(
      'normal streamed transcription emits final words, closes cleanly, and releases its pool lease',
      () async {
        final chunkBytes = 1 * 16000 * 2; // 1 second of 16 kHz s16le mono
        final pcm = Uint8List(chunkBytes * 2 + 1600); // 2 full chunks + tail
        var chunkNum = 0;

        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                final pool = _FakePool(
                  tag: encoderPath,
                  onTranscribe: () async {
                    final idx = chunkNum++;
                    return [
                      AudioWord(
                        text: 'word$idx',
                        startSeconds: 0.1,
                        endSeconds: 0.4,
                        confidence: 1,
                      ),
                    ];
                  },
                );
                spawns.add(
                  _SpawnRecord(
                    encoderPath: encoderPath,
                    decoderPath: decoderPath,
                    tokensPath: tokensPath,
                    pool: pool,
                  ),
                );
                return pool;
              },
        );

        final stages = <TranscribeProgress>[];
        await Future<void>(() async {
          await for (final stage in transcriber.transcribePcmStreamForTesting(
            Stream<List<int>>.fromIterable([pcm]),
            model: TranscriptionModel.standard,
            totalSeconds: 2.05,
            chunkSeconds: 1,
            overlapSeconds: 0,
          )) {
            stages.add(stage);
          }
        }).timeout(const Duration(seconds: 5));

        expect(stages, isNotEmpty);
        expect(stages.last.fraction, 1.0);
        expect(stages.last.words, isNotNull);
        expect(stages.last.words!.map((w) => w.text).toList(), [
          'word0',
          'word1',
          'word2',
        ]);

        // Lease was released cleanly so switching to fast disposes standard
        // immediately instead of blocking on a leaked lease.
        await transcriber
            .transcribeSamples(samples, 16000, model: TranscriptionModel.fast)
            .timeout(const Duration(seconds: 5));
        expect(spawns, hasLength(2));
        expect(spawns[0].pool.disposed, isTrue);
        await transcriber.dispose();
      },
    );

    test(
      'queued different-model streaming job emits waiting stage and cancels promptly before acquiring pool or opening PCM',
      () async {
        final firstStarted = Completer<void>();
        final releaseFirst = Completer<void>();

        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                final isFirst = spawns.isEmpty;
                final pool = _FakePool(
                  tag: isFirst ? 'active-standard' : 'unexpected-fast',
                  onTranscribe: isFirst
                      ? () async {
                          if (!firstStarted.isCompleted) {
                            firstStarted.complete();
                          }
                          await releaseFirst.future;
                          return const [
                            AudioWord(
                              text: 'done',
                              startSeconds: 0,
                              endSeconds: 1,
                              confidence: 1,
                            ),
                          ];
                        }
                      : null,
                );
                spawns.add(
                  _SpawnRecord(
                    encoderPath: encoderPath,
                    decoderPath: decoderPath,
                    tokensPath: tokensPath,
                    pool: pool,
                  ),
                );
                return pool;
              },
        );

        final activeJob = transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.standard,
        );
        await firstStarted.future;

        var openedPcm = false;
        final waitingReceived = Completer<TranscribeProgress>();
        final sub = transcriber
            .transcribePcmStreamForTesting(
              const Stream<List<int>>.empty(),
              model: TranscriptionModel.fast,
              totalSeconds: 60,
              chunkSeconds: 1,
              overlapSeconds: 0,
              onOpenPcmStream: () => openedPcm = true,
            )
            .listen((stage) {
              if (!waitingReceived.isCompleted) {
                waitingReceived.complete(stage);
              }
            });

        final waitingStage = await waitingReceived.future.timeout(
          const Duration(seconds: 2),
        );
        expect(
          waitingStage.label,
          'Waiting for active transcription to finish…',
        );
        expect(waitingStage.fraction, isNull);

        // Cancel must return promptly while the active standard job is still
        // blocked, without spawning tiny.en or opening PCM decode.
        await sub.cancel().timeout(const Duration(seconds: 2));
        expect(openedPcm, isFalse);
        expect(spawns, hasLength(1));

        // Active standard job completes undisturbed.
        releaseFirst.complete();
        final stdWords = await activeJob;
        expect(stdWords.single.text, 'done');
        await transcriber.dispose();
      },
    );

    test(
      'stalled native pool shutdown bounds later waiters with TimeoutException without allocating a second pool and recovers once free completes',
      () async {
        final finishFirstDispose = Completer<void>();

        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolShutdownTimeout: const Duration(milliseconds: 60),
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                final isFirst = spawns.isEmpty;
                final pool = _FakePool(
                  tag: isFirst ? 'stalled-standard' : 'recovered-fast',
                  onDispose: isFirst ? () => finishFirstDispose.future : null,
                );
                spawns.add(
                  _SpawnRecord(
                    encoderPath: encoderPath,
                    decoderPath: decoderPath,
                    tokensPath: tokensPath,
                    pool: pool,
                  ),
                );
                return pool;
              },
        );

        await transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.standard,
        );
        expect(spawns, hasLength(1));

        // Switching to fast starts disposing standard; since dispose stalls,
        // fast reports TimeoutException instead of hanging or spawning a
        // second resident pool.
        await expectLater(
          transcriber.transcribeSamples(
            samples,
            16000,
            model: TranscriptionModel.fast,
          ),
          throwsA(isA<TimeoutException>()),
        );
        expect(spawns, hasLength(1));

        // Subsequent waiter also fails fast while shutdown remains stalled.
        await expectLater(
          transcriber.transcribeSamples(
            samples,
            16000,
            model: TranscriptionModel.fast,
          ),
          throwsA(isA<TimeoutException>()),
        );
        expect(spawns, hasLength(1));

        // Once the stalled owner-isolate free finally finishes, the next job
        // recovers cleanly and spawns fast.
        finishFirstDispose.complete();
        await Future<void>.delayed(const Duration(milliseconds: 10));

        final words = await transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.fast,
        );
        expect(words.single.text, 'recovered-fast');
        expect(spawns, hasLength(2));
        await transcriber.dispose();
      },
    );

    test(
      'dispose during in-flight spawn disposes the pool once ready',
      () async {
        final spawnGate = Completer<_FakePool>();
        final pool = _FakePool(tag: 'slow-spawn');

        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) => spawnGate.future,
        );

        final jobFuture = transcriber.transcribeSamples(
          samples,
          16000,
          model: TranscriptionModel.standard,
        );
        await Future<void>.delayed(Duration.zero);
        await transcriber.dispose();

        spawnGate.complete(pool);
        await expectLater(jobFuture, throwsA(isA<StateError>()));
        expect(pool.disposed, isTrue);
      },
    );
  });

  group('AlignmentService model-aware caching', () {
    late Directory temp;
    late LibraryStorage storage;
    late Directory cacheDir;
    late TranscriptCache cache;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-align-model-test-');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      cacheDir = Directory('${temp.path}/transcript_cache');
      cache = TranscriptCache(directory: cacheDir);
    });

    tearDown(() async {
      await temp.delete(recursive: true);
    });

    Future<StoredBook> createBook() async {
      final dir = await storage.bookDir('book');
      final audio = await File(
        '${dir.path}/audiobook.m4b',
      ).writeAsString('sample audiobook bytes');
      final book = StoredBook(
        id: 'book',
        title: 'Sample',
        author: 'Author',
        segments: const [
          TextSegment(id: 'ch-1', text: 'Call me Ishmael sailing westward.'),
        ],
        audioPath: audio.path,
        addedAt: DateTime.utc(2026),
      );
      await storage.save(book);
      return book;
    }

    test(
      'alignBook keys caches per model and stamps AlignmentMap.modelIdentifier',
      () async {
        final book = await createBook();
        final fake = _RecordingTranscriber(
          wordsByModel: {
            TranscriptionModel.fast: const [
              AudioWord(
                text: 'Ishmael',
                startSeconds: 1.0,
                endSeconds: 1.5,
                confidence: 1,
              ),
              AudioWord(
                text: 'westward',
                startSeconds: 2.0,
                endSeconds: 2.5,
                confidence: 1,
              ),
            ],
            TranscriptionModel.standard: const [
              AudioWord(
                text: 'Ishmael',
                startSeconds: 1.1,
                endSeconds: 1.6,
                confidence: 1,
              ),
              AudioWord(
                text: 'sailing',
                startSeconds: 1.7,
                endSeconds: 2.0,
                confidence: 1,
              ),
              AudioWord(
                text: 'westward',
                startSeconds: 2.1,
                endSeconds: 2.6,
                confidence: 1,
              ),
            ],
          },
        );
        final service = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriber: fake,
        );

        final bookDir = await storage.bookDir(book.id);
        final alignedBook = book.copyWith(
          alignmentPath: '${bookDir.path}/alignment.json',
        );

        // First fast run transcribes with fast and writes tiny.en provenance.
        await service.alignBook(book, model: TranscriptionModel.fast).toList();
        expect(fake.downloadedModels, [TranscriptionModel.fast]);
        expect(fake.transcribedModels, [TranscriptionModel.fast]);
        final fastMap = await storage.loadAlignment(alignedBook);
        expect(
          fastMap!.modelIdentifier,
          TranscriptionModel.fast.modelIdentifier,
        );
        expect(fastMap.words, hasLength(2));

        // Second fast run hits cache without transcribing again.
        final secondFastStages = await service
            .alignBook(book, model: TranscriptionModel.fast)
            .toList();
        expect(
          secondFastStages.any(
            (s) => s.label.startsWith('Loaded cached transcript'),
          ),
          isTrue,
        );
        expect(fake.transcribedModels, [TranscriptionModel.fast]);

        // Re-aligning with standard must NOT reuse tiny.en cache.
        await service
            .alignBook(book, model: TranscriptionModel.standard)
            .toList();
        expect(fake.transcribedModels, [
          TranscriptionModel.fast,
          TranscriptionModel.standard,
        ]);
        final stdMap = await storage.loadAlignment(alignedBook);
        expect(
          stdMap!.modelIdentifier,
          TranscriptionModel.standard.modelIdentifier,
        );
        expect(stdMap.words, hasLength(3));
      },
    );

    test(
      'alignBook reuses legacy unkeyed cache for standard but not for fast',
      () async {
        final book = await createBook();
        final audioHash = await audioSha256(File(book.audioPath!));
        await cacheDir.create(recursive: true);
        await File('${cacheDir.path}/$audioHash.json').writeAsString(
          jsonEncode({
            'version': 2,
            'words': [
              const AudioWord(
                text: 'Ishmael',
                startSeconds: 0.5,
                endSeconds: 1.0,
                confidence: 1,
              ).toJson(),
            ],
          }),
        );

        final fake = _RecordingTranscriber(
          wordsByModel: {
            TranscriptionModel.fast: const [
              AudioWord(
                text: 'westward',
                startSeconds: 2.0,
                endSeconds: 2.5,
                confidence: 1,
              ),
            ],
          },
        );
        final service = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriber: fake,
        );

        final stdStages = await service
            .alignBook(book, model: TranscriptionModel.standard)
            .toList();
        expect(
          stdStages.any((s) => s.label.startsWith('Loaded cached transcript')),
          isTrue,
        );
        expect(fake.transcribedModels, isEmpty);

        // Fast mode must ignore the legacy unkeyed cache and transcribe with tiny.en.
        await service.alignBook(book, model: TranscriptionModel.fast).toList();
        expect(fake.transcribedModels, [TranscriptionModel.fast]);
      },
    );

    test(
      'alignBook reuses cached transcripts between Normal and Light, and between Fast and Light and fast',
      () async {
        final book = await createBook();
        final fake = _RecordingTranscriber(
          wordsByModel: {
            TranscriptionModel.standard: const [
              AudioWord(
                text: 'Ishmael',
                startSeconds: 1.0,
                endSeconds: 1.5,
                confidence: 1,
              ),
              AudioWord(
                text: 'westward',
                startSeconds: 2.0,
                endSeconds: 2.5,
                confidence: 1,
              ),
            ],
            TranscriptionModel.fast: const [
              AudioWord(
                text: 'Ishmael',
                startSeconds: 1.2,
                endSeconds: 1.6,
                confidence: 1,
              ),
            ],
          },
        );
        final service = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriber: fake,
        );
        final bookDir = await storage.bookDir(book.id);
        final alignedBook = book.copyWith(
          alignmentPath: '${bookDir.path}/alignment.json',
        );

        // Normal populates the base.en cache using balanced performance.
        await service
            .alignBook(
              book,
              model: AlignmentChoice.normal.model,
              performance: AlignmentChoice.normal.performance,
            )
            .toList();
        expect(fake.transcribedModels, [TranscriptionModel.standard]);
        expect(fake.transcribedPerformances, [
          TranscriptionPerformance.balanced,
        ]);

        // Light reuses Normal's base.en cache without re-transcribing.
        final lightStages = await service
            .alignBook(
              book,
              model: AlignmentChoice.light.model,
              performance: AlignmentChoice.light.performance,
            )
            .toList();
        expect(
          lightStages.any((s) => s.label.startsWith('Loaded cached transcript')),
          isTrue,
        );
        expect(fake.transcribedModels, [TranscriptionModel.standard]);
        expect(
          (await storage.loadAlignment(alignedBook))!.modelIdentifier,
          TranscriptionModel.standardModelIdentifier,
        );

        // Fast transcribes with tiny.en and max performance.
        await service
            .alignBook(
              book,
              model: AlignmentChoice.fast.model,
              performance: AlignmentChoice.fast.performance,
            )
            .toList();
        expect(fake.transcribedModels, [
          TranscriptionModel.standard,
          TranscriptionModel.fast,
        ]);
        expect(fake.transcribedPerformances, [
          TranscriptionPerformance.balanced,
          TranscriptionPerformance.max,
        ]);

        // Light and fast reuses Fast's tiny.en cache without re-transcribing.
        final lightFastStages = await service
            .alignBook(
              book,
              model: AlignmentChoice.lightFast.model,
              performance: AlignmentChoice.lightFast.performance,
            )
            .toList();
        expect(
          lightFastStages.any(
            (s) => s.label.startsWith('Loaded cached transcript'),
          ),
          isTrue,
        );
        expect(fake.transcribedModels, [
          TranscriptionModel.standard,
          TranscriptionModel.fast,
        ]);
        expect(
          (await storage.loadAlignment(alignedBook))!.modelIdentifier,
          TranscriptionModel.fastModelIdentifier,
        );
      },
    );

    test(
      'WhisperTranscriber spawns pool using explicit per-job performance instead of global notifier',
      () async {
        final spawnedConfigs = <({int count, int threads})>[];
        final prevPerf = activeTranscriptionPerformance.value;
        addTearDown(() => activeTranscriptionPerformance.value = prevPerf);
        activeTranscriptionPerformance.value = TranscriptionPerformance.max;

        final transcriber = WhisperTranscriber(
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                spawnedConfigs.add((
                  count: count,
                  threads: numThreadsPerWorker,
                ));
                return _FakePool(tag: '$count:$numThreadsPerWorker');
              },
        );
        addTearDown(transcriber.dispose);

        await transcriber.transcribeSamples(
          Float32List(16),
          16000,
          model: TranscriptionModel.standard,
          performance: TranscriptionPerformance.light,
        );
        final lightCfg = WhisperConfig.forLevel(TranscriptionPerformance.light);
        expect(spawnedConfigs, [
          (count: lightCfg.workerCount, threads: lightCfg.threadsPerWorker),
        ]);

        // Subsequent job with explicit balanced performance respawns with balanced config.
        await transcriber.transcribeSamples(
          Float32List(16),
          16000,
          model: TranscriptionModel.standard,
          performance: TranscriptionPerformance.balanced,
        );
        final balancedCfg = WhisperConfig.forLevel(
          TranscriptionPerformance.balanced,
        );
        expect(spawnedConfigs.last, (
          count: balancedCfg.workerCount,
          threads: balancedCfg.threadsPerWorker,
        ));
      },
    );

    test(
      'Light performance avoids queued extra PCM chunk buffer and retires the pool when its last lease releases',
      () async {
        var inFlight = 0;
        var maxInFlight = 0;
        var dispatched = 0;
        final spawnedPools = <_FakePool>[];

        final transcriber = WhisperTranscriber(
          applicationSupportDirectoryProvider: () async => temp,
          poolSpawner:
              ({
                required encoderPath,
                required decoderPath,
                required tokensPath,
                required useNNAPI,
                required count,
                required numThreadsPerWorker,
                bool preferCpuProvider = false,
                WhisperSessionOptions sessionOptions =
                    WhisperSessionOptions.defaults,
                List<String> providerConfigDirs = const [],
              }) async {
                late final _FakePool pool;
                pool = _FakePool(
                  tag: 'light-${spawnedPools.length}',
                  onTranscribe: () async {
                    dispatched++;
                    inFlight++;
                    if (inFlight > maxInFlight) maxInFlight = inFlight;
                    await Future<void>.delayed(const Duration(milliseconds: 5));
                    inFlight--;
                    return [
                      AudioWord(
                        text: 'word$dispatched',
                        startSeconds: 0.1,
                        endSeconds: 0.2,
                        confidence: 1,
                      ),
                    ];
                  },
                );
                spawnedPools.add(pool);
                return pool;
              },
        );
        addTearDown(transcriber.dispose);

        // 3 chunks of 1 second each (16000 * 2 bytes per second).
        final oneSecPcm = Uint8List(16000 * 2);
        final pcmStream = Stream<List<int>>.fromIterable([
          oneSecPcm,
          oneSecPcm,
          oneSecPcm,
        ]);

        final events = await transcriber
            .transcribePcmStreamForTesting(
              pcmStream,
              model: TranscriptionModel.standard,
              performance: TranscriptionPerformance.light,
              totalSeconds: 3.0,
              chunkSeconds: 1,
              overlapSeconds: 0,
            )
            .toList();

        expect(dispatched, 3);
        // Light mode drains each chunk before dispatching the next -> never >1 in flight.
        expect(maxInFlight, 1);
        expect(events.last.words, hasLength(3));
        // Light pool retires and disposes immediately when its last lease ends.
        await Future<void>.delayed(Duration.zero);
        expect(spawnedPools, hasLength(1));
        expect(spawnedPools.single.disposed, isTrue);

        // Balanced mode keeps its pool resident after finishing.
        final balancedPcm = Stream<List<int>>.fromIterable([oneSecPcm]);
        await transcriber
            .transcribePcmStreamForTesting(
              balancedPcm,
              model: TranscriptionModel.standard,
              performance: TranscriptionPerformance.balanced,
              totalSeconds: 1.0,
              chunkSeconds: 1,
              overlapSeconds: 0,
            )
            .toList();
        await Future<void>.delayed(Duration.zero);
        expect(spawnedPools, hasLength(2));
        expect(spawnedPools.last.disposed, isFalse);
      },
    );
  });
}
