import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, FileSystemEntityType, FileSystemException;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';

import '../persistence/library_storage.dart';

/// Shared key and Android provider constants between Dart and
/// `ContinueListeningWidgetProvider.kt` / `ContinueListeningWidgetActionReceiver.kt`.
abstract final class ContinueListeningWidgetKeys {
  static const androidProviderName = 'ContinueListeningWidgetProvider';
  static const bookId = 'book_id';
  static const snapshot = 'widget_snapshot';
  static const title = 'title';
  static const subtitle = 'subtitle';
  static const coverPath = 'cover_path';
  static const isPlaying = 'is_playing';
  static const hasBook = 'has_book';
  static const lastCommandToken = 'last_command_token';
}

/// Safe public metadata snapshot rendered by the Android Continue Listening
/// home-screen and Galaxy Flip Flex Window widget.
///
/// Never carries ebook body text: only book id, title, chapter/author subtitle,
/// validated cover file path, cover version, and playing state.
@immutable
class ContinueListeningWidgetSnapshot {
  final String? bookId;
  final String? title;
  final String? subtitle;
  final String? coverPath;
  final int? coverVersion;
  final bool isPlaying;

  const ContinueListeningWidgetSnapshot({
    this.bookId,
    this.title,
    this.subtitle,
    this.coverPath,
    this.coverVersion,
    required this.isPlaying,
  });

  const ContinueListeningWidgetSnapshot.empty()
    : bookId = null,
      title = null,
      subtitle = null,
      coverPath = null,
      coverVersion = null,
      isPlaying = false;

  bool get hasBook => bookId != null && title != null && title!.isNotEmpty;

  @override
  bool operator ==(Object other) =>
      other is ContinueListeningWidgetSnapshot &&
      other.bookId == bookId &&
      other.title == title &&
      other.subtitle == subtitle &&
      other.coverPath == coverPath &&
      other.coverVersion == coverVersion &&
      other.isPlaying == isPlaying;

  @override
  int get hashCode =>
      Object.hash(bookId, title, subtitle, coverPath, coverVersion, isPlaying);

  @override
  String toString() =>
      'ContinueListeningWidgetSnapshot(bookId: $bookId, title: $title, '
      'subtitle: $subtitle, coverPath: $coverPath, coverVersion: $coverVersion, '
      'isPlaying: $isPlaying)';
}

/// Platform storage abstraction over `home_widget` so Dart unit tests can
/// verify exact key writes, retry behavior, and command acknowledgements
/// without a native channel.
abstract interface class ContinueListeningWidgetStore {
  Future<void> saveData<T>(String key, T? value);
  Future<void> updateWidget();
}

/// Default `home_widget` 0.10.x Android implementation.
class HomeWidgetContinueListeningStore implements ContinueListeningWidgetStore {
  const HomeWidgetContinueListeningStore();

  @override
  Future<void> saveData<T>(String key, T? value) async {
    final saved = await HomeWidget.saveWidgetData<T>(
      key,
      value,
      deleteFile: false,
    );
    if (saved != true) {
      throw PlatformException(
        code: 'save_failed',
        message: 'HomeWidget.saveWidgetData returned $saved for key "$key".',
      );
    }
  }

  @override
  Future<void> updateWidget() async {
    final updated = await HomeWidget.updateWidget(
      androidName: ContinueListeningWidgetKeys.androidProviderName,
    );
    if (updated != true) {
      throw PlatformException(
        code: 'update_failed',
        message:
            'HomeWidget.updateWidget returned $updated for '
            '"${ContinueListeningWidgetKeys.androidProviderName}".',
      );
    }
  }
}

/// Deduplicated, serialized publisher that mirrors [EcholeafAudioHandler]'s
/// current or most-recent audiobook state into Android's `home_widget` storage.
///
/// Strictly a no-op when [isAndroid] is false (Windows, Linux, macOS).
class ContinueListeningWidgetSync {
  final bool isAndroid;
  final ContinueListeningWidgetStore _store;

  ContinueListeningWidgetSnapshot? _lastSynced;
  ContinueListeningWidgetSnapshot? _writing;
  ContinueListeningWidgetSnapshot? _pending;
  Future<void>? _inFlight;
  bool _disposed = false;

  String? _cachedCoverPath;
  ({String? path, int? version})? _cachedCoverInfo;

  ContinueListeningWidgetSync({
    required this.isAndroid,
    ContinueListeningWidgetStore? store,
  }) : _store = store ?? const HomeWidgetContinueListeningStore();

  /// Builds a widget snapshot using only safe public book/chapter metadata.
  ContinueListeningWidgetSnapshot buildSnapshot({
    required StoredBook? book,
    required String? chapterTitle,
    required bool isPlaying,
    bool refreshCoverStat = false,
  }) {
    if (book == null) {
      return const ContinueListeningWidgetSnapshot.empty();
    }
    final title = book.title.trim();
    if (title.isEmpty) {
      return const ContinueListeningWidgetSnapshot.empty();
    }
    final trimmedChapter = chapterTitle?.trim();
    final trimmedAuthor = book.author.trim();
    final subtitle = (trimmedChapter != null && trimmedChapter.isNotEmpty)
        ? trimmedChapter
        : (trimmedAuthor.isNotEmpty ? trimmedAuthor : null);
    final cover = _resolveCover(
      book.coverPath,
      refresh: refreshCoverStat,
    );
    return ContinueListeningWidgetSnapshot(
      bookId: book.id,
      title: title,
      subtitle: subtitle,
      coverPath: cover.path,
      coverVersion: cover.version,
      isPlaying: isPlaying,
    );
  }

  ({String? path, int? version}) _resolveCover(
    String? rawPath, {
    required bool refresh,
  }) {
    if (rawPath == null || rawPath.isEmpty) {
      _cachedCoverPath = null;
      _cachedCoverInfo = null;
      return (path: null, version: null);
    }
    if (!refresh && _cachedCoverPath == rawPath && _cachedCoverInfo != null) {
      return _cachedCoverInfo!;
    }
    ({String? path, int? version}) result;
    try {
      final stat = File(rawPath).statSync();
      if (stat.type == FileSystemEntityType.file) {
        result = (
          path: rawPath,
          version: stat.modified.toUtc().millisecondsSinceEpoch,
        );
      } else {
        result = (path: null, version: null);
      }
    } on FileSystemException {
      result = (path: null, version: null);
    }
    _cachedCoverPath = rawPath;
    _cachedCoverInfo = result;
    return result;
  }

  void invalidateCoverCache() {
    _cachedCoverPath = null;
    _cachedCoverInfo = null;
  }

  /// Schedules a serialized update if [snapshot] differs from the last queued
  /// or successfully written state (or when [force] is true).
  Future<void> sync(
    ContinueListeningWidgetSnapshot snapshot, {
    bool force = false,
  }) {
    if (!isAndroid || _disposed) return Future<void>.value();
    final latestTarget = _pending ?? _writing ?? _lastSynced;
    if (!force && latestTarget == snapshot) {
      return _inFlight ?? Future<void>.value();
    }
    _pending = snapshot;
    _inFlight ??= _drain();
    return _inFlight!;
  }

  /// Writes [token] to `HomeWidgetPreferences` so `ContinueListeningWidgetActionReceiver`
  /// receives an explicit completion signal after playback/seek and persistence
  /// have finished.
  Future<void> acknowledgeCommand(String token) async {
    if (!isAndroid || _disposed || token.isEmpty) return;
    try {
      await _store.saveData<String>(
        ContinueListeningWidgetKeys.lastCommandToken,
        token,
      );
    } on MissingPluginException {
      // Headless unit tests or non-Android runtimes without plugin bindings.
    } on PlatformException catch (e) {
      debugPrint('ContinueListeningWidgetSync ack failed: $e');
    } catch (e) {
      debugPrint('ContinueListeningWidgetSync ack unexpected error: $e');
    }
  }

  Future<void> _drain() async {
    try {
      while (!_disposed && _pending != null) {
        final next = _pending!;
        _pending = null;
        _writing = next;
        final ok = await _writeSnapshot(next);
        _lastSynced = ok ? next : null;
        _writing = null;
      }
    } finally {
      _writing = null;
      _inFlight = null;
      if (!_disposed && _pending != null) {
        _inFlight = _drain();
      }
    }
  }

  Future<bool> _writeSnapshot(ContinueListeningWidgetSnapshot snapshot) async {
    try {
      // System-driven launcher refreshes can interleave with separate
      // preference writes. Publish the rendered metadata and target as one.
      await _store.saveData<String>(
        ContinueListeningWidgetKeys.snapshot,
        jsonEncode({
          ContinueListeningWidgetKeys.bookId: snapshot.bookId,
          ContinueListeningWidgetKeys.title: snapshot.title,
          ContinueListeningWidgetKeys.subtitle: snapshot.subtitle,
          ContinueListeningWidgetKeys.coverPath: snapshot.coverPath,
          ContinueListeningWidgetKeys.isPlaying: snapshot.isPlaying,
          ContinueListeningWidgetKeys.hasBook: snapshot.hasBook,
        }),
      );
      await _store.saveData<bool>(
        ContinueListeningWidgetKeys.hasBook,
        snapshot.hasBook,
      );
      await _store.saveData<String>(
        ContinueListeningWidgetKeys.bookId,
        snapshot.bookId,
      );
      await _store.saveData<String>(
        ContinueListeningWidgetKeys.title,
        snapshot.title,
      );
      await _store.saveData<String>(
        ContinueListeningWidgetKeys.subtitle,
        snapshot.subtitle,
      );
      await _store.saveData<String>(
        ContinueListeningWidgetKeys.coverPath,
        snapshot.coverPath,
      );
      await _store.saveData<bool>(
        ContinueListeningWidgetKeys.isPlaying,
        snapshot.isPlaying,
      );
      await _store.updateWidget();
      return true;
    } on MissingPluginException {
      // Headless unit tests or non-Android runtimes without plugin bindings.
      return false;
    } on PlatformException catch (e) {
      debugPrint('ContinueListeningWidgetSync failed: $e');
      return false;
    } catch (e) {
      debugPrint('ContinueListeningWidgetSync unexpected error: $e');
      return false;
    }
  }

  Future<void> flush() async {
    while (_inFlight != null) {
      await _inFlight;
    }
  }

  void dispose() {
    _disposed = true;
    _pending = null;
  }
}
