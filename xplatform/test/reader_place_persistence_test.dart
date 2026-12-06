import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'reader_test_support.dart';

class _SilentStubPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  @override
  bool get isReady => false;
  @override
  bool get isPlaying => false;
  @override
  ja.ProcessingState get processingState => ja.ProcessingState.idle;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get bufferedPosition => Duration.zero;
  @override
  Duration? get duration => null;
  @override
  double get rate => 1.0;
  @override
  String? get currentPath => null;
  @override
  Duration? get sleepRemaining => null;
  @override
  bool get hasSleepTimer => false;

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
  }) async {}

  @override
  Duration? readyDurationFor(String? path) => null;
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> togglePlay() async {}
  @override
  Future<void> seekSeconds(double seconds) async {}
  @override
  Future<void> skip(Duration delta) async {}
  @override
  Future<void> setRate(double rate) async {}
  @override
  void setSleepTimer(Duration? duration) {}

  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _DelayedSaveStorage extends LibraryStorage {
  Completer<void>? saveGate;
  int saveCalls = 0;

  _DelayedSaveStorage({required super.root});

  @override
  Future<void> save(StoredBook book) async {
    saveCalls++;
    final gate = saveGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    await super.save(book);
  }
}

Future<({Directory root, LibraryStorage storage, StoredBook book})>
_seedSyntheticBook({
  required int segmentIndex,
  required int pageInChapter,
  required int? wordIndex,
  LibraryStorage Function(Directory root)? makeStorage,
}) async {
  final epubFile = File('test/fixtures/front_matter_sample.epub');
  expect(
    epubFile.existsSync(),
    isTrue,
    reason: 'Synthetic EPUB fixture must exist at test/fixtures/front_matter_sample.epub',
  );
  final parsed = await EPUBImporter().importBook(epubFile);
  final root = Directory.systemTemp.createTempSync('echoleaf_place_test_');
  final storage = makeStorage != null ? makeStorage(root) : LibraryStorage(root: root);
  const bookId = 'harbor-lanterns';
  final dir = await storage.bookDir(bookId);
  await epubFile.copy('${dir.path}/book.epub');

  String? coverPath;
  if (parsed.coverImageData != null) {
    final coverFile = File('${dir.path}/cover');
    await coverFile.writeAsBytes(parsed.coverImageData!, flush: true);
    coverPath = coverFile.path;
  }

  final book = StoredBook(
    id: bookId,
    title: parsed.title,
    author: parsed.author,
    segments: parsed.segments,
    coverPath: coverPath,
    addedAt: DateTime.utc(2026, 12, 6),
    currentSegmentIndex: segmentIndex,
    currentPageInChapter: pageInChapter,
    currentWordIndex: wordIndex,
  );
  await storage.save(book);
  return (root: root, storage: storage, book: book);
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
Future<void> _settlePresentationScan(WidgetTester tester) async {
  await tester.runAsync(() async {
    await Future<void>.delayed(const Duration(milliseconds: 250));
  });
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadReaderTestFonts();
  });

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
  });

  test('synthetic front_matter_sample.epub matches cover + front-matter + chapters shape', () async {
    final epubFile = File('test/fixtures/front_matter_sample.epub');
    final parsed = await EPUBImporter().importBook(epubFile);

    expect(parsed.title, 'Harbor Lanterns');
    expect(parsed.author, 'Clara Finch');
    expect(parsed.coverImageData, isNotNull);
    expect(parsed.segments.map((s) => s.id).toList(), [
      'titlepage_0',
      'title_0',
      'contents_0',
      'dedication_0',
      'chapter1_0',
      'chapter2_0',
    ]);
    expect(parsed.segments.map((s) => s.title).toList(), [
      'Cover',
      'Title Page',
      'Contents',
      'Dedication',
      'Chapter 1',
      'Chapter 2',
    ]);
    // Segment 0 matches the real import shape: single-word generic "Cover"
    // placeholder in stored text, rendered as cover artwork with zero text.
    expect(parsed.segments.first.text.trim(), 'Cover');
    expect(parsed.segments[1].text, contains('Northlight Press'));
  });

  for (final scenario in const [
    (
      name: 'cover-only first section (0, 0, 0)',
      seg: 0,
      page: 0,
      word: 0,
      expectedAnchorPage: 0,
      expectedSnippet: 'Northlight Press',
    ),
    (
      name: 'title page (1, 0, 0)',
      seg: 1,
      page: 0,
      word: 0,
      expectedAnchorPage: 0,
      expectedSnippet: 'Northlight Press',
    ),
    (
      name: 'contents (2, 0, 0)',
      seg: 2,
      page: 0,
      word: 0,
      expectedAnchorPage: 2,
      expectedSnippet: 'The Glass Pier',
    ),
    (
      name: 'dedication (3, 0, 0)',
      seg: 3,
      page: 0,
      word: 0,
      expectedAnchorPage: 2,
      expectedSnippet: 'lamp burning by the quay',
    ),
    (
      name: 'never-opened book (0, 0, null)',
      seg: 0,
      page: 0,
      word: null,
      expectedAnchorPage: 0,
      expectedSnippet: 'Northlight Press',
    ),
  ]) {
    testWidgets(
      'reopen preserves saved place and spread without jumping: ${scenario.name}',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(tester.view.reset);

        final seeded = await tester.runAsync(
          () => _seedSyntheticBook(
            segmentIndex: scenario.seg,
            pageInChapter: scenario.page,
            wordIndex: scenario.word,
          ),
        );
        addTearDown(() => _cleanUpTempRoot(seeded!.root));

        // Session 1: open, let EPUB presentation scan settle, close without input.
        final store1 = LibraryStore(storage: seeded!.storage);
        await tester.runAsync(store1.load);
        final player1 = _SilentStubPlayer();
        addTearDown(() {
          store1.dispose();
          player1.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store1,
              book: store1.books.single,
              player: player1,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pump();
        await _settlePresentationScan(tester);

        final curl1 = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(curl1.spread, isTrue);
        expect(curl1.controller.page, scenario.expectedAnchorPage);
        expect(
          find.textContaining(scenario.expectedSnippet),
          findsWidgets,
        );
        if (scenario.seg == 0) {
          expect(find.bySemanticsLabel('Harbor Lanterns cover'), findsOneWidget);
          expect(
            find.text('Cover'),
            findsNothing,
            reason: 'Cover leaf must render artwork with zero literal "Cover" text',
          );
        }
        if (scenario.seg < 4) {
          expect(
            find.textContaining('harbor bell rang twice'),
            findsNothing,
            reason: 'Must never skip front matter to Chapter 1',
          );
        }

        // Simulate normal desktop window close + unmount without any user turn.
        final exitResponse = await tester.runAsync(
          () => tester.binding.handleRequestAppExit(),
        );
        expect(exitResponse, ui.AppExitResponse.exit);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );

        // Reload fresh from disk (simulating relaunch).
        final reloadedBooks = await tester.runAsync(
          () => LibraryStorage(root: seeded.root).loadAll(),
        );
        final saved = reloadedBooks!.single;
        expect(saved.currentSegmentIndex, scenario.seg);
        expect(saved.currentPageInChapter, scenario.page);
        expect(saved.currentWordIndex, 0);

        // Session 2: reopen from fresh store and verify identical spread + place.
        final store2 = LibraryStore(storage: LibraryStorage(root: seeded.root));
        await tester.runAsync(store2.load);
        final player2 = _SilentStubPlayer();
        addTearDown(() {
          store2.dispose();
          player2.dispose();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store2,
              book: store2.books.single,
              player: player2,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pump();
        await _settlePresentationScan(tester);

        final curl2 = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(curl2.spread, isTrue);
        expect(curl2.controller.page, scenario.expectedAnchorPage);
        expect(
          find.textContaining(scenario.expectedSnippet),
          findsWidgets,
        );
        if (scenario.seg == 0) {
          expect(find.bySemanticsLabel('Harbor Lanterns cover'), findsOneWidget);
          expect(find.text('Cover'), findsNothing);
        }

        // Reflow from spread to single page keeps right-hand front-matter
        // anchors (Title Page / Dedication) pinned to their exact section.
        tester.view.physicalSize = const Size(480, 800);
        await tester.pump();
        await tester.pump();
        final curlSingle = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(curlSingle.spread, isFalse);
        if (scenario.seg == 1) {
          expect(find.textContaining('Northlight Press'), findsWidgets);
        } else if (scenario.seg == 3) {
          expect(find.textContaining('lamp burning by the quay'), findsWidgets);
        }

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'chapter jump via TOC/rail in paginated mode persists immediately before 2s timer or dispose',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final seeded = await tester.runAsync(
        () => _seedSyntheticBook(segmentIndex: 0, pageInChapter: 0, wordIndex: 0),
      );
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final store = LibraryStore(storage: seeded!.storage);
      await tester.runAsync(store.load);
      final player = _SilentStubPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: store.books.single,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await _settlePresentationScan(tester);

      // Jump to Dedication (seg 3) via desktop rail chapter picker.
      await pickReaderChapter(tester, 3);

      // Pump microtasks + real I/O without advancing fake clock (so the 2s
      // periodic timer cannot fire) and without disposing ReaderScreen.
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump();
      }

      final onDisk = await tester.runAsync(
        () => LibraryStorage(root: seeded.root).find(seeded.book.id),
      );

      expect(
        onDisk?.currentSegmentIndex,
        3,
        reason: '_goToSegment must persist immediately like _onPageChanged and scroll jumps',
      );
      expect(onDisk?.currentPageInChapter, 0);
      expect(onDisk?.currentWordIndex, 0);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'PageTurnMode.curl desktop spread preserves cover-only opening across exit and reopen',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      final seeded = await tester.runAsync(
        () => _seedSyntheticBook(segmentIndex: 0, pageInChapter: 0, wordIndex: 0),
      );
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final store1 = LibraryStore(storage: seeded!.storage);
      await tester.runAsync(store1.load);
      final player1 = _SilentStubPlayer();
      addTearDown(() {
        store1.dispose();
        player1.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store1,
            book: store1.books.single,
            player: player1,
            pageTurnMode: PageTurnMode.curl,
          ),
        ),
      );
      await tester.pump();
      await _settlePresentationScan(tester);

      final curl1 = tester.widget<CurlPageView>(find.byType(CurlPageView));
      expect(curl1.pageTurnMode, PageTurnMode.curl);
      expect(curl1.spread, isTrue);
      expect(curl1.controller.page, 0);
      expect(find.bySemanticsLabel('Harbor Lanterns cover'), findsOneWidget);
      expect(find.text('Cover'), findsNothing);
      expect(find.textContaining('Northlight Press'), findsWidgets);

      final exitResponse = await tester.runAsync(
        () => tester.binding.handleRequestAppExit(),
      );
      expect(exitResponse, ui.AppExitResponse.exit);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      final store2 = LibraryStore(storage: LibraryStorage(root: seeded.root));
      await tester.runAsync(store2.load);
      final player2 = _SilentStubPlayer();
      addTearDown(() {
        store2.dispose();
        player2.dispose();
      });

      final saved = store2.books.single;
      expect(saved.currentSegmentIndex, 0);
      expect(saved.currentPageInChapter, 0);
      expect(saved.currentWordIndex, 0);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store2,
            book: saved,
            player: player2,
            pageTurnMode: PageTurnMode.curl,
          ),
        ),
      );
      await tester.pump();
      await _settlePresentationScan(tester);

      final curl2 = tester.widget<CurlPageView>(find.byType(CurlPageView));
      expect(curl2.pageTurnMode, PageTurnMode.curl);
      expect(curl2.spread, isTrue);
      expect(curl2.controller.page, 0);
      expect(find.bySemanticsLabel('Harbor Lanterns cover'), findsOneWidget);
      expect(find.text('Cover'), findsNothing);
      expect(find.textContaining('Northlight Press'), findsWidgets);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'desktop exit request awaits pending changed-anchor flush and writes updated disk snapshot',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      late _DelayedSaveStorage delayedStorage;
      final seeded = await tester.runAsync(
        () => _seedSyntheticBook(
          segmentIndex: 0,
          pageInChapter: 0,
          wordIndex: 0,
          makeStorage: (root) {
            delayedStorage = _DelayedSaveStorage(root: root);
            return delayedStorage;
          },
        ),
      );
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final store = LibraryStore(storage: delayedStorage);
      await tester.runAsync(store.load);
      final player = _SilentStubPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: store.books.single,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await _settlePresentationScan(tester);

      final savesBeforeNav = delayedStorage.saveCalls;
      final gate = Completer<void>();
      delayedStorage.saveGate = gate;

      // Navigate to a new chapter (seg 4, Chapter 1), leaving its atomic write
      // in flight behind `gate`, then immediately request desktop exit.
      await pickReaderChapter(tester, 4);

      ui.AppExitResponse? response;
      final exitFuture = tester.binding.handleRequestAppExit().then((res) {
        response = res;
        return res;
      });
      await tester.pump();

      expect(
        delayedStorage.saveCalls,
        greaterThan(savesBeforeNav),
        reason: 'chapter jump + onExitRequested must flush progress to disk',
      );
      expect(
        response,
        isNull,
        reason:
            'onExitRequested must wait for the serialized atomic save before returning exit',
      );

      gate.complete();
      for (var i = 0; i < 12 && response == null; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pump();
      expect(response, ui.AppExitResponse.exit);
      expect(await exitFuture, ui.AppExitResponse.exit);

      final onDisk = await tester.runAsync(
        () => LibraryStorage(root: seeded!.root).find(seeded.book.id),
      );
      expect(onDisk?.currentSegmentIndex, 4);
      expect(onDisk?.currentPageInChapter, 0);
      // Chapter 1 suppresses the duplicate "Chapter 1" heading (2 words), so
      // page 0's first body paragraph starts at word index 2.
      expect(onDisk?.currentWordIndex, 2);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'background lifecycle cascade (inactive -> hidden -> paused) writes once via onHide',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.reset);

      late _DelayedSaveStorage countingStorage;
      final seeded = await tester.runAsync(
        () => _seedSyntheticBook(
          segmentIndex: 0,
          pageInChapter: 0,
          wordIndex: 0,
          makeStorage: (root) {
            countingStorage = _DelayedSaveStorage(root: root);
            return countingStorage;
          },
        ),
      );
      addTearDown(() => _cleanUpTempRoot(seeded!.root));

      final store = LibraryStore(storage: countingStorage);
      await tester.runAsync(store.load);
      final player = _SilentStubPlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: store.books.single,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pump();
      await _settlePresentationScan(tester);

      final savesBeforeLifecycle = countingStorage.saveCalls;
      final gate = Completer<void>();
      countingStorage.saveGate = gate;

      // Simulate a full desktop/mobile background cascade.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      expect(
        countingStorage.saveCalls,
        savesBeforeLifecycle + 1,
        reason: 'Only onHide should persist during inactive -> hidden -> paused',
      );

      // A subsequent desktop exit request awaits the serialized write queue.
      ui.AppExitResponse? response;
      final exitFuture = tester.binding.handleRequestAppExit().then((res) {
        response = res;
        return res;
      });
      await tester.pump();
      expect(response, isNull);

      gate.complete();
      for (var i = 0; i < 16 && response == null; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pump();
      expect(response, ui.AppExitResponse.exit);
      expect(await exitFuture, ui.AppExitResponse.exit);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
