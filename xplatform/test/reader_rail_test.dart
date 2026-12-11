// Brief 40 C6 (rail tooltips, kind icons in the bookmarks list) and C11's
// reader half (the rail's ⋯ holds a Settings item).
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/theme.dart';

import 'reader_test_support.dart';
import 'support/reader_host.dart';
import 'support/temp_dir.dart';

const _segments = [
  TextSegment(
    id: 'one',
    title: 'Chapter 1',
    text: 'The first paragraph.\n\nThe second paragraph.',
  ),
  TextSegment(id: 'two', title: 'Chapter 2', text: 'Later on.'),
];

Annotation _mark(String id, AnnotationKind kind, {String? note}) => Annotation(
  id: id,
  segmentId: 'one',
  paragraphIndex: 0,
  kind: kind,
  quote: 'The first paragraph.',
  note: note,
  color: HighlightColor.sage,
  createdAt: DateTime.utc(2026, 1, id.length),
);

Future<AnnotationStore> _loadedAnnotations(
  WidgetTester tester,
  StoredBook book,
  List<Annotation> marks,
) async {
  final directory = Directory.systemTemp.createTempSync('echoleaf-rail-');
  addTearDown(() => deleteTempDirBestEffort(directory));
  final storage = HostStorage(directory);
  final store = AnnotationStore(
    storage: storage,
    book: book,
    writeJsonOverride: (file, value) async =>
        file.writeAsStringSync(jsonEncode(value)),
  );
  await tester.runAsync(() async {
    final file = await AnnotationStore.annotationsFileFor(storage, book.id);
    file.writeAsStringSync(jsonEncode([for (final m in marks) m.toJson()]));
    await store.load();
  });
  return store;
}

Future<void> _pumpRail(
  WidgetTester tester, {
  required AnnotationStore annotations,
  required StoredBook book,
  required bool expanded,
  ReaderSidebarTab tab = ReaderSidebarTab.chapters,
  ReaderPalette? palette,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildTheme(Brightness.light),
    home: Scaffold(
      body: SizedBox(
        width: expanded ? 300 : 64,
        height: 600,
        child: ReaderChapterRail(
          palette: palette,
          book: book,
          annotations: annotations,
          currentSegmentIndex: 0,
          tab: tab,
          expanded: expanded,
          onTabChange: (_) {},
          onTabAndExpand: (_) {},
          onCollapse: () {},
          onExpand: () {},
          onPickChapter: (_) {},
          onJumpToAnnotation: (_) {},
          onSettings: () {},
          expandedWidth: 300,
          showCollapseButton: false,
        ),
      ),
    ),
  ),
);

void main() {
  final book = StoredBook(
    id: 'rail-book',
    title: 'Rail Book',
    author: 'Test',
    segments: _segments,
    addedAt: DateTime.utc(2026),
  );

  testWidgets('C6: every collapsed rail icon names itself in a tooltip', (
    tester,
  ) async {
    final annotations = await _loadedAnnotations(tester, book, const []);
    await _pumpRail(
      tester,
      annotations: annotations,
      book: book,
      expanded: false,
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    for (final label in [
      ...ReaderSidebarTab.values.map((t) => t.label),
      'Reader options',
    ]) {
      expect(find.byTooltip(label), findsOneWidget, reason: label);
      await mouse.moveTo(tester.getCenter(find.byTooltip(label)));
      await tester.pump(const Duration(seconds: 2));
      expect(
        find.descendant(of: find.byType(Overlay), matching: find.text(label)),
        findsOneWidget,
        reason: '$label shows on hover',
      );
      await mouse.moveTo(const Offset(400, 590));
      await tester.pumpAndSettle();
    }
    // The ⋯ replaces the gear (C11).
    expect(find.byIcon(Icons.more_horiz), findsOneWidget);
    expect(find.byIcon(Icons.settings_outlined), findsNothing);
  });

  testWidgets('C6: bookmarks list entries show their kind', (tester) async {
    final annotations = await _loadedAnnotations(tester, book, [
      _mark('b', AnnotationKind.bookmark),
      _mark('hh', AnnotationKind.highlight),
    ]);
    await _pumpRail(
      tester,
      annotations: annotations,
      book: book,
      expanded: true,
      tab: ReaderSidebarTab.bookmarks,
    );
    await tester.pumpAndSettle();
    final bookmarkIcon = find.byKey(const ValueKey('annotation-kind-b'));
    final highlightIcon = find.byKey(const ValueKey('annotation-kind-hh'));
    // Parchment's bookmark, drawn (brief 40 C18).
    final ribbon = tester.widget<ReaderBookmarkRibbon>(
      find.descendant(
        of: bookmarkIcon,
        matching: find.byType(ReaderBookmarkRibbon),
      ),
    );
    expect(ribbon.style.tip, ReaderBookmarkTip.forked);
    expect(ribbon.style.color, const Color(0xFF8E2F2A));
    expect(ribbon.style.finish, ReaderBookmarkFinish.silk);
    final swatch = tester.widget<Container>(
      find.descendant(of: highlightIcon, matching: find.byType(Container)),
    );
    expect(
      (swatch.decoration! as BoxDecoration).color,
      HighlightColor.sage.swatch,
    );
    expect(find.bySemanticsLabel(RegExp('^Bookmark')), findsWidgets);
    expect(find.bySemanticsLabel(RegExp('Highlight')), findsWidgets);
  });

  testWidgets('C18: a bookmark entry draws its rail theme\'s ribbon', (
    tester,
  ) async {
    final annotations = await _loadedAnnotations(tester, book, [
      _mark('b', AnnotationKind.bookmark),
    ]);
    await _pumpRail(
      tester,
      annotations: annotations,
      book: book,
      expanded: true,
      tab: ReaderSidebarTab.bookmarks,
      palette: ReaderPalette.sage,
    );
    await tester.pumpAndSettle();
    final ribbon = tester.widget<ReaderBookmarkRibbon>(
      find.descendant(
        of: find.byKey(const ValueKey('annotation-kind-b')),
        matching: find.byType(ReaderBookmarkRibbon),
      ),
    );
    // Pale Sage: Leaf, Forest #42603C, Silk, on its own paper.
    expect(ribbon.style.tip, ReaderBookmarkTip.leaf);
    expect(ribbon.style.color, const Color(0xFF42603C));
    expect(ribbon.style.colorName, 'Forest');
    expect(ribbon.style.finish, ReaderBookmarkFinish.silk);
    expect(ribbon.style.paper, const Color(0xFFE0EADB));
    expect(ribbon.size, const Size(5, 8));
  });

  testWidgets('C11: the rail ⋯ holds Settings, which opens app Settings', (
    tester,
  ) async {
    await loadReaderTestFonts();
    var opened = 0;
    await openHostedReader(
      tester,
      segments: _segments,
      size: const Size(1280, 820),
      platform: TargetPlatform.linux,
      onOpenSettings: () => opened++,
    );
    if (find.byTooltip('Reader options').evaluate().isEmpty) {
      final rect = tester.getRect(find.byType(CurlPageView));
      await tester.tapAt(rect.center);
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byTooltip('Reader options'));
    await tester.pumpAndSettle();
    expect(find.text('Reading settings (Aa)'), findsOneWidget);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.text('Reading settings (Aa)'), findsNothing);
  });
}
