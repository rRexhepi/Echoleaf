import 'dart:convert';
import 'dart:io';
import 'dart:ui' show SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/paginator.dart';
import 'package:ink_and_echo/reader/reader_page_bookmarks.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

import 'reader_test_support.dart';
import 'support/temp_dir.dart';

PagedParagraph _chunk(int paragraphIndex, {int offset = 0}) => PagedParagraph(
  text: 'Some words',
  paragraphIndex: paragraphIndex,
  startWordIndex: paragraphIndex * 10 + offset,
  wordCount: 2,
  chunkWordOffset: offset,
);

({String segmentId, ReaderPage page}) _leaf(
  List<PagedParagraph> chunks, {
  String segmentId = 'first',
}) => (segmentId: segmentId, page: ReaderPage(items: chunks));

ReaderBookmarkLocator _locator(int index, [String segmentId = 'first']) =>
    (segmentId: segmentId, paragraphIndex: index);

Annotation _annotation(
  String id,
  String segmentId, {
  AnnotationKind kind = AnnotationKind.bookmark,
}) => Annotation(
  id: id,
  segmentId: segmentId,
  paragraphIndex: 0,
  kind: kind,
  quote: 'Annotation $id',
  createdAt: DateTime.utc(2026),
);

class _BookmarkStorage extends LibraryStorage {
  _BookmarkStorage(this.directory);

  final Directory directory;

  @override
  Future<Directory> bookDir(String id) async => directory;

  @override
  Future<void> save(StoredBook book) async {}
}

class _IdlePlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  @override
  bool get isReady => false;

  @override
  bool get isPlaying => false;

  @override
  Duration get position => Duration.zero;

  @override
  Future<void> initSession() async {}

  @override
  Future<void> dispose() async => super.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<AnnotationStore> _openReader(
  WidgetTester tester, {
  required List<TextSegment> segments,
  List<Annotation> initialAnnotations = const [],
  Size size = const Size(412, 760),
  ReaderSettings settings = const ReaderSettings(
    twoPages: ReaderTwoPagesMode.never,
  ),
  int? wordsPerPage,
  PageTurnMode turnMode = PageTurnMode.none,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  activeReaderSettings.value = settings;
  addTearDown(() => activeReaderSettings.value = const ReaderSettings());

  final directory = Directory.systemTemp.createTempSync('echoleaf-bookmarks-');
  final storage = _BookmarkStorage(directory);
  final store = LibraryStore(storage: storage);
  final player = _IdlePlayer();
  addTearDown(() async {
    await player.dispose();
    store.dispose();
    await deleteTempDirBestEffort(directory);
  });
  final book = StoredBook(
    id: 'bookmarks-test',
    title: 'A Book for Bookmarks',
    author: 'Test Author',
    segments: segments,
    addedAt: DateTime.utc(2026),
  );
  final annotations = AnnotationStore(
    storage: storage,
    book: book,
    writeJsonOverride: (file, value) async =>
        file.writeAsStringSync(jsonEncode(value)),
  );
  await tester.runAsync(() async {
    final file = await AnnotationStore.annotationsFileFor(storage, book.id);
    file.writeAsStringSync(
      jsonEncode(initialAnnotations.map((mark) => mark.toJson()).toList()),
    );
    await annotations.load();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(
        Brightness.light,
      ).copyWith(platform: TargetPlatform.android),
      home: ReaderScreen(
        store: store,
        book: book,
        player: player,
        annotationStore: annotations,
        wordsPerPageOverride: wordsPerPage,
        pageTurnMode: turnMode,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return annotations;
}

/// Shows the controls unless they show. They show on open and hide once by
/// themselves on the first page turn (brief 40 C1).
Future<void> _showChrome(WidgetTester tester, Finder body) async {
  if (find.byType(ReaderHeader).evaluate().isNotEmpty) return;
  final rect = tester.getRect(body);
  await tester.tapAt(Offset(rect.center.dx, rect.top + 2));
  await tester.pumpAndSettle();
}

Future<void> _showAnnotations(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('All annotations'));
  await tester.pumpAndSettle();
}

const _firstParagraph = 'Rain pattered against the reading room windows.';
const _chapters = [
  TextSegment(id: 'first', title: 'Chapter 1', text: _firstParagraph),
  TextSegment(id: 'second', title: 'Chapter 2', text: 'The rain stopped.'),
  TextSegment(id: 'third', title: 'Chapter 3', text: 'The sun came out.'),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadReaderTestFonts);

  test('a page counts all paragraph starts, in order', () {
    expect(
      pageBookmarkLocators([
        _leaf([_chunk(2), _chunk(3)]),
      ]),
      [_locator(2), _locator(3)],
    );
    expect(
      pageBookmarkLocators([
        (segmentId: 'first', page: const ReaderPage.emptySection()),
      ]),
      isEmpty,
    );
  });

  test(
    'a split paragraph counts on its first page and on continuation-only pages',
    () {
      expect(
        pageBookmarkLocators([
          _leaf([_chunk(2)]),
        ]),
        [_locator(2)],
      );
      expect(
        pageBookmarkLocators([
          _leaf([_chunk(2, offset: 2)]),
        ]),
        [_locator(2)],
      );
      expect(
        pageBookmarkLocators([
          _leaf([_chunk(2, offset: 4), _chunk(3)]),
        ]),
        [_locator(3)],
      );
    },
  );

  test(
    'spread counts starts across chapters and picks the left leaf first',
    () {
      expect(
        pageBookmarkLocators([
          _leaf([_chunk(2), _chunk(3)]),
          _leaf([_chunk(0)], segmentId: 'second'),
        ]),
        [_locator(2), _locator(3), _locator(0, 'second')],
      );
      expect(
        pageBookmarkLocators([
          _leaf([_chunk(3, offset: 2)]),
          _leaf([_chunk(0)], segmentId: 'second'),
        ]),
        [_locator(0, 'second')],
      );
    },
  );

  test(
    'scroll prefers visible starts and falls back to the crossing paragraph',
    () {
      const crossing = (paragraphIndex: 1, top: -40.0, bottom: 40.0);
      const below = (paragraphIndex: 2, top: 48.0, bottom: 70.0);
      const atBottom = (paragraphIndex: 3, top: 100.0, bottom: 120.0);
      List<ReaderBookmarkLocator> locators(
        List<({int paragraphIndex, double top, double bottom})> rows,
      ) => scrollBookmarkLocators(
        segmentId: 'first',
        paragraphs: rows,
        viewportHeight: 100,
      );
      expect(locators([atBottom, below, crossing]), [_locator(2)]);
      expect(locators([crossing, atBottom]), [_locator(1)]);
      expect(locators([(paragraphIndex: 1, top: 0, bottom: 40), below]), [
        _locator(1),
        _locator(2),
      ]);
      expect(locators([atBottom]), isEmpty);
    },
  );

  testWidgets('bar adds a bookmark to All annotations and removes it again', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final annotations = await _openReader(tester, segments: _chapters);
    final add = find.bySemanticsLabel('Bookmark this page');
    final remove = find.bySemanticsLabel('Remove bookmark');
    final pager = find.byType(CurlPageView);
    // The controls show on open (brief 40 C1).
    await _showChrome(tester, pager);
    expect(
      tester
          .getSemantics(add)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(remove, findsOneWidget);

    await _showAnnotations(tester);
    final sheet = find.byType(DraggableScrollableSheet);
    expect(
      find.descendant(of: sheet, matching: find.text(_firstParagraph)),
      findsOneWidget,
    );
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(add, findsOneWidget);
    expect(annotations.items, isEmpty);

    await tester.tap(add);
    await tester.pumpAndSettle();
    final controller = tester.widget<CurlPageView>(pager).controller;
    await controller.animateToPage(1, fromUser: true);
    await tester.pump();
    // The first turn hid the controls (brief 40 C1).
    await _showChrome(tester, pager);
    expect(add, findsOneWidget);
    await pickReaderChapter(tester, 0);
    expect(remove, findsOneWidget);

    await _showAnnotations(tester);
    await tester.tap(
      find.descendant(of: sheet, matching: find.byIcon(Icons.delete_outline)),
    );
    await tester.pumpAndSettle();
    expect(find.text('No annotations yet.'), findsOneWidget);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(add, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });

  for (final mode in PageTurnMode.values) {
    testWidgets('bar ignores taps during a ${mode.name} drag', (tester) async {
      final annotations = await _openReader(
        tester,
        segments: _chapters,
        turnMode: mode,
      );
      final pager = find.byType(CurlPageView);
      await _showChrome(tester, pager);
      final rect = tester.getRect(pager);
      // Below the header, which is drawn over the page top (brief 40 C1).
      final drag = await tester.startGesture(
        Offset(rect.right - 20, rect.top + rect.height * 0.4),
      );
      await drag.moveBy(Offset(-rect.width * .75, 0));
      await tester.pump();
      final controller = tester.widget<CurlPageView>(pager).controller;
      expect(controller.isTurning, isTrue);
      await tester.tap(find.byTooltip('Bookmark this page'));
      expect(annotations.items, isEmpty);
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.page, 1);
      expect(controller.isTurning, isFalse);
      // The first turn hid the controls (brief 40 C1).
      await _showChrome(tester, pager);

      await tester.tap(find.byTooltip('Bookmark this page'));
      expect(annotations.items.single.segmentId, 'second');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final mode in [PageTurnMode.curl, PageTurnMode.slide]) {
    testWidgets('bar ignores taps while a keyboard ${mode.name} turn lands', (
      tester,
    ) async {
      final annotations = await _openReader(
        tester,
        segments: _chapters,
        turnMode: mode,
        initialAnnotations: [_annotation('original', 'first')],
      );
      final pager = find.byType(CurlPageView);
      await _showChrome(tester, pager);
      final controller = tester.widget<CurlPageView>(pager).controller;
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(controller.page, 0);
      expect(controller.isTurning, isTrue);
      await tester.tap(find.byTooltip('Remove bookmark'));
      expect(annotations.items.single.id, 'original');
      await tester.pumpAndSettle();
      expect(controller.page, 1);
      await _showChrome(tester, pager);
      expect(find.byTooltip('Bookmark this page'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('bar ignores taps while a programmatic turn is in flight', (
    tester,
  ) async {
    final annotations = await _openReader(
      tester,
      segments: _chapters,
      turnMode: PageTurnMode.curl,
      initialAnnotations: [_annotation('original', 'first')],
    );
    final pager = find.byType(CurlPageView);
    await _showChrome(tester, pager);
    final controller = tester.widget<CurlPageView>(pager).controller;
    final turn = controller.animateToPage(1);
    await tester.pump();
    expect(controller.page, 0);
    expect(controller.effectivePage, 1);
    expect(controller.isUserInteracting, isFalse);
    await tester.tap(find.byTooltip('Remove bookmark'));
    expect(annotations.items.single.id, 'original');
    await tester.pumpAndSettle();
    await turn;
    expect(controller.page, 1);
    await _showChrome(tester, pager);
    expect(find.byTooltip('Bookmark this page'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'reopening the bar shows the new page bookmark on the first frame',
    (tester) async {
      await _openReader(
        tester,
        segments: _chapters,
        initialAnnotations: [_annotation('marked', 'second')],
      );
      final pager = find.byType(CurlPageView);
      await _showChrome(tester, pager);
      expect(find.byTooltip('Bookmark this page'), findsOneWidget);
      final rect = tester.getRect(pager);
      // The header covers the page top while it shows (brief 40 C1).
      await tester.tapAt(Offset(rect.center.dx, rect.top + rect.height * 0.4));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderHeader), findsNothing);

      final controller = tester.widget<CurlPageView>(pager).controller;
      await controller.animateToPage(1, fromUser: true);
      await tester.pumpAndSettle();
      final hiddenRect = tester.getRect(pager);
      await tester.tapAt(Offset(hiddenRect.center.dx, hiddenRect.top + 2));
      await tester.pump();
      expect(find.byTooltip('Remove bookmark'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'spread bar removes every counted bookmark, including duplicates',
    (tester) async {
      final annotations = await _openReader(
        tester,
        segments: _chapters,
        size: const Size(1260, 820),
        settings: const ReaderSettings(twoPages: ReaderTwoPagesMode.always),
        wordsPerPage: 100,
        initialAnnotations: [
          _annotation('left', 'first'),
          _annotation('right-a', 'second'),
          _annotation('right-b', 'second'),
          _annotation('off-spread', 'third'),
          _annotation('highlight', 'first', kind: AnnotationKind.highlight),
        ],
      );
      final pager = find.byType(CurlPageView);
      await _showChrome(tester, pager);
      expect(tester.widget<CurlPageView>(pager).spread, isTrue);
      await tester.tap(find.byTooltip('Remove bookmark'));
      await tester.pumpAndSettle();
      expect(annotations.items.map((mark) => mark.id), [
        'off-spread',
        'highlight',
      ]);
      expect(find.byTooltip('Bookmark this page'), findsOneWidget);

      await tester.tap(find.byTooltip('Bookmark this page'));
      await tester.pumpAndSettle();
      expect(annotations.items.last.segmentId, 'first');
      expect(annotations.items.last.paragraphIndex, 0);
      expect(find.byTooltip('Remove bookmark'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('scroll updates the button when a new paragraph starts in view', (
    tester,
  ) async {
    final longParagraph = List.filled(
      70,
      'The hours passed in silence.',
    ).join(' ');
    final annotations = await _openReader(
      tester,
      segments: [
        TextSegment(
          id: 'first',
          title: 'Chapter 1',
          text:
              '$longParagraph\n\nA new paragraph starts here.\n\n$longParagraph',
        ),
      ],
      settings: const ReaderSettings(scroll: true),
    );
    final scrollView = find.byType(CustomScrollView);
    await _showChrome(tester, scrollView);
    final scrollable = find
        .descendant(of: scrollView, matching: find.byType(Scrollable))
        .first;
    // Showing the controls can rebuild the scroll view: read it fresh.
    ScrollPosition position() =>
        tester.state<ScrollableState>(scrollable).position;
    position().jumpTo(200);
    await tester.pumpAndSettle();
    // Scrolling a quarter screen hid the controls (brief 40 C1).
    await _showChrome(tester, scrollView);

    await tester.tap(find.byTooltip('Bookmark this page'));
    await tester.pumpAndSettle();
    expect(annotations.items.single.paragraphIndex, 0);
    expect(find.byTooltip('Remove bookmark'), findsOneWidget);

    final aa = find.byTooltip('Reading settings');
    final settingsControl = tester.widget(aa);
    position().jumpTo(260);
    await tester.pump();
    expect(find.byTooltip('Remove bookmark'), findsOneWidget);
    expect(tester.widget(aa), same(settingsControl));

    final second = find.byKey(const ValueKey(('first', 'slot', 1)));
    await tester.scrollUntilVisible(second, 180, scrollable: scrollable);
    await tester.pumpAndSettle();
    final viewportTop = tester.getTopLeft(scrollView).dy;
    final secondOffset =
        position().pixels + tester.getTopLeft(second).dy - viewportTop - 80;
    position().jumpTo(200);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Remove bookmark'), findsOneWidget);
    position().jumpTo(secondOffset);
    await tester.pump();
    expect(tester.getTopLeft(second).dy, closeTo(viewportTop + 80, 1));
    expect(find.byTooltip('Bookmark this page'), findsOneWidget);
    await tester.tap(find.byTooltip('Bookmark this page'));
    await tester.pumpAndSettle();
    expect(annotations.items.map((mark) => mark.paragraphIndex), [0, 1]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a note crossing the viewport top does not count as its paragraph',
    (tester) async {
      final note = List.filled(
        105,
        'A long note about this passage.',
      ).join(' ');
      await _openReader(
        tester,
        segments: [_chapters.first],
        initialAnnotations: [
          _annotation('marked', 'first'),
          Annotation(
            id: 'long-note',
            segmentId: 'first',
            paragraphIndex: 0,
            kind: AnnotationKind.note,
            note: note,
            quote: _firstParagraph,
            createdAt: DateTime.utc(2026),
          ),
        ],
        settings: const ReaderSettings(scroll: true),
      );
      final viewport = find.byType(CustomScrollView);
      await _showChrome(tester, viewport);
      expect(find.byTooltip('Remove bookmark'), findsOneWidget);

      final scrollable = find
          .descendant(of: viewport, matching: find.byType(Scrollable))
          .first;
      final position = tester.state<ScrollableState>(scrollable).position;
      final noteText = find.text(note);
      final viewportTop = tester.getTopLeft(viewport).dy;
      position.jumpTo(
        position.pixels + tester.getTopLeft(noteText).dy - viewportTop + 40,
      );
      await tester.pumpAndSettle();
      await _showChrome(tester, viewport);

      final paragraph = find.descendant(
        of: viewport,
        matching: find.byType(SelectableText),
      );
      expect(tester.getBottomLeft(paragraph).dy, lessThan(viewportTop));
      expect(tester.getTopLeft(noteText).dy, lessThan(viewportTop));
      expect(tester.getBottomLeft(noteText).dy, greaterThan(viewportTop));
      expect(find.byTooltip('Bookmark this page'), findsOneWidget);
      expect(
        tester.widget<ReaderHeader>(find.byType(ReaderHeader)).onPageBookmark,
        isNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
