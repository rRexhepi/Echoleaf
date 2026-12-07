import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../formats/audio_format_probe.dart';
import 'android_native_decoder.dart';

/// Result of a single audio-decode invocation. `code` follows ffmpeg
/// convention (0 = success, non-zero = failure); `output` is the merged
/// stdout/stderr so callers can surface failures with real diagnostics.
class FfmpegResult {
  final int code;
  final String output;
  const FfmpegResult(this.code, this.output);
  bool get ok => code == 0;
}

/// Platform-dispatched audio decoder.
///
/// On Android we go through `AndroidNativeDecoder` — a `MediaExtractor`
/// / `MediaCodec` slot living in the Kotlin layer. We dropped the
/// `ffmpeg_kit_flutter_*` packages: every published x86_64 build crashes
/// at `JNI_OnLoad` on modern Android emulators, and MediaExtractor /
/// MediaCodec are first-party APIs available since API 16 that decode
/// every audio format the system knows. On Windows / Linux / macOS we
/// shell out to a system-installed `ffmpeg` / `ffprobe` on PATH (or
/// whatever `INK_AND_ECHO_FFMPEG` / `INK_AND_ECHO_FFPROBE` env vars point
/// at). The Apple iOS / macOS app isn't a Flutter target — it lives in
/// `App/` + `InkAndEchoCore/` and uses WhisperKit + AVFoundation, no
/// ffmpeg involved.
class FfmpegRunner {
  static final FfmpegRunner instance = FfmpegRunner._();
  FfmpegRunner._();

  bool get useNativeAndroid => Platform.isAndroid;

  /// Decode a (possibly trimmed) section of [inputPath] into a 16-bit
  /// PCM WAV at [outputPath]. Defaults match what the whisper pipeline
  /// wants: 16 kHz mono.
  Future<FfmpegResult> decodeToWav({
    required String inputPath,
    required String outputPath,
    double? startSeconds,
    double? durationSeconds,
    int sampleRate = 16000,
    int channels = 1,
  }) {
    if (useNativeAndroid) {
      return _decodeAndroidNative(
        inputPath: inputPath,
        outputPath: outputPath,
        startSeconds: startSeconds,
        durationSeconds: durationSeconds,
        sampleRate: sampleRate,
        channels: channels,
      );
    }
    return _decodeViaHostFfmpeg(
      inputPath: inputPath,
      outputPath: outputPath,
      startSeconds: startSeconds,
      durationSeconds: durationSeconds,
      sampleRate: sampleRate,
      channels: channels,
    );
  }

  /// Total duration of [inputPath] in seconds, or `0` if the probe fails.
  Future<double> probeDurationSeconds(String inputPath) async {
    if (useNativeAndroid) {
      return AndroidNativeDecoder.durationSeconds(inputPath);
    }
    final r = await _runHostBinary(_ffprobeBin, [
      '-v', 'quiet',
      '-show_entries', 'format=duration',
      '-of', 'default=noprint_wrappers=1:nokey=1',
      inputPath,
    ]);
    if (!r.ok) return 0;
    final seconds = double.tryParse(r.output.trim());
    return (seconds != null && seconds.isFinite && seconds > 0) ? seconds : 0;
  }

  /// Lossless concat of same-codec [inputPaths] into [outputPath] via the
  /// concat demuxer (`-c copy`). Desktop-only; the Android multi-part
  /// attach is a follow-up increment (MediaCodec re-mux).
  Future<FfmpegResult> concatAudio({
    required List<String> inputPaths,
    required String outputPath,
  }) async {
    if (useNativeAndroid) {
      throw UnsupportedError('concatAudio is desktop-only.');
    }
    final listDir = await Directory.systemTemp.createTemp('inkandecho-concat');
    final listFile = File('${listDir.path}/parts.txt');
    // concat-demuxer quoting: single-quoted, embedded quotes escaped as '\''.
    final lines = inputPaths
        .map((p) => "file '${p.replaceAll("'", "'\\''")}'")
        .join('\n');
    await listFile.writeAsString('$lines\n');
    try {
      final args = <String>[
        '-y',
        '-f', 'concat',
        '-safe', '0',
        '-i', listFile.path,
        '-c', 'copy',
      ];
      if (outputPath.toLowerCase().endsWith('.m4p')) {
        args.addAll(['-f', 'mp4']);
      }
      args.add(outputPath);
      return await _runHostBinary(_ffmpegBin, args);
    } finally {
      try {
        await listDir.delete(recursive: true);
      } catch (_) {}
    }
  }

  static const _probeTimeout = Duration(seconds: 15);

  static final _unsupportedCodecPattern = RegExp(
    r'(decoding requested,\s*but no decoder found for\b|'
    r'no decoder found for\b|'
    r'decoder\s+\([^)]*\)\s+not found|'
    r'decoder\s+\S+\s+not found|'
    r'unknown decoder|'
    r'unsupported codec|'
    r'codec not currently supported|'
    r'no decoder could be found)',
    caseSensitive: false,
  );

  /// Returns true when ffmpeg/ffprobe output clearly reports a missing or
  /// unsupported audio decoder (as opposed to corrupt container/stream data).
  @visibleForTesting
  static bool looksLikeUnsupportedCodec(String output) =>
      _unsupportedCodecPattern.hasMatch(output);

  /// Probes [inputPath] using `ffprobe` (format/streams/packet side-data) and
  /// a short `ffmpeg` decode pass to distinguish playable audio from DRM,
  /// unsupported codecs, and unreadable/damaged files on desktop.
  Future<AudioProbeResult> probeAudio(
    String inputPath, {
    @visibleForTesting String? ffmpegBin,
    @visibleForTesting String? ffprobeBin,
  }) async {
    if (useNativeAndroid && ffmpegBin == null && ffprobeBin == null) {
      return AndroidNativeDecoder.probe(inputPath);
    }

    final ffprobeExe = ffprobeBin ?? _ffprobeBin;
    final ffmpegExe = ffmpegBin ?? _ffmpegBin;

    final ({int exitCode, String stdout, String stderr}) probeProc;
    try {
      probeProc = await _runBoundedProcess(
        ffprobeExe,
        [
          '-v', 'error',
          '-show_format',
          '-show_streams',
          '-show_packets',
          '-read_intervals', '%+#3',
          '-print_format', 'json',
          inputPath,
        ],
        timeout: _probeTimeout,
      );
    } on ProcessException {
      return const AudioProbeResult.playable(detail: 'ffmpeg_unavailable');
    } on TimeoutException {
      return const AudioProbeResult.unreadable(detail: 'ffprobe timed out');
    }

    final probeStdout = probeProc.stdout.trim();
    final probeStderr = probeProc.stderr.trim();
    if (probeProc.exitCode != 0) {
      final detail = probeStderr.isNotEmpty ? probeStderr : probeStdout;
      if (looksLikeUnsupportedCodec(detail)) {
        return AudioProbeResult.unsupportedCodec(detail: detail);
      }
      return AudioProbeResult.unreadable(detail: detail);
    }

    final Map<String, dynamic> decoded;
    try {
      final raw = jsonDecode(probeStdout);
      if (raw is! Map<String, dynamic>) {
        return const AudioProbeResult.unreadable(
          detail: 'Unexpected ffprobe JSON',
        );
      }
      decoded = raw;
    } catch (e) {
      return AudioProbeResult.unreadable(detail: 'Invalid ffprobe JSON: $e');
    }

    final streams = (decoded['streams'] as List<dynamic>?) ?? const [];
    final audioStreams = [
      for (final s in streams)
        if (s is Map<String, dynamic> && s['codec_type'] == 'audio') s,
    ];
    if (audioStreams.isEmpty) {
      return const AudioProbeResult.unreadable(detail: 'No audio stream found');
    }

    for (final stream in audioStreams) {
      final tag = (stream['codec_tag_string'] as String?)?.toLowerCase();
      if (tag == 'drms' || tag == 'drmi' || tag == 'enca' || tag == 'aavd') {
        return AudioProbeResult.drmProtected(detail: 'Encrypted stream ($tag)');
      }
    }

    final packets = (decoded['packets'] as List<dynamic>?) ?? const [];
    for (final pkt in packets) {
      if (pkt is! Map<String, dynamic>) continue;
      final sideData = (pkt['side_data_list'] as List<dynamic>?) ?? const [];
      for (final entry in sideData) {
        if (entry is! Map<String, dynamic>) continue;
        final kind = (entry['side_data_type'] as String?)?.toLowerCase() ?? '';
        if (kind.contains('encryption')) {
          return AudioProbeResult.drmProtected(detail: kind);
        }
      }
    }

    final format = decoded['format'] as Map<String, dynamic>?;
    final rawDuration =
        format?['duration'] ?? audioStreams.first['duration'];
    final parsedDuration = rawDuration is num
        ? rawDuration.toDouble()
        : double.tryParse(rawDuration?.toString() ?? '');
    final duration = (parsedDuration != null &&
            parsedDuration.isFinite &&
            parsedDuration > 0)
        ? parsedDuration
        : null;

    // Decode a short slice to confirm frames actually decode cleanly.
    final ({int exitCode, String stdout, String stderr}) decodeProc;
    try {
      decodeProc = await _runBoundedProcess(
        ffmpegExe,
        [
          '-v', 'error',
          '-i', inputPath,
          '-map', '0:a:0',
          '-t', '0.5',
          '-f', 'null',
          '-',
        ],
        timeout: _probeTimeout,
      );
    } on ProcessException {
      return AudioProbeResult.playable(
        durationSeconds: duration,
        detail: 'ffmpeg_unavailable',
      );
    } on TimeoutException {
      return const AudioProbeResult.unreadable(detail: 'ffmpeg probe timed out');
    }
    if (decodeProc.exitCode != 0) {
      final detail = decodeProc.stderr.trim().isNotEmpty
          ? decodeProc.stderr.trim()
          : decodeProc.stdout.trim();
      if (looksLikeUnsupportedCodec(detail)) {
        return AudioProbeResult.unsupportedCodec(detail: detail);
      }
      return AudioProbeResult.unreadable(detail: detail);
    }
    return AudioProbeResult.playable(durationSeconds: duration);
  }

  Future<({int exitCode, String stdout, String stderr})> _runBoundedProcess(
    String exe,
    List<String> args, {
    required Duration timeout,
  }) async {
    final proc = await Process.start(exe, args, runInShell: false);
    const decoder = Utf8Decoder(allowMalformed: true);
    final stdoutFuture = proc.stdout.transform(decoder).join();
    final stderrFuture = proc.stderr.transform(decoder).join();
    try {
      final code = await proc.exitCode.timeout(timeout);
      final out = await stdoutFuture;
      final err = await stderrFuture;
      return (exitCode: code, stdout: out, stderr: err);
    } on TimeoutException {
      proc.kill(ProcessSignal.sigkill);
      unawaited(stdoutFuture.catchError((_) => ''));
      unawaited(stderrFuture.catchError((_) => ''));
      rethrow;
    }
  }

  /// Value of a container-level metadata [tag] (e.g. 'track', 'title'), or
  /// null when absent or the probe fails. Android has no ffprobe — null.
  Future<String?> probeFormatTag(String inputPath, String tag) async {
    if (useNativeAndroid) return null;
    final r = await _runHostBinary(_ffprobeBin, [
      '-v', 'quiet',
      '-show_entries', 'format_tags=$tag',
      '-of', 'default=noprint_wrappers=1:nokey=1',
      inputPath,
    ]);
    if (!r.ok) return null;
    final value = r.output.trim();
    return value.isEmpty ? null : value;
  }

  /// Spawn ffmpeg with its stdout/stderr exposed for streaming consumption.
  /// Desktop-only. Callers must `await Process.exitCode` to reap the child.
  Future<Process> startFfmpeg(List<String> args) {
    if (useNativeAndroid) {
      throw UnsupportedError(
        'startFfmpeg is desktop-only. On Android, use startNativeStream().',
      );
    }
    return Process.start(_ffmpegBin, args, runInShell: false);
  }

  /// Start a streaming decode of [inputPath] on Android via EventChannel.
  /// Returns a stream of raw s16le PCM bytes, same shape as ffmpeg stdout.
  /// When [maxInFlightEvents] is positive, enables bounded credit-window
  /// backpressure on the native decoder.
  Stream<Uint8List> startNativeStream({
    required String inputPath,
    int sampleRate = 16000,
    int channels = 1,
    int? maxInFlightEvents,
    int? ackBatchSize,
  }) {
    if (!useNativeAndroid) {
      throw UnsupportedError('startNativeStream is Android-only.');
    }
    return AndroidNativeDecoder.streamDecode(
      sourcePath: inputPath,
      sampleRate: sampleRate,
      channels: channels,
      maxInFlightEvents: maxInFlightEvents,
      ackBatchSize: ackBatchSize,
    );
  }

  bool get supportsStreaming => true;

  Future<FfmpegResult> _decodeAndroidNative({
    required String inputPath,
    required String outputPath,
    double? startSeconds,
    double? durationSeconds,
    int sampleRate = 16000,
    int channels = 1,
  }) async {
    try {
      await AndroidNativeDecoder.decode(
        sourcePath: inputPath,
        outputPath: outputPath,
        startSeconds: startSeconds ?? 0,
        durationSeconds: durationSeconds,
        sampleRate: sampleRate,
        channels: channels,
      );
      return const FfmpegResult(0, '');
    } catch (e) {
      return FfmpegResult(1, 'NativeAudioDecoder.decode failed: $e');
    }
  }

  Future<FfmpegResult> _decodeViaHostFfmpeg({
    required String inputPath,
    required String outputPath,
    double? startSeconds,
    double? durationSeconds,
    int sampleRate = 16000,
    int channels = 1,
  }) {
    final args = <String>['-y'];
    if (startSeconds != null && startSeconds > 0) {
      args.addAll(['-ss', startSeconds.toString()]);
    }
    if (durationSeconds != null && durationSeconds > 0) {
      args.addAll(['-t', durationSeconds.toString()]);
    }
    args.addAll([
      '-i', inputPath,
      '-ar', '$sampleRate',
      '-ac', '$channels',
      '-c:a', 'pcm_s16le',
      outputPath,
    ]);
    return _runHostBinary(_ffmpegBin, args);
  }

  String get _ffmpegBin =>
      Platform.environment['INK_AND_ECHO_FFMPEG'] ?? 'ffmpeg';
  String get _ffprobeBin =>
      Platform.environment['INK_AND_ECHO_FFPROBE'] ?? 'ffprobe';

  Future<FfmpegResult> _runHostBinary(String exe, List<String> args) async {
    try {
      final result = await Process.run(exe, args, runInShell: false);
      final out = '${result.stdout}\n${result.stderr}'.trim();
      return FfmpegResult(result.exitCode, out);
    } on ProcessException catch (e) {
      return FfmpegResult(
        127,
        'Failed to launch "$exe": ${e.message}. '
        'Install ffmpeg/ffprobe and ensure they are on PATH, or set '
        'INK_AND_ECHO_FFMPEG / INK_AND_ECHO_FFPROBE.',
      );
    }
  }
}
