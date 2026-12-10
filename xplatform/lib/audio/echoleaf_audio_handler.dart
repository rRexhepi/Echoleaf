import 'dart:async';
import 'dart:io' show File, FileSystemEntityType, FileSystemException, Platform;

import 'package:audio_service/audio_service.dart';
import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:rxdart/rxdart.dart';

import '../persistence/library_storage.dart';
import '../state/library_store.dart';
import 'audio_coordinator.dart';
import 'audio_player.dart';
import 'audiobook_chapters.dart';
import 'continue_listening_widget_sync.dart';

/// Stable browse folder IDs exposed to Android Auto and media browsers.
const kBrowseContinueListeningId = 'continue_listening';
const kBrowseLibraryId = 'library';
const kBrowseChaptersId = 'chapters';

/// Custom MediaSession action names for Android Auto one-tap controls.
const kActionCycleSpeed = 'com.rexhep.inkandecho.action.CYCLE_SPEED';
const kActionCycleSleep = 'com.rexhep.inkandecho.action.CYCLE_SLEEP';

/// Internal MediaSession custom action used by the Android Continue Listening
/// widget so the receiver awaits play/pause/skip + persistence completion
/// before unbinding. Never exposed in `PlaybackState.controls`.
const kActionWidgetCommand = 'com.rexhep.inkandecho.action.WIDGET_COMMAND';
const kWidgetCommandToggle = 'toggle';
const kWidgetCommandRewind = 'rewind';
const kWidgetCommandForward = 'forward';

/// Native Android drawable resource references owned by `xplatform/android`.
const kCarIconRewind = 'drawable/ic_car_rewind';
const kCarIconForward = 'drawable/ic_car_forward';
const kCarIconSpeed = 'drawable/ic_car_speed';
const kCarIconSleep = 'drawable/ic_car_sleep';
const kCarIconSleepActive = 'drawable/ic_car_sleep_active';

/// Notification channel and icon matching the pre-existing Android channel.
const kAndroidAudioNotificationChannelId = 'com.rexhep.inkandecho.audio';
const kAndroidAudioNotificationChannelName = 'Audiobook playback';
const kAndroidAudioNotificationIcon = 'mipmap/ic_launcher';

const _kCoverAuthority = 'com.rexhep.inkandecho.covers';
final _kSafeCoverBookId = RegExp(r'^[A-Za-z0-9_-]+$');

String bookMediaId(String bookId) => 'book:$bookId';
String chapterMediaId(String bookId, int index) => 'chapter:$bookId:$index';

/// Parses `'book:<bookId>'` into `<bookId>`, or returns `null`.
String? parseBookMediaId(String mediaId) {
  if (!mediaId.startsWith('book:')) return null;
  final id = mediaId.substring('book:'.length);
  return id.isEmpty ? null : id;
}

/// Parses `'chapter:<bookId>:<index>'` into `(bookId, index)`, or `null`.
({String bookId, int index})? parseChapterMediaId(String mediaId) {
  if (!mediaId.startsWith('chapter:')) return null;
  final rest = mediaId.substring('chapter:'.length);
  final sep = rest.lastIndexOf(':');
  if (sep <= 0 || sep >= rest.length - 1) return null;
  final bookId = rest.substring(0, sep);
  final index = int.tryParse(rest.substring(sep + 1));
  if (bookId.isEmpty || index == null || index < 0) return null;
  return (bookId: bookId, index: index);
}

/// Formats the sleep custom action label shown on Android Auto.
String formatSleepActionLabel(Duration? remaining) {
  if (remaining == null || remaining <= Duration.zero) return 'Sleep: Off';
  if (remaining.inSeconds >= 60) {
    return 'Sleep: ${(remaining.inSeconds / 60).ceil()}m';
  }
  return 'Sleep: ${remaining.inSeconds}s';
}

/// Builds a versioned `content://com.rexhep.inkandecho.covers/<bookId>?v=<ms>`
/// URI for an existing cover file on Android, returning `null` on non-Android
/// platforms, missing files, invalid IDs, or concurrent file removal.
Uri? coverArtUriForBook(StoredBook book, {required bool isAndroid}) {
  if (!isAndroid) return null;
  final path = book.coverPath;
  if (path == null || path.isEmpty) return null;
  if (!_kSafeCoverBookId.hasMatch(book.id)) return null;
  try {
    final stat = File(path).statSync();
    if (stat.type != FileSystemEntityType.file) return null;
    final version = stat.modified.toUtc().millisecondsSinceEpoch;
    return Uri(
      scheme: 'content',
      host: _kCoverAuthority,
      pathSegments: [book.id],
      queryParameters: {'v': '$version'},
    );
  } on FileSystemException {
    return null;
  }
}

/// Returns true only on mobile platforms where `audio_service` is active.
/// Windows, Linux, and macOS stay on `JustAudioMediaKit` and never touch
/// `audio_service`.
bool shouldUseAudioService({bool? isAndroid, bool? isIOS}) =>
    (isAndroid ?? Platform.isAndroid) || (isIOS ?? Platform.isIOS);

/// Standard `AudioServiceConfig` preserving Echoleaf's notification channel,
/// icon, ongoing/background behavior, 15s skip intervals, cover downscaling,
/// and Android Auto browse list hints.
AudioServiceConfig buildAudioServiceConfig() => const AudioServiceConfig(
  androidNotificationChannelId: kAndroidAudioNotificationChannelId,
  androidNotificationChannelName: kAndroidAudioNotificationChannelName,
  androidNotificationIcon: kAndroidAudioNotificationIcon,
  androidNotificationOngoing: true,
  androidStopForegroundOnPause: true,
  androidResumeOnClick: true,
  androidNotificationClickStartsActivity: true,
  artDownscaleWidth: 512,
  artDownscaleHeight: 512,
  fastForwardInterval: kAudiobookSkipInterval,
  rewindInterval: kAudiobookSkipInterval,
  androidBrowsableRootExtras: {
    AndroidContentStyle.supportedKey: true,
    AndroidContentStyle.browsableHintKey: AndroidContentStyle.listItemHintValue,
    AndroidContentStyle.playableHintKey: AndroidContentStyle.listItemHintValue,
  },
);

/// Initializes platform audio in `main()`:
/// - Android / iOS: creates one app-lifetime [AudioCoordinator] and registers
///   [EcholeafAudioHandler] with `AudioService.init` promptly so cold-start
///   Android Auto browse requests succeed without `MainActivity`.
/// - Windows / Linux / macOS: initializes `JustAudioMediaKit` and returns
///   `null`, never invoking `AudioService`.
Future<({AudioCoordinator? coordinator, EcholeafAudioHandler? handler})>
initPlatformAudio({
  required LibraryStore store,
  bool? isAndroid,
  bool? isIOS,
  Future<EcholeafAudioHandler> Function(AudioCoordinator coordinator)?
  initService,
  VoidCallback? initDesktopMediaKit,
  EmbeddedAudioChaptersReader? readEmbeddedChapters,
}) async {
  final android = isAndroid ?? Platform.isAndroid;
  final ios = isIOS ?? Platform.isIOS;
  if (!shouldUseAudioService(isAndroid: android, isIOS: ios)) {
    (initDesktopMediaKit ?? JustAudioMediaKit.ensureInitialized)();
    return (coordinator: null, handler: null);
  }

  final coordinator = AudioCoordinator(
    store: store,
    chapterLoader: readEmbeddedChapters == null
        ? AudiobookChapterLoader(storage: store.storage)
        : AudiobookChapterLoader(
            storage: store.storage,
            readEmbedded: readEmbeddedChapters,
          ),
  );
  EcholeafAudioHandler? handler;
  try {
    if (initService != null) {
      handler = await initService(coordinator);
    } else {
      handler = await AudioService.init<EcholeafAudioHandler>(
        builder: () => EcholeafAudioHandler(
          coordinator: coordinator,
          isAndroid: android,
        ),
        config: buildAudioServiceConfig(),
      );
    }
  } catch (e, st) {
    debugPrint('AudioService.init failed: $e\n$st');
  }
  return (coordinator: coordinator, handler: handler);
}

typedef NotifyPlatformChildrenChanged = Future<void> Function(String parentId);

/// `audio_service` handler backing Android Auto's browse tree, Now Playing
/// controls, lock-screen metadata, notification controls, and Bluetooth
/// headset buttons.
class EcholeafAudioHandler extends BaseAudioHandler {
  final AudioCoordinator coordinator;
  final bool _isAndroid;
  final Duration skipInterval;
  final Duration _browseRefreshThrottle;
  final DateTime Function() _clock;
  final NotifyPlatformChildrenChanged _notifyPlatformChildrenChanged;
  final ContinueListeningWidgetSync _widgetSync;

  final Map<String, BehaviorSubject<Map<String, dynamic>>> _childrenSubjects =
      {};

  String? _lastMediaItemKey;
  String? _lastStateKey;
  int _lastObservedOwnershipRevision = -1;
  int _lastObservedCatalogRevision = -1;
  String? _cachedCoverBookId;
  String? _cachedCoverPath;
  Uri? _cachedCoverUri;
  String? _lastLibrarySig;
  String? _lastRecentSig;
  String? _lastChaptersSig;
  DateTime? _lastStoreBrowseRefreshAt;
  Timer? _storeBrowseRefreshTimer;
  bool _storeBrowseRefreshPending = false;
  Future<bool>? _inFlightColdRecovery;
  Future<void> _widgetCommandQueue = Future<void>.value();
  StoredBook? _cachedWidgetFallbackBook;
  bool _widgetFallbackComputed = false;
  bool _disposed = false;

  EcholeafAudioHandler({
    required this.coordinator,
    bool? isAndroid,
    this.skipInterval = kAudiobookSkipInterval,
    Duration browseRefreshThrottle = const Duration(milliseconds: 250),
    DateTime Function()? clock,
    NotifyPlatformChildrenChanged? onNotifyChildrenChanged,
    ContinueListeningWidgetSync? widgetSync,
  }) : _isAndroid = isAndroid ?? Platform.isAndroid,
       _browseRefreshThrottle = browseRefreshThrottle,
       _clock = clock ?? DateTime.now,
       _notifyPlatformChildrenChanged =
           onNotifyChildrenChanged ?? _defaultNotifyPlatformChildrenChanged,
       _widgetSync =
           widgetSync ??
           ContinueListeningWidgetSync(
             isAndroid: isAndroid ?? Platform.isAndroid,
           ) {
    coordinator.addListener(_onCoordinatorChanged);
    coordinator.store.addListener(_onStoreChanged);
    _lastObservedOwnershipRevision = coordinator.ownershipRevision;
    _lastObservedCatalogRevision = coordinator.store.catalogRevision;
    _syncMetadata();
    _syncPlaybackState(force: true);
    _syncWidget(refreshSelection: true);
    _captureBrowseSignatures();
  }

  /// Waits for any queued Android Continue Listening widget updates to finish.
  Future<void> flushWidgetSync() => _widgetSync.flush();

  static Future<void> _defaultNotifyPlatformChildrenChanged(
    String parentId,
  ) async {
    try {
      await AudioServicePlatform.instance.notifyChildrenChanged(
        NotifyChildrenChangedRequest(
          parentMediaId: parentId,
          options: const <String, dynamic>{},
        ),
      );
    } catch (_) {
      // Service may not be bound in headless unit tests or during teardown.
    }
  }

  /// Notifies Android Auto / MediaBrowser clients subscribed during cold start
  /// (when native `AudioService.onLoadChildren` returned empty before Dart
  /// configured its handler) to reload root, recent, and collection folders.
  Future<void> notifyStartupReady() async {
    if (_disposed) return;
    _captureBrowseSignatures();
    _syncWidget(refreshSelection: true, refreshCoverStat: true);
    await _notifyParents(const [
      AudioService.browsableRootId,
      AudioService.recentRootId,
      kBrowseContinueListeningId,
      kBrowseLibraryId,
      kBrowseChaptersId,
    ]);
  }

  // ---------------------------------------------------------------------------
  // Browse Tree
  // ---------------------------------------------------------------------------

  @override
  ValueStream<Map<String, dynamic>> subscribeToChildren(String parentMediaId) {
    return _childrenSubjects.putIfAbsent(
      parentMediaId,
      () => BehaviorSubject<Map<String, dynamic>>(),
    );
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    await coordinator.store.ensureLoaded();

    switch (parentMediaId) {
      case AudioService.browsableRootId:
        return _rootFolders();
      case AudioService.recentRootId:
      case kBrowseContinueListeningId:
        return [
          for (final book in coordinator.continueListeningBooks())
            _bookMediaItem(book),
        ];
      case kBrowseLibraryId:
        return [
          for (final book in coordinator.playableLibraryBooks())
            _bookMediaItem(book),
        ];
      case kBrowseChaptersId:
        return _chapterMediaItemsForCurrentBook();
      default:
        return const [];
    }
  }

  @override
  Future<MediaItem?> getMediaItem(String mediaId) async {
    await coordinator.store.ensureLoaded();

    for (final folder in _rootFolders()) {
      if (folder.id == mediaId) return folder;
    }

    final bookId = parseBookMediaId(mediaId);
    if (bookId != null) {
      final book = coordinator.store.bookById(bookId);
      if (book == null || !coordinator.hasExistingAudioFile(book)) return null;
      return _bookMediaItem(book);
    }

    final chapterRef = parseChapterMediaId(mediaId);
    if (chapterRef != null) {
      final book = coordinator.store.bookById(chapterRef.bookId);
      if (book == null || !coordinator.hasExistingAudioFile(book)) return null;
      final chapters = await coordinator.loadChaptersForBook(book);
      if (chapterRef.index < 0 || chapterRef.index >= chapters.length) {
        return null;
      }
      return _chapterMediaItem(
        book,
        chapters[chapterRef.index],
        chapterRef.index,
      );
    }

    return null;
  }

  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    await coordinator.store.ensureLoaded();

    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      final recent = coordinator.continueListeningBooks();
      final fallback = recent.isNotEmpty
          ? recent
          : coordinator.playableLibraryBooks();
      return [for (final book in fallback) _bookMediaItem(book)];
    }

    final playable = coordinator.playableLibraryBooks();
    final titleMatches = <StoredBook>[];
    final authorMatches = <StoredBook>[];
    for (final book in playable) {
      if (book.title.toLowerCase().contains(q)) {
        titleMatches.add(book);
      } else if (book.author.toLowerCase().contains(q)) {
        authorMatches.add(book);
      }
    }
    return [
      for (final book in [...titleMatches, ...authorMatches])
        _bookMediaItem(book),
    ];
  }

  List<MediaItem> _rootFolders() => const [
    MediaItem(
      id: kBrowseContinueListeningId,
      title: 'Continue Listening',
      playable: false,
    ),
    MediaItem(id: kBrowseLibraryId, title: 'Library', playable: false),
    MediaItem(id: kBrowseChaptersId, title: 'Chapters', playable: false),
  ];

  StoredBook? _bookForChaptersFolder() {
    final loaded = coordinator.loadedBook;
    if (loaded != null && coordinator.hasExistingAudioFile(loaded)) {
      return loaded;
    }
    final recent = coordinator.continueListeningBooks();
    return recent.isNotEmpty ? recent.first : null;
  }

  Future<List<MediaItem>> _chapterMediaItemsForCurrentBook() async {
    final book = _bookForChaptersFolder();
    if (book == null) return const [];
    final chapters = await coordinator.loadChaptersForBook(book);
    return [
      for (var i = 0; i < chapters.length; i++)
        _chapterMediaItem(book, chapters[i], i),
    ];
  }

  MediaItem _bookMediaItem(StoredBook book) {
    final author = book.author.trim();
    return MediaItem(
      id: bookMediaId(book.id),
      title: book.title,
      artist: author.isEmpty ? null : author,
      displayTitle: book.title,
      displaySubtitle: author.isEmpty ? null : author,
      artUri: coverArtUriForBook(book, isAndroid: _isAndroid),
      playable: true,
      extras: {'bookId': book.id},
    );
  }

  MediaItem _chapterMediaItem(
    StoredBook book,
    AudiobookChapter chapter,
    int index,
  ) {
    final elapsed = formatDuration(
      Duration(milliseconds: (chapter.startSeconds * 1000).round()),
    );
    return MediaItem(
      id: chapterMediaId(book.id, index),
      title: chapter.title,
      album: book.title,
      artist: book.author.trim().isEmpty ? null : book.author.trim(),
      displayTitle: chapter.title,
      displaySubtitle: elapsed,
      artUri: coverArtUriForBook(book, isAndroid: _isAndroid),
      playable: true,
      extras: {
        'bookId': book.id,
        'chapterIndex': index,
        'startSeconds': chapter.startSeconds,
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Playback & Transport Controls
  // ---------------------------------------------------------------------------

  @override
  Future<void> prepareFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) => _openMediaId(mediaId, autoPlay: false);

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) => _openMediaId(mediaId, autoPlay: true);

  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    await coordinator.store.ensureLoaded();
    if (query.trim().isEmpty) {
      await play();
      return;
    }
    final hits = await search(query, extras);
    if (hits.isNotEmpty) {
      await playFromMediaId(hits.first.id);
    }
  }

  Future<void> _openMediaId(String mediaId, {required bool autoPlay}) async {
    await coordinator.store.ensureLoaded();

    final bookId = parseBookMediaId(mediaId);
    if (bookId != null) {
      final book = coordinator.store.bookById(bookId);
      if (book == null || !coordinator.hasExistingAudioFile(book)) {
        _emitPlaybackError('Audiobook file missing');
        return;
      }
      final ok = await coordinator.switchToBook(
        book,
        autoPlay: autoPlay,
        fromMediaSession: true,
      );
      if (!ok) {
        _emitPlaybackError('Could not open audiobook');
      } else {
        _syncMetadata();
        _syncPlaybackState(force: true);
      }
      return;
    }

    final chapterRef = parseChapterMediaId(mediaId);
    if (chapterRef != null) {
      final book = coordinator.store.bookById(chapterRef.bookId);
      if (book == null || !coordinator.hasExistingAudioFile(book)) {
        _emitPlaybackError('Audiobook file missing');
        return;
      }
      final chapters = await coordinator.loadChaptersForBook(book);
      if (chapterRef.index < 0 || chapterRef.index >= chapters.length) {
        _emitPlaybackError('Chapter unavailable');
        return;
      }
      final target = chapters[chapterRef.index];
      final ok = await coordinator.switchToBook(
        book,
        startSeconds: target.startSeconds,
        autoPlay: autoPlay,
        fromMediaSession: true,
        preloadedChapters: chapters,
      );
      if (!ok) {
        _emitPlaybackError('Could not open audiobook');
      } else {
        _syncMetadata();
        _syncPlaybackState(force: true);
      }
      return;
    }

    _emitPlaybackError('Audiobook unavailable');
  }

  @override
  Future<void> play() async {
    if (_inFlightColdRecovery != null) {
      final ok = await _inFlightColdRecovery!;
      if (ok && coordinator.hasAudio && !coordinator.player.isPlaying) {
        coordinator.markMediaSessionActive();
        await coordinator.play();
        _syncPlaybackState(force: true);
        _syncWidget();
      }
      return;
    }
    if (coordinator.isSwitching) return;
    if (coordinator.hasAudio) {
      coordinator.markMediaSessionActive();
      await coordinator.play();
      _syncPlaybackState(force: true);
      _syncWidget();
      return;
    }
    await _recoverLastBookCold(autoPlay: true);
  }

  Future<bool> _recoverLastBookCold({required bool autoPlay}) async {
    if (_inFlightColdRecovery != null) {
      final ok = await _inFlightColdRecovery!;
      if (ok &&
          autoPlay &&
          coordinator.hasAudio &&
          !coordinator.player.isPlaying) {
        coordinator.markMediaSessionActive();
        await coordinator.play();
        _syncPlaybackState(force: true);
        _syncWidget();
      }
      return ok && coordinator.hasAudio;
    }
    if (coordinator.isSwitching) return false;

    final task = () async {
      await coordinator.store.ensureLoaded();
      if (_disposed) return false;
      if (coordinator.hasAudio) {
        coordinator.markMediaSessionActive();
        if (autoPlay && !coordinator.player.isPlaying) {
          await coordinator.play();
        }
        _syncMetadata();
        _syncPlaybackState(force: true);
        _syncWidget(refreshSelection: true, refreshCoverStat: true);
        return true;
      }
      if (coordinator.isSwitching) return false;
      final recent = coordinator.continueListeningBooks();
      if (recent.isEmpty) {
        _syncWidget(refreshSelection: true);
        return false;
      }
      final ok = await coordinator.switchToBook(
        recent.first,
        autoPlay: autoPlay,
        fromMediaSession: true,
      );
      if (_disposed) return false;
      if (!ok) {
        if (!coordinator.isSwitching && !coordinator.hasAudio) {
          _emitPlaybackError('Audiobook file missing');
        }
        _syncWidget(refreshSelection: true, refreshCoverStat: true);
        return false;
      }
      _syncMetadata();
      _syncPlaybackState(force: true);
      _syncWidget(refreshSelection: true, refreshCoverStat: true);
      return true;
    }();
    _inFlightColdRecovery = task;
    try {
      return await task;
    } finally {
      if (identical(_inFlightColdRecovery, task)) {
        _inFlightColdRecovery = null;
      }
    }
  }

  Future<void> _skipWithColdRecovery(Duration delta) async {
    if (_inFlightColdRecovery != null) {
      final ok = await _inFlightColdRecovery!;
      if (!ok || !coordinator.hasAudio) return;
    } else if (coordinator.isSwitching) {
      return;
    } else if (!coordinator.hasAudio) {
      final ok = await _recoverLastBookCold(autoPlay: false);
      if (!ok || !coordinator.hasAudio) return;
    } else {
      coordinator.markMediaSessionActive();
    }
    await coordinator.skip(delta);
    await coordinator.flushPendingPersistence();
    _syncMetadata();
    _syncPlaybackState(force: true);
    _syncWidget();
  }

  @override
  Future<void> pause() async {
    await coordinator.pause();
    _syncPlaybackState(force: true);
    _syncWidget();
  }

  @override
  Future<void> stop() async {
    await coordinator.unload();
    _lastMediaItemKey = null;
    _lastStateKey = null;
    playbackState.add(
      PlaybackState(
        processingState: AudioProcessingState.idle,
        playing: false,
      ),
    );
    _syncWidget(refreshSelection: true, refreshCoverStat: true);
  }

  @override
  Future<void> seek(Duration position) async {
    await coordinator.seekSeconds(position.inMilliseconds / 1000.0);
    _syncMetadata();
    _syncPlaybackState(force: true);
    _syncWidget();
  }

  @override
  Future<void> fastForward() => _skipWithColdRecovery(skipInterval);

  @override
  Future<void> rewind() => _skipWithColdRecovery(-skipInterval);

  @override
  Future<void> skipToNext() async {
    if (await coordinator.skipToNextChapter()) {
      _syncMetadata();
      _syncPlaybackState(force: true);
    }
  }

  @override
  Future<void> skipToPrevious() async {
    if (await coordinator.skipToPreviousChapter()) {
      _syncMetadata();
      _syncPlaybackState(force: true);
    }
  }

  @override
  Future<void> setSpeed(double speed) async {
    await coordinator.setRate(speed);
    _syncPlaybackState(force: true);
  }

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    switch (name) {
      case kActionCycleSpeed:
        final next = await coordinator.cyclePlaybackRate();
        _syncPlaybackState(force: true);
        return next;
      case kActionCycleSleep:
        final next = coordinator.cycleSleepTimer();
        _syncPlaybackState(force: true);
        return next?.inSeconds;
      case kActionWidgetCommand:
        final command = extras?['command'] as String?;
        final token = extras?['token'] as String?;
        final rawBookId = extras?['bookId'];
        final bookId = rawBookId is String && rawBookId.trim().isNotEmpty
            ? rawBookId
            : null;
        await _handleWidgetCommand(command, token: token, bookId: bookId);
        return true;
      default:
        return null;
    }
  }

  Future<bool> _prepareWidgetBook(String bookId) async {
    if (_disposed || coordinator.isSwitching || _inFlightColdRecovery != null) {
      return false;
    }
    if (coordinator.hasAudio) return coordinator.isLoaded(bookId);

    await coordinator.store.ensureLoaded();
    if (_disposed || coordinator.isSwitching || _inFlightColdRecovery != null) {
      return false;
    }
    if (coordinator.hasAudio) return coordinator.isLoaded(bookId);

    final target = coordinator.store.bookById(bookId);
    if (target == null) return false;
    return coordinator.switchToBook(target, fromMediaSession: true);
  }

  Future<void> _applyWidgetCommand(String? command, String? bookId) async {
    if (bookId == null ||
        (command != kWidgetCommandToggle &&
            command != kWidgetCommandRewind &&
            command != kWidgetCommandForward)) {
      return;
    }
    if (!await _prepareWidgetBook(bookId) ||
        _disposed ||
        coordinator.isSwitching ||
        !coordinator.isLoaded(bookId)) {
      return;
    }

    coordinator.markMediaSessionActive();
    switch (command) {
      case kWidgetCommandToggle:
        if (coordinator.player.isPlaying) {
          await coordinator.pause(expectedBookId: bookId);
        } else {
          await coordinator.play(expectedBookId: bookId);
          await _waitForPlayingState(bookId);
        }
      case kWidgetCommandRewind:
        await coordinator.skip(-skipInterval, expectedBookId: bookId);
      case kWidgetCommandForward:
        await coordinator.skip(skipInterval, expectedBookId: bookId);
    }
    _syncMetadata();
    _syncPlaybackState(force: true);
  }

  Future<void> _handleWidgetCommand(
    String? command, {
    String? token,
    String? bookId,
  }) {
    final run = _widgetCommandQueue.then((_) async {
      try {
        if (_disposed) return;
        await _applyWidgetCommand(command, bookId);
        if (_disposed) return;
        await coordinator.flushPendingPersistence();
        await coordinator.store.flushPendingWrites();
        _syncWidget(refreshSelection: true, force: true);
        await flushWidgetSync();
      } finally {
        if (token != null && token.isNotEmpty) {
          await _widgetSync.acknowledgeCommand(token);
        }
      }
    });
    _widgetCommandQueue = run.catchError((Object _, StackTrace _) {});
    return run;
  }

  Future<void> _waitForPlayingState(
    String bookId, {
    Duration timeout = const Duration(seconds: 2),
  }) async {
    bool reachedEnd() =>
        _disposed ||
        coordinator.isSwitching ||
        !coordinator.isLoaded(bookId) ||
        coordinator.player.isPlaying;
    if (reachedEnd()) return;

    final completer = Completer<void>();
    void listener() {
      if (reachedEnd() && !completer.isCompleted) completer.complete();
    }

    coordinator.addListener(listener);
    coordinator.player.addListener(listener);
    try {
      await completer.future.timeout(timeout, onTimeout: () {});
    } finally {
      coordinator.removeListener(listener);
      coordinator.player.removeListener(listener);
    }
  }

  @override
  Future<void> onTaskRemoved() async {
    if (!coordinator.player.isPlaying) {
      await stop();
    }
  }

  @override
  Future<void> onNotificationDeleted() => stop();

  // ---------------------------------------------------------------------------
  // Metadata & PlaybackState Publishing
  // ---------------------------------------------------------------------------

  void _onCoordinatorChanged() {
    if (_disposed) return;
    final ownershipChanged =
        coordinator.ownershipRevision != _lastObservedOwnershipRevision;
    if (ownershipChanged) {
      _lastObservedOwnershipRevision = coordinator.ownershipRevision;
    }
    _syncMetadata(refreshCoverStat: ownershipChanged);
    _syncPlaybackState(force: false);
    _syncWidget(
      refreshSelection: ownershipChanged,
      refreshCoverStat: ownershipChanged,
    );
    if (ownershipChanged) {
      _notifyChangedBrowseParents(includeLibrary: false);
    }
  }

  void _onStoreChanged() {
    if (_disposed) return;
    final catalogRev = coordinator.store.catalogRevision;
    if (catalogRev == _lastObservedCatalogRevision) return;
    _lastObservedCatalogRevision = catalogRev;

    // Leading-edge throttle + trailing coalesce: first real catalog change
    // refreshes immediately (keeping cold startup and cover updates timely),
    // while bursts collapse into one trailing pass after the throttle window.
    final now = _clock();
    final last = _lastStoreBrowseRefreshAt;
    if (_browseRefreshThrottle <= Duration.zero ||
        last == null ||
        now.difference(last) >= _browseRefreshThrottle) {
      _storeBrowseRefreshTimer?.cancel();
      _storeBrowseRefreshTimer = null;
      _storeBrowseRefreshPending = false;
      _runStoreBrowseRefresh();
    } else {
      _storeBrowseRefreshPending = true;
      if (_storeBrowseRefreshTimer == null) {
        final remaining = _browseRefreshThrottle - now.difference(last);
        _storeBrowseRefreshTimer = Timer(remaining, () {
          _storeBrowseRefreshTimer = null;
          if (_disposed || !_storeBrowseRefreshPending) return;
          _storeBrowseRefreshPending = false;
          _runStoreBrowseRefresh();
        });
      }
    }
  }

  void _runStoreBrowseRefresh() {
    _lastStoreBrowseRefreshAt = _clock();
    _invalidateCoverCache();
    _widgetSync.invalidateCoverCache();
    _syncMetadata(refreshCoverStat: true);
    _syncWidget(refreshSelection: true, refreshCoverStat: true);
    _notifyChangedBrowseParents(includeLibrary: true);
  }

  StoredBook? _bookForWidget({required bool refreshSelection}) {
    final loaded = coordinator.loadedBook;
    if (loaded != null) {
      if (!refreshSelection) return loaded;
      if (coordinator.hasExistingAudioFile(loaded)) {
        return loaded;
      }
    }
    if (refreshSelection || !_widgetFallbackComputed) {
      final recent = coordinator.continueListeningBooks();
      _cachedWidgetFallbackBook = recent.isNotEmpty ? recent.first : null;
      _widgetFallbackComputed = true;
    }
    final cached = _cachedWidgetFallbackBook;
    if (cached == null) return null;
    return coordinator.store.bookById(cached.id) ?? cached;
  }

  void _syncWidget({
    bool refreshSelection = false,
    bool refreshCoverStat = false,
    bool force = false,
  }) {
    if (_disposed || !_isAndroid) return;
    if (!coordinator.hasAudio && !coordinator.store.isLoaded) return;
    final book = _bookForWidget(refreshSelection: refreshSelection);
    final isLoadedBook = book != null && coordinator.loadedBookId == book.id;
    final chapterTitle = isLoadedBook
        ? coordinator.currentChapter()?.title
        : null;
    final isPlaying = isLoadedBook && coordinator.player.isPlaying;
    final snapshot = _widgetSync.buildSnapshot(
      book: book,
      chapterTitle: chapterTitle,
      isPlaying: isPlaying,
      refreshCoverStat: refreshCoverStat,
    );
    unawaited(_widgetSync.sync(snapshot, force: force));
  }

  void _invalidateCoverCache() {
    _cachedCoverBookId = null;
    _cachedCoverPath = null;
    _cachedCoverUri = null;
  }

  Uri? _coverArtUriForLoadedBook(StoredBook book, {required bool refresh}) {
    if (!refresh &&
        _cachedCoverBookId == book.id &&
        _cachedCoverPath == book.coverPath) {
      return _cachedCoverUri;
    }
    final uri = coverArtUriForBook(book, isAndroid: _isAndroid);
    _cachedCoverBookId = book.id;
    _cachedCoverPath = book.coverPath;
    _cachedCoverUri = uri;
    return uri;
  }

  void _syncMetadata({bool refreshCoverStat = false}) {
    final book = coordinator.loadedBook;
    if (book == null) return;
    final chapter = coordinator.currentChapter();
    final author = book.author.trim();
    final duration = coordinator.player.duration;
    final artUri = _coverArtUriForLoadedBook(book, refresh: refreshCoverStat);

    // Never place ebook text in metadata — only title, author, chapter title.
    final key =
        '${book.id}|${book.title}|$author|${chapter?.title ?? ''}|'
        '${duration?.inMilliseconds ?? -1}|${artUri?.toString() ?? ''}';
    if (key == _lastMediaItemKey) return;
    _lastMediaItemKey = key;

    mediaItem.add(
      MediaItem(
        id: bookMediaId(book.id),
        title: book.title,
        artist: author.isEmpty ? null : author,
        album: chapter?.title,
        displayTitle: book.title,
        displaySubtitle: author.isEmpty ? chapter?.title : author,
        displayDescription: author.isEmpty ? null : chapter?.title,
        duration: duration,
        artUri: artUri,
        playable: true,
        extras: {
          'bookId': book.id,
          if (chapter != null) 'chapterTitle': chapter.title,
        },
      ),
    );
  }

  void _syncPlaybackState({required bool force}) {
    final player = coordinator.player;
    final hasAudio = coordinator.hasAudio;
    final processing = _mapProcessingState(player, hasAudio: hasAudio);
    if (processing == AudioProcessingState.idle && !hasAudio) {
      final key = 'idle';
      if (!force && _lastStateKey == key) return;
      _lastStateKey = key;
      playbackState.add(
        PlaybackState(
          processingState: AudioProcessingState.idle,
          playing: false,
        ),
      );
      return;
    }

    final playing = player.isPlaying;
    final hasChapters = coordinator.chapters.isNotEmpty;
    final rate = player.rate;
    final speedLabel = 'Speed ${formatPlaybackRate(rate)}';
    final hasSleep = player.hasSleepTimer;
    final sleepLabel = formatSleepActionLabel(player.sleepRemaining);

    final stateKey =
        '${processing.index}|$playing|$hasChapters|$speedLabel|$hasSleep|$sleepLabel';

    // Avoid rebroadcasting PlaybackState on every smooth position tick;
    // rebroadcast only on state/controls/label changes or position jumps.
    final prev = playbackState.valueOrNull;
    if (!force && prev != null && stateKey == _lastStateKey) {
      final projected = prev.position;
      final driftMs = (player.position - projected).inMilliseconds.abs();
      if (driftMs < 1500) return;
    }
    _lastStateKey = stateKey;

    final controls = <MediaControl>[
      if (hasChapters) MediaControl.skipToPrevious,
      const MediaControl(
        androidIcon: kCarIconRewind,
        label: 'Back 15s',
        action: MediaAction.rewind,
      ),
      playing ? MediaControl.pause : MediaControl.play,
      const MediaControl(
        androidIcon: kCarIconForward,
        label: 'Forward 15s',
        action: MediaAction.fastForward,
      ),
      if (hasChapters) MediaControl.skipToNext,
      MediaControl.custom(
        androidIcon: kCarIconSpeed,
        label: speedLabel,
        name: kActionCycleSpeed,
      ),
      MediaControl.custom(
        androidIcon: hasSleep ? kCarIconSleepActive : kCarIconSleep,
        label: sleepLabel,
        name: kActionCycleSleep,
      ),
    ];

    final compactIndices = hasChapters ? const [1, 2, 3] : const [0, 1, 2];

    playbackState.add(
      PlaybackState(
        controls: controls,
        androidCompactActionIndices: compactIndices,
        systemActions: {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.setSpeed,
          MediaAction.rewind,
          MediaAction.fastForward,
          if (hasChapters) MediaAction.skipToPrevious,
          if (hasChapters) MediaAction.skipToNext,
        },
        processingState: processing,
        playing: playing,
        updatePosition: player.position,
        bufferedPosition: player.bufferedPosition,
        speed: rate,
      ),
    );
  }

  AudioProcessingState _mapProcessingState(
    InkAndEchoAudioPlayer player, {
    required bool hasAudio,
  }) {
    if (!hasAudio) return AudioProcessingState.idle;
    if (!player.isReady) return AudioProcessingState.loading;
    return switch (player.processingState) {
      ja.ProcessingState.idle => AudioProcessingState.ready,
      ja.ProcessingState.loading => AudioProcessingState.loading,
      ja.ProcessingState.buffering => AudioProcessingState.buffering,
      ja.ProcessingState.ready => AudioProcessingState.ready,
      ja.ProcessingState.completed => AudioProcessingState.completed,
    };
  }

  void _emitPlaybackError(String message) {
    if (coordinator.player.isPlaying) return;
    _lastStateKey = 'error|$message';
    playbackState.add(
      PlaybackState(
        processingState: AudioProcessingState.error,
        playing: false,
        errorCode: 1,
        errorMessage: message,
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Browse Change Notifications
  // ---------------------------------------------------------------------------

  String _computeLibrarySig() => coordinator
      .playableLibraryBooks()
      .map(
        (b) =>
            '${b.id}:${b.title}:${b.author}:${coverArtUriForBook(b, isAndroid: _isAndroid)}',
      )
      .join('|');

  String _computeRecentSig() => coordinator
      .continueListeningBooks()
      .map(
        (b) =>
            '${b.id}:${b.title}:${b.author}:${coverArtUriForBook(b, isAndroid: _isAndroid)}',
      )
      .join('|');

  String _computeChaptersSig() {
    final book = _bookForChaptersFolder();
    if (book == null) return '';
    final loadedChapters = coordinator.loadedBookId == book.id
        ? coordinator.chapters
        : const <AudiobookChapter>[];
    return '${book.id}:${loadedChapters.map((c) => '${c.title}@${c.startSeconds}').join(',')}';
  }

  void _captureBrowseSignatures() {
    _lastLibrarySig = _computeLibrarySig();
    _lastRecentSig = _computeRecentSig();
    _lastChaptersSig = _computeChaptersSig();
  }

  void _notifyChangedBrowseParents({required bool includeLibrary}) {
    final changed = <String>[];
    if (includeLibrary) {
      final nextLib = _computeLibrarySig();
      if (nextLib != _lastLibrarySig) {
        _lastLibrarySig = nextLib;
        changed.add(kBrowseLibraryId);
      }
    }
    final nextRecent = _computeRecentSig();
    if (nextRecent != _lastRecentSig) {
      _lastRecentSig = nextRecent;
      changed.add(kBrowseContinueListeningId);
      changed.add(AudioService.recentRootId);
    }
    final nextChapters = _computeChaptersSig();
    if (nextChapters != _lastChaptersSig) {
      _lastChaptersSig = nextChapters;
      changed.add(kBrowseChaptersId);
    }
    if (changed.isNotEmpty) {
      unawaited(_notifyParents(changed));
    }
  }

  Future<void> _notifyParents(Iterable<String> parentIds) async {
    for (final id in parentIds) {
      final subject = _childrenSubjects[id];
      if (subject != null && subject.hasListener) {
        subject.add(const <String, dynamic>{});
      } else {
        await _notifyPlatformChildrenChanged(id);
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _storeBrowseRefreshTimer?.cancel();
    _storeBrowseRefreshTimer = null;
    _widgetSync.dispose();
    coordinator.removeListener(_onCoordinatorChanged);
    coordinator.store.removeListener(_onStoreChanged);
    for (final subject in _childrenSubjects.values) {
      await subject.close();
    }
    _childrenSubjects.clear();
  }
}
