import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../persistence/library_storage.dart';
import '../whisper/transcription_model.dart';
import '../whisper/whisper_config.dart';
import 'alignment_service.dart';

/// Single key carrying the atomic JSON-encoded [TranscriptionTaskRequest] into
/// the Android foreground service isolate via [FlutterForegroundTask]'s store.
const kTranscriptionRequestTaskKey = 'transcriptionRequest';

/// Notification action button ID for cancelling an active Android foreground
/// alignment job from the notification shade.
const kAlignmentCancelNotificationButtonId = 'cancel_alignment';

/// Method channel bridging Dart to Android's [AlignmentNotificationPlugin] for
/// one-shot terminal done/failed notifications after foreground service stop.
const MethodChannel kAlignmentNotificationsChannel = MethodChannel(
  'com.rexhep.inkandecho/alignment_notifications',
);

/// Formats the ongoing Android foreground-service notification title and text
/// for an active alignment [stage].
@visibleForTesting
({String title, String text}) formatAndroidAlignmentStageNotification({
  required AlignStage stage,
  required String bookTitle,
}) {
  final pct = stage.fraction == null
      ? null
      : (stage.fraction!.clamp(0.0, 1.0) * 100).round();
  return (
    title: 'Aligning audiobook',
    text: pct == null
        ? '${stage.label} · $bookTitle'
        : '$pct% · ${stage.label}',
  );
}

/// Formats the dismissible Android terminal notification shown when alignment
/// completes (with or without landed anchors).
@visibleForTesting
({String title, String body}) formatAndroidAlignmentDoneNotification({
  required String bookTitle,
  required int wordCount,
}) => (
  title: wordCount > 0 ? 'Alignment complete' : 'Alignment finished',
  body: wordCount > 0
      ? '$bookTitle · $wordCount anchors synced'
      : '$bookTitle · no anchors landed',
);

/// Formats the dismissible Android terminal notification shown when alignment
/// fails or is stopped unexpectedly.
@visibleForTesting
({String title, String body}) formatAndroidAlignmentFailedNotification({
  required String bookTitle,
  required String message,
}) => (
  title: 'Alignment failed',
  body: bookTitle.isNotEmpty ? '$bookTitle · $message' : message,
);

/// Posts a dismissible Android terminal notification when alignment finishes or
/// fails. Returns `true` when Android accepted the notification, or `false` on
/// non-Android / unbridged / permission-denied environments.
Future<bool> showAndroidAlignmentTerminalNotification({
  required String title,
  required String body,
  required String bookId,
  int? accentColor,
}) async {
  if (!Platform.isAndroid) return false;
  try {
    final posted = await kAlignmentNotificationsChannel.invokeMethod<bool>(
      'showTerminalNotification',
      <String, Object?>{
        'title': title,
        'body': body,
        'bookId': bookId,
        'accentColor': ?accentColor,
      },
    );
    return posted == true;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// Atomic book + model + performance handoff for a single Android foreground
/// alignment job.
class TranscriptionTaskRequest {
  const TranscriptionTaskRequest({
    required this.bookId,
    required this.model,
    this.performance = TranscriptionPerformance.balanced,
    this.accentColor,
  });

  final String bookId;
  final TranscriptionModel model;
  final TranscriptionPerformance performance;
  final int? accentColor;

  String encode() => jsonEncode({
    'bookId': bookId,
    'model': model.name,
    'performance': performance.name,
    if (accentColor != null) 'accentColor': accentColor,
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
          final accentRaw = decoded['accentColor'];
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
              accentColor: accentRaw is int ? accentRaw : null,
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
  StreamSubscription<AlignStage>? _sub;
  AlignmentService? _service;
  LibraryStorage? _storage;
  StoredBook? _book;
  String? _bookId;
  String _bookTitle = '';
  int? _accentColor;
  bool _terminalSent = false;
  bool _cancelRequested = false;
  bool _alignmentCommitted = false;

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
      _accentColor = request.accentColor;

      final storage = LibraryStorage();
      _storage = storage;
      final book = await storage.find(bookId);
      if (_cancelRequested) {
        await _finishCancelled();
        return;
      }
      if (book == null) {
        await _failAndStop('No book with id=$bookId on storage.');
        return;
      }
      _book = book;
      _bookTitle = book.title;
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
            onAlignmentCommitted: () {
              _alignmentCommitted = true;
            },
          )
          .listen(
            (stage) {
              if (_cancelRequested || _terminalSent) return;
              final notification = formatAndroidAlignmentStageNotification(
                stage: stage,
                bookTitle: book.title,
              );
              FlutterForegroundTask.updateService(
                notificationTitle: notification.title,
                notificationText: notification.text,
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
              if (_alignmentCommitted) {
                await _finishDone();
                return;
              }
              if (_cancelRequested) {
                await _finishCancelled();
                return;
              }
              debugPrint('alignment service error: $e\n$st');
              await _failAndStop('$e');
            },
            onDone: () async {
              if (_cancelRequested && !_alignmentCommitted) {
                await _finishCancelled();
                return;
              }
              await _finishDone();
            },
            cancelOnError: true,
          );
    } catch (e, st) {
      if (_cancelRequested) {
        await _finishCancelled();
        return;
      }
      debugPrint('alignment service onStart error: $e\n$st');
      await _failAndStop('$e');
    }
  }

  @override
  void onReceiveData(Object data) {
    if (data is! String) return;
    try {
      final decoded = jsonDecode(data);
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['event'] != 'cancel') return;
      final msgBookId = decoded['bookId'];
      if (msgBookId != null && _bookId != null && msgBookId != _bookId) return;
      unawaited(_cancelAndStop());
    } catch (_) {}
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == kAlignmentCancelNotificationButtonId) {
      unawaited(_cancelAndStop());
    }
  }

  Future<void> _cancelAndStop() async {
    if (_terminalSent) return;
    _cancelRequested = true;
    final sub = _sub;
    _sub = null;
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    if (_alignmentCommitted) {
      await _finishDone();
    } else {
      await _finishCancelled();
    }
  }

  Future<void> _finishDone() async {
    if (_terminalSent) return;
    _terminalSent = true;
    final bookId = _bookId;
    final storage = _storage;
    final book = _book;
    var wordCount = 0;
    if (bookId != null && storage != null && book != null) {
      try {
        final fresh = await storage.find(bookId) ?? book;
        final map = await storage.loadAlignment(
          fresh.copyWith(
            alignmentPath:
                '${(await storage.bookDir(bookId)).path}/alignment.json',
          ),
        );
        wordCount = map?.words.length ?? 0;
      } catch (_) {}
    }
    final title = _bookTitle.isNotEmpty ? _bookTitle : (book?.title ?? '');
    final notification = formatAndroidAlignmentDoneNotification(
      bookTitle: title,
      wordCount: wordCount,
    );
    final notified = await showAndroidAlignmentTerminalNotification(
      title: notification.title,
      body: notification.body,
      bookId: bookId ?? '',
      accentColor: _accentColor,
    );
    FlutterForegroundTask.sendDataToMain(
      jsonEncode({
        'event': 'done',
        'bookId': bookId,
        'wordCount': wordCount,
        'notified': notified,
      }),
    );
    await FlutterForegroundTask.stopService();
  }

  Future<void> _finishCancelled() async {
    if (!_terminalSent) {
      _terminalSent = true;
      FlutterForegroundTask.sendDataToMain(
        jsonEncode({'event': 'cancelled', 'bookId': _bookId}),
      );
    }
    await FlutterForegroundTask.stopService();
  }

  Future<void> _failAndStop(String message) async {
    if (!_terminalSent) {
      _terminalSent = true;
      final notification = formatAndroidAlignmentFailedNotification(
        bookTitle: _bookTitle,
        message: message,
      );
      final notified = await showAndroidAlignmentTerminalNotification(
        title: notification.title,
        body: notification.body,
        bookId: _bookId ?? '',
        accentColor: _accentColor,
      );
      FlutterForegroundTask.sendDataToMain(
        jsonEncode({
          'event': 'error',
          'bookId': _bookId,
          'message': message,
          'notified': notified,
        }),
      );
    }
    await FlutterForegroundTask.stopService();
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    if (!_terminalSent) {
      _terminalSent = true;
      if (_cancelRequested) {
        FlutterForegroundTask.sendDataToMain(
          jsonEncode({'event': 'cancelled', 'bookId': _bookId}),
        );
      } else {
        final message = isTimeout
            ? "Background alignment reached Android's time limit."
            : 'Background alignment stopped before finishing.';
        final notification = formatAndroidAlignmentFailedNotification(
          bookTitle: _bookTitle,
          message: message,
        );
        final notified = await showAndroidAlignmentTerminalNotification(
          title: notification.title,
          body: notification.body,
          bookId: _bookId ?? '',
          accentColor: _accentColor,
        );
        FlutterForegroundTask.sendDataToMain(
          jsonEncode({
            'event': 'error',
            'bookId': _bookId,
            'message': message,
            'notified': notified,
          }),
        );
      }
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
