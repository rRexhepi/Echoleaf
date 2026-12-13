import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/audio/echoleaf_audio_handler.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/library/library_widgets.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/update/update_service.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_test_support.dart';

class _ControllableAudioPlayer extends ChangeNotifier
    implements InkAndEchoAudioPlayer {
  bool _ready = false;
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration;
  double _rate = 1.0;
  String? _currentPath;
  Completer<void>? loadGate;
  Completer<void>? seekGate;
  final List<double> seekCalls = [];

  _ControllableAudioPlayer({
    Duration duration = const Duration(minutes: 10),
  }) : _duration = duration;

  @override
  bool get isReady => _ready;

  @override
  bool get isPlaying => _playing;

  @override
  ja.ProcessingState get processingState =>
      _ready ? ja.ProcessingState.ready : ja.ProcessingState.idle;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => _duration;

  @override
  Duration? get duration => _ready ? _duration : null;

  @override
  double get rate => _rate;

  @override
  String? get currentPath => _currentPath;

  @override
  Duration? get sleepRemaining => null;

  @override
  bool get hasSleepTimer => false;

  void advanceToSeconds(double seconds) {
    _position = Duration(milliseconds: (seconds * 1000).round());
    notifyListeners();
  }

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => const Stream.empty();

  @override
  Future<void> initSession() async {}

  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {
    _ready = false;
    _playing = false;
    _currentPath = path;
    _position = Duration.zero;
    notifyListeners();
    final gate = loadGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    _ready = true;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (_ready && path != null && path == _currentPath) ? _duration : null;

  @override
  Future<void> play() async {
    if (!_ready) return;
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _ready = false;
    _currentPath = null;
    _position = Duration.zero;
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
    seekCalls.add(seconds);
    final gate = seekGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    _position = Duration(milliseconds: (seconds * 1000).round());
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) async {
    final next = _position + delta;
    _position = next < Duration.zero ? Duration.zero : next;
    notifyListeners();
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) {}

  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _DelayedSaveStorage extends LibraryStorage {
  Completer<void>? saveGate;
  final List<StoredBook> savedSnapshots = [];

  _DelayedSaveStorage({required super.root});

  @override
  Future<void> save(StoredBook book) async {
    final gate = saveGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    await super.save(book);
    savedSnapshots.add(book);
  }
}

List<TextSegment> _makeChapters(String prefix) {
  String chapterText(int chapterNum) {
    final buf = StringBuffer();
    for (var p = 1; p <= 80; p++) {
      buf.write(
        '$prefix chapter $chapterNum paragraph $p opens along the quiet river '
        'where lanterns glow above timber pilings and steady footsteps echo '
        'across damp flagstones while bells answer from the ridge. ',
      );
      buf.write('\n\n');
    }
    return buf.toString().trim();
  }

  return [
    TextSegment(id: '$prefix-ch1', title: 'Chapter 1', text: chapterText(1)),
    TextSegment(id: '$prefix-ch2', title: 'Chapter 2', text: chapterText(2)),
    TextSegment(id: '$prefix-ch3', title: 'Chapter 3', text: chapterText(3)),
  ];
}

Future<({Directory root, StoredBook bookA, StoredBook bookB})> _seedTwoBooks({
  bool withAudio = false,
  double? bookAAudioSeconds,
  double? bookBAudioSeconds,
}) async {
  final root = Directory.systemTemp.createTempSync('echoleaf_switch_quit_');
  final storage = LibraryStorage(root: root);

  String? audioA;
  String? audioB;
  if (withAudio) {
    final dirA = await storage.bookDir('book-a');
    final fileA = File('${dirA.path}/audiobook.m4b');
    await fileA.writeAsString('fake audio A');
    audioA = fileA.path;

    final dirB = await storage.bookDir('book-b');
    final fileB = File('${dirB.path}/audiobook.m4b');
    await fileB.writeAsString('fake audio B');
    audioB = fileB.path;
  }

  final bookA = StoredBook(
    id: 'book-a',
    title: 'Alpha Chronicles',
    author: 'Author One',
    segments: _makeChapters('alpha'),
    audioPath: audioA,
    addedAt: DateTime.utc(2026, 12, 1),
    currentAudioSeconds: bookAAudioSeconds,
  );
  final bookB = StoredBook(
    id: 'book-b',
    title: 'Beta Voyages',
    author: 'Author Two',
    segments: _makeChapters('beta'),
    audioPath: audioB,
    addedAt: DateTime.utc(2026, 12, 2),
    currentAudioSeconds: bookBAudioSeconds,
  );
  await storage.save(bookA);
  await storage.save(bookB);
  return (root: root, bookA: bookA, bookB: bookB);
}

Future<void> _cleanUpTempRoot(Directory root) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    if (!root.existsSync()) return;
    try {
      root.deleteSync(recursive: true);
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }
}

Future<T> _awaitWithRealIO<T>(
  WidgetTester tester,
  Future<T> future,
) async {
  var done = false;
  Object? error;
  StackTrace? stackTrace;
  late T value;
  future.then(
    (v) {
      value = v;
      done = true;
    },
    onError: (Object e, StackTrace st) {
      error = e;
      stackTrace = st;
      done = true;
    },
  );
  while (!done) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  if (error != null) {
    Error.throwWithStackTrace(error!, stackTrace!);
  }
  return value;
}

Future<void> _flushStore(WidgetTester tester, LibraryStore store) =>
    _awaitWithRealIO(tester, store.flushPendingWrites());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadReaderTestFonts();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'inkandecho.hasCompletedOnboarding': true,
    });
    activeReaderSettings.value = const ReaderSettings();
  });

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
  });

  testWidgets(
    'Part A without audio: open A -> later chapter/page -> close -> open B -> read -> close -> reopen A & B -> quit & relaunch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final seeded = await tester.runAsync(() => _seedTwoBooks());
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final store1 = LibraryStore(storage: LibraryStorage(root: seeded!.root));
      await tester.runAsync(store1.load);
      addTearDown(store1.dispose);

      Widget buildApp(LibraryStore store, InkAndEchoAudioPlayer player) {
        return MaterialApp(
          theme: buildTheme(Brightness.light),
          home: LibraryScreen(
            store: store,
            currentTheme: AppThemeChoice.light,
            onThemeChanged: (_) {},
            pageTurnMode: PageTurnMode.none,
            onPageTurnModeChanged: (_) {},
            defaultHighlightColor: HighlightColor.amber,
            onDefaultHighlightColorChanged: (_) {},
            swipeToFlipEnabled: true,
            onSwipeToFlipChanged: (_) {},
            readAlongMode: ReadAlongMode.sentence,
            onReadAlongModeChanged: (_) {},
            onOpenBook: (_) {},
          ),
        );
      }

      // Open A directly, jump to Chapter 3, turn two pages forward.
      final playerA1 = _ControllableAudioPlayer();
      addTearDown(playerA1.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store1,
            book: store1.bookById('book-a')!,
            player: playerA1,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      await pickReaderChapter(tester, 2); // Chapter 3
      final curlA = tester.widget<CurlPageView>(find.byType(CurlPageView));
      final aCh3Start = curlA.controller.page;
      final aTargetPage = aCh3Start + (curlA.spread ? 2 : 1);
      await curlA.controller.animateToPage(aTargetPage, fromUser: true);
      await _flushStore(tester, store1);

      // Close A (unmount ReaderScreen).
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store1);

      final savedAAfterClose = await tester.runAsync(
        () => LibraryStorage(root: seeded.root).find('book-a'),
      );
      expect(savedAAfterClose!.currentSegmentIndex, 2);
      expect(savedAAfterClose.currentPageInChapter, greaterThan(0));
      expect(savedAAfterClose.currentWordIndex, greaterThan(0));
      expect(
        savedAAfterClose.currentAudioSeconds,
        isNull,
        reason: 'Text-only book must never persist 0.0 audio seconds',
      );
      final expectedAWord = savedAAfterClose.currentWordIndex!;
      final expectedAPageInChapter = savedAAfterClose.currentPageInChapter;

      // Open B, jump to Chapter 2, turn 1 page forward, close B.
      final playerB1 = _ControllableAudioPlayer();
      addTearDown(playerB1.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store1,
            book: store1.bookById('book-b')!,
            player: playerB1,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      await pickReaderChapter(tester, 1); // Chapter 2
      final curlB = tester.widget<CurlPageView>(find.byType(CurlPageView));
      final bCh2Start = curlB.controller.page;
      final bTargetPage = bCh2Start + (curlB.spread ? 2 : 1);
      await curlB.controller.animateToPage(bTargetPage, fromUser: true);
      await _flushStore(tester, store1);

      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store1);

      final savedBAfterClose = await tester.runAsync(
        () => LibraryStorage(root: seeded.root).find('book-b'),
      );
      expect(savedBAfterClose!.currentSegmentIndex, 1);
      expect(savedBAfterClose.currentPageInChapter, greaterThan(0));
      expect(savedBAfterClose.currentWordIndex, greaterThan(0));
      final expectedBWord = savedBAfterClose.currentWordIndex!;
      final expectedBPageInChapter = savedBAfterClose.currentPageInChapter;

      // Reopen A in same session: must land on same page.
      final playerA2 = _ControllableAudioPlayer();
      addTearDown(playerA2.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store1,
            book: store1.bookById('book-a')!,
            player: playerA2,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
        aTargetPage,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store1);

      // Full quit & relaunch: brand new LibraryStore loaded from disk.
      final store2 = LibraryStore(storage: LibraryStorage(root: seeded.root));
      await tester.runAsync(store2.load);
      addTearDown(store2.dispose);

      expect(store2.bookById('book-a')!.currentSegmentIndex, 2);
      expect(store2.bookById('book-a')!.currentPageInChapter, expectedAPageInChapter);
      expect(store2.bookById('book-a')!.currentWordIndex, expectedAWord);
      expect(store2.bookById('book-b')!.currentSegmentIndex, 1);
      expect(store2.bookById('book-b')!.currentPageInChapter, expectedBPageInChapter);
      expect(store2.bookById('book-b')!.currentWordIndex, expectedBWord);

      // Reopen B in relaunched session.
      final playerB2 = _ControllableAudioPlayer();
      addTearDown(playerB2.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store2,
            book: store2.bookById('book-b')!,
            player: playerB2,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
        bTargetPage,
      );

      // Also verify LibraryScreen builds cleanly with buildApp helper.
      await tester.pumpWidget(buildApp(store2, playerB2));
      await tester.pump();
      expect(find.byType(BookTile), findsNWidgets(2));
    },
  );

  testWidgets(
    'Part A with audio playing: open A & play -> close -> open B & switch audio -> close -> reopen A & B -> quit & relaunch',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final seeded = await tester.runAsync(
        () => _seedTwoBooks(withAudio: true),
      );
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final store1 = LibraryStore(storage: LibraryStorage(root: seeded!.root));
      await tester.runAsync(store1.load);
      final player1 = _ControllableAudioPlayer();
      final coordinator1 = AudioCoordinator(
        store: store1,
        player: player1,
        chapterLoader: AudiobookChapterLoader(
          storage: store1.storage,
          readEmbedded: (_) async => const [],
        ),
        progressPersistInterval: const Duration(minutes: 5),
        fileExists: (_) => true,
      );
      addTearDown(() {
        coordinator1.dispose();
        store1.dispose();
      });

      // 1. Open Book A, jump to Chapter 2 page 2, play audio to 42.5s.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store1,
            book: store1.bookById('book-a')!,
            audioCoordinator: coordinator1,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await _flushStore(tester, store1);

      await pickReaderChapter(tester, 1);
      final curlA = tester.widget<CurlPageView>(find.byType(CurlPageView));
      final aCh2Page2 = curlA.controller.page + (curlA.spread ? 2 : 1);
      await curlA.controller.animateToPage(aCh2Page2, fromUser: true);
      await _flushStore(tester, store1);
      await _awaitWithRealIO(tester, coordinator1.play());
      player1.advanceToSeconds(42.5);
      await _flushStore(tester, store1);

      // 2. Close Book A while audio is still playing, open Book B, read 2 pages,
      //    switch playback onto B, advance to 18.25s, close B.
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store1);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store1,
            book: store1.bookById('book-b')!,
            audioCoordinator: coordinator1,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await _flushStore(tester, store1);

      // A is still playing so B shouldn't hijack playback automatically.
      expect(coordinator1.loadedBookId, 'book-a');
      await pickReaderChapter(tester, 2);
      final curlB = tester.widget<CurlPageView>(find.byType(CurlPageView));
      final bCh3Page1 = curlB.controller.page + (curlB.spread ? 2 : 1);
      await curlB.controller.animateToPage(bCh3Page1, fromUser: true);
      await _flushStore(tester, store1);

      // Now explicitly switch playback to B (must save A's 42.5s first).
      await _awaitWithRealIO(
        tester,
        coordinator1.switchToBook(
          store1.bookById('book-b')!,
          autoPlay: true,
        ),
      );
      expect(coordinator1.loadedBookId, 'book-b');
      player1.advanceToSeconds(18.25);
      await _awaitWithRealIO(tester, coordinator1.pause());
      await _flushStore(tester, store1);

      // Close B.
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store1);

      // 3. Reopen A: page AND audio (42.5s) restored.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store1,
            book: store1.bookById('book-a')!,
            audioCoordinator: coordinator1,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await _flushStore(tester, store1);
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
        aCh2Page2,
      );
      expect(coordinator1.loadedBookId, 'book-a');
      expect(player1.position.inMilliseconds, 42500);

      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store1);

      // 4. Full quit & relaunch from disk: both books keep pages + audio.
      final bSavedWord = store1.bookById('book-b')!.currentWordIndex;
      final bSavedPage = store1.bookById('book-b')!.currentPageInChapter;
      final store2 = LibraryStore(storage: LibraryStorage(root: seeded.root));
      await tester.runAsync(store2.load);
      final player2 = _ControllableAudioPlayer();
      final coordinator2 = AudioCoordinator(
        store: store2,
        player: player2,
        chapterLoader: AudiobookChapterLoader(
          storage: store2.storage,
          readEmbedded: (_) async => const [],
        ),
        progressPersistInterval: const Duration(minutes: 5),
        fileExists: (_) => true,
      );
      addTearDown(() {
        coordinator2.dispose();
        store2.dispose();
      });

      expect(store2.bookById('book-a')!.currentSegmentIndex, 1);
      expect(store2.bookById('book-a')!.currentPageInChapter, greaterThan(0));
      expect(store2.bookById('book-a')!.currentAudioSeconds, closeTo(42.5, 0.01));
      expect(store2.bookById('book-b')!.currentSegmentIndex, 2);
      expect(store2.bookById('book-b')!.currentPageInChapter, bSavedPage);
      expect(store2.bookById('book-b')!.currentWordIndex, bSavedWord);
      expect(store2.bookById('book-b')!.currentAudioSeconds, closeTo(18.25, 0.01));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store2,
            book: store2.bookById('book-b')!,
            audioCoordinator: coordinator2,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await _flushStore(tester, store2);
      expect(find.textContaining('beta chapter 3'), findsWidgets);
      expect(store2.bookById('book-b')!.currentPageInChapter, bSavedPage);
      expect(store2.bookById('book-b')!.currentWordIndex, bSavedWord);
      expect(player2.position.inMilliseconds, 18250);
    },
  );

  test(
    'direct media-session switch A -> B without visiting library saves A first',
    () async {
      final seeded = await _seedTwoBooks(
        withAudio: true,
        bookBAudioSeconds: 12.0,
      );
      addTearDown(() => _cleanUpTempRoot(seeded.root));

      final store = LibraryStore(storage: LibraryStorage(root: seeded.root));
      await store.load();
      final player = _ControllableAudioPlayer();
      final coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      );
      final handler = EcholeafAudioHandler(
        coordinator: coordinator,
        isAndroid: false,
        onNotifyChildrenChanged: (_) async {},
      );
      addTearDown(() {
        handler.dispose();
        coordinator.dispose();
        store.dispose();
      });

      await handler.playFromMediaId(bookMediaId('book-a'));
      player.advanceToSeconds(55.25);

      // Direct switch to B via media session (e.g., Android Auto list).
      await handler.playFromMediaId(bookMediaId('book-b'));
      expect(coordinator.loadedBookId, 'book-b');
      expect(player.position.inMilliseconds, 12000);

      final aOnDisk = await LibraryStorage(root: seeded.root).find('book-a');
      expect(aOnDisk!.currentAudioSeconds, closeTo(55.25, 0.01));

      // Switch back to A: resumes at 55.25s.
      player.advanceToSeconds(31.5);
      await handler.playFromMediaId(bookMediaId('book-a'));
      expect(player.position.inMilliseconds, 55250);
      final bOnDisk = await LibraryStorage(root: seeded.root).find('book-b');
      expect(bOnDisk!.currentAudioSeconds, closeTo(31.5, 0.01));
    },
  );

  testWidgets(
    'immediate desktop quit from LibraryScreen after popping ReaderScreen awaits pending _bookWrites',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final seeded = await tester.runAsync(() => _seedTwoBooks());
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final delayedStorage = _DelayedSaveStorage(root: seeded!.root);
      final store = LibraryStore(storage: delayedStorage);
      final stubPlayer = _ControllableAudioPlayer();
      final coordinator = AudioCoordinator(
        store: store,
        player: stubPlayer,
        chapterLoader: AudiobookChapterLoader(
          storage: store.storage,
          readEmbedded: (_) async => const [],
        ),
        progressPersistInterval: const Duration(minutes: 5),
        fileExists: (_) => false,
      );
      final updateController = UpdateController(
        schedulePeriodicChecks: false,
        loadAppVersion: () async => null,
      );
      addTearDown(() {
        coordinator.dispose();
        store.dispose();
        updateController.dispose();
      });

      await tester.pumpWidget(
        InkAndEchoApp(
          store: store,
          audioCoordinator: coordinator,
          updateController: updateController,
        ),
      );
      await tester.pump();
      await _awaitWithRealIO(tester, store.ensureLoaded());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Tap Alpha Chronicles to open ReaderScreen.
      await tester.tap(find.text('Alpha Chronicles').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await _flushStore(tester, store);
      expect(find.byType(ReaderScreen), findsOneWidget);

      // Gate disk saves so the chapter jump & dispose saves stay in flight.
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      delayedStorage.saveGate = gate;

      await pickReaderChapter(tester, 2); // Chapter 3
      await tester.pump();

      // Pop back to LibraryScreen immediately while save is still in flight.
      Navigator.of(tester.element(find.byType(ReaderScreen))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(ReaderScreen), findsNothing);
      expect(find.byType(LibraryScreen), findsOneWidget);

      // Immediately request app exit from LibraryScreen before disk write finishes.
      ui.AppExitResponse? response;
      final exitFuture = tester.binding.handleRequestAppExit().then((res) {
        response = res;
        return res;
      });
      await tester.pump();

      expect(
        response,
        isNull,
        reason:
            'App-level onExitRequested must wait for pending LibraryStore writes after ReaderScreen pops',
      );

      gate.complete();
      final exitResponse = await _awaitWithRealIO(tester, exitFuture);
      expect(response, ui.AppExitResponse.exit);
      expect(exitResponse, ui.AppExitResponse.exit);

      final onDisk = await tester.runAsync(
        () => LibraryStorage(root: seeded.root).find('book-a'),
      );
      expect(onDisk!.currentSegmentIndex, 2);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'immediate reopen while prior dispose save is in flight preserves new page and never clobbers',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final seeded = await tester.runAsync(() => _seedTwoBooks());
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final delayedStorage = _DelayedSaveStorage(root: seeded!.root);
      final store = LibraryStore(storage: delayedStorage);
      await tester.runAsync(store.load);
      final player = _ControllableAudioPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: store.bookById('book-a')!,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await _flushStore(tester, store);

      // Gate saves before jumping to Chapter 3 and closing ReaderScreen.
      final gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      delayedStorage.saveGate = gate;

      await pickReaderChapter(tester, 2);
      await tester.pump();

      // Close ReaderScreen while Chapter 3 save is still in flight.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      // Immediately reopen Book A BEFORE the disk write finishes.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: store.bookById('book-a')!,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // Reopened reader must ALREADY be on Chapter 3 even before disk write completes.
      expect(
        store.bookById('book-a')!.currentSegmentIndex,
        2,
        reason: 'In-memory store must immediately reflect Chapter 3 before slow disk write finishes',
      );

      // Release disk writes and close again.
      gate.complete();
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store);

      final onDisk = await tester.runAsync(
        () => LibraryStorage(root: seeded.root).find('book-a'),
      );
      expect(
        onDisk!.currentSegmentIndex,
        2,
        reason:
            'Reopening while a prior save is in flight must see Chapter 3 and never clobber it back to Chapter 1',
      );
    },
  );

  testWidgets(
    'desktop close before delayed audio loadFile completes does not overwrite saved audioSeconds with 0',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final seeded = await tester.runAsync(
        () => _seedTwoBooks(withAudio: true, bookAAudioSeconds: 75.0),
      );
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final store = LibraryStore(storage: LibraryStorage(root: seeded!.root));
      await tester.runAsync(store.load);
      final player = _ControllableAudioPlayer();
      final loadGate = Completer<void>();
      player.loadGate = loadGate;
      addTearDown(() {
        if (!loadGate.isCompleted) loadGate.complete();
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: store.bookById('book-a')!,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      // Turn to Chapter 2 and close BEFORE loadFile finishes.
      await pickReaderChapter(tester, 1);
      await tester.pump();
      await tester.pumpWidget(const SizedBox.shrink());
      await _flushStore(tester, store);

      final onDisk = await tester.runAsync(
        () => LibraryStorage(root: seeded.root).find('book-a'),
      );
      expect(onDisk!.currentSegmentIndex, 1);
      expect(
        onDisk.currentAudioSeconds,
        closeTo(75.0, 0.01),
        reason:
            'Closing before audio finishes loading/seeking must preserve saved currentAudioSeconds',
      );
    },
  );
}
