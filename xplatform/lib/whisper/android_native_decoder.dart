import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';

import '../formats/audio_format_probe.dart';

/// Dart wrapper for the `inkandecho/native_decoder` MethodChannel
/// implemented in `android/.../NativeAudioDecoder.kt`. The slot the
/// platform-agnostic `FfmpegRunner` skeleton plugs in on Android.
class AndroidNativeDecoder {
  static const _channel = MethodChannel('inkandecho/native_decoder');
  static const _streamChannel = EventChannel('inkandecho/native_decoder_stream');
  static const _ackStreamMethod = 'ackStream';
  static int _nextStreamId = 1;

  /// Default batch ACK threshold for a bounded credit window of
  /// [maxInFlightEvents] 64 KiB events (50% watermark, clamped to >= 1).
  @visibleForTesting
  static int defaultAckBatchSize(int maxInFlightEvents) =>
      maxInFlightEvents <= 1 ? 1 : maxInFlightEvents ~/ 2;

  /// Decode (a range of) [sourcePath] into a 16-bit signed-little-endian
  /// WAV at [outputPath], downmixed to [channels] and resampled to
  /// [sampleRate]. Throws on failure; the caller maps that to the same
  /// non-zero-exit-code shape ffmpeg would have produced.
  static Future<void> decode({
    required String sourcePath,
    required String outputPath,
    double startSeconds = 0,
    double? durationSeconds,
    int sampleRate = 16000,
    int channels = 1,
  }) {
    return _channel.invokeMethod<void>('decode', {
      'source': sourcePath,
      'output': outputPath,
      'startSeconds': startSeconds,
      'durationSeconds': durationSeconds,
      'sampleRate': sampleRate,
      'channels': channels,
    });
  }

  /// Stream the entire [sourcePath] as raw s16le PCM at [sampleRate] Hz
  /// mono. Each event is a `Uint8List` of PCM bytes. The stream completes
  /// when the file is fully decoded. Mirrors the shape of desktop's
  /// ffmpeg stdout streaming so the transcriber can use one code path.
  ///
  /// When [maxInFlightEvents] is null or `<= 0`, uses stock unbounded
  /// EventChannel delivery. When positive, activates a per-stream credit
  /// window on native Android and sends batched `ackStream` credits once Dart
  /// has consumed [ackBatchSize] events (defaulting to half the window).
  static Stream<Uint8List> streamDecode({
    required String sourcePath,
    int sampleRate = 16000,
    int channels = 1,
    int? maxInFlightEvents,
    int? ackBatchSize,
  }) {
    if (maxInFlightEvents == null || maxInFlightEvents <= 0) {
      return _streamChannel
          .receiveBroadcastStream({
            'source': sourcePath,
            'sampleRate': sampleRate,
            'channels': channels,
          })
          .map((data) => data as Uint8List);
    }
    final batchSize = (ackBatchSize ?? defaultAckBatchSize(maxInFlightEvents))
        .clamp(1, maxInFlightEvents);
    return _boundedStreamDecode(
      sourcePath: sourcePath,
      sampleRate: sampleRate,
      channels: channels,
      maxInFlightEvents: maxInFlightEvents,
      ackBatchSize: batchSize,
    );
  }

  static Stream<Uint8List> _boundedStreamDecode({
    required String sourcePath,
    required int sampleRate,
    required int channels,
    required int maxInFlightEvents,
    required int ackBatchSize,
  }) {
    late final StreamController<Uint8List> controller;
    StreamSubscription<dynamic>? sub;
    var cancelled = false;
    var done = false;
    var consumedEvents = 0;
    var lastAckedEvents = 0;

    void sendAck(int streamId, int watermark) {
      unawaited(
        _channel
            .invokeMethod<void>(_ackStreamMethod, {
              'streamId': streamId,
              'consumedEvents': watermark,
            })
            .catchError((Object error, StackTrace stackTrace) {
              if (cancelled || done || controller.isClosed) return;
              cancelled = true;
              final activeSub = sub;
              sub = null;
              if (activeSub != null) {
                unawaited(activeSub.cancel().catchError((_) {}));
              }
              controller.addError(error, stackTrace);
              unawaited(controller.close());
            }),
      );
    }

    controller = StreamController<Uint8List>(
      sync: true,
      onListen: () {
        final streamId = _nextStreamId++;
        sub = _streamChannel
            .receiveBroadcastStream({
              'source': sourcePath,
              'sampleRate': sampleRate,
              'channels': channels,
              'streamId': streamId,
              'maxInFlightEvents': maxInFlightEvents,
            })
            .listen(
              (dynamic data) {
                if (cancelled || done) return;
                final Uint8List chunk;
                try {
                  chunk = data as Uint8List;
                } catch (error, stackTrace) {
                  cancelled = true;
                  final activeSub = sub;
                  sub = null;
                  if (activeSub != null) {
                    unawaited(activeSub.cancel().catchError((_) {}));
                  }
                  if (!controller.isClosed) {
                    controller.addError(error, stackTrace);
                    unawaited(controller.close());
                  }
                  return;
                }
                controller.add(chunk);
                if (cancelled || done) return;
                consumedEvents++;
                if (consumedEvents - lastAckedEvents >= ackBatchSize) {
                  lastAckedEvents = consumedEvents;
                  sendAck(streamId, consumedEvents);
                }
              },
              onError: (Object error, StackTrace stackTrace) {
                if (cancelled || done) return;
                if (!controller.isClosed) {
                  controller.addError(error, stackTrace);
                }
              },
              onDone: () {
                if (cancelled || done) return;
                done = true;
                if (!controller.isClosed) {
                  unawaited(controller.close());
                }
              },
            );
      },
      onPause: () {
        sub?.pause();
      },
      onResume: () {
        sub?.resume();
      },
      onCancel: () async {
        cancelled = true;
        final activeSub = sub;
        sub = null;
        if (activeSub != null) {
          await activeSub.cancel();
        }
      },
    );

    return controller.stream;
  }

  /// Total media duration in seconds via `MediaMetadataRetriever`. Returns
  /// `0` rather than throwing so callers can fall back to other strategies.
  static Future<double> durationSeconds(String sourcePath) async {
    try {
      final result = await _channel.invokeMethod<num>('duration', {
        'source': sourcePath,
      });
      final v = result?.toDouble() ?? 0.0;
      return v.isFinite && v > 0 ? v : 0;
    } catch (_) {
      return 0;
    }
  }

  /// Probe [sourcePath] through `MediaExtractor` and `MediaCodec` to determine
  /// whether the file is playable, DRM-protected, unsupported, or unreadable.
  static Future<AudioProbeResult> probe(String sourcePath) async {
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('probe', {
        'source': sourcePath,
      });
      if (raw == null) {
        return const AudioProbeResult.unreadable(
          detail: 'Native probe returned null',
        );
      }
      final status = raw['status'] as String?;
      final detail = raw['detail'] as String?;
      final duration = (raw['durationSeconds'] as num?)?.toDouble();
      return switch (status) {
        'playable' => AudioProbeResult.playable(
          durationSeconds: (duration != null && duration.isFinite && duration > 0)
              ? duration
              : null,
        ),
        'drm' => AudioProbeResult.drmProtected(detail: detail),
        'unsupported' => AudioProbeResult.unsupportedCodec(detail: detail),
        _ => AudioProbeResult.unreadable(detail: detail),
      };
    } catch (e) {
      return AudioProbeResult.unreadable(detail: e.toString());
    }
  }
}
