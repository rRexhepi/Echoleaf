import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../alignment/alignment_service.dart';
import '../alignment/alignment_types.dart';
import '../persistence/library_storage.dart';
import '../state/library_store.dart';
import 'audio_player.dart';
import 'audiobook_chapters.dart';

/// App-lifetime owner of the single shared [InkAndEchoAudioPlayer] on mobile
/// (Android / iOS), mirroring Apple's `AudioCoordinator`.
///
/// Tracks which book currently owns playback ([loadedBookId]), persists audio
/// position and `lastPlayedAt` even while `ReaderScreen` is closed or showing
/// a different book, manages chapter loading/navigation, and preserves an
/// active or car-session book when the user opens another book on the phone.
class AudioCoordinator extends ChangeNotifier {
  final LibraryStore store;
  final InkAndEchoAudioPlayer player;
  final AudiobookChapterLoader chapterLoader;
  final DateTime Function() _clock;
  final bool Function(String path) _fileExists;
  final Duration _progressPersistInterval;

  String? _loadedBookId;
  String? _loadedAudioPath;
  String? _loadedAlignmentPath;
  String _loadedTitle = '';
  String _loadedAuthor = '';
  List<AudiobookChapter> _chapters = const [];
  bool _chaptersLoadedForLoadedBook = false;
  int _loadGeneration = 0;
  int _chapterLoadToken = 0;
  int? _activeSwitchGeneration;
  bool _switchingFromMediaSession = false;
  int _ownershipRevision = 0;
  int _lastObservedCatalogRevision = 0;
  int _lastObservedAlignmentRevision = 0;
  int _loadedAudioProgressEpoch = 0;
  int? _applyingAudioProgressEpoch;
  Future<void>? _pendingRestoredAudioSeek;
  bool _wasPlaying = false;
  bool _justPersistedPlayStart = false;
  bool _suppressNextPausePersist = false;
  bool _positionIsProvisionalWordSeek = false;
  bool _mediaSessionActive = false;
  bool _disposed = false;
  Future<void>? _pendingPersist;
  Timer? _progressTimer;
  Duration? _activeCarSleepPreset;

  bool get _isSwitching => _activeSwitchGeneration != null;
  bool get isSwitching => _isSwitching;

  /// True while an externally restored audio position is pending or still
  /// seeking in [player], so callers (such as `ReaderScreen._persistProgress`)
  /// do not write the stale pre-seek playhead back to disk.
  bool isRestoringPositionFor(String bookId) =>
      _loadedBookId == bookId &&
      (_pendingRestoredAudioSeek != null ||
          store.audioProgressEpochFor(bookId) != _loadedAudioProgressEpoch);

  AudioCoordinator({
    required this.store,
    InkAndEchoAudioPlayer? player,
    AudiobookChapterLoader? chapterLoader,
    DateTime Function()? clock,
    bool Function(String path)? fileExists,
    Duration progressPersistInterval = const Duration(seconds: 2),
  }) : player = player ?? InkAndEchoAudioPlayer(),
       chapterLoader =
           chapterLoader ?? AudiobookChapterLoader(storage: store.storage),
       _clock = clock ?? DateTime.now,
       _fileExists = fileExists ?? _defaultFileExists,
       _progressPersistInterval = progressPersistInterval {
    this.player.addListener(_onPlayerChanged);
    _lastObservedCatalogRevision = store.catalogRevision;
    _lastObservedAlignmentRevision = store.alignmentRevision;
    store.addListener(_onStoreChanged);
  }

  static bool _defaultFileExists(String path) => File(path).existsSync();

  String? get loadedBookId => _loadedBookId;
  StoredBook? get loadedBook =>
      _loadedBookId == null ? null : store.bookById(_loadedBookId!);
  String get loadedTitle => loadedBook?.title ?? _loadedTitle;
  String get loadedAuthor => loadedBook?.author ?? _loadedAuthor;
  bool get hasAudio => _loadedBookId != null;
  bool get isMediaSessionActive => _mediaSessionActive;
  bool get preservesCurrentBook =>
      _switchingFromMediaSession ||
      (hasAudio && (player.isPlaying || _mediaSessionActive));
  List<AudiobookChapter> get chapters => List.unmodifiable(_chapters);
  int get ownershipRevision => _ownershipRevision;
  Duration? get activeCarSleepPreset => _activeCarSleepPreset;

  bool isLoaded(String bookId) => _loadedBookId == bookId;

  bool hasExistingAudioFile(StoredBook book) {
    final path = book.audioPath;
    if (path == null || path.isEmpty) return false;
    return _fileExists(path);
  }

  /// Marks that a car / media-browser client has interacted with this session,
  /// so a paused car book stays protected when the phone opens another book.
  void markMediaSessionActive() {
    if (_mediaSessionActive) return;
    _mediaSessionActive = true;
    notifyListeners();
  }

  /// Books with an existing audio file on disk, sorted alphabetically by title.
  List<StoredBook> playableLibraryBooks() {
    final out = store.books.where(hasExistingAudioFile).toList();
    out.sort((a, b) {
      final byTitle = a.title.toLowerCase().compareTo(b.title.toLowerCase());
      if (byTitle != 0) return byTitle;
      return a.id.compareTo(b.id);
    });
    return out;
  }

  /// Playable audiobooks with listening history (or currently loaded),
  /// ordered with the active book first and then most recently played first.
  List<StoredBook> continueListeningBooks() {
    final playable = store.books.where(hasExistingAudioFile).toList();
    if (playable.isEmpty) return const [];
    final byId = {for (final b in playable) b.id: b};
    final out = <StoredBook>[];
    final included = <String>{};

    final activeId = _loadedBookId;
    if (activeId != null) {
      final active = byId[activeId];
      if (active != null && included.add(active.id)) {
        out.add(active);
      }
    }

    final recent = playable
        .where(
          (b) =>
              !included.contains(b.id) &&
              (b.lastPlayedAt != null || (b.currentAudioSeconds ?? 0) > 0),
        )
        .toList();
    recent.sort((a, b) {
      final aPlayed = a.lastPlayedAt;
      final bPlayed = b.lastPlayedAt;
      if (aPlayed != null && bPlayed != null) {
        final cmp = bPlayed.compareTo(aPlayed);
        if (cmp != 0) return cmp;
      } else if (aPlayed != null) {
        return -1;
      } else if (bPlayed != null) {
        return 1;
      }
      final byAdded = b.addedAt.compareTo(a.addedAt);
      if (byAdded != 0) return byAdded;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    out.addAll(recent);
    return out;
  }

  /// Current chapter at [at] (defaults to [player.position]), or `null`.
  AudiobookChapter? currentChapter({Duration? at}) {
    final pos = at ?? player.position;
    return currentChapterAt(
      _chapters,
      pos.inMicroseconds / Duration.microsecondsPerSecond,
    );
  }

  /// Presents [book] when `ReaderScreen` opens.
  ///
  /// - Text-only book: never disturbs current audio.
  /// - Same book already loaded with the same audio path: no-op, returns true.
  /// - Different book while [preservesCurrentBook] is true: keeps the current
  ///   book intact and returns false so the reader shows the switch bar.
  /// - Otherwise: loads [book] at its saved audio position without autoplaying.
  Future<bool> presentBook(StoredBook book) async {
    final current = store.latestBook(book);
    if (current.audioPath == null) return false;
    if (!_isSwitching && _loadedBookId == current.id) {
      if (_loadedAudioPath == current.audioPath &&
          player.currentPath == current.audioPath &&
          player.isReady) {
        if (current.alignmentPath != _loadedAlignmentPath) {
          _loadedAlignmentPath = current.alignmentPath;
          _chaptersLoadedForLoadedBook = false;
          unawaited(_loadChaptersFor(current));
        }
        await syncInitialWordPositionIfNeeded(current);
        return true;
      }
      return switchToBook(current, autoPlay: false);
    }
    if (preservesCurrentBook) return false;
    return switchToBook(current, autoPlay: false);
  }

  /// Explicit switch to [book]. Loads its audio if needed, seeks to
  /// [startSeconds] (or saved `currentAudioSeconds`), and optionally starts
  /// playback when [autoPlay] is true. Never autoplays unless requested.
  ///
  /// When [preloadedChapters] is provided (e.g. from the same `playFromMediaId`
  /// chapter request), it is filtered against the loaded track's duration and
  /// reused instead of reparsing the file.
  Future<bool> switchToBook(
    StoredBook book, {
    double? startSeconds,
    bool autoPlay = false,
    bool fromMediaSession = false,
    bool forceReload = false,
    List<AudiobookChapter>? preloadedChapters,
  }) async {
    final current = store.latestBook(book);
    final epochForLoad = store.audioProgressEpochFor(current.id);
    final audioPath = current.audioPath;
    if (audioPath == null || audioPath.isEmpty || !_fileExists(audioPath)) {
      return false;
    }

    // Gate the fast path on no in-flight switch AND the underlying player
    // actually holding this book's file, so a concurrent switch that already
    // replaced player.currentPath (while seeking before updating _loadedBookId)
    // cannot be misclassified as alreadyLoaded.
    final alreadyLoaded =
        !forceReload &&
        !_isSwitching &&
        _loadedBookId == current.id &&
        _loadedAudioPath == audioPath &&
        player.currentPath == audioPath &&
        player.isReady;
    if (alreadyLoaded) {
      final generation = ++_loadGeneration;
      _mediaSessionActive = fromMediaSession;
      if (startSeconds != null) {
        await seekSeconds(startSeconds);
        if (_disposed || generation != _loadGeneration) return false;
      } else {
        await _seekLoadedToInitialWordIfNeeded(current, generation: generation);
        if (_disposed || generation != _loadGeneration) return false;
      }
      if (current.alignmentPath != _loadedAlignmentPath) {
        _loadedAlignmentPath = current.alignmentPath;
        _chaptersLoadedForLoadedBook = false;
        unawaited(_loadChaptersFor(current));
      }
      if (autoPlay) {
        await persistLoadedBookPosition(
          touchLastPlayedAt: true,
          notifyStore: true,
        );
        if (_disposed || generation != _loadGeneration) return false;
        if (!player.isPlaying) {
          _justPersistedPlayStart = true;
          await player.play();
        }
      }
      if (!_disposed && generation == _loadGeneration) {
        notifyListeners();
      }
      return true;
    }

    // Reserve generation synchronously BEFORE any await so overlapping
    // switchToBook requests cancel older in-flight switches cleanly.
    final generation = ++_loadGeneration;
    _activeSwitchGeneration = generation;
    _switchingFromMediaSession = fromMediaSession;
    try {
      if (_loadedBookId != null &&
          _loadedBookId != current.id &&
          player.isReady &&
          player.currentPath == _loadedAudioPath &&
          (!_positionIsProvisionalWordSeek || player.isPlaying)) {
        await _persistBookPositionUnchecked(
          _loadedBookId!,
          touchLastPlayedAt: player.isPlaying,
        );
        if (_disposed || generation != _loadGeneration) return false;
      }

      // Pause outgoing playback before replacing the source so ExoPlayer's
      // playWhenReady doesn't emit audio from 0:00 before the saved seek.
      if (player.isPlaying) {
        await player.pause();
        if (_disposed || generation != _loadGeneration) return false;
      }

      await player.initSession();
      if (_disposed || generation != _loadGeneration) return false;
      await player.loadFile(
        audioPath,
        bookId: current.id,
        title: current.title,
        author: current.author,
      );
      if (_disposed || generation != _loadGeneration) return false;
      if (!player.isReady) {
        // loadFile replaced/cleared the previous player source; drop stale
        // ownership if the underlying player no longer holds the old file.
        if (_loadedBookId != null && player.currentPath != _loadedAudioPath) {
          _clearLoadedOwnership();
        }
        return false;
      }

      // Clear any prior book's sleep timer only once the new audio loaded.
      if (_loadedBookId != current.id) {
        _activeCarSleepPreset = null;
        player.setSleepTimer(null);
      }

      final double target;
      var provisionalWordSeek = false;
      if (startSeconds != null) {
        target = startSeconds;
      } else if (current.currentAudioSeconds != null) {
        target = current.currentAudioSeconds!;
      } else {
        target = (await _initialWordAudioSeconds(current)) ?? 0.0;
        if (_disposed || generation != _loadGeneration) return false;
        provisionalWordSeek = target > 0;
      }
      if (target > 0) {
        await player.seekSeconds(target);
        if (_disposed || generation != _loadGeneration) return false;
      }

      _loadedBookId = current.id;
      _loadedAudioPath = audioPath;
      _loadedAlignmentPath = current.alignmentPath;
      _loadedAudioProgressEpoch = epochForLoad;
      _applyingAudioProgressEpoch = null;
      _pendingRestoredAudioSeek = null;
      _positionIsProvisionalWordSeek = provisionalWordSeek;
      _loadedTitle = current.title;
      _loadedAuthor = current.author;
      _mediaSessionActive = fromMediaSession;
      _lastObservedAlignmentRevision = store.alignmentRevision;
      _chapterLoadToken++;
      if (preloadedChapters != null) {
        _chapters = _filterChaptersByDuration(preloadedChapters);
        _chaptersLoadedForLoadedBook = true;
      } else {
        _chapters = const [];
        _chaptersLoadedForLoadedBook = false;
      }
      _ownershipRevision++;
    } finally {
      if (_activeSwitchGeneration == generation) {
        _activeSwitchGeneration = null;
        _switchingFromMediaSession = false;
      }
    }

    if (_disposed || generation != _loadGeneration) return false;

    if (store.audioProgressEpochFor(current.id) != _loadedAudioProgressEpoch) {
      await _applyRestoredAudioEpoch(current.id);
      if (_disposed || generation != _loadGeneration) return false;
    }

    if (!_chaptersLoadedForLoadedBook) {
      unawaited(_loadChaptersFor(current));
    }

    if (autoPlay) {
      _positionIsProvisionalWordSeek = false;
      await persistLoadedBookPosition(
        touchLastPlayedAt: true,
        notifyStore: true,
        recordZero: startSeconds != null,
      );
      if (_disposed || generation != _loadGeneration) return false;
      _justPersistedPlayStart = true;
      await player.play();
    } else if (startSeconds != null && startSeconds < 0.001) {
      await persistLoadedBookPosition(
        touchLastPlayedAt: false,
        recordZero: true,
      );
      if (_disposed || generation != _loadGeneration) return false;
    }
    if (!_disposed && generation == _loadGeneration) {
      notifyListeners();
    }
    return true;
  }

  void _clearLoadedOwnership() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _wasPlaying = false;
    _justPersistedPlayStart = false;
    _positionIsProvisionalWordSeek = false;
    _mediaSessionActive = false;
    _activeCarSleepPreset = null;
    _loadedBookId = null;
    _loadedAudioPath = null;
    _loadedAlignmentPath = null;
    _loadedAudioProgressEpoch = 0;
    _applyingAudioProgressEpoch = null;
    _pendingRestoredAudioSeek = null;
    _loadedTitle = '';
    _loadedAuthor = '';
    _chapters = const [];
    _chaptersLoadedForLoadedBook = false;
    _chapterLoadToken++;
    _ownershipRevision++;
    if (!_disposed) notifyListeners();
  }

  List<AudiobookChapter> _filterChaptersByDuration(
    List<AudiobookChapter> chapters,
  ) {
    final d = player.duration;
    if (d == null || d <= Duration.zero) return List.unmodifiable(chapters);
    final durationSeconds = d.inMicroseconds / Duration.microsecondsPerSecond;
    return List.unmodifiable(
      chapters.where((c) => c.startSeconds < durationSeconds),
    );
  }

  /// Loads chapters for [book] without disturbing playback state.
  /// Reuses the cached list (including an empty result) only for the currently
  /// loaded book; unloaded books read fresh so in-place rewrites are visible.
  Future<List<AudiobookChapter>> loadChaptersForBook(StoredBook book) async {
    if (_loadedBookId == book.id &&
        _loadedAudioPath == book.audioPath &&
        _loadedAlignmentPath == book.alignmentPath &&
        _chaptersLoadedForLoadedBook) {
      return List.unmodifiable(_chapters);
    }
    final forLoaded =
        _loadedBookId == book.id &&
        _loadedAudioPath == book.audioPath &&
        _loadedAlignmentPath == book.alignmentPath;
    final token = forLoaded ? ++_chapterLoadToken : null;
    final durationSeconds = forLoaded && player.duration != null
        ? player.duration!.inMicroseconds / Duration.microsecondsPerSecond
        : null;
    final loaded = await chapterLoader.loadFor(
      book,
      durationSeconds: durationSeconds,
    );
    if (_disposed) return loaded;
    if (forLoaded &&
        token == _chapterLoadToken &&
        _loadedBookId == book.id &&
        _loadedAudioPath == book.audioPath &&
        _loadedAlignmentPath == book.alignmentPath) {
      _chapters = loaded;
      _chaptersLoadedForLoadedBook = true;
      _ownershipRevision++;
      notifyListeners();
    }
    return List.unmodifiable(loaded);
  }

  Future<void> _loadChaptersFor(StoredBook book) async {
    final token = ++_chapterLoadToken;
    final targetBookId = book.id;
    final targetAudioPath = book.audioPath;
    final targetAlignmentPath = book.alignmentPath;
    final durationSeconds = player.duration != null
        ? player.duration!.inMicroseconds / Duration.microsecondsPerSecond
        : null;
    final loaded = await chapterLoader.loadFor(
      book,
      durationSeconds: durationSeconds,
    );
    if (_disposed ||
        token != _chapterLoadToken ||
        _loadedBookId != targetBookId ||
        _loadedAudioPath != targetAudioPath ||
        _loadedAlignmentPath != targetAlignmentPath) {
      return;
    }
    _chapters = loaded;
    _chaptersLoadedForLoadedBook = true;
    _ownershipRevision++;
    notifyListeners();
  }

  // A launcher command is tied to the book rendered by its PendingIntent.
  // Discard a late command continuation if audio ownership changes mid-command.
  bool _matchesCommandOwner(String? expectedBookId, int generation) {
    return expectedBookId == null ||
        (!_disposed &&
            !_isSwitching &&
            generation == _loadGeneration &&
            _loadedBookId == expectedBookId &&
            player.currentPath == _loadedAudioPath);
  }

  Future<void> play({String? expectedBookId}) async {
    final generation = _loadGeneration;
    if (!hasAudio || !_matchesCommandOwner(expectedBookId, generation)) return;
    await player.initSession();
    if (!_matchesCommandOwner(expectedBookId, generation)) return;
    final current = loadedBook;
    if (current != null) {
      await _seekLoadedToInitialWordIfNeeded(current, generation: generation);
      if (!_matchesCommandOwner(expectedBookId, generation)) return;
    }
    _positionIsProvisionalWordSeek = false;
    await persistLoadedBookPosition(touchLastPlayedAt: true, notifyStore: true);
    if (!_matchesCommandOwner(expectedBookId, generation)) return;
    _justPersistedPlayStart = true;
    await player.play();
  }

  Future<void> pause({String? expectedBookId}) async {
    final generation = _loadGeneration;
    if (!_matchesCommandOwner(expectedBookId, generation)) return;
    await player.pause();
    if (!_matchesCommandOwner(expectedBookId, generation)) return;
    await persistLoadedBookPosition(touchLastPlayedAt: false);
  }

  Future<void> togglePlay() async {
    if (player.isPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> seekSeconds(double seconds) async {
    final ownerId = _loadedBookId;
    final generation = _loadGeneration;
    if (!hasAudio ||
        !player.isReady ||
        ownerId == null ||
        !_matchesCommandOwner(ownerId, generation)) {
      return;
    }
    _positionIsProvisionalWordSeek = false;
    await player.seekSeconds(seconds);
    if (!_matchesCommandOwner(ownerId, generation)) return;
    await persistLoadedBookPosition(
      touchLastPlayedAt: player.isPlaying,
      recordZero: true,
    );
  }

  Future<void> skip(Duration delta, {String? expectedBookId}) async {
    final ownerId = expectedBookId ?? _loadedBookId;
    final generation = _loadGeneration;
    if (!hasAudio ||
        !player.isReady ||
        ownerId == null ||
        !_matchesCommandOwner(ownerId, generation)) {
      return;
    }
    _positionIsProvisionalWordSeek = false;
    await player.skip(delta);
    if (!_matchesCommandOwner(ownerId, generation)) return;
    await persistLoadedBookPosition(
      touchLastPlayedAt: player.isPlaying,
      recordZero: true,
    );
  }

  Future<void> setRate(double rate) async {
    await player.setRate(rate);
  }

  /// Cycles through [kAudiobookPlaybackRates] (`0.5x` .. `2.0x`).
  Future<double> cyclePlaybackRate() async {
    final next = nextPlaybackRate(player.rate);
    await player.setRate(next);
    return next;
  }

  /// Cycles Android Auto's one-tap sleep timer: `Off -> 15m -> 30m -> 60m -> Off`.
  Duration? cycleSleepTimer() {
    Duration? next;
    if (!player.hasSleepTimer) {
      next = kAndroidAutoSleepPresets.first;
    } else if (_activeCarSleepPreset != null) {
      final idx = kAndroidAutoSleepPresets.indexOf(_activeCarSleepPreset!);
      if (idx >= 0 && idx + 1 < kAndroidAutoSleepPresets.length) {
        next = kAndroidAutoSleepPresets[idx + 1];
      } else {
        next = null;
      }
    } else {
      final remaining = player.sleepRemaining ?? Duration.zero;
      for (final preset in kAndroidAutoSleepPresets) {
        if (preset > remaining) {
          next = preset;
          break;
        }
      }
    }
    _activeCarSleepPreset = next;
    player.setSleepTimer(next);
    return next;
  }

  /// Jumps to the next chapter in the loaded book, if one exists.
  Future<bool> skipToNextChapter() async {
    if (!hasAudio || !player.isReady || _chapters.isEmpty) return false;
    final posSeconds =
        player.position.inMicroseconds / Duration.microsecondsPerSecond;
    final target = nextChapterAt(_chapters, posSeconds);
    if (target == null) return false;
    await seekSeconds(target.startSeconds);
    return true;
  }

  /// Jumps to the start of the current chapter (when > 3s in) or the previous
  /// chapter, matching CarPlay.
  Future<bool> skipToPreviousChapter() async {
    if (!hasAudio || !player.isReady || _chapters.isEmpty) return false;
    final posSeconds =
        player.position.inMicroseconds / Duration.microsecondsPerSecond;
    final target = previousChapterAt(_chapters, posSeconds);
    if (target == null) return false;
    await seekSeconds(target.startSeconds);
    return true;
  }

  /// Stops playback and clears the loaded book (e.g. when deleted or stopped).
  Future<void> unload({String? ifBookId}) async {
    if (ifBookId != null && _loadedBookId != ifBookId) return;
    if (_loadedBookId != null &&
        player.isReady &&
        player.currentPath == _loadedAudioPath) {
      await persistLoadedBookPosition(touchLastPlayedAt: player.isPlaying);
    }
    _loadGeneration++;
    _activeSwitchGeneration = null;
    _switchingFromMediaSession = false;
    _clearLoadedOwnership();
    await player.stop();
  }

  /// Applies an externally restored audio position (for example from a newer
  /// sync backup) to the active player without writing the stale pre-restore
  /// playhead back to disk or advancing `progressUpdatedAt`.
  Future<void> syncRestoredPosition(StoredBook book) async {
    if (_disposed || _loadedBookId != book.id || !player.isReady) return;
    if (player.currentPath != book.audioPath) return;
    if (book.currentAudioSeconds == null) return;
    if (store.audioProgressEpochFor(book.id) != _loadedAudioProgressEpoch ||
        _pendingRestoredAudioSeek != null) {
      await _applyRestoredAudioEpoch(book.id);
      return;
    }
    final target = book.currentAudioSeconds!;
    if (player.isPlaying) {
      _suppressNextPausePersist = true;
      await player.pause();
      if (_disposed || _loadedBookId != book.id) return;
    }
    _positionIsProvisionalWordSeek = false;
    await player.seekSeconds(target);
    if (!_disposed) notifyListeners();
  }

  Future<void> _applyRestoredAudioEpoch(String bookId) {
    final existing = _pendingRestoredAudioSeek;
    if (existing != null) return existing;
    final task = () async {
      try {
        while (!_disposed &&
            _loadedBookId == bookId &&
            !_isSwitching &&
            store.audioProgressEpochFor(bookId) != _loadedAudioProgressEpoch) {
          final targetEpoch = store.audioProgressEpochFor(bookId);
          final latest = store.bookById(bookId);
          if (latest == null ||
              !player.isReady ||
              player.currentPath != latest.audioPath) {
            break;
          }
          final target = latest.currentAudioSeconds;
          _applyingAudioProgressEpoch = targetEpoch;
          if (player.isPlaying) {
            _suppressNextPausePersist = true;
            await player.pause();
            if (_disposed || _loadedBookId != bookId) break;
          }
          if (target != null) {
            _positionIsProvisionalWordSeek = false;
            await player.seekSeconds(target);
          } else {
            final wordTarget = await _initialWordAudioSeconds(latest);
            if (_disposed || _loadedBookId != bookId) break;
            if (wordTarget != null && wordTarget > 0) {
              _positionIsProvisionalWordSeek = true;
              await player.seekSeconds(wordTarget);
            } else if (player.position != Duration.zero) {
              _positionIsProvisionalWordSeek = false;
              await player.seekSeconds(0.0);
            } else {
              _positionIsProvisionalWordSeek = false;
            }
          }
          if (_disposed || _loadedBookId != bookId) break;
          if (store.audioProgressEpochFor(bookId) == targetEpoch) {
            _loadedAudioProgressEpoch = targetEpoch;
          }
        }
      } finally {
        _applyingAudioProgressEpoch = null;
        if (!_disposed) notifyListeners();
      }
    }();
    _pendingRestoredAudioSeek = task;
    unawaited(
      task.whenComplete(() {
        if (identical(_pendingRestoredAudioSeek, task)) {
          _pendingRestoredAudioSeek = null;
        }
      }),
    );
    return task;
  }

  /// Waits for any in-flight background position persistence to finish.
  Future<void> flushPendingPersistence() async {
    final pending = _pendingPersist;
    if (pending != null) await pending;
  }

  /// Persists the currently loaded book's audio position (and optionally
  /// `lastPlayedAt`) without modifying ebook reading progress.
  Future<void> persistLoadedBookPosition({
    bool touchLastPlayedAt = false,
    bool notifyStore = false,
    bool onlyIfChanged = false,
    bool recordZero = false,
  }) async {
    final id = _loadedBookId;
    if (id == null ||
        _isSwitching ||
        !player.isReady ||
        player.currentPath != _loadedAudioPath) {
      return;
    }
    if (_positionIsProvisionalWordSeek &&
        !touchLastPlayedAt &&
        !recordZero &&
        !player.isPlaying) {
      return;
    }
    if (onlyIfChanged && !recordZero) {
      final stored = store.bookById(id);
      final seconds = player.position.inMilliseconds / 1000.0;
      final prev = stored?.currentAudioSeconds;
      final changed = prev == null
          ? seconds >= 0.001
          : (seconds - prev).abs() >= 0.001;
      if (!changed) return;
    }
    await _persistBookPositionUnchecked(
      id,
      touchLastPlayedAt: touchLastPlayedAt,
      notifyStore: notifyStore,
      recordZero: recordZero,
    );
  }

  Future<void> _persistBookPositionUnchecked(
    String bookId, {
    bool touchLastPlayedAt = false,
    bool notifyStore = false,
    bool recordZero = false,
  }) async {
    if (!player.isReady || _disposed) return;
    final audioEpoch = _loadedBookId == bookId
        ? _loadedAudioProgressEpoch
        : store.audioProgressEpochFor(bookId);
    final seconds = player.position.inMilliseconds / 1000.0;
    final write = store.updateAudioProgress(
      bookId,
      audioSeconds: seconds,
      lastPlayedAt: touchLastPlayedAt ? _clock().toUtc() : null,
      notify: notifyStore,
      now: _clock(),
      expectedAudioProgressEpoch: audioEpoch,
      recordZero: recordZero,
    );
    _pendingPersist = write;
    try {
      await write;
    } catch (error, stackTrace) {
      debugPrint('Audio progress save failed: $error\n$stackTrace');
    } finally {
      if (identical(_pendingPersist, write)) _pendingPersist = null;
    }
  }

  void _onPlayerChanged() {
    if (_disposed) return;
    if (!player.hasSleepTimer && _activeCarSleepPreset != null) {
      _activeCarSleepPreset = null;
    }
    final playing = player.isPlaying;
    if (playing && !_wasPlaying) {
      _wasPlaying = true;
      _positionIsProvisionalWordSeek = false;
      _progressTimer?.cancel();
      _progressTimer = Timer.periodic(_progressPersistInterval, (_) {
        unawaited(persistLoadedBookPosition(touchLastPlayedAt: true));
      });
      if (_justPersistedPlayStart) {
        _justPersistedPlayStart = false;
      } else {
        unawaited(
          persistLoadedBookPosition(touchLastPlayedAt: true, notifyStore: true),
        );
      }
    } else if (!playing && _wasPlaying) {
      _wasPlaying = false;
      _justPersistedPlayStart = false;
      _progressTimer?.cancel();
      _progressTimer = null;
      if (_suppressNextPausePersist) {
        _suppressNextPausePersist = false;
      } else {
        unawaited(persistLoadedBookPosition(touchLastPlayedAt: true));
      }
    }
    notifyListeners();
  }

  void _onStoreChanged() {
    if (_disposed) return;
    final catalogRev = store.catalogRevision;
    final catalogChanged = catalogRev != _lastObservedCatalogRevision;
    if (!catalogChanged) return;
    _lastObservedCatalogRevision = catalogRev;

    final id = _loadedBookId;
    if (id == null) return;
    final current = store.bookById(id);
    if (current == null) {
      unawaited(unload());
      return;
    }
    var changed = false;
    if (current.title != _loadedTitle) {
      _loadedTitle = current.title;
      changed = true;
    }
    if (current.author != _loadedAuthor) {
      _loadedAuthor = current.author;
      changed = true;
    }
    // Realign / sync restore / audio replace / reimport bump alignmentRevision
    // even when alignmentPath stays the same, whereas resume position writes
    // only bump catalogRevision and must not reparse untouched chapters.
    final alignmentRev = store.alignmentRevision;
    final alignmentChanged =
        current.alignmentPath != _loadedAlignmentPath ||
        alignmentRev != _lastObservedAlignmentRevision;
    _lastObservedAlignmentRevision = alignmentRev;
    _loadedAlignmentPath = current.alignmentPath;
    if (alignmentChanged) {
      _chaptersLoadedForLoadedBook = false;
      unawaited(_loadChaptersFor(current));
      if (!_isSwitching &&
          player.isReady &&
          player.currentPath == current.audioPath &&
          !player.isPlaying &&
          player.position == Duration.zero &&
          current.currentAudioSeconds == null &&
          current.alignmentPath != null) {
        unawaited(syncInitialWordPositionIfNeeded(current));
      }
    }
    final storeAudioEpoch = store.audioProgressEpochFor(id);
    if (storeAudioEpoch != _loadedAudioProgressEpoch &&
        storeAudioEpoch != _applyingAudioProgressEpoch) {
      unawaited(_applyRestoredAudioEpoch(id));
    }
    if (changed) {
      _ownershipRevision++;
      notifyListeners();
    }
  }

  /// If [book] is loaded paused at `0:00` with no saved audio position and an
  /// alignment map is now available, positions the playhead at the saved text
  /// word's aligned time without writing `currentAudioSeconds` to disk.
  Future<void> syncInitialWordPositionIfNeeded(
    StoredBook book, {
    AlignmentMap? map,
  }) => _seekLoadedToInitialWordIfNeeded(book, map: map);

  Future<void> _seekLoadedToInitialWordIfNeeded(
    StoredBook book, {
    AlignmentMap? map,
    int? generation,
  }) async {
    final expectedGen = generation ?? _loadGeneration;
    if (_disposed ||
        _isSwitching ||
        _loadedBookId != book.id ||
        !player.isReady ||
        player.currentPath != book.audioPath ||
        player.isPlaying ||
        player.position != Duration.zero) {
      return;
    }
    final latest = store.latestBook(book);
    if (latest.currentAudioSeconds != null) return;
    if (map == null && latest.alignmentPath == null) return;
    final target = await _initialWordAudioSeconds(latest, preloadedMap: map);
    if (_disposed ||
        _isSwitching ||
        expectedGen != _loadGeneration ||
        _loadedBookId != book.id ||
        !player.isReady ||
        player.currentPath != latest.audioPath ||
        player.isPlaying ||
        player.position != Duration.zero) {
      return;
    }
    if (store.latestBook(book).currentAudioSeconds != null) return;
    if (target != null && target > 0) {
      _positionIsProvisionalWordSeek = true;
      await player.seekSeconds(target);
      if (!_disposed && expectedGen == _loadGeneration) {
        notifyListeners();
      }
    }
  }

  Future<double?> _initialWordAudioSeconds(
    StoredBook book, {
    AlignmentMap? preloadedMap,
  }) async {
    if (book.currentAudioSeconds != null) return null;
    AlignmentMap? map = preloadedMap;
    if (map == null) {
      if (book.alignmentPath == null) return null;
      try {
        map = await store.loadAlignment(book);
      } catch (_) {
        return null;
      }
    }
    if (map == null) return null;
    final raw = AlignmentService.initialAudioSecondsForWord(book, map);
    if (raw == null) return null;
    final d = player.duration;
    if (d != null && d > Duration.zero) {
      final maxSeconds = d.inMicroseconds / Duration.microsecondsPerSecond;
      return raw > maxSeconds ? maxSeconds : raw;
    }
    return raw;
  }

  @override
  void dispose() {
    _disposed = true;
    _progressTimer?.cancel();
    _progressTimer = null;
    player.removeListener(_onPlayerChanged);
    store.removeListener(_onStoreChanged);
    unawaited(player.dispose());
    super.dispose();
  }
}
