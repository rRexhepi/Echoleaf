import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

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
  int _loadGeneration = 0;
  int _ownershipRevision = 0;
  bool _restoringPosition = false;
  bool _wasPlaying = false;
  bool _justPersistedPlayStart = false;
  bool _mediaSessionActive = false;
  bool _disposed = false;
  Future<void>? _pendingPersist;
  Timer? _progressTimer;
  Duration? _activeCarSleepPreset;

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
      hasAudio && (player.isPlaying || _mediaSessionActive);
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
    if (_loadedBookId == current.id) {
      if (_loadedAudioPath == current.audioPath && player.isReady) {
        if (current.alignmentPath != _loadedAlignmentPath) {
          _loadedAlignmentPath = current.alignmentPath;
          unawaited(_loadChaptersFor(current, _loadGeneration));
        }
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
  Future<bool> switchToBook(
    StoredBook book, {
    double? startSeconds,
    bool autoPlay = false,
    bool fromMediaSession = false,
    bool forceReload = false,
  }) async {
    final current = store.latestBook(book);
    final audioPath = current.audioPath;
    if (audioPath == null || audioPath.isEmpty || !_fileExists(audioPath)) {
      return false;
    }
    if (fromMediaSession) _mediaSessionActive = true;

    final alreadyLoaded =
        !forceReload &&
        _loadedBookId == current.id &&
        _loadedAudioPath == audioPath &&
        player.isReady;
    if (alreadyLoaded) {
      final generation = ++_loadGeneration;
      if (startSeconds != null) {
        await seekSeconds(startSeconds);
        if (_disposed || generation != _loadGeneration) return false;
      }
      if (current.alignmentPath != _loadedAlignmentPath) {
        _loadedAlignmentPath = current.alignmentPath;
        unawaited(_loadChaptersFor(current, generation));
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
    _restoringPosition = true;
    try {
      if (_loadedBookId != null &&
          _loadedBookId != current.id &&
          player.isReady) {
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
      if (_disposed || generation != _loadGeneration || !player.isReady) {
        return false;
      }

      // Clear any prior book's sleep timer only once the new audio loaded.
      if (_loadedBookId != current.id) {
        _activeCarSleepPreset = null;
        player.setSleepTimer(null);
      }

      final target = startSeconds ?? current.currentAudioSeconds ?? 0.0;
      if (target > 0) {
        await player.seekSeconds(target);
        if (_disposed || generation != _loadGeneration) return false;
      }

      _loadedBookId = current.id;
      _loadedAudioPath = audioPath;
      _loadedAlignmentPath = current.alignmentPath;
      _loadedTitle = current.title;
      _loadedAuthor = current.author;
      _chapters = const [];
      _ownershipRevision++;
    } finally {
      if (generation == _loadGeneration) {
        _restoringPosition = false;
      }
    }

    if (_disposed || generation != _loadGeneration) return false;

    unawaited(_loadChaptersFor(current, generation));

    if (autoPlay) {
      await persistLoadedBookPosition(
        touchLastPlayedAt: true,
        notifyStore: true,
      );
      if (_disposed || generation != _loadGeneration) return false;
      _justPersistedPlayStart = true;
      await player.play();
    }
    if (!_disposed && generation == _loadGeneration) {
      notifyListeners();
    }
    return true;
  }

  /// Loads chapters for [book] without disturbing playback state.
  Future<List<AudiobookChapter>> loadChaptersForBook(StoredBook book) async {
    if (_loadedBookId == book.id && _chapters.isNotEmpty) {
      return List.unmodifiable(_chapters);
    }
    final durationSeconds = _loadedBookId == book.id && player.duration != null
        ? player.duration!.inMicroseconds / Duration.microsecondsPerSecond
        : null;
    final loaded = await chapterLoader.loadFor(
      book,
      durationSeconds: durationSeconds,
    );
    if (_loadedBookId == book.id && !_disposed) {
      _chapters = loaded;
      _ownershipRevision++;
      notifyListeners();
    }
    return loaded;
  }

  Future<void> _loadChaptersFor(StoredBook book, int generation) async {
    final durationSeconds = player.duration != null
        ? player.duration!.inMicroseconds / Duration.microsecondsPerSecond
        : null;
    final loaded = await chapterLoader.loadFor(
      book,
      durationSeconds: durationSeconds,
    );
    if (_disposed ||
        generation != _loadGeneration ||
        _loadedBookId != book.id) {
      return;
    }
    _chapters = loaded;
    _ownershipRevision++;
    notifyListeners();
  }

  Future<void> play() async {
    if (!hasAudio) return;
    await player.initSession();
    await persistLoadedBookPosition(touchLastPlayedAt: true, notifyStore: true);
    _justPersistedPlayStart = true;
    await player.play();
  }

  Future<void> pause() async {
    await player.pause();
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
    if (!hasAudio || !player.isReady) return;
    await player.seekSeconds(seconds);
    await persistLoadedBookPosition(touchLastPlayedAt: player.isPlaying);
  }

  Future<void> skip(Duration delta) async {
    if (!hasAudio || !player.isReady) return;
    await player.skip(delta);
    await persistLoadedBookPosition(touchLastPlayedAt: player.isPlaying);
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
    if (_loadedBookId != null && player.isReady) {
      await persistLoadedBookPosition(touchLastPlayedAt: player.isPlaying);
    }
    _loadGeneration++;
    _progressTimer?.cancel();
    _progressTimer = null;
    _wasPlaying = false;
    _restoringPosition = false;
    _mediaSessionActive = false;
    _activeCarSleepPreset = null;
    _loadedBookId = null;
    _loadedAudioPath = null;
    _loadedAlignmentPath = null;
    _loadedTitle = '';
    _loadedAuthor = '';
    _chapters = const [];
    _ownershipRevision++;
    await player.stop();
    if (!_disposed) notifyListeners();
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
  }) async {
    final id = _loadedBookId;
    if (id == null || _restoringPosition || !player.isReady) return;
    await _persistBookPositionUnchecked(
      id,
      touchLastPlayedAt: touchLastPlayedAt,
      notifyStore: notifyStore,
    );
  }

  Future<void> _persistBookPositionUnchecked(
    String bookId, {
    bool touchLastPlayedAt = false,
    bool notifyStore = false,
  }) async {
    if (!player.isReady || _disposed) return;
    final seconds = player.position.inMilliseconds / 1000.0;
    final write = store.updateAudioProgress(
      bookId,
      audioSeconds: seconds,
      lastPlayedAt: touchLastPlayedAt ? _clock().toUtc() : null,
      notify: notifyStore,
    );
    _pendingPersist = write;
    try {
      await write;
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
      unawaited(persistLoadedBookPosition(touchLastPlayedAt: true));
    }
    notifyListeners();
  }

  void _onStoreChanged() {
    if (_disposed) return;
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
    if (current.alignmentPath != _loadedAlignmentPath) {
      _loadedAlignmentPath = current.alignmentPath;
      unawaited(_loadChaptersFor(current, _loadGeneration));
    }
    if (changed) {
      _ownershipRevision++;
      notifyListeners();
    }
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
