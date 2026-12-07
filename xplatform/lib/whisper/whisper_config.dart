import 'dart:io';

import 'package:flutter/foundation.dart';

import 'whisper_provider_config.dart';

export 'whisper_provider_config.dart' show WhisperSessionOptions;

/// User-selectable CPU budget for the Whisper transcription pipeline.
/// Stored in SharedPreferences and read at pool-spawn time.
enum TranscriptionPerformance {
  /// Use everything the device has. Roughly 3x faster than [light] on a
  /// phone with 6+ cores; pulls ~540 MB resident if [WhisperConfig]
  /// decides 2 workers fit.
  max,

  /// Default. One worker with threads scaled to the device's perf cores
  /// and standard ONNX Runtime memory arenas for higher throughput.
  balanced,

  /// Smallest CPU and memory footprint. Uses 1 worker × 2 threads, disables
  /// ORT's memory pattern and CPU memory arena via session config, drains one
  /// chunk at a time, and retires the native pool when idle.
  light,
}

extension TranscriptionPerformanceCodec on TranscriptionPerformance {
  static TranscriptionPerformance parse(
    String? raw, {
    TranscriptionPerformance? fallback,
  }) =>
      TranscriptionPerformance.values.firstWhere(
        (v) => v.name == raw,
        orElse: () => fallback ?? WhisperConfig.defaultForHost,
      );
}

/// Read by [WhisperTranscriber] at pool-spawn time, so setting changes
/// take effect on the next transcription run, not retroactively.
final ValueNotifier<TranscriptionPerformance> activeTranscriptionPerformance =
    ValueNotifier<TranscriptionPerformance>(TranscriptionPerformance.balanced);

/// All `Platform.*` lookups for the Whisper pipeline live here so the
/// rest of the code stays platform-agnostic.
class WhisperConfig {
  const WhisperConfig({
    required this.workerCount,
    required this.threadsPerWorker,
    required this.useNNAPI,
    this.preferCpuProvider = false,
    this.sessionOptions = WhisperSessionOptions.defaults,
    this.androidPcmMaxInFlightEvents,
  });

  /// Measured ONNX Runtime session flags for Light / Light and fast budgets.
  static const WhisperSessionOptions lightSessionOptions =
      WhisperSessionOptions(
        enableMemPattern: false,
        enableCpuMemArena: false,
      );

  /// Bounded Android native PCM EventChannel window for mobile Light / Light
  /// and fast budgets (8 × 64 KiB = 512 KiB in flight; batch ACK every 4
  /// events = 256 KiB). Null on Normal/Fast keeps stock delivery unchanged.
  static const int lightAndroidPcmMaxInFlightEvents = 8;

  /// Isolate workers, each holding its own `OfflineRecognizer`.
  final int workerCount;

  /// `numThreads` handed to each recognizer's `decode` call. Total CPU
  /// thread pressure is `workerCount * threadsPerWorker`.
  final int threadsPerWorker;

  /// Ask sherpa-onnx to dispatch inference to Android's NNAPI. Off by
  /// default: vendor NPUs handle the int8 ops with different precision
  /// than ONNX Runtime CPU and the transcripts diverge from the Linux
  /// reference.
  final bool useNNAPI;

  /// When true, uses ONNX Runtime's `cpu` execution provider instead of
  /// Android's `xnnpack` EP when the ORT session config file is active
  /// (ignored if [useNNAPI] is true; Android retains `xnnpack` if the config
  /// file cannot be created). Used by mobile Light / Light and fast budgets
  /// while leaving Normal and Fast on XNNPACK.
  final bool preferCpuProvider;

  /// Optional per-session ONNX Runtime flags passed through sherpa-onnx's
  /// `provider:config_file` syntax.
  final WhisperSessionOptions sessionOptions;

  /// Optional bounded credit window for Android's native PCM EventChannel
  /// stream (in 64 KiB events). `null` leaves stock unbounded delivery active.
  final int? androidPcmMaxInFlightEvents;

  WhisperConfig copyWith({
    int? workerCount,
    int? threadsPerWorker,
    bool? useNNAPI,
    bool? preferCpuProvider,
    WhisperSessionOptions? sessionOptions,
    int? androidPcmMaxInFlightEvents,
  }) {
    return WhisperConfig(
      workerCount: workerCount ?? this.workerCount,
      threadsPerWorker: threadsPerWorker ?? this.threadsPerWorker,
      useNNAPI: useNNAPI ?? this.useNNAPI,
      preferCpuProvider: preferCpuProvider ?? this.preferCpuProvider,
      sessionOptions: sessionOptions ?? this.sessionOptions,
      androidPcmMaxInFlightEvents:
          androidPcmMaxInFlightEvents ?? this.androidPcmMaxInFlightEvents,
    );
  }

  /// Each worker holds ~270 MB of int8 weights; the per-platform
  /// strategies budget cores and RAM against that.
  factory WhisperConfig.forLevel(TranscriptionPerformance level) =>
      WhisperConfig.forHostSpecs(
        level: level,
        isMobile: Platform.isAndroid || Platform.isIOS,
        cores: Platform.numberOfProcessors,
        totalRamMb: _detectTotalRamMb(),
      );

  /// Pure sizing helper for a given host profile (used by [forLevel] and
  /// device-budget tests such as a 4-core, 3 GB older phone).
  factory WhisperConfig.forHostSpecs({
    required TranscriptionPerformance level,
    required bool isMobile,
    required int cores,
    int? totalRamMb,
  }) => isMobile
      ? _mobileForLevel(level, cores: cores, totalRamMb: totalRamMb)
      : _desktopForLevel(level, cores: cores, totalRamMb: totalRamMb);

  static TranscriptionPerformance get defaultForHost =>
      (Platform.isAndroid || Platform.isIOS)
          ? TranscriptionPerformance.balanced
          : TranscriptionPerformance.max;

  /// Mobile caps at 2 workers regardless of cores — phones thermal-
  /// throttle under sustained load and the OS is hostile to apps that
  /// peg every core. ONNX Runtime tops out at 4 intra-op threads, so
  /// extra cores beyond `workers × 4` are wasted anyway.
  static WhisperConfig _mobileForLevel(
    TranscriptionPerformance level, {
    required int cores,
    required int? totalRamMb,
  }) {
    switch (level) {
      case TranscriptionPerformance.max:
        final canMultiWorker = cores >= 6 &&
            (totalRamMb == null || totalRamMb >= 4000);
        final workers = canMultiWorker ? 2 : 1;
        final threads = ((cores ~/ workers).clamp(2, 4)).toInt();
        return WhisperConfig(
          workerCount: workers,
          threadsPerWorker: threads,
          useNNAPI: false,
        );
      case TranscriptionPerformance.balanced:
        return WhisperConfig(
          workerCount: 1,
          threadsPerWorker: cores >= 4 ? 4 : 2,
          useNNAPI: false,
        );
      case TranscriptionPerformance.light:
        return const WhisperConfig(
          workerCount: 1,
          threadsPerWorker: 2,
          useNNAPI: false,
          preferCpuProvider: true,
          sessionOptions: lightSessionOptions,
          androidPcmMaxInFlightEvents: lightAndroidPcmMaxInFlightEvents,
        );
    }
  }

  /// Workers cap at 4 — beyond that ORT contention and L3 thrash eat
  /// the parallelism win.
  static WhisperConfig _desktopForLevel(
    TranscriptionPerformance level, {
    required int cores,
    required int? totalRamMb,
  }) {
    switch (level) {
      case TranscriptionPerformance.max:
        final workersByCores = ((cores / 4).floor()).clamp(1, 4);
        final workersByRam = totalRamMb == null
            ? 4
            : (((totalRamMb - 1500) ~/ 700)).clamp(1, 4);
        final workers = workersByCores < workersByRam
            ? workersByCores
            : workersByRam;
        final threads = ((cores ~/ workers).clamp(2, 4)).toInt();
        return WhisperConfig(
          workerCount: workers,
          threadsPerWorker: threads,
          useNNAPI: false,
        );
      case TranscriptionPerformance.balanced:
        final workers = cores >= 16 ? 2 : 1;
        return WhisperConfig(
          workerCount: workers,
          threadsPerWorker: cores >= 4 ? 4 : 2,
          useNNAPI: false,
        );
      case TranscriptionPerformance.light:
        return const WhisperConfig(
          workerCount: 1,
          threadsPerWorker: 2,
          useNNAPI: false,
          sessionOptions: lightSessionOptions,
        );
    }
  }

  /// Returns null when the platform doesn't expose RAM via a file we
  /// can read cheaply (iOS/macOS/Windows). Pool spawn falls back to
  /// core-only scaling rather than paying a method-channel round trip.
  static int? get totalRamMb => _detectTotalRamMb();

  static int? _detectTotalRamMb() {
    if (!Platform.isAndroid && !Platform.isLinux) return null;
    try {
      final f = File('/proc/meminfo');
      if (!f.existsSync()) return null;
      for (final line in f.readAsLinesSync()) {
        if (!line.startsWith('MemTotal:')) continue;
        final m = RegExp(r'(\d+)\s*kB').firstMatch(line);
        if (m == null) return null;
        return int.parse(m.group(1)!) ~/ 1024;
      }
    } catch (_) {}
    return null;
  }

  factory WhisperConfig.forHost() =>
      WhisperConfig.forLevel(activeTranscriptionPerformance.value);
}
