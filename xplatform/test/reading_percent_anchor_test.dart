import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/persistence/reading_progress.dart';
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

Future<({Directory root, LibraryStorage storage, StoredBook book})>
_seedSyntheticBook({
  required int segmentIndex,
  required int pageInChapter,
  required int? wordIndex,
}) async {
  final epubFile = File('test/fixtures/front_matter_sample.epub');
  expect(
    epubFile.existsSync(),
    isTrue,
    reason: 'Synthetic EPUB fixture must exist at test/fixtures/front_matter_sample.epub',
  );
  final parsed = await EPUBImporter().importBook(epubFile);
  final root = Directory.systemTemp.createTempSync('echoleaf_place_test_');
  final storage = LibraryStorage(root: root);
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

  // Brief 40 C13: the library card, the Continue card and the reader footer
  // show one percent, from the reader's anchor. A saved place in the middle
  // of a page used to persist the page's first word instead.
  testWidgets('saved percent is the reader anchor the footer shows', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(420, 760);
    addTearDown(tester.view.reset);

    const segmentIndex = 4;
    const anchorWord = 70;
    final seeded = await tester.runAsync(
      () => _seedSyntheticBook(
        segmentIndex: segmentIndex,
        pageInChapter: 0,
        wordIndex: anchorWord,
      ),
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

    final segments = store.books.single.segments;
    final offsets = bookWordOffsets(segments);
    final anchorGlobal = globalWordIndexFor(
      segments,
      segmentIndex: segmentIndex,
      wordIndex: anchorWord,
      wordOffsets: offsets,
    );
    final expectedPercent = computeReadingPercent(
      globalWordIndex: anchorGlobal,
      totalWordCount: offsets.last,
    );

    expect(
      find.bySemanticsLabel(RegExp('\\b$expectedPercent percent of book')),
      findsWidgets,
    );

    final exitResponse = await tester.runAsync(
      () => tester.binding.handleRequestAppExit(),
    );
    expect(exitResponse, ui.AppExitResponse.exit);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );

    final saved = (await tester.runAsync(
      () => LibraryStorage(root: seeded.root).loadAll(),
    ))!.single;
    expect(saved.currentWordIndex, anchorWord);
    expect(saved.currentGlobalWordIndex, anchorGlobal);
    expect(saved.displayPercent, expectedPercent);
  });
}
