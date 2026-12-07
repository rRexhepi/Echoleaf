import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;

import '../alignment/aligner.dart';
import 'whisper_provider_config.dart';

/// Minimal native recognizer handle owned by a worker isolate. Extracted so
/// unit tests can exercise real [Isolate.spawn] lifecycle and shutdown paths
/// without requiring native sherpa-onnx shared libraries.
@visibleForTesting
abstract interface class WhisperRecognizerHandle {
  List<AudioWord> decode(Float32List samples, int sampleRate);
  void free();
}

@visibleForTesting
typedef WhisperRecognizerFactory =
    WhisperRecognizerHandle Function({
      required String encoderPath,
      required String decoderPath,
      required String tokensPath,
      required bool useNNAPI,
      required int numThreads,
      required String provider,
    });

class _SherpaRecognizerHandle implements WhisperRecognizerHandle {
  _SherpaRecognizerHandle(this._recognizer);

  final so.OfflineRecognizer _recognizer;

  @override
  List<AudioWord> decode(Float32List samples, int sampleRate) {
    final stream = _recognizer.createStream();
    try {
      stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
      _recognizer.decode(stream);
      final result = _recognizer.getResult(stream);
      return tokensToWords(
        tokens: result.tokens,
        timestamps: result.timestamps,
        clipDurationSeconds: samples.length / sampleRate,
      );
    } finally {
      stream.free();
    }
  }

  @override
  void free() {
    _recognizer.free();
  }
}

typedef _MallocTrimNative = ffi.Int32 Function(ffi.Size);
typedef _MallocTrimDart = int Function(int);

void _noopNativeHeapReclaim() {}

/// Configuration handed to a freshly spawned worker isolate so it can stand
/// up its own [so.OfflineRecognizer] without needing any shared state
/// from the host.
class _WorkerInit {
  const _WorkerInit({
    required this.mainPort,
    required this.encoderPath,
    required this.decoderPath,
    required this.tokensPath,
    required this.useNNAPI,
    required this.preferCpuProvider,
    required this.numThreads,
    required this.sessionOptions,
    required this.providerConfigDirs,
    this.isAndroidOverride,
    this.recognizerFactory,
  });

  final SendPort mainPort;
  final String encoderPath;
  final String decoderPath;
  final String tokensPath;
  final bool useNNAPI;
  final bool preferCpuProvider;
  final int numThreads;
  final WhisperSessionOptions sessionOptions;
  final List<String> providerConfigDirs;
  final bool? isAndroidOverride;
  final WhisperRecognizerFactory? recognizerFactory;
}

/// One transcribe request shipped from host → worker. Carries the PCM
/// samples as [TransferableTypedData] so the buffer moves zero-copy.
class _Request {
  const _Request({
    required this.id,
    required this.samples,
    required this.sampleCount,
    required this.sampleRate,
  });

  final int id;
  final TransferableTypedData samples;
  final int sampleCount;
  final int sampleRate;
}

class _Response {
  const _Response({required this.id, this.words, this.error});
  final int id;
  final List<AudioWord>? words;
  final String? error;
}

class _InitError {
  const _InitError(this.error);
  final String error;
}

class _Shutdown {
  const _Shutdown();
}

class _ShutdownAck {
  const _ShutdownAck();
}

/// A single Whisper inference worker, backed by a dedicated Dart isolate.
/// The isolate owns its own sherpa_onnx [so.OfflineRecognizer]; the host
/// just hands it sample buffers and awaits the resulting [AudioWord]s.
///
/// One worker handles one request at a time — [WhisperWorkerPool] is what
/// spreads work across N of these.
class WhisperWorker {
  WhisperWorker._();

  Isolate? _isolate;
  SendPort? _sendPort;
  final ReceivePort _receivePort = ReceivePort();
  final ReceivePort _exitPort = ReceivePort();
  final ReceivePort _errorPort = ReceivePort();
  final Completer<void> _closed = Completer<void>();
  int _nextId = 0;
  Completer<List<AudioWord>>? _pending;
  bool _disposed = false;
  bool _portsClosed = false;

  bool get isBusy => _pending != null;

  void _closePorts() {
    if (_portsClosed) return;
    _portsClosed = true;
    _isolate = null;
    _sendPort = null;
    _receivePort.close();
    _exitPort.close();
    _errorPort.close();
    if (!_closed.isCompleted) {
      _closed.complete();
    }
  }

  /// Resolves the base sherpa-onnx execution provider name before any optional
  /// `:config_file` suffix is attached.
  ///
  /// On Android, stock `cpu` uses more RSS than stock `xnnpack` when ORT's
  /// memory-pattern / arena flags cannot be loaded, so a requested `cpu`
  /// override falls back to `xnnpack` if [sessionOptionsRequested] is true and
  /// [hasProviderConfig] is false. Desktop always uses `cpu`.
  @visibleForTesting
  static String resolveBaseProvider({
    required bool useNNAPI,
    required bool preferCpuProvider,
    bool sessionOptionsRequested = false,
    bool hasProviderConfig = false,
    @visibleForTesting bool? isAndroidOverride,
  }) {
    if (useNNAPI) return 'nnapi';
    final isAndroid = isAndroidOverride ?? Platform.isAndroid;
    if (!isAndroid) return 'cpu';
    final allowCpuOverride =
        preferCpuProvider && (!sessionOptionsRequested || hasProviderConfig);
    return allowCpuOverride ? 'cpu' : 'xnnpack';
  }

  /// True only on Linux when a Light session config file with both
  /// `EnableCpuMemArena=0` and `EnableMemPattern=0` was successfully created.
  @visibleForTesting
  static bool shouldReclaimLinuxNativeHeap({
    required WhisperSessionOptions sessionOptions,
    required bool hasProviderConfig,
    @visibleForTesting bool? isLinuxOverride,
  }) =>
      (isLinuxOverride ?? Platform.isLinux) &&
      hasProviderConfig &&
      sessionOptions.enableCpuMemArena == false &&
      sessionOptions.enableMemPattern == false;

  /// Resolves glibc `malloc_trim(0)` once per worker isolate via `dart:ffi`.
  /// Returns a no-op callback when the symbol is unavailable (e.g. non-glibc
  /// libc such as musl) without mutating persistent allocator state.
  @visibleForTesting
  static void Function() resolveNativeHeapReclaimer({
    String symbolName = 'malloc_trim',
  }) {
    try {
      final trim = ffi.DynamicLibrary.process()
          .lookupFunction<_MallocTrimNative, _MallocTrimDart>(symbolName);
      return () {
        try {
          trim(0);
        } catch (_) {}
      };
    } catch (_) {
      return _noopNativeHeapReclaim;
    }
  }

  /// Spawn the worker and wait for it to load the model. Throws if the
  /// recognizer fails to initialise.
  static Future<WhisperWorker> spawn({
    required String encoderPath,
    required String decoderPath,
    required String tokensPath,
    required bool useNNAPI,
    required int numThreads,
    bool preferCpuProvider = false,
    WhisperSessionOptions sessionOptions = WhisperSessionOptions.defaults,
    List<String> providerConfigDirs = const [],
    @visibleForTesting bool? isAndroidOverride,
    @visibleForTesting WhisperRecognizerFactory? recognizerFactory,
  }) async {
    final worker = WhisperWorker._();
    final ready = Completer<SendPort>();

    void failOpenWork(Object error) {
      if (!ready.isCompleted) {
        ready.completeError(error);
      }
      final pending = worker._pending;
      worker._pending = null;
      if (pending != null && !pending.isCompleted) {
        pending.completeError(error);
      }
    }

    worker._receivePort.listen((msg) {
      if (msg is SendPort && !ready.isCompleted) {
        ready.complete(msg);
        return;
      }
      if (msg is _InitError) {
        failOpenWork(StateError(msg.error));
        worker._closePorts();
        return;
      }
      if (msg is _ShutdownAck) {
        worker._closePorts();
        return;
      }
      if (msg is _Response) {
        final c = worker._pending;
        worker._pending = null;
        if (c == null || c.isCompleted) return;
        if (msg.error != null) {
          c.completeError(StateError(msg.error!));
        } else {
          c.complete(msg.words ?? const []);
        }
      }
    });

    worker._errorPort.listen((msg) {
      final description = msg is List && msg.isNotEmpty
          ? msg.first.toString()
          : '$msg';
      failOpenWork(StateError('WhisperWorker isolate error: $description'));
      worker._closePorts();
    });

    worker._exitPort.listen((_) {
      failOpenWork(StateError('WhisperWorker isolate exited unexpectedly'));
      worker._closePorts();
    });

    try {
      worker._isolate = await Isolate.spawn<_WorkerInit>(
        _entry,
        _WorkerInit(
          mainPort: worker._receivePort.sendPort,
          encoderPath: encoderPath,
          decoderPath: decoderPath,
          tokensPath: tokensPath,
          useNNAPI: useNNAPI,
          preferCpuProvider: preferCpuProvider,
          numThreads: numThreads,
          sessionOptions: sessionOptions,
          providerConfigDirs: List<String>.unmodifiable(providerConfigDirs),
          isAndroidOverride: isAndroidOverride,
          recognizerFactory: recognizerFactory,
        ),
        onExit: worker._exitPort.sendPort,
        onError: worker._errorPort.sendPort,
      );
      worker._sendPort = await ready.future;
      return worker;
    } catch (_) {
      worker._isolate?.kill(priority: Isolate.immediate);
      worker._closePorts();
      rethrow;
    }
  }

  /// Send a chunk of PCM samples to the worker. One request at a time —
  /// callers should consult [isBusy] and route to a different worker if so.
  Future<List<AudioWord>> transcribe(Float32List samples, int sampleRate) {
    if (_disposed || _portsClosed) {
      throw StateError('WhisperWorker is disposed');
    }
    if (_pending != null) {
      throw StateError(
        'WhisperWorker is already processing a request; use a WhisperWorkerPool',
      );
    }
    final c = Completer<List<AudioWord>>();
    _pending = c;
    // Wrap as a Uint8List view bounded to the actual sample bytes so
    // TransferableTypedData doesn't transfer extra padding when `samples`
    // is a view into a larger buffer.
    final bytes = Uint8List.view(
      samples.buffer,
      samples.offsetInBytes,
      samples.lengthInBytes,
    );
    final ttd = TransferableTypedData.fromList([bytes]);
    _sendPort!.send(
      _Request(
        id: _nextId++,
        samples: ttd,
        sampleCount: samples.length,
        sampleRate: sampleRate,
      ),
    );
    return c.future;
  }

  /// Gracefully shuts down the worker isolate so it frees its native
  /// [so.OfflineRecognizer] once any in-flight decode completes.
  Future<void> dispose() {
    if (_disposed) return _closed.future;
    _disposed = true;
    final c = _pending;
    _pending = null;
    if (c != null && !c.isCompleted) {
      c.completeError(StateError('WhisperWorker disposed'));
    }
    if (_portsClosed) return _closed.future;
    final port = _sendPort;
    if (port != null) {
      port.send(const _Shutdown());
      return _closed.future;
    }
    _isolate?.kill(priority: Isolate.immediate);
    _closePorts();
    return _closed.future;
  }
}

/// Minimal pool contract used by [WhisperTranscriber] so tests can inject
/// lightweight fakes without spawning native sherpa-onnx worker isolates.
abstract interface class WhisperInferencePool {
  int get size;
  Future<List<AudioWord>> transcribe(Float32List samples, int sampleRate);
  Future<void> dispose();
}

/// Manages a pool of [WhisperWorker]s. Callers dispatch transcribe
/// requests through [transcribe]; the pool blocks them until a worker is
/// free, providing natural backpressure so we never have more than
/// [_workers.length] sample buffers in flight.
class WhisperWorkerPool implements WhisperInferencePool {
  WhisperWorkerPool._(this._workers);

  final List<WhisperWorker> _workers;
  final List<Completer<void>> _waiters = [];
  bool _disposed = false;
  Future<void>? _disposeFuture;

  @override
  int get size => _workers.length;

  /// Spawn [count] workers in parallel. If any worker fails to initialise,
  /// already-spawned workers are gracefully disposed so their native
  /// recognizers are freed before rethrowing.
  static Future<WhisperWorkerPool> spawn({
    required String encoderPath,
    required String decoderPath,
    required String tokensPath,
    required bool useNNAPI,
    required int count,
    required int numThreadsPerWorker,
    bool preferCpuProvider = false,
    WhisperSessionOptions sessionOptions = WhisperSessionOptions.defaults,
    List<String> providerConfigDirs = const [],
    @visibleForTesting WhisperRecognizerFactory? recognizerFactory,
  }) async {
    final spawned = <WhisperWorker>[];
    Object? firstError;
    StackTrace? firstStack;

    await Future.wait([
      for (var i = 0; i < count; i++)
        WhisperWorker.spawn(
          encoderPath: encoderPath,
          decoderPath: decoderPath,
          tokensPath: tokensPath,
          useNNAPI: useNNAPI,
          preferCpuProvider: preferCpuProvider,
          numThreads: numThreadsPerWorker,
          sessionOptions: sessionOptions,
          providerConfigDirs: providerConfigDirs,
          recognizerFactory: recognizerFactory,
        ).then(
          spawned.add,
          onError: (Object error, StackTrace stack) {
            if (firstError == null) {
              firstError = error;
              firstStack = stack;
            }
          },
        ),
    ]);

    if (firstError != null) {
      await Future.wait(spawned.map((w) => w.dispose()));
      Error.throwWithStackTrace(firstError!, firstStack!);
    }

    return WhisperWorkerPool._(spawned);
  }

  /// Send a chunk for transcription. Resolves with the resulting word list
  /// when one of the workers finishes processing it. If all workers are
  /// busy, the call awaits until one frees up — that's the pool's
  /// backpressure mechanism, capping memory at `size * chunkBytes`.
  @override
  Future<List<AudioWord>> transcribe(
    Float32List samples,
    int sampleRate,
  ) async {
    if (_disposed) {
      throw StateError('WhisperWorkerPool is disposed');
    }
    final worker = await _acquire();
    try {
      return await worker.transcribe(samples, sampleRate);
    } finally {
      _release();
    }
  }

  Future<WhisperWorker> _acquire() async {
    while (true) {
      for (final w in _workers) {
        if (!w.isBusy) return w;
      }
      // No idle worker — park a waiter and let _release wake us up when
      // a worker finishes. _release pops the oldest waiter, so requests
      // are dispatched FIFO.
      final c = Completer<void>();
      _waiters.add(c);
      await c.future;
    }
  }

  void _release() {
    if (_waiters.isEmpty) return;
    _waiters.removeAt(0).complete();
  }

  @override
  Future<void> dispose() {
    if (_disposed) return _disposeFuture ?? Future.value();
    _disposed = true;
    for (final c in _waiters) {
      if (!c.isCompleted) c.completeError(StateError('Pool disposed'));
    }
    _waiters.clear();
    final future = Future.wait(_workers.map((w) => w.dispose())).then((_) {});
    _disposeFuture = future;
    return future;
  }
}

// --- Worker isolate entry point ------------------------------------------

void _entry(_WorkerInit init) {
  // Desktop runs ONNX Runtime's CPU EP; Android runs XNNPACK by default for
  // Normal/Fast and opts into CPU for Light when the ORT session config file
  // is available (retaining XNNPACK if no config file can be written).
  final providerConfigFile = WhisperProviderConfigFile.tryCreate(
    candidateDirs: init.providerConfigDirs,
    options: init.sessionOptions,
    isAndroidOverride: init.isAndroidOverride,
  );
  final baseProvider = WhisperWorker.resolveBaseProvider(
    useNNAPI: init.useNNAPI,
    preferCpuProvider: init.preferCpuProvider,
    sessionOptionsRequested: !init.sessionOptions.isEmpty,
    hasProviderConfig: providerConfigFile != null,
    isAndroidOverride: init.isAndroidOverride,
  );
  final effectiveProvider =
      providerConfigFile?.providerStringFor(baseProvider) ?? baseProvider;

  final WhisperRecognizerHandle recognizer;
  try {
    try {
      final factory = init.recognizerFactory;
      if (factory != null) {
        recognizer = factory(
          encoderPath: init.encoderPath,
          decoderPath: init.decoderPath,
          tokensPath: init.tokensPath,
          useNNAPI: init.useNNAPI,
          numThreads: init.numThreads,
          provider: effectiveProvider,
        );
      } else {
        so.initBindings();
        final whisper = so.OfflineWhisperModelConfig(
          encoder: init.encoderPath,
          decoder: init.decoderPath,
          language: 'en',
          task: 'transcribe',
          enableTokenTimestamps: true,
        );
        final modelConfig = so.OfflineModelConfig(
          whisper: whisper,
          tokens: init.tokensPath,
          modelType: 'whisper',
          numThreads: init.numThreads,
          provider: effectiveProvider,
        );
        final config = so.OfflineRecognizerConfig(model: modelConfig);
        recognizer = _SherpaRecognizerHandle(so.OfflineRecognizer(config));
      }
    } finally {
      providerConfigFile?.dispose();
    }
  } catch (e) {
    init.mainPort.send(_InitError(e.toString()));
    return;
  }

  // On Linux with both Light ORT flags active, reclaim freed glibc heap pages
  // after recognizer setup and after each completed native decode/stream free.
  final void Function()? reclaimNativeHeap =
      WhisperWorker.shouldReclaimLinuxNativeHeap(
        sessionOptions: init.sessionOptions,
        hasProviderConfig: providerConfigFile != null,
      )
      ? WhisperWorker.resolveNativeHeapReclaimer()
      : null;
  reclaimNativeHeap?.call();

  final port = ReceivePort();
  init.mainPort.send(port.sendPort);

  port.listen((message) {
    if (message is _Shutdown) {
      port.close();
      try {
        recognizer.free();
      } finally {
        init.mainPort.send(const _ShutdownAck());
      }
      return;
    }
    if (message is! _Request) return;
    try {
      // Materialise the samples on this isolate's heap (zero-copy from
      // the sender) and view them as Float32 without allocating again.
      final bytes = message.samples.materialize().asUint8List();
      final samples = Float32List.view(
        bytes.buffer,
        bytes.offsetInBytes,
        message.sampleCount,
      );
      final words = recognizer.decode(samples, message.sampleRate);
      reclaimNativeHeap?.call();
      init.mainPort.send(_Response(id: message.id, words: words));
    } catch (e) {
      init.mainPort.send(
        _Response(id: message.id, error: formatWorkerDecodeError(e)),
      );
    }
  });
}

const String _malformedDecoderResultMessage =
    'Could not read transcription output from Whisper.';

/// Maps worker decode errors before crossing the isolate boundary.
///
/// A [FormatException] (for instance from malformed sherpa-onnx result JSON)
/// includes a left-sliced excerpt of its raw input, which could contain raw
/// Whisper tokens or partial words; replace it with a fixed plain message
/// while preserving all other error strings unchanged.
@visibleForTesting
String formatWorkerDecodeError(Object error) =>
    error is FormatException ? _malformedDecoderResultMessage : error.toString();

/// Worker-side copy of the BPE-token-to-word grouping. Mirrors the host's
/// `_tokensToWords` in `whisper_transcriber.dart` — kept in this file so
/// the worker isolate doesn't pull in anything from the host that isn't
/// strictly needed.
///
/// Includes the same empty/zero-timestamps fallback (sherpa-onnx whisper
/// ONNX exports without cross-attention output return an empty timestamps
/// array; we distribute word starts linearly across the clip so the
/// aligner has *some* per-word time to work with).
@visibleForTesting
List<AudioWord> tokensToWords({
  required List<String> tokens,
  required List<double> timestamps,
  required double clipDurationSeconds,
}) {
  if (tokens.isEmpty) return const [];

  final hasRealTimestamps =
      timestamps.length >= tokens.length && timestamps.any((t) => t > 0);

  final words = <AudioWord>[];
  final pending = StringBuffer();
  double? pendingStart;

  void flush(double end) {
    if (pendingStart == null) return;
    final text = pending.toString().trim();
    pending.clear();
    if (text.isEmpty) {
      pendingStart = null;
      return;
    }
    words.add(
      AudioWord(
        text: text,
        startSeconds: pendingStart!,
        endSeconds: end,
        confidence: 1.0,
      ),
    );
    pendingStart = null;
  }

  for (var i = 0; i < tokens.length; i++) {
    final t = tokens[i];
    if (t.startsWith('<|') && t.endsWith('|>')) continue;
    final ts = hasRealTimestamps ? timestamps[i] : 0.0;
    final startsWord = t.startsWith(' ');
    if (startsWord) flush(ts);
    pending.write(t);
    pendingStart ??= ts;
  }
  flush(clipDurationSeconds);

  final emitted = words.where((w) => w.text.isNotEmpty).toList(growable: false);
  if (hasRealTimestamps || emitted.isEmpty) return emitted;

  final dt = clipDurationSeconds / emitted.length;
  return [
    for (var i = 0; i < emitted.length; i++)
      AudioWord(
        text: emitted[i].text,
        startSeconds: i * dt,
        endSeconds: (i + 1) * dt,
        confidence: emitted[i].confidence,
      ),
  ];
}
