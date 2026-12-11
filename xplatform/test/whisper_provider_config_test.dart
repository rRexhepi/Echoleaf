import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:ink_and_echo/whisper/whisper_isolate.dart';
import 'package:ink_and_echo/whisper/whisper_provider_config.dart';
import 'package:ink_and_echo/whisper/whisper_transcriber.dart';

class _NoopRecognizer implements WhisperRecognizerHandle {
  const _NoopRecognizer();

  @override
  List<AudioWord> decode(Float32List samples, int sampleRate) => const [];

  @override
  void free() {}
}

class _CapturingPool implements WhisperInferencePool {
  bool disposed = false;

  @override
  int get size => 1;

  @override
  Future<List<AudioWord>> transcribe(
    Float32List samples,
    int sampleRate,
  ) async => const [
    AudioWord(text: 'ok', startSeconds: 0, endSeconds: 0.5, confidence: 1),
  ];

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}

/// Top-level factory sendable across `Isolate.spawn`.
///
/// Records the resolved `provider` string and live config-file contents (if a
/// `:configPath` suffix is present) into a marker file inside `decoderPath`.
/// Throws when `tokensPath == 'fail'` so cleanup-on-init-error can be verified.
WhisperRecognizerHandle _recordingProviderFactory({
  required String encoderPath,
  required String decoderPath,
  required String tokensPath,
  required bool useNNAPI,
  required int numThreads,
  required String provider,
}) {
  final colon = provider.indexOf(':');
  String configContents = '';
  bool configExistedDuringInit = false;
  String configPath = '';
  if (colon >= 0) {
    configPath = provider.substring(colon + 1);
    final f = File(configPath);
    configExistedDuringInit = f.existsSync();
    if (configExistedDuringInit) {
      configContents = f.readAsStringSync();
    }
  }
  final stamp = DateTime.now().microsecondsSinceEpoch;
  File(
    '$decoderPath/init-$stamp-${provider.hashCode}.log',
  ).writeAsStringSync(
    'provider=$provider\n'
    'configPath=$configPath\n'
    'existed=$configExistedDuringInit\n'
    'contents=$configContents',
  );
  if (tokensPath == 'fail') {
    throw StateError('simulated recognizer init failure');
  }
  return const _NoopRecognizer();
}

/// Lists [dir] even past MAX_PATH: on Windows, Dart's listSync of a folder
/// over 260 characters fails unless the path carries the `\\?\` prefix.
List<FileSystemEntity> _listLongPath(Directory dir) {
  if (!Platform.isWindows) return dir.listSync();
  return Directory('\\\\?\\${dir.path.replaceAll('/', '\\')}').listSync();
}

void main() {
  group('WhisperSessionOptions & WhisperProviderConfigFile', () {
    late Directory temp;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-ort-cfg-test-');
    });

    tearDown(() async {
      if (temp.existsSync()) {
        await temp.delete(recursive: true);
      }
    });

    test('formats ORT session options and respects empty defaults', () {
      expect(WhisperSessionOptions.defaults.isEmpty, isTrue);
      expect(WhisperSessionOptions.defaults.toConfigFileContents(), isEmpty);

      expect(WhisperConfig.lightSessionOptions.isEmpty, isFalse);
      expect(
        WhisperConfig.lightSessionOptions.toConfigFileContents(),
        'EnableMemPattern=0\nEnableCpuMemArena=0\n',
      );

      const custom = WhisperSessionOptions(
        enableMemPattern: false,
        enableCpuMemArena: true,
      );
      expect(
        custom.toConfigFileContents(),
        'EnableMemPattern=0\nEnableCpuMemArena=1\n',
      );
      expect(
        custom,
        const WhisperSessionOptions(
          enableMemPattern: false,
          enableCpuMemArena: true,
        ),
      );
      expect(custom, isNot(WhisperConfig.lightSessionOptions));
    });

    test(
      'creates unique config files per call and removes them cleanly on dispose',
      () {
        final cwdBefore = Directory.current.path;
        final cfg1 = WhisperProviderConfigFile.tryCreate(
          candidateDirs: [temp.path],
          options: WhisperConfig.lightSessionOptions,
          isWindowsOverride: false,
        );
        final cfg2 = WhisperProviderConfigFile.tryCreate(
          candidateDirs: [temp.path],
          options: WhisperConfig.lightSessionOptions,
          isWindowsOverride: false,
        );
        expect(cfg1, isNotNull);
        expect(cfg2, isNotNull);
        expect(cfg1!.nativePath, isNot(cfg2!.nativePath));
        expect(
          File(cfg1.nativePath).readAsStringSync(),
          'EnableMemPattern=0\nEnableCpuMemArena=0\n',
        );
        expect(
          cfg1.providerStringFor('xnnpack'),
          'xnnpack:${cfg1.nativePath}',
        );
        expect(Directory.current.path, cwdBefore);

        cfg1.dispose();
        cfg1.dispose(); // idempotent
        cfg2.dispose();
        expect(File(cfg1.nativePath).existsSync(), isFalse);
        expect(File(cfg2.nativePath).existsSync(), isFalse);
        expect(temp.listSync(), isEmpty);
      },
    );

    test('falls back cleanly when candidate directories fail creation', () {
      final missing = '${temp.path}/does-not-exist';
      final fileNotDir = File('${temp.path}/not-a-dir')..writeAsStringSync('x');

      // On Android, missing/invalid candidates must NOT probe Directory.systemTemp.
      final androidFallback = WhisperProviderConfigFile.tryCreate(
        candidateDirs: [missing, fileNotDir.path],
        options: WhisperConfig.lightSessionOptions,
        isWindowsOverride: false,
        isAndroidOverride: true,
      );
      expect(androidFallback, isNull);

      // Falls through bad candidates to a later valid candidate.
      final validDir = Directory('${temp.path}/valid')..createSync();
      final recovered = WhisperProviderConfigFile.tryCreate(
        candidateDirs: [missing, fileNotDir.path, validDir.path],
        options: WhisperConfig.lightSessionOptions,
        isWindowsOverride: false,
        isAndroidOverride: true,
      );
      expect(recovered, isNotNull);
      expect(recovered!.nativePath.startsWith(validDir.path), isTrue);
      recovered.dispose();
      expect(validDir.listSync(), isEmpty);
    });

    test(
      'Windows non-ASCII paths probe short-path resolver and fall back safely if unrepresentable',
      () {
        final nonAsciiDir = Directory('${temp.path}/Jos\u00e9')..createSync();
        final asciiAliasDir = Directory('${temp.path}/short-alias')
          ..createSync();

        // Case 1: Resolver cannot produce an ASCII short path -> returns null and cleans up.
        var resolverCalls = 0;
        final unrepresentable = WhisperProviderConfigFile.tryCreate(
          candidateDirs: [nonAsciiDir.path],
          options: WhisperConfig.lightSessionOptions,
          isWindowsOverride: true,
          windowsShortPathResolver: (longPath) {
            resolverCalls++;
            return longPath; // Still non-ASCII (e.g. 8.3 disabled on NTFS).
          },
        );
        expect(resolverCalls, 1);
        expect(unrepresentable, isNull);
        expect(nonAsciiDir.listSync(), isEmpty);

        // Case 2: Resolver returns an ASCII path that points to the real file -> succeeds.
        final shortResolved = WhisperProviderConfigFile.tryCreate(
          candidateDirs: [nonAsciiDir.path],
          options: WhisperConfig.lightSessionOptions,
          isWindowsOverride: true,
          windowsShortPathResolver: (longPath) {
            final link = Link('${asciiAliasDir.path}/s.cfg');
            if (link.existsSync()) link.deleteSync();
            link.createSync(longPath);
            return link.path;
          },
        );
        expect(shortResolved, isNotNull);
        expect(
          WhisperProviderConfigFile.isStrictAsciiPath(
            shortResolved!.nativePath,
          ),
          isTrue,
        );
        expect(
          File(shortResolved.nativePath).readAsStringSync(),
          'EnableMemPattern=0\nEnableCpuMemArena=0\n',
        );
        shortResolved.dispose();
        expect(nonAsciiDir.listSync(), isEmpty);

        // Case 3: Non-ASCII primary falls through to an ASCII secondary candidate.
        final asciiFallback = WhisperProviderConfigFile.tryCreate(
          candidateDirs: [nonAsciiDir.path, asciiAliasDir.path],
          options: WhisperConfig.lightSessionOptions,
          isWindowsOverride: true,
          windowsShortPathResolver: (_) => null,
        );
        expect(asciiFallback, isNotNull);
        expect(asciiFallback!.nativePath.startsWith(asciiAliasDir.path), isTrue);
        asciiFallback.dispose();
        expect(nonAsciiDir.listSync(), isEmpty);
      },
    );

    test(
      'Windows accepts drive-letter colon plus inner space, rejects MAX_PATH >= 260 unless short path fits, and logs fallback without user paths',
      () {
        // Drive letter + inner space survives sherpa-onnx first-colon split and Trim().
        const driveWithSpace =
            r'C:\Users\Jane Doe\AppData\Local\Temp\inkecho-ort-123\s.cfg';
        expect(
          WhisperProviderConfigFile.isValidWindowsNativePath(driveWithSpace),
          isTrue,
        );

        final spacedDir = Directory('${temp.path}/Jane Doe/Temp')
          ..createSync(recursive: true);
        final spacedCfg = WhisperProviderConfigFile.tryCreate(
          candidateDirs: [spacedDir.path],
          options: WhisperConfig.lightSessionOptions,
          isWindowsOverride: true,
        );
        expect(spacedCfg, isNotNull);
        expect(spacedCfg!.nativePath, contains('Jane Doe'));
        expect(
          spacedCfg.providerStringFor('cpu'),
          'cpu:${spacedCfg.nativePath}',
        );
        spacedCfg.dispose();
        expect(spacedDir.listSync(), isEmpty);

        // Exact MAX_PATH (260 including NUL => 259 max characters) boundary.
        const prefix = r'C:\t\';
        final path259 =
            '$prefix${'a' * (WhisperProviderConfigFile.windowsMaxAnsiPathLength - prefix.length)}';
        final path260 = '${path259}b';
        expect(path259.length, 259);
        expect(path260.length, 260);
        expect(
          WhisperProviderConfigFile.isValidWindowsNativePath(path259),
          isTrue,
        );
        expect(
          WhisperProviderConfigFile.isValidWindowsNativePath(path260),
          isFalse,
        );

        // Deep directory pushing `.../inkecho-ort-XXXXXX/s.cfg` past 259 chars.
        final deepSegments = List<String>.filled(8, 'segment_0123456789_abcdef0123456789');
        final deepDir = Directory('${temp.path}/${deepSegments.join('/')}')
          ..createSync(recursive: true);
        expect(deepDir.path.length, greaterThanOrEqualTo(260));

        final shortAliasDir = Directory('${temp.path}/s')..createSync();
        expect(shortAliasDir.path.length, lessThan(200));

        // Too-long path with no short path -> cleans up, returns null, logs debug note without path.
        final logged = <String>[];
        final prevDebugPrint = debugPrint;
        debugPrint = (String? message, {int? wrapWidth}) {
          if (message != null) logged.add(message);
        };
        // On real Windows, Dart's createTempSync fails under a parent of 260+
        // characters (even with LongPathsEnabled), so tryCreate falls back
        // before it reaches the short-path resolver. The fallback is the same.
        var resolverCalled = false;
        try {
          final tooLongFallback = WhisperProviderConfigFile.tryCreate(
            candidateDirs: [deepDir.path],
            options: WhisperConfig.lightSessionOptions,
            isWindowsOverride: true,
            windowsShortPathResolver: (longPath) {
              resolverCalled = true;
              expect(longPath.length, greaterThan(259));
              return null;
            },
          );
          if (!Platform.isWindows) expect(resolverCalled, isTrue);
          expect(tooLongFallback, isNull);
          expect(_listLongPath(deepDir), isEmpty);
        } finally {
          debugPrint = prevDebugPrint;
        }
        expect(logged, isNotEmpty);
        expect(
          logged.join('\n'),
          isNot(contains('segment_0123456789')),
        );
        expect(logged.join('\n'), isNot(contains(temp.path)));

        // Too-long path recovered via <=259-char ASCII short path -> succeeds.
        // Unreachable on real Windows when the temp folder cannot be made there.
        if (!Platform.isWindows || resolverCalled) {
          final recovered = WhisperProviderConfigFile.tryCreate(
            candidateDirs: [deepDir.path],
            options: WhisperConfig.lightSessionOptions,
            isWindowsOverride: true,
            windowsShortPathResolver: (longPath) {
              final link = Link('${shortAliasDir.path}/s.cfg');
              if (link.existsSync()) link.deleteSync();
              link.createSync(longPath);
              return link.path;
            },
          );
          expect(recovered, isNotNull);
          expect(
            WhisperProviderConfigFile.isValidWindowsNativePath(
              recovered!.nativePath,
            ),
            isTrue,
          );
          expect(
            File(recovered.nativePath).readAsStringSync(),
            'EnableMemPattern=0\nEnableCpuMemArena=0\n',
          );
          recovered.dispose();
          expect(_listLongPath(deepDir), isEmpty);
        }
      },
    );

    test('rejects hostile paths with whitespace padding or control chars', () {
      expect(
        WhisperProviderConfigFile.isSafeNativeConfigPath(' /tmp/a.cfg'),
        isFalse,
      );
      expect(
        WhisperProviderConfigFile.isSafeNativeConfigPath('/tmp/a.cfg '),
        isFalse,
      );
      expect(
        WhisperProviderConfigFile.isSafeNativeConfigPath('/tmp/a\nb.cfg'),
        isFalse,
      );
      expect(
        WhisperProviderConfigFile.isStrictAsciiPath(r'C:\Users\Jose\s.cfg'),
        isTrue,
      );
      expect(
        WhisperProviderConfigFile.isStrictAsciiPath('C:\\Users\\Jos\u00e9\\s.cfg'),
        isFalse,
      );
    });
  });

  group('WhisperWorker & WhisperTranscriber session-option integration', () {
    late Directory temp;
    late Directory markerDir;
    late Directory cfgDir;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('inkecho-worker-ort-');
      markerDir = Directory('${temp.path}/markers')..createSync();
      cfgDir = Directory('${temp.path}/cfg')..createSync();
    });

    tearDown(() async {
      if (temp.existsSync()) {
        await temp.delete(recursive: true);
      }
    });

    test(
      'parallel workers each get an isolated provider config file that is deleted after init (and on init error)',
      () async {
        final pool = await WhisperWorkerPool.spawn(
          encoderPath: 'unused',
          decoderPath: markerDir.path,
          tokensPath: 'ok',
          useNNAPI: false,
          count: 2,
          numThreadsPerWorker: 1,
          sessionOptions: WhisperConfig.lightSessionOptions,
          providerConfigDirs: [cfgDir.path],
          recognizerFactory: _recordingProviderFactory,
        );
        await pool.dispose();

        final logs = markerDir.listSync().whereType<File>().toList();
        expect(logs, hasLength(2));
        final seenPaths = <String>{};
        for (final log in logs) {
          final text = log.readAsStringSync();
          expect(text, contains('existed=true'));
          expect(
            text,
            contains('contents=EnableMemPattern=0\nEnableCpuMemArena=0\n'),
          );
          final pathLine = text
              .split('\n')
              .firstWhere((l) => l.startsWith('configPath='));
          final path = pathLine.substring('configPath='.length);
          expect(path, startsWith(cfgDir.path));
          expect(File(path).existsSync(), isFalse);
          seenPaths.add(path);
        }
        // Each worker used its own unique ephemeral path.
        expect(seenPaths, hasLength(2));
        expect(cfgDir.listSync(), isEmpty);

        // Init failure must also remove its ephemeral config directory.
        await expectLater(
          WhisperWorker.spawn(
            encoderPath: 'unused',
            decoderPath: markerDir.path,
            tokensPath: 'fail',
            useNNAPI: false,
            numThreads: 1,
            sessionOptions: WhisperConfig.lightSessionOptions,
            providerConfigDirs: [cfgDir.path],
            recognizerFactory: _recordingProviderFactory,
          ),
          throwsA(isA<StateError>()),
        );
        expect(cfgDir.listSync(), isEmpty);
      },
    );

    test(
      'empty session options pass plain base provider without creating config files',
      () async {
        final worker = await WhisperWorker.spawn(
          encoderPath: 'unused',
          decoderPath: markerDir.path,
          tokensPath: 'ok',
          useNNAPI: false,
          numThreads: 1,
          sessionOptions: WhisperSessionOptions.defaults,
          providerConfigDirs: [cfgDir.path],
          recognizerFactory: _recordingProviderFactory,
        );
        await worker.dispose();

        final log = markerDir.listSync().whereType<File>().single;
        final text = log.readAsStringSync();
        expect(text, contains('provider=cpu\n'));
        expect(text, contains('configPath=\n'));
        expect(cfgDir.listSync(), isEmpty);
      },
    );

    test(
      'resolveBaseProvider uses cpu on Android Light only when config file is available and retains xnnpack on IO fallback',
      () {
        // Android Normal / Fast stay on xnnpack.
        expect(
          WhisperWorker.resolveBaseProvider(
            useNNAPI: false,
            preferCpuProvider: false,
            isAndroidOverride: true,
          ),
          'xnnpack',
        );
        // Android Light / Light and fast with session config file -> cpu.
        expect(
          WhisperWorker.resolveBaseProvider(
            useNNAPI: false,
            preferCpuProvider: true,
            sessionOptionsRequested: true,
            hasProviderConfig: true,
            isAndroidOverride: true,
          ),
          'cpu',
        );
        // Android Light / Light and fast when config file creation fails -> retain xnnpack.
        expect(
          WhisperWorker.resolveBaseProvider(
            useNNAPI: false,
            preferCpuProvider: true,
            sessionOptionsRequested: true,
            hasProviderConfig: false,
            isAndroidOverride: true,
          ),
          'xnnpack',
        );
        // Desktop stays on plain cpu even when config file creation fails.
        expect(
          WhisperWorker.resolveBaseProvider(
            useNNAPI: false,
            preferCpuProvider: false,
            sessionOptionsRequested: true,
            hasProviderConfig: false,
            isAndroidOverride: false,
          ),
          'cpu',
        );
        expect(
          WhisperWorker.resolveBaseProvider(
            useNNAPI: false,
            preferCpuProvider: true,
            sessionOptionsRequested: true,
            hasProviderConfig: false,
            isAndroidOverride: false,
          ),
          'cpu',
        );
        // Explicit NNAPI still wins when enabled.
        expect(
          WhisperWorker.resolveBaseProvider(
            useNNAPI: true,
            preferCpuProvider: true,
            sessionOptionsRequested: true,
            hasProviderConfig: true,
            isAndroidOverride: true,
          ),
          'nnapi',
        );
      },
    );

    test(
      'worker retains xnnpack on Android and plain cpu on desktop when provider config file cannot be created',
      () async {
        final missingDir = '${temp.path}/missing-dir';
        final fileNotDir = File('${temp.path}/not-a-dir')
          ..writeAsStringSync('x');

        // Android Light with valid config dir -> cpu:<path>, cleaned up after init.
        final androidOk = await WhisperWorker.spawn(
          encoderPath: 'unused',
          decoderPath: markerDir.path,
          tokensPath: 'ok',
          useNNAPI: false,
          preferCpuProvider: true,
          numThreads: 2,
          sessionOptions: WhisperConfig.lightSessionOptions,
          providerConfigDirs: [cfgDir.path],
          isAndroidOverride: true,
          recognizerFactory: _recordingProviderFactory,
        );
        await androidOk.dispose();

        final okLog = markerDir.listSync().whereType<File>().single;
        final okText = okLog.readAsStringSync();
        expect(okText, contains('provider=cpu:${cfgDir.path}'));
        expect(okText, contains('existed=true'));
        expect(cfgDir.listSync(), isEmpty);
        okLog.deleteSync();

        // Android Light when neither candidate dir can supply a config file -> plain xnnpack.
        final androidFallback = await WhisperWorker.spawn(
          encoderPath: 'unused',
          decoderPath: markerDir.path,
          tokensPath: 'ok',
          useNNAPI: false,
          preferCpuProvider: true,
          numThreads: 2,
          sessionOptions: WhisperConfig.lightSessionOptions,
          providerConfigDirs: [missingDir, fileNotDir.path],
          isAndroidOverride: true,
          recognizerFactory: _recordingProviderFactory,
        );
        await androidFallback.dispose();

        final androidFallbackLog = markerDir.listSync().whereType<File>().single;
        final androidFallbackText = androidFallbackLog.readAsStringSync();
        expect(androidFallbackText, contains('provider=xnnpack\n'));
        expect(androidFallbackText, contains('configPath=\n'));
        androidFallbackLog.deleteSync();

        // Desktop Light when candidate dirs fail -> plain cpu.
        final desktopFallback = await WhisperWorker.spawn(
          encoderPath: 'unused',
          decoderPath: markerDir.path,
          tokensPath: 'ok',
          useNNAPI: false,
          preferCpuProvider: false,
          numThreads: 2,
          sessionOptions: WhisperConfig.lightSessionOptions,
          providerConfigDirs: [missingDir, fileNotDir.path],
          isAndroidOverride: false,
          recognizerFactory: _recordingProviderFactory,
        );
        await desktopFallback.dispose();

        final desktopFallbackLog = markerDir.listSync().whereType<File>().single;
        final desktopFallbackText = desktopFallbackLog.readAsStringSync();
        expect(desktopFallbackText, contains('provider=cpu\n'));
        expect(desktopFallbackText, contains('configPath=\n'));
      },
    );

    test(
      'WhisperTranscriber forwards Light sessionOptions, skips temp-dir lookup for Normal/Fast, and fences pools when options change',
      () async {
        final recordedOptions = <WhisperSessionOptions>[];
        final recordedPreferCpu = <bool>[];
        final recordedDirs = <List<String>>[];
        final pools = <_CapturingPool>[];
        var tempDirCalls = 0;

        final transcriber = WhisperTranscriber(
          applicationSupportDirectoryProvider: () async => temp,
          temporaryDirectoryProvider: () async {
            tempDirCalls++;
            return cfgDir;
          },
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
                recordedOptions.add(sessionOptions);
                recordedPreferCpu.add(preferCpuProvider);
                recordedDirs.add(providerConfigDirs);
                final pool = _CapturingPool();
                pools.add(pool);
                return pool;
              },
        );
        addTearDown(transcriber.dispose);

        await transcriber.transcribeSamples(
          Float32List(16),
          16000,
          model: TranscriptionModel.standard,
          performance: TranscriptionPerformance.light,
        );
        expect(recordedOptions, [WhisperConfig.lightSessionOptions]);
        expect(recordedPreferCpu, [
          WhisperConfig.forLevel(TranscriptionPerformance.light)
              .preferCpuProvider,
        ]);
        expect(recordedDirs.single.first, cfgDir.path);
        expect(tempDirCalls, 1);
        // Light retires its pool when idle.
        await Future<void>.delayed(Duration.zero);
        expect(pools.single.disposed, isTrue);

        // Normal (balanced) uses default ORT session options, skips temp-dir
        // lookup entirely, and keeps pool resident.
        await transcriber.transcribeSamples(
          Float32List(16),
          16000,
          model: TranscriptionModel.standard,
          performance: TranscriptionPerformance.balanced,
        );
        expect(recordedOptions, [
          WhisperConfig.lightSessionOptions,
          WhisperSessionOptions.defaults,
        ]);
        expect(recordedPreferCpu.last, isFalse);
        expect(recordedDirs.last, isEmpty);
        expect(tempDirCalls, 1);
        await Future<void>.delayed(Duration.zero);
        expect(pools.last.disposed, isFalse);

        // Switching back to Light disposes the balanced pool before spawning Light.
        await transcriber.transcribeSamples(
          Float32List(16),
          16000,
          model: TranscriptionModel.standard,
          performance: TranscriptionPerformance.light,
        );
        expect(pools[1].disposed, isTrue);
        expect(recordedOptions.last, WhisperConfig.lightSessionOptions);
        expect(tempDirCalls, 2);
      },
    );

    test(
      'WhisperTranscriber forwards preferCpuProvider override cleanly when explicitly configured',
      () async {
        final recordedPreferCpu = <bool>[];
        final transcriber = WhisperTranscriber(
          config: const WhisperConfig(
            workerCount: 1,
            threadsPerWorker: 2,
            useNNAPI: false,
            preferCpuProvider: true,
            sessionOptions: WhisperConfig.lightSessionOptions,
          ),
          applicationSupportDirectoryProvider: () async => temp,
          temporaryDirectoryProvider: () async => cfgDir,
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
                recordedPreferCpu.add(preferCpuProvider);
                return _CapturingPool();
              },
        );
        addTearDown(transcriber.dispose);

        await transcriber.transcribeSamples(
          Float32List(16),
          16000,
          model: TranscriptionModel.standard,
        );
        expect(recordedPreferCpu, [true]);
      },
    );
  });

  group('Linux native heap reclamation (malloc_trim)', () {
    test(
      'shouldReclaimLinuxNativeHeap requires Linux, created config, and both Light flags',
      () {
        expect(
          WhisperWorker.shouldReclaimLinuxNativeHeap(
            sessionOptions: WhisperConfig.lightSessionOptions,
            hasProviderConfig: true,
            isLinuxOverride: true,
          ),
          isTrue,
        );
        expect(
          WhisperWorker.shouldReclaimLinuxNativeHeap(
            sessionOptions: WhisperConfig.lightSessionOptions,
            hasProviderConfig: true,
            isLinuxOverride: false,
          ),
          isFalse,
        );
        expect(
          WhisperWorker.shouldReclaimLinuxNativeHeap(
            sessionOptions: WhisperConfig.lightSessionOptions,
            hasProviderConfig: false,
            isLinuxOverride: true,
          ),
          isFalse,
        );
        expect(
          WhisperWorker.shouldReclaimLinuxNativeHeap(
            sessionOptions: WhisperSessionOptions.defaults,
            hasProviderConfig: true,
            isLinuxOverride: true,
          ),
          isFalse,
        );
        expect(
          WhisperWorker.shouldReclaimLinuxNativeHeap(
            sessionOptions: const WhisperSessionOptions(
              enableCpuMemArena: false,
            ),
            hasProviderConfig: true,
            isLinuxOverride: true,
          ),
          isFalse,
        );
        expect(
          WhisperWorker.shouldReclaimLinuxNativeHeap(
            sessionOptions: const WhisperSessionOptions(
              enableMemPattern: false,
            ),
            hasProviderConfig: true,
            isLinuxOverride: true,
          ),
          isFalse,
        );
        expect(
          WhisperWorker.shouldReclaimLinuxNativeHeap(
            sessionOptions: const WhisperSessionOptions(
              enableCpuMemArena: false,
              enableMemPattern: true,
            ),
            hasProviderConfig: true,
            isLinuxOverride: true,
          ),
          isFalse,
        );
      },
    );

    test(
      'resolveNativeHeapReclaimer returns a safe no-op for missing symbols',
      () {
        final missing = WhisperWorker.resolveNativeHeapReclaimer(
          symbolName: 'inkecho_nonexistent_malloc_trim_symbol',
        );
        expect(() {
          missing();
          missing();
        }, returnsNormally);

        final hostDefault = WhisperWorker.resolveNativeHeapReclaimer();
        expect(() {
          hostDefault();
        }, returnsNormally);
      },
    );
  });
}
