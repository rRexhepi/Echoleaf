import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import '../alignment/aligner.dart';
import 'ffmpeg_runner.dart';
import 'transcription_model.dart';
import 'whisper_config.dart';
import 'whisper_isolate.dart';

typedef WhisperPoolSpawner =
    Future<WhisperInferencePool> Function({
      required String encoderPath,
      required String decoderPath,
      required String tokensPath,
      required bool useNNAPI,
      required int count,
      required int numThreadsPerWorker,
      bool preferCpuProvider,
      WhisperSessionOptions sessionOptions,
      List<String> providerConfigDirs,
    });

class TranscribeProgress {
  final String label;
  final double? fraction;

  /// Non-null only on the final emit of a streaming transcribe — carries
  /// the full word list back to the caller.
  final List<AudioWord>? words;
  const TranscribeProgress(this.label, {this.fraction, this.words});
}

/// Whisper transcription on top of `sherpa_onnx` (ONNX Runtime + Whisper).
///
/// Desktop runs ONNX Runtime's CPU execution provider; Android uses XNNPACK
/// for Normal/Fast and CPU with low-memory session options for Light
/// (falling back to XNNPACK if no session config file can be written).
///
/// Model files (encoder.int8.onnx, decoder.int8.onnx, tokens.txt) are
/// downloaded on first run from k2-fsa's HuggingFace mirror — ~161 MB
/// for base.en int8 quantized (Normal / Light) or ~104 MB for tiny.en int8
/// (Fast / Light and fast).
class WhisperTranscriber {
  static bool _bindingsInitialized = false;

  static void _ensureBindingsInitialized() {
    if (_bindingsInitialized) return;
    so.initBindings();
    _bindingsInitialized = true;
  }

  /// Currently cached worker pool (keyed by model + config), retired pools
  /// still finishing an in-flight transcription, and pending async pool
  /// disposals so [dispose] can wait for native recognizers to free cleanly.
  /// At most one native pool is resident at a time: mismatched callers wait
  /// for the active pool to drain and free before spawning a replacement.
  _ManagedPool? _currentPool;
  final Set<_ManagedPool> _retiredPools = {};
  final Set<Future<void>> _pendingDisposals = {};
  final Map<TranscriptionModel, _ActiveDownload> _activeDownloads = {};
  int _disposeEpoch = 0;

  static const _defaultPoolShutdownTimeout = Duration(seconds: 15);

  WhisperTranscriber({
    WhisperConfig? config,
    @visibleForTesting
    Future<Directory> Function()? applicationSupportDirectoryProvider,
    @visibleForTesting
    Future<Directory> Function()? temporaryDirectoryProvider,
    @visibleForTesting WhisperPoolSpawner? poolSpawner,
    @visibleForTesting
    String Function(TranscriptionModel model)? downloadRootForModel,
    @visibleForTesting bool? useWindowsCurlForDownloads,
    @visibleForTesting Duration? poolShutdownTimeout,
  }) : _configOverride = config,
       _appSupportDirProvider =
           applicationSupportDirectoryProvider ??
           getApplicationSupportDirectory,
       _tempDirProvider = temporaryDirectoryProvider ?? getTemporaryDirectory,
       _poolSpawner = poolSpawner,
       _downloadRootForModel = downloadRootForModel,
       _useWindowsCurlForDownloads = useWindowsCurlForDownloads,
       _poolShutdownTimeout =
           poolShutdownTimeout ?? _defaultPoolShutdownTimeout {
    if (_poolSpawner == null) {
      _ensureBindingsInitialized();
    }
  }

  /// When null, the pool resolves [WhisperConfig.forLevel] from the job's
  /// snapshotted performance level (falling back to [WhisperConfig.forHost]).
  final WhisperConfig? _configOverride;
  final Future<Directory> Function() _appSupportDirProvider;
  final Future<Directory> Function() _tempDirProvider;
  final WhisperPoolSpawner? _poolSpawner;
  final String Function(TranscriptionModel model)? _downloadRootForModel;
  final bool? _useWindowsCurlForDownloads;
  final Duration _poolShutdownTimeout;

  WhisperConfig _resolveConfig(TranscriptionPerformance? performance) =>
      _configOverride ??
      (performance != null
          ? WhisperConfig.forLevel(performance)
          : WhisperConfig.forHost());

  bool _isLightPerformance(TranscriptionPerformance? performance) {
    final effective =
        performance ??
        (_configOverride == null ? activeTranscriptionPerformance.value : null);
    return effective == TranscriptionPerformance.light;
  }

  String _downloadRoot(TranscriptionModel model) =>
      _downloadRootForModel?.call(model) ?? model.huggingFaceRoot;

  Future<Directory> _modelDir(
    TranscriptionModel model, {
    bool create = true,
  }) async {
    final base = await _appSupportDirProvider();
    final dir = Directory('${base.path}/${model.directoryName}');
    if (create && !dir.existsSync()) await dir.create(recursive: true);
    return dir;
  }

  /// Returns true when all ONNX and token files for [model] are already cached
  /// under Application Support, without initializing native `sherpa_onnx`
  /// bindings.
  static Future<bool> isModelCachedOnDisk(
    TranscriptionModel model, {
    Future<Directory> Function()? applicationSupportDirectoryProvider,
  }) async {
    final base = await (applicationSupportDirectoryProvider ??
        getApplicationSupportDirectory)();
    final dir = Directory('${base.path}/${model.directoryName}');
    if (!dir.existsSync()) return false;
    for (final name in model.fileNames) {
      final f = File('${dir.path}/$name');
      if (!f.existsSync() || f.lengthSync() == 0) return false;
    }
    return true;
  }

  Future<bool> isModelDownloaded({
    TranscriptionModel model = TranscriptionModel.standard,
  }) => isModelCachedOnDisk(
    model,
    applicationSupportDirectoryProvider: _appSupportDirProvider,
  );

  /// Stream the model download with progress fractions in [0, 1].
  ///
  /// We download three files in sequence (encoder, decoder, tokens). The
  /// fraction we emit is the global byte progress across all three so the
  /// UI bar advances monotonically instead of resetting per file.
  ///
  /// Concurrent callers for the same [model] share one in-flight download
  /// and receive its progress events; each download also stages into an
  /// OS-unique temporary directory inside the model directory before
  /// atomically renaming verified files into place.
  Stream<TranscribeProgress> downloadModel({
    TranscriptionModel model = TranscriptionModel.standard,
  }) async* {
    if (await isModelDownloaded(model: model)) {
      yield const TranscribeProgress('Model ready.', fraction: 1.0);
      return;
    }

    final existing = _activeDownloads[model];
    if (existing != null && !existing.isCancelled) {
      yield* existing.subscribe();
      return;
    }

    late final _ActiveDownload download;
    download = _ActiveDownload(
      initialProgress: TranscribeProgress(
        'Downloading ${model.modelName} model…',
        fraction: 0.0,
      ),
      onCancel: () {
        if (identical(_activeDownloads[model], download)) {
          _activeDownloads.remove(model);
        }
      },
    );
    _activeDownloads[model] = download;
    unawaited(_runSharedDownload(model, download));
    yield* download.subscribe();
  }

  Future<void> _runSharedDownload(
    TranscriptionModel model,
    _ActiveDownload download,
  ) async {
    StreamSubscription<TranscribeProgress>? sub;
    try {
      final done = Completer<void>();
      sub = _downloadModelOnce(
        model,
        cancelSignal: download.cancelSignal,
      ).listen(
        download.emit,
        onError: (Object error, StackTrace stackTrace) {
          if (!done.isCompleted) done.completeError(error, stackTrace);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      unawaited(
        download.cancelSignal.then((_) async {
          try {
            await sub?.cancel();
          } catch (_) {}
          if (!done.isCompleted) done.complete();
        }),
      );
      await done.future;
      if (!download.isCancelled) {
        download.complete();
      }
    } catch (error, stackTrace) {
      if (!download.isCancelled) {
        download.fail(error, stackTrace);
      }
    } finally {
      if (identical(_activeDownloads[model], download)) {
        _activeDownloads.remove(model);
      }
    }
  }

  Stream<TranscribeProgress> _downloadModelOnce(
    TranscriptionModel model, {
    Future<void>? cancelSignal,
  }) async* {
    var cancelled = false;
    cancelSignal?.then((_) => cancelled = true);
    final dir = await _modelDir(model);
    if (cancelled) return;
    final files = model.fileNames;
    final huggingFaceRoot = _downloadRoot(model);
    final stagingDir = await dir.createTemp('.download-');

    try {
      // Windows: Dart's HttpClient uses BoringSSL with bundled roots and
      // rejects certs that Schannel (and curl.exe) would accept — most
      // visibly when an AV is inspecting TLS. Shell out to curl.exe so
      // verification uses the Windows certificate store instead.
      if (_useWindowsCurlForDownloads ?? Platform.isWindows) {
        yield* _downloadModelViaCurl(
          model,
          dir,
          stagingDir,
          files,
          huggingFaceRoot,
          cancelSignal: cancelSignal,
        );
        return;
      }

      // First pass: HEAD each URL to get total bytes so the fraction below
      // is meaningful. If a HEAD fails we still proceed; the bar just runs
      // indeterminate until that file finishes.
      final client = HttpClient();
      unawaited(
        cancelSignal?.then((_) {
          cancelled = true;
          try {
            client.close(force: true);
          } catch (_) {}
        }),
      );
      try {
        var totalBytes = 0;
        final sizes = <String, int>{};
        for (final name in files) {
          if (cancelled) return;
          final req = await client.headUrl(Uri.parse('$huggingFaceRoot/$name'));
          final resp = await req.close();
          final len =
              resp.statusCode == HttpStatus.ok &&
                  resp.headers.value(HttpHeaders.contentEncodingHeader) == null
              ? resp.contentLength
              : -1;
          if (len > 0) sizes[name] = len;
          totalBytes += len > 0 ? len : 0;
          await resp.drain<void>();
        }

        var written = 0;
        for (final name in files) {
          if (cancelled) return;
          final dest = File('${dir.path}/$name');
          final tmp = File('${stagingDir.path}/$name');

          final uri = Uri.parse('$huggingFaceRoot/$name');
          final req = await client.getUrl(uri);
          final resp = await req.close();
          if (cancelled) {
            await resp.drain<void>();
            return;
          }
          if (resp.statusCode != HttpStatus.ok) {
            await resp.drain<void>();
            throw HttpException(
              'Failed to download $name (HTTP ${resp.statusCode})',
              uri: uri,
            );
          }
          final int? expectedLen =
              resp.compressionState ==
                  HttpClientResponseCompressionState.notCompressed
              ? (resp.contentLength > 0 ? resp.contentLength : sizes[name])
              : null;
          var fileWritten = 0;
          final sink = tmp.openWrite();
          try {
            await for (final chunk in resp) {
              if (cancelled) break;
              sink.add(chunk);
              fileWritten += chunk.length;
              written += chunk.length;
              if (totalBytes > 0) {
                yield TranscribeProgress(
                  downloadProgressLabel(model, written, totalBytes),
                  fraction: (written / totalBytes).clamp(0.0, 1.0),
                );
              }
            }
            await sink.close();
          } catch (_) {
            await sink.close();
            if (cancelled) return;
            rethrow;
          }
          if (cancelled) return;
          if (fileWritten == 0 ||
              (expectedLen != null && fileWritten != expectedLen)) {
            throw HttpException(
              'Incomplete download for $name '
              '(got $fileWritten bytes, expected ${expectedLen ?? 'non-empty'})',
              uri: uri,
            );
          }
          await tmp.rename(dest.path);
        }

        if (!cancelled) {
          yield const TranscribeProgress('Model ready.', fraction: 1.0);
        }
      } finally {
        client.close(force: cancelled);
      }
    } finally {
      try {
        if (stagingDir.existsSync()) {
          await stagingDir.delete(recursive: true);
        }
      } catch (_) {}
    }
  }

  @visibleForTesting
  static String downloadProgressLabel(
    TranscriptionModel model,
    int writtenBytes,
    int totalBytes,
  ) {
    final writtenMb = (writtenBytes / 1024 / 1024).toStringAsFixed(0);
    if (totalBytes >= 1024 * 1024) {
      final totalMb = (totalBytes / 1024 / 1024).toStringAsFixed(0);
      return 'Downloading ${model.modelName} model… $writtenMb / $totalMb MB';
    }
    return 'Downloading ${model.modelName} model… $writtenMb MB';
  }

  Stream<TranscribeProgress> _downloadModelViaCurl(
    TranscriptionModel model,
    Directory dir,
    Directory stagingDir,
    List<String> files,
    String huggingFaceRoot, {
    Future<void>? cancelSignal,
  }) async* {
    var cancelled = false;
    Process? activeProcess;
    unawaited(
      cancelSignal?.then((_) {
        cancelled = true;
        try {
          activeProcess?.kill(ProcessSignal.sigterm);
        } catch (_) {}
      }),
    );

    final sizes = <String, int>{};
    var totalBytes = 0;
    for (final name in files) {
      if (cancelled) return;
      final headProcess = await Process.start('curl.exe', [
        '-sIL',
        '--max-time',
        '30',
        '$huggingFaceRoot/$name',
      ]);
      activeProcess = headProcess;
      if (cancelled) {
        try {
          headProcess.kill(ProcessSignal.sigterm);
        } catch (_) {}
        return;
      }
      final stdoutFuture = headProcess.stdout.transform(utf8.decoder).join();
      final stderrFuture = headProcess.stderr.drain<void>();
      final exitCode = await headProcess.exitCode;
      final stdoutText = await stdoutFuture;
      await stderrFuture;
      if (identical(activeProcess, headProcess)) {
        activeProcess = null;
      }
      if (cancelled) return;
      final len = exitCode == 0 ? parseFinalContentLength(stdoutText) : 0;
      if (len > 0) {
        sizes[name] = len;
        totalBytes += len;
      }
    }

    var written = 0;
    for (final name in files) {
      if (cancelled) return;
      final dest = File('${dir.path}/$name');
      final tmp = File('${stagingDir.path}/$name');

      final base = written;
      final process = await Process.start('curl.exe', [
        '-fL',
        '-s',
        '-o',
        tmp.path,
        '$huggingFaceRoot/$name',
      ]);
      activeProcess = process;
      if (cancelled) {
        try {
          process.kill(ProcessSignal.sigterm);
        } catch (_) {}
        return;
      }
      final stderrBuf = StringBuffer();
      process.stderr.transform(utf8.decoder).listen(stderrBuf.write);
      final exitFuture = process.exitCode;
      var done = false;
      // ignore: unawaited_futures
      exitFuture.whenComplete(() => done = true);

      while (!done && !cancelled) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (cancelled) break;
        if (tmp.existsSync() && totalBytes > 0) {
          final cur = base + tmp.lengthSync();
          yield TranscribeProgress(
            downloadProgressLabel(model, cur, totalBytes),
            fraction: (cur / totalBytes).clamp(0.0, 1.0),
          );
        }
      }

      if (cancelled) {
        try {
          process.kill(ProcessSignal.sigterm);
        } catch (_) {}
        return;
      }
      final code = await exitFuture;
      activeProcess = null;
      if (cancelled) return;
      if (code != 0) {
        throw Exception(
          'curl failed for $name (exit $code): ${stderrBuf.toString().trim()}',
        );
      }
      final actualSize = tmp.existsSync() ? tmp.lengthSync() : 0;
      final expectedSize = sizes[name];
      if (actualSize == 0 ||
          (expectedSize != null && actualSize != expectedSize)) {
        throw Exception(
          'Incomplete download for $name '
          '(got $actualSize bytes, expected ${expectedSize ?? 'non-empty'})',
        );
      }
      written = base + actualSize;
      await tmp.rename(dest.path);
    }

    if (!cancelled) {
      yield const TranscribeProgress('Model ready.', fraction: 1.0);
    }
  }

  /// Parses `Content-Length` strictly from the final HTTP response header
  /// block in `curl -sIL` output, returning `0` (unknown) when the final
  /// status is not 200, has no Content-Length, or carries a non-identity
  /// Content-Encoding.
  @visibleForTesting
  static int parseFinalContentLength(String headers) {
    final statusRe = RegExp(r'^HTTP/\S+\s+(\d{3})\b', caseSensitive: false);
    final lengthRe = RegExp(
      r'^content-length:\s*(\d+)\s*$',
      caseSensitive: false,
    );
    final encodingRe = RegExp(
      r'^content-encoding:\s*(\S+)',
      caseSensitive: false,
    );

    int? finalStatus;
    var blockLength = 0;
    var blockCompressed = false;

    for (final rawLine in const LineSplitter().convert(headers)) {
      final line = rawLine.trim();
      final statusMatch = statusRe.firstMatch(line);
      if (statusMatch != null) {
        finalStatus = int.parse(statusMatch.group(1)!);
        blockLength = 0;
        blockCompressed = false;
        continue;
      }
      if (finalStatus == null) continue;

      final lengthMatch = lengthRe.firstMatch(line);
      if (lengthMatch != null) {
        blockLength = int.parse(lengthMatch.group(1)!);
        continue;
      }
      final encodingMatch = encodingRe.firstMatch(line);
      if (encodingMatch != null &&
          encodingMatch.group(1)!.toLowerCase() != 'identity') {
        blockCompressed = true;
      }
    }

    if (finalStatus != HttpStatus.ok || blockCompressed) return 0;
    return blockLength;
  }

  Future<List<String>> _resolveProviderConfigDirs(Directory modelDir) async {
    final dirs = <String>[];
    try {
      final tmp = await _tempDirProvider();
      if (tmp.path.isNotEmpty) {
        dirs.add(tmp.path);
      }
    } catch (_) {}
    if (modelDir.path.isNotEmpty && !dirs.contains(modelDir.path)) {
      dirs.add(modelDir.path);
    }
    return dirs;
  }

  Future<WhisperInferencePool> _spawnPool(
    TranscriptionModel model,
    WhisperConfig config,
  ) async {
    final dir = await _modelDir(model);
    final providerConfigDirs = config.sessionOptions.isEmpty
        ? const <String>[]
        : await _resolveProviderConfigDirs(dir);
    final spawner = _poolSpawner ?? WhisperWorkerPool.spawn;
    return spawner(
      encoderPath: '${dir.path}/${model.encoderFileName}',
      decoderPath: '${dir.path}/${model.decoderFileName}',
      tokensPath: '${dir.path}/${model.tokensFileName}',
      useNNAPI: config.useNNAPI,
      count: config.workerCount,
      numThreadsPerWorker: config.threadsPerWorker,
      preferCpuProvider: config.preferCpuProvider,
      sessionOptions: config.sessionOptions,
      providerConfigDirs: providerConfigDirs,
    );
  }

  /// Acquire a lease on a worker pool matching [model] and [performance]
  /// (or the current host config when omitted). Compatible pools are reused
  /// across jobs; when an existing pool has a different key or was retired, it
  /// keeps running undisturbed while incoming mismatched jobs wait for its
  /// leases to drain and native recognizers to free so at most one pool is
  /// resident at a time.
  ///
  /// Returns `null` if [cancelSignal] fires before a pool is acquired.
  /// Throws [TimeoutException] if a retired pool's native shutdown stalls
  /// past [_poolShutdownTimeout] without allocating a replacement pool.
  Future<(_ManagedPool, WhisperInferencePool, WhisperConfig)?> _acquirePool(
    TranscriptionModel model, {
    TranscriptionPerformance? performance,
    Future<void>? cancelSignal,
    void Function()? onWaiting,
  }) async {
    final epoch = _disposeEpoch;
    while (true) {
      if (_disposeEpoch != epoch) {
        throw StateError('WhisperTranscriber is disposed');
      }
      final config = _resolveConfig(performance);
      final retireWhenIdle = _isLightPerformance(performance);
      final key = _PoolKey(
        model: model,
        workerCount: config.workerCount,
        threadsPerWorker: config.threadsPerWorker,
        useNNAPI: config.useNNAPI,
        preferCpuProvider: config.preferCpuProvider,
        retireWhenIdle: retireWhenIdle,
        sessionOptions: config.sessionOptions,
      );

      final existing = _currentPool;
      if (existing != null && existing.key == key && !existing.retired) {
        existing.activeLeases++;
        try {
          final pool = await existing.poolFuture;
          if (existing.disposed || _disposeEpoch != epoch) {
            throw StateError('WhisperTranscriber is disposed');
          }
          return (existing, pool, config);
        } catch (_) {
          _releasePool(existing);
          rethrow;
        }
      }

      final blocking =
          existing ?? (_retiredPools.isEmpty ? null : _retiredPools.first);
      if (blocking != null) {
        if (identical(_currentPool, blocking)) {
          _currentPool = null;
          _retirePool(blocking);
        }
        if (blocking.activeLeases > 0) {
          onWaiting?.call();
        }
        final drained = await _waitForBlockingPool(
          blocking,
          cancelSignal: cancelSignal,
        );
        if (!drained) return null;
        continue;
      }

      late final _ManagedPool managed;
      final poolFuture = _spawnPool(model, config).then(
        (pool) {
          managed.pool = pool;
          if (managed.retired && managed.activeLeases == 0) {
            _disposeManagedPool(managed);
          }
          return pool;
        },
        onError: (Object error, StackTrace st) {
          if (identical(_currentPool, managed)) {
            _currentPool = null;
          }
          _retiredPools.remove(managed);
          if (!managed.leasesReleased.isCompleted) {
            managed.leasesReleased.complete();
          }
          if (!managed.drained.isCompleted) {
            managed.drained.complete();
          }
          Error.throwWithStackTrace(error, st);
        },
      );

      managed = _ManagedPool(key: key, poolFuture: poolFuture);
      managed.activeLeases = 1;
      _currentPool = managed;

      try {
        final pool = await managed.poolFuture;
        if (managed.disposed || _disposeEpoch != epoch) {
          throw StateError('WhisperTranscriber is disposed');
        }
        return (managed, pool, config);
      } catch (_) {
        _releasePool(managed);
        rethrow;
      }
    }
  }

  /// Waits for [blocking] to release active leases (cancellable promptly,
  /// never timing out while active transcription is legitimately running) and
  /// then bounds waiting on its native shutdown to [_poolShutdownTimeout].
  Future<bool> _waitForBlockingPool(
    _ManagedPool blocking, {
    Future<void>? cancelSignal,
  }) async {
    if (blocking.activeLeases > 0 && !blocking.leasesReleased.isCompleted) {
      if (cancelSignal != null) {
        final outcome = await _raceCancel(
          blocking.leasesReleased.future.then((_) => true),
          cancelSignal,
        );
        if (outcome != true) return false;
      } else {
        await blocking.leasesReleased.future;
      }
    }

    if (blocking.drained.isCompleted) return true;

    final startedAt = blocking.shutdownStartedAt;
    final remaining = startedAt == null
        ? _poolShutdownTimeout
        : _poolShutdownTimeout - DateTime.now().difference(startedAt);
    if (remaining <= Duration.zero) {
      throw TimeoutException(
        'Timed out waiting for previous Whisper worker pool to shut down.',
        _poolShutdownTimeout,
      );
    }

    final done = Completer<bool>();
    final timer = Timer(remaining, () {
      if (!done.isCompleted) {
        done.completeError(
          TimeoutException(
            'Timed out waiting for previous Whisper worker pool to shut down.',
            _poolShutdownTimeout,
          ),
        );
      }
    });

    unawaited(
      blocking.drained.future.then((_) {
        if (!done.isCompleted) done.complete(true);
      }),
    );
    if (cancelSignal != null) {
      unawaited(
        cancelSignal.then((_) {
          if (!done.isCompleted) done.complete(false);
        }),
      );
    }

    try {
      return await done.future;
    } finally {
      timer.cancel();
    }
  }

  static Future<T?> _raceCancel<T>(Future<T> future, Future<void> cancel) {
    final completer = Completer<T?>();
    future.then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    cancel.then((_) {
      if (!completer.isCompleted) completer.complete(null);
    });
    return completer.future;
  }

  void _releasePool(_ManagedPool managed) {
    if (managed.activeLeases > 0) {
      managed.activeLeases--;
    }
    if (managed.activeLeases == 0 &&
        managed.key.retireWhenIdle &&
        !managed.retired) {
      if (identical(_currentPool, managed)) {
        _currentPool = null;
      }
      _retirePool(managed);
      return;
    }
    if (managed.retired && managed.activeLeases == 0) {
      if (!managed.leasesReleased.isCompleted) {
        managed.leasesReleased.complete();
      }
      _disposeManagedPool(managed);
    }
  }

  void _retirePool(_ManagedPool managed) {
    managed.retired = true;
    _retiredPools.add(managed);
    if (managed.activeLeases == 0) {
      if (!managed.leasesReleased.isCompleted) {
        managed.leasesReleased.complete();
      }
      _disposeManagedPool(managed);
    }
  }

  void _disposeManagedPool(_ManagedPool managed) {
    if (managed.disposed) return;
    final pool = managed.pool;
    if (pool == null) return;
    managed.disposed = true;
    managed.shutdownStartedAt = DateTime.now();
    final future = Future<void>.sync(pool.dispose)
        .catchError((Object e) {
          debugPrint('WhisperWorkerPool dispose: $e');
        })
        .whenComplete(() {
          _retiredPools.remove(managed);
          if (!managed.drained.isCompleted) {
            managed.drained.complete();
          }
        });
    _pendingDisposals.add(future);
    unawaited(future.whenComplete(() => _pendingDisposals.remove(future)));
  }

  /// Run transcription on a whole file. Used only when the audio is short
  /// enough to fit in one whisper pass — long audiobooks always go
  /// through [transcribeChunked].
  Future<List<AudioWord>> transcribe(
    File audio, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    Future<void>? cancelSignal,
  }) async {
    var cancelled = false;
    unawaited(cancelSignal?.then((_) => cancelled = true));
    final wavPath = await _toWav(audio);
    try {
      if (cancelled) return const [];
      return await _transcribeWav(
        wavPath,
        model: model,
        performance: performance,
        cancelSignal: cancelSignal,
      );
    } finally {
      if (wavPath != audio.path) {
        try {
          await File(wavPath).delete();
        } catch (_) {}
      }
    }
  }

  /// Chunked transcribe.
  ///
  /// **Whisper's encoder accepts exactly 30 seconds of audio.** Anything
  /// longer than 30 s gets silently truncated by sherpa-onnx; anything
  /// shorter gets padded with silence. Earlier versions of this code fed
  /// 600 s chunks and got back only ~70 words per chunk — that's because
  /// only the first 30 s of each chunk was actually transcribed. We now
  /// chunk at the native window: 28 s of fresh audio plus 2 s overlap =
  /// 30 s per Whisper call. The 2 s overlap covers words straddling
  /// boundaries; duplicates are pruned in [_appendWithOverlapDedup].
  ///
  /// Desktop uses a single long-lived ffmpeg process that decodes the
  /// whole audiobook once and streams 16 kHz mono s16le PCM to stdout.
  /// Dart slices the byte stream into overlap-aware chunks and feeds the
  /// recognizer's `acceptWaveform` directly.
  ///
  /// Mobile keeps a per-chunk decode (MediaCodec on Android, no live PCM
  /// pipe), but uses the same overlap + dedup.
  Stream<TranscribeProgress> transcribeChunked(
    File audio, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    int chunkSeconds = 28,
    int overlapSeconds = 2,
  }) {
    final cancelCompleter = Completer<void>();
    final finished = Completer<void>();
    late final StreamController<TranscribeProgress> controller;

    void emit(TranscribeProgress progress) {
      if (!cancelCompleter.isCompleted && !controller.isClosed) {
        controller.add(progress);
      }
    }

    Future<void> run() async {
      StreamSubscription<TranscribeProgress>? streamingSub;
      try {
        emit(const TranscribeProgress('Preparing audio…', fraction: 0));
        if (cancelCompleter.isCompleted) return;

        final totalSeconds = await _raceCancel(
          _probeDurationSeconds(audio),
          cancelCompleter.future,
        );
        if (totalSeconds == null || cancelCompleter.isCompleted) return;

        if (totalSeconds <= 0 || totalSeconds <= chunkSeconds.toDouble()) {
          emit(
            const TranscribeProgress('Transcribing audiobook…', fraction: null),
          );
          final words = await transcribe(
            audio,
            model: model,
            performance: performance,
            cancelSignal: cancelCompleter.future,
          );
          if (cancelCompleter.isCompleted) return;
          emit(TranscribeProgress('Transcribed.', fraction: 1.0, words: words));
          return;
        }

        final streamDone = Completer<void>();
        streamingSub = _transcribeStreaming(
          audio,
          model: model,
          performance: performance,
          totalSeconds: totalSeconds,
          chunkSeconds: chunkSeconds,
          overlapSeconds: overlapSeconds,
          cancelSignal: cancelCompleter.future,
        ).listen(
          emit,
          onError: (Object error, StackTrace stackTrace) {
            if (!streamDone.isCompleted) {
              streamDone.completeError(error, stackTrace);
            }
          },
          onDone: () {
            if (!streamDone.isCompleted) streamDone.complete();
          },
          cancelOnError: true,
        );
        unawaited(
          cancelCompleter.future.then((_) async {
            final sub = streamingSub;
            streamingSub = null;
            if (sub != null) {
              try {
                await sub.cancel();
              } catch (_) {}
            }
            if (!streamDone.isCompleted) streamDone.complete();
          }),
        );
        await streamDone.future;
      } catch (error, stackTrace) {
        if (!cancelCompleter.isCompleted && !controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      } finally {
        final sub = streamingSub;
        streamingSub = null;
        if (sub != null) {
          try {
            await sub.cancel();
          } catch (_) {}
        }
        if (!finished.isCompleted) {
          finished.complete();
        }
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      }
    }

    controller = StreamController<TranscribeProgress>(
      onListen: () {
        unawaited(run());
      },
      onCancel: () {
        if (!cancelCompleter.isCompleted) {
          cancelCompleter.complete();
        }
        return finished.future;
      },
    );
    return controller.stream;
  }

  /// Streaming path: one decode source for the whole file, raw PCM
  /// streamed to Dart. Desktop uses a long-lived ffmpeg process on stdout.
  /// Android uses an EventChannel backed by MediaExtractor + MediaCodec.
  Stream<TranscribeProgress> _transcribeStreaming(
    File audio, {
    required TranscriptionModel model,
    TranscriptionPerformance? performance,
    required double totalSeconds,
    required int chunkSeconds,
    required int overlapSeconds,
    Future<void>? cancelSignal,
  }) {
    const sampleRate = 16000;
    final runner = FfmpegRunner.instance;
    Process? proc;
    StreamSubscription<String>? stderrSub;
    final stderrBuf = StringBuffer();

    return _transcribePcmStream(
      (config) async {
        if (runner.useNativeAndroid) {
          return runner.startNativeStream(
            inputPath: audio.path,
            maxInFlightEvents: config.androidPcmMaxInFlightEvents,
          );
        }
        proc = await runner.startFfmpeg([
          '-nostdin',
          '-loglevel',
          'error',
          '-i',
          audio.path,
          '-ar',
          '$sampleRate',
          '-ac',
          '1',
          '-f',
          's16le',
          '-',
        ]);
        stderrSub = proc!.stderr
            .transform(utf8.decoder)
            .listen(stderrBuf.write);
        return proc!.stdout;
      },
      model: model,
      performance: performance,
      totalSeconds: totalSeconds,
      chunkSeconds: chunkSeconds,
      overlapSeconds: overlapSeconds,
      cancelSignal: cancelSignal,
      onCompleted: (allWords) async {
        if (proc != null) {
          final code = await proc!.exitCode;
          if (code != 0 && allWords.isEmpty) {
            throw StateError(
              'ffmpeg exited with code $code while streaming '
              '${audio.path}:\n${stderrBuf.toString().trim()}',
            );
          }
        }
      },
      onCleanup: () async {
        await stderrSub?.cancel();
        try {
          proc?.kill(ProcessSignal.sigterm);
        } catch (_) {}
      },
    );
  }

  @visibleForTesting
  Stream<TranscribeProgress> transcribePcmStreamForTesting(
    Stream<List<int>> pcmStream, {
    required TranscriptionModel model,
    TranscriptionPerformance? performance,
    required double totalSeconds,
    int chunkSeconds = 28,
    int overlapSeconds = 2,
    void Function()? onOpenPcmStream,
  }) => _transcribePcmStream(
    (_) async {
      onOpenPcmStream?.call();
      return pcmStream;
    },
    model: model,
    performance: performance,
    totalSeconds: totalSeconds,
    chunkSeconds: chunkSeconds,
    overlapSeconds: overlapSeconds,
  );

  Stream<TranscribeProgress> _transcribePcmStream(
    Future<Stream<List<int>>> Function(WhisperConfig config) openPcmStream, {
    required TranscriptionModel model,
    TranscriptionPerformance? performance,
    required double totalSeconds,
    required int chunkSeconds,
    required int overlapSeconds,
    Future<void>? cancelSignal,
    Future<void> Function(List<AudioWord> allWords)? onCompleted,
    Future<void> Function()? onCleanup,
  }) {
    final cancelCompleter = Completer<void>();
    if (cancelSignal != null) {
      unawaited(
        cancelSignal.then((_) {
          if (!cancelCompleter.isCompleted) {
            cancelCompleter.complete();
          }
        }),
      );
    }
    final finished = Completer<void>();
    late final StreamController<TranscribeProgress> controller;

    Future<void> run() async {
      const sampleRate = 16000;
      const bytesPerSample = 2;
      final chunkBytes = chunkSeconds * sampleRate * bytesPerSample;
      final overlapBytes = overlapSeconds * sampleRate * bytesPerSample;

      final pending = <_PendingChunk>[];
      _ManagedPool? managedPool;
      StreamIterator<List<int>>? pcmIter;

      void emit(TranscribeProgress progress) {
        if (!cancelCompleter.isCompleted && !controller.isClosed) {
          controller.add(progress);
        }
      }

      try {
        var emittedWaiting = false;
        final acquired = await _acquirePool(
          model,
          performance: performance,
          cancelSignal: cancelCompleter.future,
          onWaiting: () {
            if (emittedWaiting) return;
            emittedWaiting = true;
            emit(
              const TranscribeProgress(
                'Waiting for active transcription to finish…',
                fraction: null,
              ),
            );
          },
        );
        if (acquired == null) return;
        final (acquiredManaged, pool, config) = acquired;
        managedPool = acquiredManaged;
        if (cancelCompleter.isCompleted) return;

        final pcmStream = await openPcmStream(config);
        if (cancelCompleter.isCompleted) return;

        final acc = BytesBuilder(copy: false);
        var chunkIndex = 0;
        Uint8List carryOver = Uint8List(0);
        final allWords = <AudioWord>[];
        // Light mode drains each chunk before reading/converting the next so
        // no extra queued Float32 PCM buffer sits in RAM alongside the active
        // chunk, while preserving the exact 28 s + 2 s chunk samples. Drive
        // from the acquired pool key so mutable host state cannot drift mid-run.
        final maxInFlight = acquiredManaged.key.retireWhenIdle ? 0 : pool.size;

        void dispatchChunk(Uint8List newBytes, {required bool isLast}) {
          final Uint8List samplesBytes = carryOver.isEmpty
              ? newBytes
              : (Uint8List(carryOver.length + newBytes.length)
                  ..setRange(0, carryOver.length, carryOver)
                  ..setRange(
                    carryOver.length,
                    carryOver.length + newBytes.length,
                    newBytes,
                  ));
          final chunkStartTime = chunkIndex == 0
              ? 0.0
              : (chunkIndex * chunkSeconds - overlapSeconds).toDouble();
          final overlapEndsAt = (chunkIndex * chunkSeconds).toDouble();
          final ci = chunkIndex;

          final samples = _s16leToFloat32(samplesBytes);
          final future = pool.transcribe(samples, sampleRate);
          // Mark the future as handled so an early error on a later chunk or a
          // cancelled stream cannot surface as an unhandled async error while
          // still propagating when awaited in `_drainOldestPending`.
          unawaited(future.then<void>((_) {}, onError: (_) {}));
          pending.add(
            _PendingChunk(
              index: ci,
              chunkStartTime: chunkStartTime,
              overlapEndGlobalTime: overlapEndsAt,
              isFirstChunk: ci == 0,
              future: future,
            ),
          );

          carryOver = (!isLast && samplesBytes.length >= overlapBytes)
              ? Uint8List.fromList(
                  samplesBytes.sublist(samplesBytes.length - overlapBytes),
                )
              : Uint8List(0);
          chunkIndex++;
        }

        pcmIter = StreamIterator<List<int>>(pcmStream);
        while (!cancelCompleter.isCompleted) {
          final hasNext = await _raceCancel(
            pcmIter.moveNext(),
            cancelCompleter.future,
          );
          if (hasNext != true || cancelCompleter.isCompleted) break;
          acc.add(pcmIter.current);
          while (acc.length >= chunkBytes && !cancelCompleter.isCompleted) {
            final all = acc.takeBytes();
            final chunkPiece = Uint8List.sublistView(all, 0, chunkBytes);
            if (all.length > chunkBytes) {
              acc.add(Uint8List.sublistView(all, chunkBytes));
            }
            dispatchChunk(chunkPiece, isLast: false);

            while (pending.length > maxInFlight &&
                !cancelCompleter.isCompleted) {
              final c = await _drainOldestPendingOrCancel(
                pending,
                allWords,
                cancelCompleter.future,
              );
              if (c == null || cancelCompleter.isCompleted) break;
              emit(
                _progressFor(
                  c,
                  label:
                      'Transcribing… '
                      '${(c.chunkStartTime / 60).toStringAsFixed(0)}'
                      ' / ${(totalSeconds / 60).toStringAsFixed(0)} min',
                  totalSeconds: totalSeconds,
                  chunkSeconds: chunkSeconds,
                ),
              );
            }
          }
        }

        if (cancelCompleter.isCompleted) return;

        if (acc.length > 0) {
          final tail = acc.takeBytes();
          dispatchChunk(tail, isLast: true);
        }

        while (pending.isNotEmpty && !cancelCompleter.isCompleted) {
          final c = await _drainOldestPendingOrCancel(
            pending,
            allWords,
            cancelCompleter.future,
          );
          if (c == null || cancelCompleter.isCompleted) break;
          emit(
            _progressFor(
              c,
              label: 'Transcribing final chunks…',
              totalSeconds: totalSeconds,
              chunkSeconds: chunkSeconds,
            ),
          );
        }

        if (cancelCompleter.isCompleted) return;

        if (onCompleted != null) {
          await onCompleted(allWords);
        }

        emit(
          TranscribeProgress(
            'Transcribed ${allWords.length} words.',
            fraction: 1.0,
            words: allWords,
          ),
        );
      } catch (error, stackTrace) {
        if (!cancelCompleter.isCompleted && !controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      } finally {
        try {
          if (pcmIter != null) {
            try {
              await pcmIter.cancel();
            } catch (_) {}
          }
          if (onCleanup != null) {
            try {
              await onCleanup();
            } catch (_) {}
          }
          if (pending.isNotEmpty) {
            await Future.wait(
              pending.map((c) => c.future.then<void>((_) {}, onError: (_) {})),
            );
            pending.clear();
          }
        } finally {
          if (managedPool != null) {
            _releasePool(managedPool);
          }
          if (!finished.isCompleted) {
            finished.complete();
          }
          if (!controller.isClosed) {
            unawaited(controller.close());
          }
        }
      }
    }

    controller = StreamController<TranscribeProgress>(
      onListen: () {
        unawaited(run());
      },
      onCancel: () {
        if (!cancelCompleter.isCompleted) {
          cancelCompleter.complete();
        }
        return finished.future;
      },
    );
    return controller.stream;
  }

  Future<_PendingChunk?> _drainOldestPendingOrCancel(
    List<_PendingChunk> pending,
    List<AudioWord> allWords,
    Future<void> cancelFuture,
  ) async {
    final head = pending.first;
    final words = await _raceCancel(head.future, cancelFuture);
    if (words == null) {
      // Leave `head` in `pending` so `finally` awaits its clean worker drain
      // after immediately tearing down ffmpeg / pcmIter.
      return null;
    }
    pending.removeAt(0);
    _appendWithOverlapDedup(
      allWords,
      words,
      chunkStartTime: head.chunkStartTime,
      overlapEndGlobalTime: head.overlapEndGlobalTime,
      isFirstChunk: head.isFirstChunk,
    );
    return head;
  }

  TranscribeProgress _progressFor(
    _PendingChunk c, {
    required String label,
    required double totalSeconds,
    required int chunkSeconds,
  }) => TranscribeProgress(
    label,
    fraction: totalSeconds > 0
        ? (c.chunkStartTime + chunkSeconds) / totalSeconds
        : null,
  );

  /// Hand a Float32 sample buffer off to the worker pool. Inference runs
  /// on a background isolate; the UI thread keeps responding to OS
  /// heartbeats while we await.
  @visibleForTesting
  Future<List<AudioWord>> transcribeSamples(
    Float32List samples,
    int sampleRate, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    Future<void>? cancelSignal,
  }) async {
    final acquired = await _acquirePool(
      model,
      performance: performance,
      cancelSignal: cancelSignal,
    );
    if (acquired == null) return const [];
    final (managedPool, pool, _) = acquired;
    try {
      return await pool.transcribe(samples, sampleRate);
    } finally {
      _releasePool(managedPool);
    }
  }

  /// Run sherpa_onnx on a prepared 16 kHz mono PCM WAV. Whisper emits BPE
  /// tokens (sub-word pieces); they're regrouped into words by
  /// `_tokensToWords` downstream.
  Future<List<AudioWord>> _transcribeWav(
    String wavPath, {
    required TranscriptionModel model,
    TranscriptionPerformance? performance,
    Future<void>? cancelSignal,
  }) async {
    _ensureBindingsInitialized();
    final wave = so.readWave(wavPath);
    if (wave.samples.isEmpty) {
      throw StateError('Cannot read WAV: $wavPath');
    }
    return transcribeSamples(
      wave.samples,
      wave.sampleRate,
      model: model,
      performance: performance,
      cancelSignal: cancelSignal,
    );
  }

  /// Decode raw s16le PCM (the format ffmpeg streams when invoked with
  /// `-f s16le`) into a Float32List normalized to `[-1, 1]`, which is what
  /// sherpa_onnx's `acceptWaveform` expects.
  static Float32List _s16leToFloat32(Uint8List bytes) {
    final n = bytes.length ~/ 2;
    final out = Float32List(n);
    final view = ByteData.sublistView(bytes);
    for (var i = 0; i < n; i++) {
      out[i] = view.getInt16(i * 2, Endian.little) / 32768.0;
    }
    return out;
  }

  /// Append a chunk's worth of words to `target`, skipping any that fall
  /// inside the overlap zone *and* duplicate a word the previous chunk
  /// already emitted. Identity is "same normalized text within 0.5 s of an
  /// already-emitted word."
  static void _appendWithOverlapDedup(
    List<AudioWord> target,
    List<AudioWord> chunkWords, {
    required double chunkStartTime,
    required double overlapEndGlobalTime,
    required bool isFirstChunk,
  }) {
    for (final w in chunkWords) {
      final gstart = w.startSeconds + chunkStartTime;
      final gend = w.endSeconds + chunkStartTime;
      if (!isFirstChunk && gstart < overlapEndGlobalTime) {
        final normT = _normalizeForDedup(w.text);
        var dup = false;
        // Scan backward through recently-emitted words. Once we're more
        // than ~6 seconds older than the candidate we're well outside any
        // plausible overlap window — stop.
        for (var i = target.length - 1; i >= 0; i--) {
          final e = target[i];
          if (gstart - e.startSeconds > 6.0) break;
          if ((e.startSeconds - gstart).abs() < 0.5 &&
              _normalizeForDedup(e.text) == normT) {
            dup = true;
            break;
          }
        }
        if (dup) continue;
      }
      target.add(
        AudioWord(
          text: w.text,
          startSeconds: gstart,
          endSeconds: gend,
          confidence: w.confidence,
        ),
      );
    }
  }

  static final RegExp _dedupPunctSpace = RegExp(
    r'^[\s\p{P}]+|[\s\p{P}]+$',
    unicode: true,
  );

  static String _normalizeForDedup(String s) =>
      s.replaceAll(_dedupPunctSpace, '').toLowerCase();

  /// Audio probe. Returns 0 on any failure so chunked transcribe falls
  /// back to the single-call path rather than guessing.
  Future<double> _probeDurationSeconds(File audio) =>
      FfmpegRunner.instance.probeDurationSeconds(audio.path);

  /// Ensure the audio is in the shape sherpa_onnx expects: 16 kHz mono
  /// pcm_s16le WAV. Skips conversion if the input already ends in `.wav`
  /// — `readWave` will reject the file with samples.isEmpty if the
  /// header doesn't match, and the caller will see that as a clear error.
  Future<String> _toWav(File audio) async {
    if (audio.path.toLowerCase().endsWith('.wav')) return audio.path;
    final tmp = await getTemporaryDirectory();
    final outPath =
        '${tmp.path}/palimp_full_${DateTime.now().millisecondsSinceEpoch}.wav';
    final result = await FfmpegRunner.instance.decodeToWav(
      inputPath: audio.path,
      outputPath: outPath,
    );
    if (!result.ok) {
      throw StateError('ffmpeg conversion failed: ${result.output}');
    }
    return outPath;
  }

  Future<void> dispose() async {
    _disposeEpoch++;
    final toDispose = <_ManagedPool>{?_currentPool, ..._retiredPools};
    _currentPool = null;
    for (final managed in toDispose) {
      managed.retired = true;
      managed.activeLeases = 0;
      if (!managed.leasesReleased.isCompleted) {
        managed.leasesReleased.complete();
      }
      _retiredPools.add(managed);
      _disposeManagedPool(managed);
    }
    if (_pendingDisposals.isNotEmpty) {
      try {
        await Future.wait(
          List.of(_pendingDisposals),
        ).timeout(_poolShutdownTimeout);
      } on TimeoutException {
        debugPrint(
          'Timed out waiting for WhisperWorkerPool shutdown during dispose',
        );
      }
    }
  }

  /// Retires the cached worker pool so the next transcription respawns it
  /// from the current [WhisperConfig.forHost] and requested model. Any
  /// transcription already in flight keeps running undisturbed and disposes
  /// its retired pool once finished.
  Future<void> resetPool() async {
    final existing = _currentPool;
    _currentPool = null;
    if (existing != null) {
      _retirePool(existing);
    }
  }
}

class _PoolKey {
  const _PoolKey({
    required this.model,
    required this.workerCount,
    required this.threadsPerWorker,
    required this.useNNAPI,
    required this.preferCpuProvider,
    required this.retireWhenIdle,
    required this.sessionOptions,
  });

  final TranscriptionModel model;
  final int workerCount;
  final int threadsPerWorker;
  final bool useNNAPI;
  final bool preferCpuProvider;
  final bool retireWhenIdle;
  final WhisperSessionOptions sessionOptions;

  @override
  bool operator ==(Object other) =>
      other is _PoolKey &&
      other.model == model &&
      other.workerCount == workerCount &&
      other.threadsPerWorker == threadsPerWorker &&
      other.useNNAPI == useNNAPI &&
      other.preferCpuProvider == preferCpuProvider &&
      other.retireWhenIdle == retireWhenIdle &&
      other.sessionOptions == sessionOptions;

  @override
  int get hashCode => Object.hash(
    model,
    workerCount,
    threadsPerWorker,
    useNNAPI,
    preferCpuProvider,
    retireWhenIdle,
    sessionOptions,
  );
}

class _ManagedPool {
  _ManagedPool({required this.key, required this.poolFuture});

  final _PoolKey key;
  final Future<WhisperInferencePool> poolFuture;
  WhisperInferencePool? pool;
  int activeLeases = 0;
  bool retired = false;
  bool disposed = false;
  DateTime? shutdownStartedAt;
  final Completer<void> leasesReleased = Completer<void>();
  final Completer<void> drained = Completer<void>();
}

class _ActiveDownload {
  _ActiveDownload({
    required TranscribeProgress initialProgress,
    VoidCallback? onCancel,
  }) : _latestProgress = initialProgress,
       _onCancel = onCancel;

  TranscribeProgress _latestProgress;
  final VoidCallback? _onCancel;
  final Set<StreamController<TranscribeProgress>> _subscribers = {};
  final Completer<void> _cancelCompleter = Completer<void>();
  bool _hadSubscriber = false;
  bool _done = false;
  Object? _error;
  StackTrace? _stackTrace;

  Future<void> get cancelSignal => _cancelCompleter.future;
  bool get isCancelled => _cancelCompleter.isCompleted;

  Stream<TranscribeProgress> subscribe() {
    late final StreamController<TranscribeProgress> controller;
    controller = StreamController<TranscribeProgress>(
      onListen: () {
        if (_cancelCompleter.isCompleted) {
          unawaited(controller.close());
          return;
        }
        _hadSubscriber = true;
        controller.add(_latestProgress);
        if (_done) {
          if (_error != null) {
            controller.addError(_error!, _stackTrace);
          }
          unawaited(controller.close());
          return;
        }
        _subscribers.add(controller);
      },
      onCancel: () {
        _subscribers.remove(controller);
        if (_hadSubscriber &&
            _subscribers.isEmpty &&
            !_done &&
            !_cancelCompleter.isCompleted) {
          _cancelCompleter.complete();
          _onCancel?.call();
        }
      },
    );
    return controller.stream;
  }

  void emit(TranscribeProgress progress) {
    if (_done) return;
    _latestProgress = progress;
    for (final sub in List.of(_subscribers)) {
      if (!sub.isClosed) sub.add(progress);
    }
  }

  void complete() {
    if (_done) return;
    _done = true;
    for (final sub in List.of(_subscribers)) {
      if (!sub.isClosed) unawaited(sub.close());
    }
    _subscribers.clear();
  }

  void fail(Object error, StackTrace stackTrace) {
    if (_done) return;
    _done = true;
    _error = error;
    _stackTrace = stackTrace;
    for (final sub in List.of(_subscribers)) {
      if (!sub.isClosed) {
        sub.addError(error, stackTrace);
        unawaited(sub.close());
      }
    }
    _subscribers.clear();
  }
}

/// A chunk that's been handed off to the worker pool but whose words
/// haven't been welded into [allWords] yet. The streaming loop tracks
/// these in submission order so dedup is deterministic regardless of
/// which worker finishes first.
class _PendingChunk {
  _PendingChunk({
    required this.index,
    required this.chunkStartTime,
    required this.overlapEndGlobalTime,
    required this.isFirstChunk,
    required this.future,
  });
  final int index;
  final double chunkStartTime;
  final double overlapEndGlobalTime;
  final bool isFirstChunk;
  final Future<List<AudioWord>> future;
}
