import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/audio/echoleaf_audio_handler.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:just_audio/just_audio.dart' as ja;

class _FakePlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = false;
  bool _playing = false;
  ja.ProcessingState _processingState = ja.ProcessingState.idle;
  Duration _position = Duration.zero;
  Duration? _duration = const Duration(minutes: 30);
  double _rate = 1.0;
  String? _currentPath;
  Duration? _sleepRemaining;
  bool _hasSleepTimer = false;
  int initSessionCalls = 0;
  final List<String> events = [];
  Completer<void>? pendingLoadGate;
  Completer<void>? pendingSeekGate;
  VoidCallback? onSeekStarted;
  final _readAlong = StreamController<Duration>.broadcast(sync: true);
  int readAlongListenCount = 0;
  int readAlongCancelCount = 0;

  int get activeReadAlongListeners =>
      readAlongListenCount - readAlongCancelCount;

  @override
  bool get isReady => _ready;
  @override
  bool get isPlaying => _playing;
  @override
  ja.ProcessingState get processingState => _processingState;
  @override
  Duration get position => _position;
  @override
  Duration get bufferedPosition => _position;
  @override
  Duration? get duration => _duration;
  @override
  double get rate => _rate;
  @override
  String? get currentPath => _currentPath;
  @override
  Duration? get sleepRemaining => _sleepRemaining;
  @override
  bool get hasSleepTimer => _hasSleepTimer;

  void setDuration(Duration? d) {
    _duration = d;
    notifyListeners();
  }

  void setPosition(Duration pos) {
    _position = pos;
    notifyListeners();
    if (_playing && !_readAlong.isClosed) {
      _readAlong.add(pos);
    }
  }

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) {
    late StreamController<Duration> ctrl;
    StreamSubscription<Duration>? sub;
    ctrl = StreamController<Duration>(
      sync: true,
      onListen: () {
        readAlongListenCount++;
        sub = _readAlong.stream.listen(ctrl.add);
      },
      onCancel: () {
        readAlongCancelCount++;
        return sub?.cancel();
      },
    );
    return ctrl.stream;
  }

  @override
  Future<void> initSession() async {
    initSessionCalls++;
  }

  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {
    events.add('load:${bookId ?? path}:playing=$_playing');
    _ready = false;
    _currentPath = path;
    _position = Duration.zero;
    _processingState = ja.ProcessingState.loading;
    notifyListeners();
    final gate = pendingLoadGate;
    if (gate != null) {
      pendingLoadGate = null;
      await gate.future;
    }
    _ready = true;
    _processingState = ja.ProcessingState.ready;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (_ready && path != null && _currentPath == path) ? _duration : null;

  @override
  Future<void> play() async {
    events.add('play:${_position.inSeconds}');
    _playing = true;
    _processingState = ja.ProcessingState.ready;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    events.add('pause');
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    events.add('stop');
    _playing = false;
    _ready = false;
    _currentPath = null;
    _sleepRemaining = null;
    _hasSleepTimer = false;
    _processingState = ja.ProcessingState.idle;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seekSeconds(double seconds) async {
    final maxSec = (_duration?.inMilliseconds ?? 1800000) / 1000.0;
    final clamped = seconds.clamp(0.0, maxSec);
    events.add('seek:${clamped.toStringAsFixed(1)}');
    final gate = pendingSeekGate;
    if (gate != null) {
      pendingSeekGate = null;
      onSeekStarted?.call();
      await gate.future;
    }
    _position = Duration(milliseconds: (clamped * 1000).round());
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) =>
      seekSeconds((_position + delta).inMilliseconds / 1000.0);

  @override
  Future<void> setRate(double rate) async {
    events.add('rate:$rate');
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) {
    if (duration == null || duration <= Duration.zero) {
      _hasSleepTimer = false;
      _sleepRemaining = null;
    } else {
      _hasSleepTimer = true;
      _sleepRemaining = duration;
    }
    events.add('sleep:${duration?.inMinutes ?? 0}');
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    await _readAlong.close();
    super.dispose();
  }
}

/// Runs [body] in a zone that holds back every timer of exactly [duration]
/// instead of scheduling it, so a test can fire it at a moment it chooses.
/// Timers of any other duration run as usual.
Future<T> _withHeldTimers<T>(
  Duration duration,
  Future<T> Function(List<_HeldTimer> held) body,
) {
  final held = <_HeldTimer>[];
  return runZoned(
    () => body(held),
    zoneSpecification: ZoneSpecification(
      createTimer: (self, parent, zone, timerDuration, callback) {
        if (timerDuration != duration) {
          return parent.createTimer(zone, timerDuration, callback);
        }
        final timer = _HeldTimer(callback);
        held.add(timer);
        return timer;
      },
    ),
  );
}

class _HeldTimer implements Timer {
  _HeldTimer(this._callback);

  final void Function() _callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => _active ? 0 : 1;

  @override
  void cancel() => _active = false;

  void fire() {
    expect(_active, isTrue, reason: 'held timer was cancelled or fired');
    _active = false;
    _callback();
  }
}

Future<StoredBook> _seedBook(
  LibraryStorage storage, {
  required String id,
  required String title,
  required String author,
  DateTime? addedAt,
  DateTime? lastPlayedAt,
  double? currentAudioSeconds,
  bool createAudioFile = true,
  bool createCoverFile = false,
  List<Map<String, Object>>? chaptersJson,
  AlignmentMap? alignmentMap,
  List<TextSegment>? segments,
}) async {
  final dir = await storage.bookDir(id);
  String? audioPath;
  if (createAudioFile) {
    final audio = File('${dir.path}/audiobook.m4b');
    await audio.writeAsBytes(const [0, 1, 2, 3]);
    audioPath = audio.path;
  }
  String? coverPath;
  if (createCoverFile) {
    final cover = File('${dir.path}/cover');
    await cover.writeAsBytes(const [0xFF, 0xD8, 0xFF, 0xD9]);
    coverPath = cover.path;
  }
  if (chaptersJson != null) {
    final chaptersFile = File('${dir.path}/chapters.json');
    await chaptersFile.writeAsString(jsonEncode({'chapters': chaptersJson}));
  }
  String? alignmentPath;
  if (alignmentMap != null) {
    final alignFile = File('${dir.path}/alignment.json');
    await alignFile.writeAsString(alignmentMap.toJsonString());
    alignmentPath = alignFile.path;
  }
  final book = StoredBook(
    id: id,
    title: title,
    author: author,
    segments:
        segments ??
        const [
          TextSegment(
            id: 'ch1',
            title: 'Chapter 1',
            text: 'SECRET BODY TEXT THAT MUST NEVER APPEAR IN METADATA.',
          ),
          TextSegment(
            id: 'ch2',
            title: 'Chapter 2',
            text: 'Second chapter body text.',
          ),
        ],
    coverPath: coverPath,
    audioPath: audioPath,
    alignmentPath: alignmentPath,
    addedAt: addedAt ?? DateTime.utc(2026, 1, 1),
    currentAudioSeconds: currentAudioSeconds,
    lastPlayedAt: lastPlayedAt,
  );
  await storage.save(book);
  return book;
}

void main() {
  // Written for the reader's immersive start before brief 40 C1.
  setUp(() => ReaderScreen.debugOpenImmersive = true);
  tearDown(() => ReaderScreen.debugOpenImmersive = false);
  group('Android Auto browse tree', () {
    late Directory tempDir;
    late LibraryStorage storage;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('echoleaf_auto_test_');
      storage = LibraryStorage(root: tempDir);
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('empty library returns root folders and empty lists', () async {
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      final coordinator = AudioCoordinator(store: store, player: player);
      final handler = EcholeafAudioHandler(
        coordinator: coordinator,
        isAndroid: true,
        onNotifyChildrenChanged: (_) async {},
      );
      addTearDown(() async {
        await handler.dispose();
        coordinator.dispose();
        store.dispose();
      });

      final root = await handler.getChildren(AudioService.browsableRootId);
      expect(root.map((i) => i.id).toList(), [
        kBrowseContinueListeningId,
        kBrowseLibraryId,
        kBrowseChaptersId,
      ]);
      expect(root.every((i) => i.playable == false), isTrue);

      expect(await handler.getChildren(kBrowseContinueListeningId), isEmpty);
      expect(await handler.getChildren(AudioService.recentRootId), isEmpty);
      expect(await handler.getChildren(kBrowseLibraryId), isEmpty);
      expect(await handler.getChildren(kBrowseChaptersId), isEmpty);
      // Browsing must never autoplay on car connection.
      expect(player.isPlaying, isFalse);
      expect(player.events, isEmpty);
    });

    test(
      'cold start awaits store bootstrap, notifies root/recent, and does not autoplay',
      () async {
        await _seedBook(
          storage,
          id: 'book_cold',
          title: 'The Selfish Giant',
          author: 'Oscar Wilde',
          lastPlayedAt: DateTime.utc(2026, 12, 5, 10),
          currentAudioSeconds: 42.0,
          createCoverFile: true,
        );
        // Deliberately do NOT call store.load() beforehand.
        final store = LibraryStore(storage: storage);
        expect(store.isLoaded, isFalse);
        final player = _FakePlayer();
        final notifiedParents = <String>[];
        final coordinator = AudioCoordinator(store: store, player: player);
        final handler = EcholeafAudioHandler(
          coordinator: coordinator,
          isAndroid: true,
          onNotifyChildrenChanged: (id) async => notifiedParents.add(id),
        );
        addTearDown(() async {
          await handler.dispose();
          coordinator.dispose();
          store.dispose();
        });

        await handler.notifyStartupReady();
        expect(
          notifiedParents,
          containsAll([
            AudioService.browsableRootId,
            AudioService.recentRootId,
            kBrowseContinueListeningId,
            kBrowseLibraryId,
            kBrowseChaptersId,
          ]),
        );

        final recent = await handler.getChildren(kBrowseContinueListeningId);
        expect(store.isLoaded, isTrue);
        expect(recent, hasLength(1));
        expect(recent.single.id, bookMediaId('book_cold'));
        expect(recent.single.artUri?.scheme, 'content');
        expect(recent.single.artUri?.host, 'com.rexhep.inkandecho.covers');
        expect(recent.single.artUri?.pathSegments, ['book_cold']);
        expect(recent.single.artUri?.queryParameters['v'], isNotEmpty);
        expect(player.isPlaying, isFalse);
      },
    );

    test(
      'orders Continue Listening most-recent-first, Library alphabetically, and handles missing audio/covers',
      () async {
        await _seedBook(
          storage,
          id: 'b_zeta',
          title: 'Zeta Tales',
          author: 'Author Z',
          lastPlayedAt: DateTime.utc(2026, 12, 1),
          currentAudioSeconds: 100,
          createCoverFile: true,
        );
        await _seedBook(
          storage,
          id: 'b_alpha',
          title: 'Alpha Novel',
          author: 'Author A',
          lastPlayedAt: DateTime.utc(2026, 12, 5),
          currentAudioSeconds: 15,
          createCoverFile: false,
        );
        await _seedBook(
          storage,
          id: 'b_unplayed',
          title: 'Middle Book',
          author: 'Author M',
          createCoverFile: true,
        );
        await _seedBook(
          storage,
          id: 'b_text_only',
          title: 'Text Only Book',
          author: 'Author T',
          createAudioFile: false,
        );
        final missingBook = await _seedBook(
          storage,
          id: 'b_missing',
          title: 'Gone Audio',
          author: 'Author G',
          lastPlayedAt: DateTime.utc(2026, 12, 6),
          currentAudioSeconds: 50,
          createAudioFile: true,
          createCoverFile: true,
        );
        // Delete the audio file on disk after saving book.json.
        await File(missingBook.audioPath!).delete();

        final store = LibraryStore(storage: storage);
        final player = _FakePlayer();
        final coordinator = AudioCoordinator(store: store, player: player);
        final handler = EcholeafAudioHandler(
          coordinator: coordinator,
          isAndroid: true,
          onNotifyChildrenChanged: (_) async {},
        );
        addTearDown(() async {
          await handler.dispose();
          coordinator.dispose();
          store.dispose();
        });

        final recent = await handler.getChildren(kBrowseContinueListeningId);
        expect(recent.map((m) => m.id).toList(), [
          bookMediaId('b_alpha'),
          bookMediaId('b_zeta'),
        ]);
        expect(recent[0].artUri, isNull); // no cover
        expect(recent[1].artUri?.host, 'com.rexhep.inkandecho.covers');

        final library = await handler.getChildren(kBrowseLibraryId);
        expect(library.map((m) => m.id).toList(), [
          bookMediaId('b_alpha'),
          bookMediaId('b_unplayed'),
          bookMediaId('b_zeta'),
        ]);

        // Missing audio file: absent from getMediaItem and fails gracefully.
        expect(await handler.getMediaItem(bookMediaId('b_missing')), isNull);
        await handler.playFromMediaId(bookMediaId('b_missing'));
        expect(player.isPlaying, isFalse);
        expect(
          handler.playbackState.value.processingState,
          AudioProcessingState.error,
        );
        expect(
          handler.playbackState.value.errorMessage,
          'Audiobook file missing',
        );

        // Cover removed concurrently still yields valid browse item without art.
        final zeta = store.bookById('b_zeta')!;
        await File(zeta.coverPath!).delete();
        final refreshed = await handler.getMediaItem(bookMediaId('b_zeta'));
        expect(refreshed, isNotNull);
        expect(refreshed!.artUri, isNull);
      },
    );

    test('cover URI updates v query param when cover file changes', () async {
      final book = await _seedBook(
        storage,
        id: 'cover_ver',
        title: 'Cover Book',
        author: 'Author',
        createCoverFile: true,
      );
      final coverFile = File(book.coverPath!);
      await coverFile.setLastModified(DateTime.utc(2026, 12, 1, 0, 0, 0));
      final firstUri = coverArtUriForBook(book, isAndroid: true);

      await coverFile.setLastModified(DateTime.utc(2026, 12, 2, 0, 0, 0));
      final secondUri = coverArtUriForBook(book, isAndroid: true);

      expect(firstUri, isNotNull);
      expect(secondUri, isNotNull);
      expect(firstUri!.path, secondUri!.path);
      expect(firstUri.queryParameters['v'], isNot(secondUri.queryParameters['v']));
      expect(coverArtUriForBook(book, isAndroid: false), isNull);
    });

    test(
      'chapters resolve chapters.json -> embedded -> aligned fallback and IDs survive restart',
      () async {
        // 1. Book with chapters.json
        await _seedBook(
          storage,
          id: 'ch_sidecar',
          title: 'Sidecar Book',
          author: 'Author S',
          lastPlayedAt: DateTime.utc(2026, 12, 6),
          currentAudioSeconds: 120,
          chaptersJson: const [
            {'title': 'Opening', 'startSeconds': 0},
            {'title': 'The Journey', 'startSeconds': 180},
            {'title': 'Finale', 'startSeconds': 600},
          ],
        );

        // 2. Book with aligned ebook timeline only (including early outlier word)
        await _seedBook(
          storage,
          id: 'ch_aligned',
          title: 'Aligned Book',
          author: 'Author A',
          alignmentMap: AlignmentMap(
            createdAt: DateTime.utc(2026, 12, 1),
            modelIdentifier: 'base.en',
            sentences: const [],
            words: const [
              WordAnchor(
                segmentId: 'ch1',
                wordIndex: 0,
                startSeconds: 5.0,
                endSeconds: 5.5,
                confidence: 0.9,
              ),
              // Early outlier in ch2 followed by consistent opening words
              WordAnchor(
                segmentId: 'ch2',
                wordIndex: 0,
                startSeconds: 10.0,
                endSeconds: 10.4,
                confidence: 0.9,
              ),
              WordAnchor(
                segmentId: 'ch2',
                wordIndex: 1,
                startSeconds: 300.0,
                endSeconds: 300.5,
                confidence: 0.9,
              ),
              WordAnchor(
                segmentId: 'ch2',
                wordIndex: 2,
                startSeconds: 300.6,
                endSeconds: 301.0,
                confidence: 0.9,
              ),
            ],
          ),
        );

        // 3. Book with embedded chapters via reader callback
        final embeddedBook = await _seedBook(
          storage,
          id: 'ch_embedded',
          title: 'Embedded Book',
          author: 'Author E',
        );

        final loader = AudiobookChapterLoader(
          storage: storage,
          readEmbedded: (file) async {
            if (file.path == embeddedBook.audioPath) {
              return const [
                (title: 'Part I', startSeconds: 0.0),
                (title: 'Part II', startSeconds: 240.0),
              ];
            }
            return const [];
          },
        );

        final store1 = LibraryStore(storage: storage);
        final player1 = _FakePlayer();
        final coord1 = AudioCoordinator(
          store: store1,
          player: player1,
          chapterLoader: loader,
        );
        final handler1 = EcholeafAudioHandler(
          coordinator: coord1,
          isAndroid: true,
          onNotifyChildrenChanged: (_) async {},
        );

        final chaptersBeforeRestart = await handler1.getChildren(
          kBrowseChaptersId,
        );
        expect(chaptersBeforeRestart.map((c) => c.id).toList(), [
          chapterMediaId('ch_sidecar', 0),
          chapterMediaId('ch_sidecar', 1),
          chapterMediaId('ch_sidecar', 2),
        ]);
        expect(chaptersBeforeRestart.map((c) => c.title).toList(), [
          'Opening',
          'The Journey',
          'Finale',
        ]);
        final savedBookId = bookMediaId('ch_sidecar');
        final savedChapterId = chaptersBeforeRestart[1].id;

        // Verify embedded & aligned loaders directly too.
        final embeddedLoaded = await loader.loadFor(embeddedBook);
        expect(embeddedLoaded.map((c) => c.title).toList(), [
          'Part I',
          'Part II',
        ]);
        final alignedLoaded = await loader.loadFor(
          store1.bookById('ch_aligned')!,
        );
        expect(alignedLoaded.length, 2);
        expect(alignedLoaded[0].startSeconds, 5.0);
        // Outlier at 10.0s rejected in favor of 300.0s.
        expect(alignedLoaded[1].startSeconds, 300.0);

        await handler1.dispose();
        coord1.dispose();
        store1.dispose();

        // Simulate cold restart with fresh instances against the same storage.
        final store2 = LibraryStore(storage: storage);
        final player2 = _FakePlayer();
        final coord2 = AudioCoordinator(
          store: store2,
          player: player2,
          chapterLoader: loader,
        );
        final handler2 = EcholeafAudioHandler(
          coordinator: coord2,
          isAndroid: true,
          onNotifyChildrenChanged: (_) async {},
        );
        addTearDown(() async {
          await handler2.dispose();
          coord2.dispose();
          store2.dispose();
        });

        final resolvedBook = await handler2.getMediaItem(savedBookId);
        expect(resolvedBook?.title, 'Sidecar Book');
        final resolvedChapter = await handler2.getMediaItem(savedChapterId);
        expect(resolvedChapter?.title, 'The Journey');

        // Playing the saved book resumes at its persisted position (120s).
        await handler2.playFromMediaId(savedBookId);
        expect(coord2.loadedBookId, 'ch_sidecar');
        expect(player2.isPlaying, isTrue);
        expect(player2.position, const Duration(seconds: 120));

        // Playing the saved chapter seeks to 180s.
        await handler2.playFromMediaId(savedChapterId);
        expect(player2.position, const Duration(seconds: 180));
      },
    );

    test('search prioritizes title matches then author matches', () async {
      await _seedBook(
        storage,
        id: 's1',
        title: 'Dune',
        author: 'Frank Herbert',
      );
      await _seedBook(
        storage,
        id: 's2',
        title: 'Children of Time',
        author: 'Dune Fan',
      );
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      final coordinator = AudioCoordinator(store: store, player: player);
      final handler = EcholeafAudioHandler(
        coordinator: coordinator,
        isAndroid: true,
        onNotifyChildrenChanged: (_) async {},
      );
      addTearDown(() async {
        await handler.dispose();
        coordinator.dispose();
        store.dispose();
      });

      final results = await handler.search('dune');
      expect(results.map((m) => m.id).toList(), [
        bookMediaId('s1'),
        bookMediaId('s2'),
      ]);
    });
  });

  group('Android Auto Now Playing controls & custom actions', () {
    late Directory tempDir;
    late LibraryStorage storage;
    late LibraryStore store;
    late _FakePlayer player;
    late AudioCoordinator coordinator;
    late EcholeafAudioHandler handler;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('echoleaf_ctrl_test_');
      storage = LibraryStorage(root: tempDir);
      await _seedBook(
        storage,
        id: 'np_book',
        title: 'Moby-Dick',
        author: 'Herman Melville',
        chaptersJson: const [
          {'title': 'Loomings', 'startSeconds': 0},
          {'title': 'The Carpet-Bag', 'startSeconds': 100},
          {'title': 'The Spouter-Inn', 'startSeconds': 250},
        ],
      );
      store = LibraryStore(storage: storage);
      await store.load();
      player = _FakePlayer();
      coordinator = AudioCoordinator(
        store: store,
        player: player,
        chapterLoader: AudiobookChapterLoader(
          storage: storage,
          readEmbedded: null,
        ),
      );
      handler = EcholeafAudioHandler(
        coordinator: coordinator,
        isAndroid: true,
        onNotifyChildrenChanged: (_) async {},
      );
    });

    tearDown(() async {
      await coordinator.flushPendingPersistence();
      await handler.dispose();
      coordinator.dispose();
      store.dispose();
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'Now Playing exposes title, author, chapter (never book text), standard skip/rewind/ff, and speed/sleep actions',
      () async {
        await handler.playFromMediaId(bookMediaId('np_book'));
        // Allow async chapter load to settle.
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        final item = handler.mediaItem.value;
        expect(item, isNotNull);
        expect(item!.title, 'Moby-Dick');
        expect(item.artist, 'Herman Melville');
        expect(item.album, 'Loomings');
        expect(item.toString(), isNot(contains('SECRET BODY TEXT')));

        final controls = handler.playbackState.value.controls;
        expect(
          controls.map((c) => c.action).toList(),
          [
            MediaAction.skipToPrevious,
            MediaAction.rewind,
            MediaAction.pause,
            MediaAction.fastForward,
            MediaAction.skipToNext,
            MediaAction.custom,
            MediaAction.custom,
          ],
        );
        expect(
          controls
              .firstWhere((c) => c.action == MediaAction.rewind)
              .androidIcon,
          kCarIconRewind,
        );
        expect(
          controls
              .firstWhere((c) => c.action == MediaAction.fastForward)
              .androidIcon,
          kCarIconForward,
        );

        // Fast-forward and rewind use the 15s skip interval.
        await handler.fastForward();
        expect(player.position, const Duration(seconds: 15));
        await handler.rewind();
        expect(player.position, Duration.zero);

        // Next chapter & previous chapter (>3s restarts current, <=3s goes back).
        await handler.skipToNext();
        expect(player.position, const Duration(seconds: 100));
        expect(handler.mediaItem.value?.album, 'The Carpet-Bag');

        await handler.seek(const Duration(seconds: 110));
        await handler.skipToPrevious();
        expect(player.position, const Duration(seconds: 100));

        await handler.skipToPrevious();
        expect(player.position, Duration.zero);
        expect(handler.mediaItem.value?.album, 'Loomings');

        // Speed custom action cycles through kAudiobookPlaybackRates.
        MediaControl speedControl() => handler.playbackState.value.controls
            .firstWhere((c) => c.customAction?.name == kActionCycleSpeed);

        expect(speedControl().androidIcon, kCarIconSpeed);
        expect(speedControl().label, 'Speed 1.0x');

        for (final expected in [1.25, 1.5, 1.75, 2.0, 0.5, 0.75, 1.0]) {
          await handler.customAction(kActionCycleSpeed);
          expect(player.rate, expected);
          expect(handler.playbackState.value.speed, expected);
          expect(
            speedControl().label,
            'Speed ${formatPlaybackRate(expected)}',
          );
        }

        // Sleep custom action cycles Off -> 15m -> 30m -> 60m -> Off with icon/label updates.
        MediaControl sleepControl() => handler.playbackState.value.controls
            .firstWhere((c) => c.customAction?.name == kActionCycleSleep);

        expect(sleepControl().androidIcon, kCarIconSleep);
        expect(sleepControl().label, 'Sleep: Off');

        await handler.customAction(kActionCycleSleep);
        expect(player.sleepRemaining, const Duration(minutes: 15));
        expect(sleepControl().androidIcon, kCarIconSleepActive);
        expect(sleepControl().label, 'Sleep: 15m');

        await handler.customAction(kActionCycleSleep);
        expect(player.sleepRemaining, const Duration(minutes: 30));
        expect(sleepControl().androidIcon, kCarIconSleepActive);
        expect(sleepControl().label, 'Sleep: 30m');

        await handler.customAction(kActionCycleSleep);
        expect(player.sleepRemaining, const Duration(minutes: 60));
        expect(sleepControl().androidIcon, kCarIconSleepActive);
        expect(sleepControl().label, 'Sleep: 60m');

        await handler.customAction(kActionCycleSleep);
        expect(player.hasSleepTimer, isFalse);
        expect(sleepControl().androidIcon, kCarIconSleep);
        expect(sleepControl().label, 'Sleep: Off');
      },
    );

    test(
      'switching books pauses outgoing playback before loading new source and persists off-screen position',
      () async {
        final bookB = await _seedBook(
          storage,
          id: 'book_b',
          title: 'Second Book',
          author: 'Author B',
          currentAudioSeconds: 95.0,
        );
        await store.load();

        await handler.playFromMediaId(bookMediaId('np_book'));
        await handler.seek(const Duration(seconds: 77));
        player.events.clear();

        await handler.playFromMediaId(bookMediaId(bookB.id));

        // Outgoing playback was paused BEFORE loadFile ran.
        final pauseIdx = player.events.indexOf('pause');
        final loadIdx = player.events.indexWhere(
          (e) => e.startsWith('load:book_b:'),
        );
        expect(pauseIdx, greaterThanOrEqualTo(0));
        expect(loadIdx, greaterThan(pauseIdx));
        expect(player.events[loadIdx], 'load:book_b:playing=false');

        // Outgoing book persisted its off-screen position to book.json.
        final reloadedA = await storage.find('np_book');
        expect(reloadedA?.currentAudioSeconds, closeTo(77.0, 0.1));
        expect(reloadedA?.lastPlayedAt, isNotNull);

        // New book resumed at 95s and started playing.
        expect(coordinator.loadedBookId, 'book_b');
        expect(player.position, const Duration(seconds: 95));
        expect(player.isPlaying, isTrue);
      },
    );

    test('overlapping switchToBook cancels the stale request', () async {
      final bookB = await _seedBook(
        storage,
        id: 'book_b',
        title: 'Book B',
        author: 'Author B',
      );
      await store.load();
      final bookA = store.bookById('np_book')!;

      final gate = Completer<void>();
      player.pendingLoadGate = gate;

      final first = coordinator.switchToBook(bookA, autoPlay: true);
      final second = coordinator.switchToBook(bookB, autoPlay: true);
      gate.complete();

      expect(await first, isFalse);
      expect(await second, isTrue);
      expect(coordinator.loadedBookId, 'book_b');
    });

    test(
      'switchToBook back to previous book during in-flight seek does not hit alreadyLoaded or leave state stuck',
      () async {
        final bookB = await _seedBook(
          storage,
          id: 'book_b',
          title: 'Book B',
          author: 'Author B',
          currentAudioSeconds: 80.0,
        );
        await store.load();
        final bookA = store.bookById('np_book')!;

        // Load Book A first so _loadedBookId == 'np_book'.
        expect(await coordinator.switchToBook(bookA, autoPlay: false), isTrue);
        expect(coordinator.loadedBookId, 'np_book');
        expect(player.currentPath, bookA.audioPath);

        // Start switching to Book B and pause after loadFile completes, inside seekSeconds.
        final seekStarted = Completer<void>();
        final seekGate = Completer<void>();
        player.onSeekStarted = () {
          if (!seekStarted.isCompleted) seekStarted.complete();
        };
        player.pendingSeekGate = seekGate;

        final switchToB = coordinator.switchToBook(bookB, autoPlay: true);
        await seekStarted.future;
        // Player now holds Book B's file (isReady == true) while _loadedBookId is still Book A.
        expect(player.currentPath, bookB.audioPath);
        expect(player.isReady, isTrue);
        expect(coordinator.loadedBookId, 'np_book');

        // Switch back to Book A before Book B finishes seeking.
        final switchBackToA = coordinator.switchToBook(
          bookA,
          startSeconds: 45.0,
          autoPlay: true,
        );
        seekGate.complete();

        expect(await switchToB, isFalse);
        expect(await switchBackToA, isTrue);
        expect(coordinator.loadedBookId, 'np_book');
        expect(player.currentPath, bookA.audioPath);
        expect(player.position, const Duration(seconds: 45));
        expect(player.isPlaying, isTrue);

        // Persistence must still work (proving _activeSwitchGeneration is not stuck).
        player.setPosition(const Duration(seconds: 62));
        await coordinator.persistLoadedBookPosition(touchLastPlayedAt: true);
        final persistedA = await storage.find('np_book');
        expect(persistedA?.currentAudioSeconds, closeTo(62.0, 0.1));
      },
    );

    test(
      'browse/search does not latch car ownership; remote prepare/play latches paused protection until phone switches',
      () async {
        final bookB = await _seedBook(
          storage,
          id: 'book_b',
          title: 'Second Book',
          author: 'Author B',
        );
        await store.load();
        final bookA = store.bookById('np_book')!;

        // Phone loads and pauses Book A.
        expect(await coordinator.presentBook(bookA), isTrue);
        expect(coordinator.isMediaSessionActive, isFalse);

        // External Android Auto browse & search alone must NOT latch car ownership.
        await handler.getChildren(AudioService.browsableRootId);
        await handler.getChildren(kBrowseLibraryId);
        await handler.search('Moby');
        expect(coordinator.isMediaSessionActive, isFalse);
        expect(coordinator.preservesCurrentBook, isFalse);

        // Because Book A is paused on phone and no remote playback happened,
        // opening Book B on phone switches cleanly to Book B.
        expect(await coordinator.presentBook(bookB), isTrue);
        expect(coordinator.loadedBookId, 'book_b');

        // Now remote Android Auto prepares/plays Book A, then pauses it.
        await handler.playFromMediaId(bookMediaId('np_book'));
        await handler.pause();
        expect(player.isPlaying, isFalse);
        expect(coordinator.isMediaSessionActive, isTrue);
        expect(coordinator.preservesCurrentBook, isTrue);

        // Opening Book B on phone keeps paused car-selected Book A protected.
        expect(await coordinator.presentBook(bookB), isFalse);
        expect(coordinator.loadedBookId, 'np_book');

        // Explicit phone switch to Book B takes ownership and clears car latch.
        expect(await coordinator.switchToBook(bookB, autoPlay: false), isTrue);
        expect(coordinator.loadedBookId, 'book_b');
        expect(coordinator.isMediaSessionActive, isFalse);
        expect(coordinator.preservesCurrentBook, isFalse);
      },
    );

    test(
      'ensureLoaded clears shared future so explicit load reloads new books from disk',
      () async {
        final freshStore = LibraryStore(storage: storage);
        addTearDown(freshStore.dispose);

        await freshStore.ensureLoaded();
        expect(freshStore.books.map((b) => b.id).toList(), ['np_book']);

        await _seedBook(
          storage,
          id: 'added_later',
          title: 'Added Later',
          author: 'Author L',
        );
        await freshStore.load();
        expect(
          freshStore.books.map((b) => b.id).toSet(),
          {'np_book', 'added_later'},
        );
      },
    );

    test(
      'non-catalog store updates skip browse refresh and catalog bursts coalesce',
      () async {
        // The trailing refresh runs on a real Timer. A distinctive throttle
        // lets the zone below hold exactly that timer, so the test fires it
        // when it chooses instead of racing real time against file I/O.
        const throttle = Duration(seconds: 7);
        await _withHeldTimers(throttle, (held) async {
          var now = DateTime.utc(2026, 12, 6, 12, 0, 0);
          final notifications = <String>[];
          final throttledHandler = EcholeafAudioHandler(
            coordinator: coordinator,
            isAndroid: true,
            browseRefreshThrottle: throttle,
            clock: () => now,
            onNotifyChildrenChanged: (id) async => notifications.add(id),
          );
          addTearDown(throttledHandler.dispose);

          // Non-catalog LibraryStore notifications (e.g. transcription model
          // changes) must not trigger browse recomputation or notifications.
          store.setTranscriptionModel(TranscriptionModel.fast);
          store.setTranscriptionModel(TranscriptionModel.standard);
          await Future<void>.delayed(Duration.zero);
          expect(notifications, isEmpty);
          expect(held, isEmpty);

          // First real catalog change refreshes immediately (leading edge).
          await _seedBook(
            storage,
            id: 'burst_1',
            title: 'Burst One',
            author: 'Author',
          );
          await store.load();
          await Future<void>.delayed(Duration.zero);
          expect(notifications, contains(kBrowseLibraryId));
          expect(held, isEmpty);
          notifications.clear();

          // Two rapid catalog changes inside the throttle window coalesce into
          // one pending trailing refresh.
          await _seedBook(
            storage,
            id: 'burst_2',
            title: 'Burst Two',
            author: 'Author',
          );
          await store.load();
          await _seedBook(
            storage,
            id: 'burst_3',
            title: 'Burst Three',
            author: 'Author',
          );
          await store.load();
          await Future<void>.delayed(Duration.zero);
          expect(notifications, isEmpty);
          expect(held, hasLength(1));

          // Once the window has passed, the one trailing refresh notifies once
          // and schedules nothing further.
          now = now.add(throttle + const Duration(milliseconds: 10));
          held.single.fire();
          await Future<void>.delayed(Duration.zero);
          expect(
            notifications.where((id) => id == kBrowseLibraryId).length,
            1,
          );
          expect(held, hasLength(1));
        });
      },
    );

    test(
      'caches empty chapters for loaded book and reuses same-request chapters with duration enforcement on playFromMediaId',
      () async {
        final noChaptersBook = await _seedBook(
          storage,
          id: 'no_ch',
          title: 'Unchaptered Book',
          author: 'Author U',
          lastPlayedAt: DateTime.utc(2026, 12, 6, 10),
        );
        final withChaptersBook = await _seedBook(
          storage,
          id: 'with_ch',
          title: 'Chaptered Book',
          author: 'Author C',
          lastPlayedAt: DateTime.utc(2026, 12, 6, 11),
        );
        await store.load();

        var embeddedReads = 0;
        final fakePlayer = _FakePlayer()
          ..setDuration(const Duration(seconds: 200));
        final countingCoord = AudioCoordinator(
          store: store,
          player: fakePlayer,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (file) async {
              embeddedReads++;
              if (file.path == withChaptersBook.audioPath) {
                return const [
                  (title: 'First', startSeconds: 0.0),
                  (title: 'Second', startSeconds: 90.0),
                  // Beyond loaded 200s track duration — must be filtered once loaded.
                  (title: 'Past End', startSeconds: 250.0),
                ];
              }
              return const [];
            },
          ),
        );
        final countingHandler = EcholeafAudioHandler(
          coordinator: countingCoord,
          isAndroid: true,
          onNotifyChildrenChanged: (_) async {},
        );
        addTearDown(() async {
          await countingCoord.flushPendingPersistence();
          await countingHandler.dispose();
          countingCoord.dispose();
        });

        // 1. playFromMediaId for a chapter parses once, reuses that list for
        // the switch, and enforces the loaded track's duration.
        await countingHandler.playFromMediaId(
          chapterMediaId(withChaptersBook.id, 1),
        );
        await Future<void>.delayed(Duration.zero);
        expect(countingCoord.loadedBookId, withChaptersBook.id);
        expect(countingCoord.player.position, const Duration(seconds: 90));
        expect(embeddedReads, 1);
        expect(countingCoord.chapters.map((c) => c.title).toList(), [
          'First',
          'Second',
        ]);

        // Subsequent browse of Chapters for the loaded book reuses it without reparsing.
        final loadedChapters = await countingHandler.getChildren(
          kBrowseChaptersId,
        );
        expect(loadedChapters.map((c) => c.title).toList(), [
          'First',
          'Second',
        ]);
        expect(embeddedReads, 1);

        // 2. Loaded book with empty chapter list caches the empty result.
        embeddedReads = 0;
        await countingCoord.switchToBook(noChaptersBook, autoPlay: false);
        await Future<void>.delayed(Duration.zero);
        expect(embeddedReads, 1);

        expect(await countingHandler.getChildren(kBrowseChaptersId), isEmpty);
        expect(await countingHandler.getChildren(kBrowseChaptersId), isEmpty);
        expect(embeddedReads, 1);
      },
    );

    test(
      'aligned book resume does not reparse chapters, while alignment rewrite refreshes them',
      () async {
        final alignedBook = await _seedBook(
          storage,
          id: 'aligned_resume',
          title: 'Aligned Resume Book',
          author: 'Author R',
          alignmentMap: AlignmentMap(
            createdAt: DateTime.utc(2026, 12, 1),
            modelIdentifier: 'base.en',
            sentences: const [],
            words: const [
              WordAnchor(
                segmentId: 'ch1',
                wordIndex: 0,
                startSeconds: 5.0,
                endSeconds: 5.5,
                confidence: 0.95,
              ),
              WordAnchor(
                segmentId: 'ch2',
                wordIndex: 0,
                startSeconds: 120.0,
                endSeconds: 120.5,
                confidence: 0.95,
              ),
            ],
          ),
        );
        await store.load();

        final loader = _CountingChapterLoader(storage: storage);
        final coord = AudioCoordinator(
          store: store,
          player: _FakePlayer(),
          chapterLoader: loader,
        );
        addTearDown(() async {
          await coord.flushPendingPersistence();
          coord.dispose();
        });

        await coord.switchToBook(alignedBook, autoPlay: true);
        await loader.settled(1);
        expect(coord.chapters.map((c) => c.startSeconds).toList(), [5.0, 120.0]);
        expect(loader.calls, 1);

        // Pausing and resuming (which triggers notifyStore: true progress writes)
        // must NOT reparse untouched alignment chapters.
        await coord.pause();
        await coord.play();
        await coord.pause();
        await coord.play();
        await coord.flushPendingPersistence();
        expect(loader.calls, 1);

        // Rewriting alignment.json in place and reloading bumps alignmentRevision
        // and refreshes chapters cleanly.
        final updatedMap = AlignmentMap(
          createdAt: DateTime.utc(2026, 12, 6),
          modelIdentifier: 'base.en',
          sentences: const [],
          words: const [
            WordAnchor(
              segmentId: 'ch1',
              wordIndex: 0,
              startSeconds: 10.0,
              endSeconds: 10.5,
              confidence: 0.95,
            ),
            WordAnchor(
              segmentId: 'ch2',
              wordIndex: 0,
              startSeconds: 150.0,
              endSeconds: 150.5,
              confidence: 0.95,
            ),
          ],
        );
        await File(alignedBook.alignmentPath!).writeAsString(
          updatedMap.toJsonString(),
        );
        await store.load();
        await loader.settled(2);
        expect(loader.calls, 2);
        expect(coord.chapters.map((c) => c.startSeconds).toList(), [
          10.0,
          150.0,
        ]);
      },
    );

    test(
      'pending chapter load survives same-book seek/play and passive presentBook does not cancel in-flight remote switch',
      () async {
        final bookA = await _seedBook(
          storage,
          id: 'remote_a',
          title: 'Remote A',
          author: 'Author A',
        );
        final bookB = await _seedBook(
          storage,
          id: 'local_b',
          title: 'Local B',
          author: 'Author B',
        );
        await store.load();

        final chapterGate = Completer<void>();
        final fakePlayer = _FakePlayer();
        final coord = AudioCoordinator(
          store: store,
          player: fakePlayer,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (file) async {
              if (file.path == bookA.audioPath) {
                await chapterGate.future;
                return const [
                  (title: 'Ch One', startSeconds: 0.0),
                  (title: 'Ch Two', startSeconds: 60.0),
                ];
              }
              return const [];
            },
          ),
        );
        addTearDown(() async {
          await coord.flushPendingPersistence();
          coord.dispose();
        });

        // 1. Passive reader open during an in-flight remote switch must not cancel it.
        final loadGate = Completer<void>();
        fakePlayer.pendingLoadGate = loadGate;
        final remoteSwitch = coord.switchToBook(
          bookA,
          autoPlay: true,
          fromMediaSession: true,
        );
        expect(coord.preservesCurrentBook, isTrue);
        expect(await coord.presentBook(bookB), isFalse);

        loadGate.complete();
        expect(await remoteSwitch, isTrue);
        expect(coord.loadedBookId, bookA.id);

        // 2. While bookA's chapter load is still pending, same-book seek/play
        // completes without discarding the pending chapter load.
        expect(
          await coord.switchToBook(
            bookA,
            startSeconds: 25.0,
            autoPlay: true,
            fromMediaSession: true,
          ),
          isTrue,
        );
        chapterGate.complete();
        await Future<void>.delayed(Duration.zero);
        expect(coord.chapters.map((c) => c.title).toList(), [
          'Ch One',
          'Ch Two',
        ]);
      },
    );
  });

  group('Desktop platform guard', () {
    test(
      'desktop never initializes AudioService and initializes JustAudioMediaKit',
      () async {
        final store = LibraryStore();
        addTearDown(store.dispose);

        var desktopInitCalls = 0;
        var audioServiceInitCalls = 0;
        expect(shouldUseAudioService(isAndroid: false, isIOS: false), isFalse);

        final result = await initPlatformAudio(
          store: store,
          isAndroid: false,
          isIOS: false,
          initDesktopMediaKit: () => desktopInitCalls++,
          initService: (coordinator) async {
            audioServiceInitCalls++;
            return EcholeafAudioHandler(
              coordinator: coordinator,
              isAndroid: false,
              onNotifyChildrenChanged: (_) async {},
            );
          },
        );

        expect(desktopInitCalls, 1);
        expect(audioServiceInitCalls, 0);
        expect(result.coordinator, isNull);
        expect(result.handler, isNull);
      },
    );

    test('Android initializes AudioService and skips desktop MediaKit', () async {
      final store = LibraryStore();
      var desktopInitCalls = 0;
      var audioServiceInitCalls = 0;
      expect(shouldUseAudioService(isAndroid: true, isIOS: false), isTrue);

      final result = await initPlatformAudio(
        store: store,
        isAndroid: true,
        isIOS: false,
        initDesktopMediaKit: () => desktopInitCalls++,
        initService: (coordinator) async {
          audioServiceInitCalls++;
          return EcholeafAudioHandler(
            coordinator: coordinator,
            isAndroid: true,
            onNotifyChildrenChanged: (_) async {},
          );
        },
      );
      addTearDown(() async {
        await result.handler?.dispose();
        result.coordinator?.dispose();
        store.dispose();
      });

      expect(desktopInitCalls, 0);
      expect(audioServiceInitCalls, 1);
      expect(result.coordinator, isNotNull);
      expect(result.handler, isNotNull);
    });
  });

  group('ReaderScreen ownership, read-along gating, and switch bar', () {
    testWidgets(
      'opening another book while Book A plays keeps Book A playing, gates read-along and position, and offers Play this audiobook',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final memoryStorage = _InMemoryLibraryStorage();
        final bookA = StoredBook(
          id: 'book_a',
          title: 'Playing Book A',
          author: 'Author A',
          segments: const [
            TextSegment(id: 'a1', title: 'Chapter 1', text: 'Book A text.'),
          ],
          audioPath: '/virtual/book_a/audiobook.m4b',
          addedAt: DateTime.utc(2026, 1, 1),
          currentAudioSeconds: 120.0,
        );
        final bookB = StoredBook(
          id: 'book_b',
          title: 'Reading Book B',
          author: 'Author B',
          segments: const [
            TextSegment(
              id: 'seg1',
              title: 'Chapter 1',
              text: 'Alpha beta gamma delta epsilon.',
            ),
          ],
          audioPath: '/virtual/book_b/audiobook.m4b',
          addedAt: DateTime.utc(2026, 1, 2),
          currentAudioSeconds: 33.0,
        );
        memoryStorage.seed(bookA);
        memoryStorage.seed(bookB);

        final alignmentB = AlignmentMap(
          createdAt: DateTime.utc(2026, 12, 1),
          modelIdentifier: 'base.en',
          words: const [
            WordAnchor(
              segmentId: 'seg1',
              wordIndex: 0,
              startSeconds: 0.0,
              endSeconds: 1.0,
              confidence: 0.95,
            ),
            WordAnchor(
              segmentId: 'seg1',
              wordIndex: 1,
              startSeconds: 1.0,
              endSeconds: 2.0,
              confidence: 0.95,
            ),
          ],
          sentences: const [
            SentenceAnchor(
              segmentId: 'seg1',
              sentenceIndex: 0,
              startSeconds: 0.0,
              endSeconds: 5.0,
            ),
          ],
        );

        final store = LibraryStore(storage: memoryStorage);
        await store.load();
        final player = _FakePlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          fileExists: (_) => true,
          chapterLoader: AudiobookChapterLoader(
            storage: memoryStorage,
            readEmbedded: null,
          ),
        );
        addTearDown(() async {
          coordinator.dispose();
          store.dispose();
        });

        // Start Book A playing (e.g. from Android Auto).
        await coordinator.switchToBook(
          bookA,
          autoPlay: true,
          fromMediaSession: true,
        );
        expect(coordinator.loadedBookId, 'book_a');
        expect(player.isPlaying, isTrue);
        expect(player.position, const Duration(seconds: 120));

        // Open Book B on the phone reader while Book A plays.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store,
              book: bookB,
              audioCoordinator: coordinator,
              initialAlignment: alignmentB,
              pageTurnMode: PageTurnMode.none,
              readAlongMode: ReadAlongMode.word,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Book A stays loaded and playing; Book B's read-along is gated off.
        expect(coordinator.loadedBookId, 'book_a');
        expect(player.isPlaying, isTrue);
        expect(player.activeReadAlongListeners, 0);

        // Reader opens immersive (header hidden), yet the compact switch-to-
        // audiobook cue stays discoverable immediately without taking over Book
        // A's playback or showing Book A's floating pill controls.
        expect(find.byType(ReaderHeader), findsNothing);
        expect(find.byTooltip('Show audio controls'), findsNothing);
        expect(find.text('Play this audiobook'), findsOneWidget);
        expect(find.text('“Playing Book A” is playing'), findsOneWidget);

        // Advance past ReaderScreen's 2s progress timer and verify Book B's
        // saved audio position (33s) was NOT overwritten by Book A's 120s.
        await tester.pump(const Duration(seconds: 3));
        final savedB = await memoryStorage.find('book_b');
        expect(savedB?.currentAudioSeconds, closeTo(33.0, 0.1));

        // Tapping "Play this audiobook" while immersive switches playback to
        // Book B (stays on Book B screen, keeps top bars hidden, and surfaces
        // Book B's floating playback pill).
        await tester.tap(find.text('Play this audiobook'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(coordinator.loadedBookId, 'book_b');
        expect(player.isPlaying, isTrue);
        expect(player.position, const Duration(seconds: 33));
        expect(find.text('Play this audiobook'), findsNothing);
        expect(find.byType(ReaderHeader), findsNothing);
        expect(find.byTooltip('Show audio controls'), findsOneWidget);
        // Book B's text is still on screen (no route takeover), and read-along is now active!
        expect(find.textContaining('Alpha beta gamma'), findsOneWidget);
        expect(player.activeReadAlongListeners, 1);

        // Unmount ReaderScreen cleanly; shared playback stays alive!
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(player.isPlaying, isTrue);

        // Stop coordinator before the test body ends so FakeAsync has no pending timer.
        await coordinator.unload();
      },
    );
  });
}

class _InMemoryLibraryStorage extends LibraryStorage {
  final Map<String, StoredBook> _books = {};
  final Directory _dir = Directory(
    '${Directory.systemTemp.path}/echoleaf-auto-widget-stub',
  );

  void seed(StoredBook book) => _books[book.id] = book;

  @override
  Future<Directory> bookDir(String id) async => _dir;

  @override
  Future<List<StoredBook>> loadAll() async => _books.values.toList();

  @override
  Future<void> save(StoredBook book) async {
    _books[book.id] = book;
  }

  @override
  Future<StoredBook?> find(String id) async => _books[id];
}

class _CountingChapterLoader extends AudiobookChapterLoader {
  _CountingChapterLoader({required super.storage}) : super(readEmbedded: null);

  final List<Future<List<AudiobookChapter>>> _loads = [];
  final _started = StreamController<void>.broadcast(sync: true);

  int get calls => _loads.length;

  /// Completes once load number [count] has started and finished, and the
  /// coordinator has had a turn to apply its result.
  Future<void> settled(int count) async {
    while (_loads.length < count) {
      await _started.stream.first;
    }
    await _loads[count - 1];
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<List<AudiobookChapter>> loadFor(
    StoredBook book, {
    double? durationSeconds,
  }) {
    final load = super.loadFor(book, durationSeconds: durationSeconds);
    _loads.add(load);
    _started.add(null);
    return load;
  }
}
