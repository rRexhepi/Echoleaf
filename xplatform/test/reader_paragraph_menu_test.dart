// Brief 40 C2 and C3: the paragraph menu's order and labels, and the
// paragraph Bookmark as a toggle.
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';

import 'reader_test_support.dart';
import 'support/reader_host.dart';

const _text = 'Every afternoon the children played in the garden.';

Annotation _mark(
  String id,
  AnnotationKind kind, {
  String? note,
  int paragraphIndex = 0,
  String segmentId = 'seg-1',
  String quote = _text,
}) => Annotation(
  id: id,
  segmentId: segmentId,
  paragraphIndex: paragraphIndex,
  kind: kind,
  quote: quote,
  note: note,
  createdAt: DateTime.utc(2026),
);

Widget _harness(ReaderParagraphRowTestHarness child) => MaterialApp(
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: SizedBox(width: 340, child: child),
      ),
    ),
  ),
);

Future<void> _openMenu(WidgetTester tester) async {
  await tester.longPress(find.byType(SelectableText));
  await tester.pumpAndSettle();
}

/// The menu rows' labels from top to bottom.
List<String> _menuLabels(WidgetTester tester, List<String> candidates) {
  final shown = [
    for (final label in candidates)
      if (find.text(label).evaluate().isNotEmpty) label,
  ];
  shown.sort(
    (a, b) => tester
        .getTopLeft(find.text(a))
        .dy
        .compareTo(tester.getTopLeft(find.text(b)).dy),
  );
  return shown;
}

const _allLabels = [
  'Play from Here',
  'Play from Here (Align Audio First)',
  'Highlight',
  'Remove Highlight',
  'Add Note…',
  'Bookmark',
  'Remove Bookmark',
  'Note: A thought',
  'View',
  'Delete',
  'Copy Paragraph',
];

void main() {
  group('C2 paragraph menu order', () {
    testWidgets('with an aligned audiobook: Play, Highlight, Add Note…, '
        'Bookmark, Copy Paragraph', (tester) async {
      final actions = <String>[];
      await tester.pumpWidget(
        _harness(
          ReaderParagraphRowTestHarness(
            text: _text,
            wordCount: 8,
            onAction: (type, {color, id}) => actions.add(type),
          ),
        ),
      );
      await _openMenu(tester);
      expect(_menuLabels(tester, _allLabels), [
        'Play from Here',
        'Highlight',
        'Add Note…',
        'Bookmark',
        'Copy Paragraph',
      ]);
      // The colors live inside the one Highlight entry.
      expect(find.bySemanticsLabel('Highlight Sage'), findsNothing);
      await tester.tap(find.text('Highlight'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Highlight Sage'));
      await tester.pumpAndSettle();
      expect(actions, ['highlight']);
    });

    testWidgets('no Play from Here without an audiobook', (tester) async {
      await tester.pumpWidget(
        _harness(
          const ReaderParagraphRowTestHarness(
            text: _text,
            wordCount: 8,
            hasAudio: false,
            hasAlignment: false,
          ),
        ),
      );
      await _openMenu(tester);
      expect(_menuLabels(tester, _allLabels), [
        'Highlight',
        'Add Note…',
        'Bookmark',
        'Copy Paragraph',
      ]);
    });

    testWidgets('with an audiobook but no sync, Play shows disabled', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final actions = <String>[];
      await tester.pumpWidget(
        _harness(
          ReaderParagraphRowTestHarness(
            text: _text,
            wordCount: 8,
            hasAlignment: false,
            onAction: (type, {color, id}) => actions.add(type),
          ),
        ),
      );
      await _openMenu(tester);
      const label = 'Play from Here (Align Audio First)';
      expect(_menuLabels(tester, _allLabels).first, label);
      expect(
        tester.getSemantics(find.bySemanticsLabel(label)),
        isNot(matchesSemantics(isEnabled: true, hasEnabledState: true)),
      );
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(actions, isEmpty, reason: 'disabled, as on Apple');
      expect(find.text(label), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a highlighted, bookmarked, annotated paragraph keeps one '
        'Highlight slot, then notes, Copy Paragraph last', (tester) async {
      final actions = <String>[];
      await tester.pumpWidget(
        _harness(
          ReaderParagraphRowTestHarness(
            text: _text,
            wordCount: 8,
            existingAnnotations: [
              _mark('hl', AnnotationKind.highlight),
              _mark('bm', AnnotationKind.bookmark),
              _mark('nt', AnnotationKind.note, note: 'A thought'),
            ],
            onAction: (type, {color, id}) =>
                actions.add(id == null ? type : '$type:$id'),
          ),
        ),
      );
      await _openMenu(tester);
      expect(_menuLabels(tester, _allLabels), [
        'Play from Here',
        'Highlight',
        'Add Note…',
        'Remove Bookmark',
        'Note: A thought',
        'Copy Paragraph',
      ]);

      await tester.tap(find.text('Highlight'));
      await tester.pumpAndSettle();
      expect(_menuLabels(tester, _allLabels), [
        'Play from Here',
        'Highlight',
        'Remove Highlight',
        'Add Note…',
        'Remove Bookmark',
        'Note: A thought',
        'Copy Paragraph',
      ]);

      await tester.tap(find.text('Note: A thought'));
      await tester.pumpAndSettle();
      expect(
        _menuLabels(tester, _allLabels).sublist(3),
        ['Remove Bookmark', 'Note: A thought', 'View', 'Delete', 'Copy Paragraph'],
      );
      await tester.tap(find.text('View'));
      await tester.pumpAndSettle();
      expect(actions, ['viewNote:nt']);
    });

    testWidgets('screen-reader actions follow the menu order', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        _harness(
          ReaderParagraphRowTestHarness(
            text: _text,
            wordCount: 8,
            wholeHighlight: _mark('hl', AnnotationKind.highlight),
            existingAnnotations: [
              _mark('hl', AnnotationKind.highlight),
              _mark('bm', AnnotationKind.bookmark),
              _mark('nt', AnnotationKind.note, note: 'A thought'),
            ],
          ),
        ),
      );
      await tester.pump();
      SemanticsNode? row;
      void visit(SemanticsNode node) {
        final ids = node.getSemanticsData().customSemanticsActionIds;
        if (ids != null && ids.isNotEmpty) row ??= node;
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      visit(
        tester.binding.renderViews.first.owner!.semanticsOwner!
            .rootSemanticsNode!,
      );
      final labels = [
        for (final id in row!.getSemanticsData().customSemanticsActionIds!)
          CustomSemanticsAction.getAction(id)!.label,
      ];
      expect(labels, [
        'Paragraph actions',
        'Select text',
        'Play from Here',
        'Highlight Sage',
        'Highlight Rose',
        'Highlight Slate',
        'Highlight Plum',
        'Remove Highlight',
        'Add Note…',
        'Remove Bookmark',
        'View Note: A thought',
        'Delete Note: A thought',
        'Copy Paragraph',
      ]);
      handle.dispose();
    });
  });

  SemanticsNode rowNode(WidgetTester tester) {
    SemanticsNode? row;
    void visit(SemanticsNode node) {
      final ids = node.getSemanticsData().customSemanticsActionIds;
      if (ids != null && ids.isNotEmpty) row ??= node;
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(
      tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!,
    );
    return row!;
  }

  List<String> actionLabels(WidgetTester tester) => [
    for (final id in rowNode(tester).getSemanticsData().customSemanticsActionIds!)
      CustomSemanticsAction.getAction(id)!.label!,
  ];

  testWidgets('without a sync, screen readers get no Play action', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _harness(
        const ReaderParagraphRowTestHarness(
          text: _text,
          wordCount: 8,
          hasAlignment: false,
        ),
      ),
    );
    await tester.pump();
    expect(actionLabels(tester).where((l) => l.startsWith('Play')), isEmpty);
    handle.dispose();
  });

  testWidgets('every note and highlight keeps its own screen-reader actions', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final actions = <String>[];
    Annotation range(String id) => Annotation(
      id: id,
      segmentId: 'seg-1',
      paragraphIndex: 0,
      kind: AnnotationKind.highlight,
      quote: 'children',
      quoteStart: 20,
      quoteEnd: 28,
      createdAt: DateTime.utc(2026),
    );
    await tester.pumpWidget(
      _harness(
        ReaderParagraphRowTestHarness(
          text: _text,
          wordCount: 8,
          existingAnnotations: [
            range('h1'),
            range('h2'),
            _mark('n1', AnnotationKind.note, note: 'Same thought'),
            _mark('n2', AnnotationKind.note, note: 'Same thought'),
          ],
          onAction: (type, {color, id}) => actions.add('$type:$id'),
        ),
      ),
    );
    await tester.pump();
    final labels = actionLabels(tester);
    expect(labels, containsAll([
      'Remove Highlight: “children”',
      'Remove Highlight: “children” (2)',
      'View Note: Same thought',
      'View Note: Same thought (2)',
      'Delete Note: Same thought',
      'Delete Note: Same thought (2)',
    ]));
    final node = rowNode(tester);
    final ids = node.getSemanticsData().customSemanticsActionIds!;
    int idOf(String label) =>
        ids.firstWhere((id) => CustomSemanticsAction.getAction(id)!.label == label);
    final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;
    owner.performAction(
      node.id,
      SemanticsAction.customAction,
      idOf('Delete Note: Same thought (2)'),
    );
    owner.performAction(
      node.id,
      SemanticsAction.customAction,
      idOf('Remove Highlight: “children” (2)'),
    );
    await tester.pump();
    expect(actions, ['remove:n2', 'remove:h2']);
    handle.dispose();
  });

  // A 400x420 screen with the paragraph at its top.
  const shortScreen = Size(400, 420);
  for (final opening in ['press and hold', 'right-click']) {
    testWidgets('on a short screen a full card is clamped fully on screen as '
        'it grows ($opening)', (tester) async {
      await _openMenuAt(
        tester,
        opening: opening,
        top: 8,
        screen: shortScreen,
        marks: [
          _mark('hl', AnnotationKind.highlight),
          for (var i = 0; i < 3; i++)
            _mark('n$i', AnnotationKind.note, note: 'Thought $i'),
        ],
      );
      _expectCardOnScreen(tester, shortScreen);
      await tester.tap(find.text('Highlight'));
      await tester.pumpAndSettle();
      _expectCardOnScreen(tester, shortScreen);
      await tester.tap(find.text('Note: Thought 2'));
      await tester.pumpAndSettle();
      _expectCardOnScreen(tester, shortScreen);
    });
  }

  testWidgets('on a short screen a selection menu with no room above opens '
      'below its paragraph and stays on screen as it grows', (tester) async {
    await _openMenuAt(
      tester,
      opening: 'press and hold',
      top: 8,
      screen: shortScreen,
      marks: [_mark('hl', AnnotationKind.highlight)],
    );
    final pressed = tester.getCenter(find.byType(SelectableText)).dy;
    expect(tester.getRect(_card).top, greaterThan(pressed));
    _expectCardOnScreen(tester, shortScreen);
    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    _expectCardOnScreen(tester, shortScreen);
  });

  testWidgets('a menu placed above its paragraph stays above as a submenu '
      'opens', (tester) async {
    const screen = Size(400, 900);
    await _openMenuAt(
      tester,
      opening: 'press and hold',
      top: 300,
      screen: screen,
      marks: [_mark('hl', AnnotationKind.highlight)],
    );
    final paragraph = tester.getRect(find.byType(SelectableText));
    final closed = tester.getRect(_card);
    // Above: it ends on the pressed line, its anchor.
    expect(closed.top, lessThan(paragraph.top));
    expect(closed.bottom, lessThan(paragraph.bottom));
    // Open, it no longer fits above its anchor but would below: it grows
    // upward against the screen top instead of jumping below the paragraph.
    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    final grown = tester.getRect(_card);
    expect(grown.height, greaterThan(closed.bottom - 16));
    expect(grown.top, lessThanOrEqualTo(closed.top));
    _expectCardOnScreen(tester, screen);
  });

  testWidgets('a selection menu decides its side again when its anchor '
      'moves', (tester) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final words = [for (var i = 0; i < 44; i++) 'word$i'];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.fromLTRB(24, 40, 24, 0),
            child: SizedBox(
              width: 340,
              child: ReaderParagraphRowTestHarness(
                text: words.join(' '),
                wordCount: words.length,
              ),
            ),
          ),
        ),
      ),
    );
    final paragraph = tester.getRect(find.byType(SelectableText));
    expect(paragraph.bottom, greaterThan(500));
    await tester.longPressAt(Offset(paragraph.center.dx, paragraph.bottom - 8));
    await tester.pumpAndSettle();
    EditableTextState editable() =>
        tester.state<EditableTextState>(find.byType(EditableText));
    final opened = editable().contextMenuAnchors;
    expect(tester.getRect(_card).bottom, closeTo(opened.primaryAnchor.dy, 1));

    // Shift+Up carries the selection's start up until the card no longer
    // fits above it: the card goes below the selection instead of being
    // clamped down over it.
    for (var line = 0; line < 30; line++) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
    }
    final moved = editable().contextMenuAnchors;
    final card = tester.getRect(_card);
    expect(moved.primaryAnchor.dy, lessThan(card.height + 16));
    expect(card.top, greaterThanOrEqualTo(moved.secondaryAnchor!.dy - 1));
    _expectCardOnScreen(tester, const Size(400, 900));
  });

  for (final opening in ['press and hold', 'right-click']) {
    testWidgets('a menu that grows near the screen bottom stays on screen '
        '($opening)', (tester) async {
      tester.view.physicalSize = const Size(400, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Spacer(),
                Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: SizedBox(
                  width: 340,
                  child: ReaderParagraphRowTestHarness(
                    text: _text,
                    wordCount: 8,
                    existingAnnotations: [
                      _mark('hl', AnnotationKind.highlight),
                      for (var i = 0; i < 3; i++)
                        _mark('n$i', AnnotationKind.note, note: 'Thought $i'),
                    ],
                  ),
                ),
              ),
              ],
            ),
          ),
        ),
      );
      expect(
        tester.getRect(find.byType(SelectableText)).bottom,
        greaterThan(600),
      );
      if (opening == 'press and hold') {
        await _openMenu(tester);
      } else {
        final click = await tester.startGesture(
          tester.getCenter(find.byType(SelectableText)),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await click.up();
        await tester.pumpAndSettle();
      }
      expect(find.text('Copy Paragraph'), findsOneWidget);
      Future<void> expectAllOnScreen() async {
        for (final label in ['Highlight', 'Bookmark', 'Copy Paragraph']) {
          final finder = find.text(label == 'Bookmark' ? 'Remove Bookmark' : label);
          if (label == 'Bookmark' && finder.evaluate().isEmpty) {
            expect(find.text('Bookmark'), findsOneWidget);
            continue;
          }
          final rect = tester.getRect(finder);
          expect(rect.bottom, lessThanOrEqualTo(700), reason: label);
          expect(rect.top, greaterThanOrEqualTo(0), reason: label);
        }
      }

      await expectAllOnScreen();
      await tester.tap(find.text('Highlight'));
      await tester.pumpAndSettle();
      await expectAllOnScreen();
      await tester.tap(find.text('Note: Thought 2'));
      await tester.pumpAndSettle();
      await expectAllOnScreen();
      expect(tester.getRect(find.text('Delete')).bottom, lessThanOrEqualTo(700));
    });
  }

  group('C3 paragraph Bookmark toggle', () {
    setUpAll(loadReaderTestFonts);

    const segments = [
      TextSegment(
        id: 'seg-1',
        title: 'Chapter 1',
        text: '$_text\n\nThe second paragraph stays.',
      ),
    ];

    testWidgets('Remove Bookmark drops every bookmark on the paragraph, '
        'duplicates included, and nothing else', (tester) async {
      final hosted = await openHostedReader(
        tester,
        segments: segments,
        initialAnnotations: [
          _mark('bm-a', AnnotationKind.bookmark),
          _mark('bm-b', AnnotationKind.bookmark),
          _mark(
            'bm-other',
            AnnotationKind.bookmark,
            paragraphIndex: 1,
            quote: 'The second paragraph stays.',
          ),
          _mark('nt', AnnotationKind.note, note: 'Keep me'),
        ],
      );
      await tester.longPress(find.byType(SelectableText).first);
      await tester.pumpAndSettle();
      expect(find.text('Remove Bookmark'), findsOneWidget);
      expect(find.text('Bookmark'), findsNothing);

      await tester.tap(find.text('Remove Bookmark'));
      await tester.pumpAndSettle();
      expect(
        hosted.annotations.items.map((a) => a.id),
        unorderedEquals(['bm-other', 'nt']),
      );

      await tester.longPress(find.byType(SelectableText).first);
      await tester.pumpAndSettle();
      expect(find.text('Bookmark'), findsOneWidget);
      expect(find.text('Remove Bookmark'), findsNothing);
      await tester.tap(find.text('Bookmark'));
      await tester.pumpAndSettle();
      expect(
        hosted.annotations.items
            .where((a) => a.kind == AnnotationKind.bookmark)
            .map((a) => a.paragraphIndex),
        unorderedEquals([0, 1]),
      );
    });

    testWidgets(
      'whitespace-collapsed and range-tagged bookmarks from another platform '
      'show Remove Bookmark in the paragraph menu and clear on removal',
      (tester) async {
        const spacedPara =
            'First   line with  extra spaces.\nSecond line of the same paragraph.';
        final hosted = await openHostedReader(
          tester,
          segments: const [
            TextSegment(
              id: 'seg-1',
              title: 'Chapter 1',
              text: '$spacedPara\n\nSecond paragraph stays.',
            ),
          ],
          initialAnnotations: [
            Annotation(
              id: 'bm-collapsed',
              segmentId: 'seg-1',
              paragraphIndex: 0,
              kind: AnnotationKind.bookmark,
              quote: 'First line with extra spaces. Second line of the same paragraph.',
              createdAt: DateTime.utc(2026, 12, 1),
            ),
            Annotation(
              id: 'bm-range',
              segmentId: 'seg-1',
              paragraphIndex: 0,
              kind: AnnotationKind.bookmark,
              quote: 'First line',
              quoteStart: 0,
              quoteEnd: 10,
              createdAt: DateTime.utc(2026, 12, 1),
            ),
          ],
        );

        // Header bookmark button is filled because both count on paragraph 0.
        expect(find.byTooltip('Remove bookmark'), findsOneWidget);
        // Margin mark on paragraph 0 is shown too.
        expect(find.bySemanticsLabel('Bookmarked'), findsOneWidget);

        await tester.longPress(find.byType(SelectableText).first);
        await tester.pumpAndSettle();
        expect(find.text('Remove Bookmark'), findsOneWidget);
        expect(find.text('Bookmark'), findsNothing);

        await tester.tap(find.text('Remove Bookmark'));
        await tester.pumpAndSettle();
        expect(
          hosted.annotations.items.where(
            (a) => a.kind == AnnotationKind.bookmark,
          ),
          isEmpty,
        );
        expect(find.byTooltip('Bookmark this page'), findsOneWidget);
      },
    );

    testWidgets(
      'range-tagged bookmark on chunk 0 is still removable from continuation chunk menu',
      (tester) async {
        final longPara = List.generate(
          12,
          (s) => 'sent${s.toString().padLeft(2, '0')} alpha beta gamma delta.',
        ).join(' ');
        final hosted = await openHostedReader(
          tester,
          segments: [
            TextSegment(id: 'seg-1', title: 'Chapter 1', text: longPara),
          ],
          wordsPerPage: 20,
          initialAnnotations: [
            Annotation(
              id: 'bm-head-range',
              segmentId: 'seg-1',
              paragraphIndex: 0,
              kind: AnnotationKind.bookmark,
              quote: 'sent00',
              quoteStart: 0,
              quoteEnd: 6,
              createdAt: DateTime.utc(2026, 12, 1),
            ),
          ],
        );

        // Turn to page 2 (continuation chunk of paragraph 0, past quoteEnd=6).
        final pagerRect = tester.getRect(find.byType(ReaderScreen));
        await tester.tapAt(Offset(pagerRect.right - 10, pagerRect.center.dy));
        await tester.pumpAndSettle();
        expect(find.textContaining('sent00'), findsNothing);
        expect(find.textContaining('sent05'), findsOneWidget);

        await tester.longPress(find.byType(SelectableText).first);
        await tester.pumpAndSettle();
        expect(find.text('Remove Bookmark'), findsOneWidget);
        expect(find.text('Bookmark'), findsNothing);

        await tester.tap(find.text('Remove Bookmark'));
        await tester.pumpAndSettle();
        expect(hosted.annotations.items, isEmpty);
      },
    );

    testWidgets('a highlight color picked on a highlighted paragraph changes '
        'its color instead of adding a second highlight', (tester) async {
      final hosted = await openHostedReader(
        tester,
        segments: segments,
        initialAnnotations: [_mark('hl', AnnotationKind.highlight)],
      );
      await tester.longPress(find.byType(SelectableText).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Highlight'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Highlight Plum'));
      await tester.pumpAndSettle();
      final highlights = hosted.annotations.items
          .where((a) => a.kind == AnnotationKind.highlight)
          .toList();
      expect(highlights.single.id, 'hl');
      expect(highlights.single.color, HighlightColor.plum);
    });
  });
}

final _card = find.byWidgetPredicate(
  (widget) => widget.runtimeType.toString() == '_ParagraphMenuCard',
);

void _expectCardOnScreen(WidgetTester tester, Size screen) {
  final card = tester.getRect(_card);
  expect(card.top, greaterThanOrEqualTo(0), reason: '$card');
  expect(card.bottom, lessThanOrEqualTo(screen.height), reason: '$card');
}

/// A paragraph [top] px down a [screen], carrying [marks], its menu opened
/// by [opening] ('press and hold' or 'right-click').
Future<void> _openMenuAt(
  WidgetTester tester, {
  required String opening,
  required double top,
  required Size screen,
  required List<Annotation> marks,
}) async {
  tester.view.physicalSize = screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_menuScreen(top: top, marks: marks));
  if (opening == 'press and hold') {
    await _openMenu(tester);
  } else {
    final click = await tester.startGesture(
      tester.getCenter(find.byType(SelectableText)),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await tester.pumpAndSettle();
  }
  expect(find.text('Copy Paragraph'), findsOneWidget);
}

/// A paragraph [top] px down the screen, carrying [marks].
Widget _menuScreen({required double top, required List<Annotation> marks}) =>
    MaterialApp(
      home: Scaffold(
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(height: top),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: SizedBox(
                width: 340,
                child: ReaderParagraphRowTestHarness(
                  text: _text,
                  wordCount: 8,
                  existingAnnotations: marks,
                ),
              ),
            ),
          ],
        ),
      ),
    );
