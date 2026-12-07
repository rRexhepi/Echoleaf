import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../persistence/library_storage.dart';
import '../whisper/transcription_model.dart';
import '../whisper/whisper_config.dart';
import 'alignment_service.dart';

/// Single key carrying the atomic JSON-encoded [TranscriptionTaskRequest] into
/// the Android foreground service isolate via [FlutterForegroundTask]'s store.
const kTranscriptionRequestTaskKey = 'transcriptionRequest';

/// Atomic book + model + performance handoff for a single Android foreground
/// alignment job.
class TranscriptionTaskRequest {
  const TranscriptionTaskRequest({
    required this.bookId,
    required this.model,
    this.performance = TranscriptionPerformance.balanced,
  });

  final String bookId;
  final TranscriptionModel model;
  final TranscriptionPerformance performance;

  String encode() => jsonEncode({
    'bookId': bookId,
    'model': model.name,
    'performance': performance.name,
  });

  /// Decodes an atomic request from [kTranscriptionRequestTaskKey], falling
  /// back to a legacy [legacyBookId] (with [TranscriptionModel.standard] and
  /// [TranscriptionPerformance.balanced]) if an older key is present.
  static TranscriptionTaskRequest? decode(String? raw, {String? legacyBookId}) {
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          final bookId = decoded['bookId'];
          final modelRaw = decoded['model'];
          final perfRaw = decoded['performance'];
          if (bookId is String && bookId.isNotEmpty) {
            return TranscriptionTaskRequest(
              bookId: bookId,
              model: TranscriptionModel.parse(
                modelRaw is String ? modelRaw : null,
              ),
              performance: TranscriptionPerformanceCodec.parse(
                perfRaw is String ? perfRaw : null,
                fallback: TranscriptionPerformance.balanced,
              ),
            );
          }
        }
      } catch (_) {}
    }
    if (legacyBookId != null && legacyBookId.isNotEmpty) {
      return TranscriptionTaskRequest(
        bookId: legacyBookId,
        model: TranscriptionModel.standard,
        performance: TranscriptionPerformance.balanced,
      );
    }
    return null;
  }
}

/// Foreground-service isolate entry point. The atomic request payload is read
/// from [FlutterForegroundTask]'s key/value store rather than handler args
/// because plain MethodChannel arguments aren't bridged into onStart.
@pragma('vm:entry-point')
void startTranscriptionTaskHandler() {
  // Re-register plugin instances for this service isolate; path_provider
  // and friends won't resolve their MethodChannels without it.
  DartPluginRegistrant.ensureInitialized();
  FlutterForegroundTask.setTaskHandler(_TranscriptionTaskHandler());
}

class _TranscriptionTaskHandler extends TaskHandler {
  StreamSubscription? _sub;
  AlignmentService? _service;
  String? _bookId;
  bool _terminalSent = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    try {
      final requestRaw = await FlutterForegroundTask.getData<String>(
        key: kTranscriptionRequestTaskKey,
      );
      final legacyBookId = requestRaw == null
          ? await FlutterForegroundTask.getData<String>(key: 'bookId')
          : null;
      final request = TranscriptionTaskRequest.decode(
        requestRaw,
        legacyBookId: legacyBookId,
      );
      if (request == null) {
        await _failAndStop('Missing alignment request for alignment service.');
        return;
      }
      final bookId = request.bookId;
      _bookId = bookId;

      final storage = LibraryStorage();
      final book = await storage.find(bookId);
      if (book == null) {
        await _failAndStop('No book with id=$bookId on storage.');
        return;
      }
      if (book.audioPath == null) {
        await _failAndStop('Book has no audio to transcribe.');
        return;
      }

      final service = AlignmentService(storage: storage);
      _service = service;
      _sub = service
          .alignBook(
            book,
            model: request.model,
            performance: request.performance,
          )
          .listen(
            (stage) {
              final pct = stage.fraction == null
                  ? null
                  : (stage.fraction!.clamp(0.0, 1.0) * 100).round();
              FlutterForegroundTask.updateService(
                notificationTitle: 'Aligning audiobook',
                notificationText: pct == null
                    ? '${stage.label} · ${book.title}'
                    : '$pct% · ${stage.label}',
              );
              FlutterForegroundTask.sendDataToMain(
                jsonEncode({
                  'event': 'stage',
                  'bookId': bookId,
                  'label': stage.label,
                  'fraction': stage.fraction,
                }),
              );
            },
            onError: (Object e, StackTrace st) async {
              debugPrint('alignment service error: $e\n$st');
              await _failAndStop('$e');
            },
            onDone: () async {
              if (_terminalSent) return;
              _terminalSent = true;
              FlutterForegroundTask.sendDataToMain(
                jsonEncode({'event': 'done', 'bookId': bookId}),
              );
              await FlutterForegroundTask.stopService();
            },
            cancelOnError: true,
          );
    } catch (e, st) {
      debugPrint('alignment service onStart error: $e\n$st');
      await _failAndStop('$e');
    }
  }

  Future<void> _failAndStop(String message) async {
    if (!_terminalSent) {
      _terminalSent = true;
      FlutterForegroundTask.sendDataToMain(
        jsonEncode({'event': 'error', 'bookId': _bookId, 'message': message}),
      );
    }
    await FlutterForegroundTask.stopService();
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    if (!_terminalSent) {
      _terminalSent = true;
      final message = isTimeout
          ? "Background alignment reached Android's time limit."
          : 'Background alignment stopped before finishing.';
      FlutterForegroundTask.sendDataToMain(
        jsonEncode({'event': 'error', 'bookId': _bookId, 'message': message}),
      );
    }
    try {
      await _sub?.cancel();
    } finally {
      _sub = null;
      try {
        await _service?.resetTranscriberPool();
      } finally {
        _service = null;
      }
    }
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}
}
