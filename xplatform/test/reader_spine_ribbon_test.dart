// Brief 40 C15: on an Android two-page spread the ribbon at the spine is the
// spread's bookmark, by the top-bar button's rule.
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';

import 'reader_test_support.dart';
import 'support/reader_host.dart';

const _fold = 420.0;
final _ribbon = find.byKey(const ValueKey<String>('reader-spine-ribbon'));

final _segments = [
  TextSegment(
    id: 'one',
    title: 'Chapter 1',
    text: [
      for (var i = 0; i < 60; i++)
        'Paragraph $i holds a few plain words that wrap across the page so '
            'the spread has text on both leaves.',
    ].join('\n\n'),
  ),
];

Annotation _bookmark(int paragraph, {String? id}) => Annotation(
  id: id ?? 'bm-$paragraph',
  segmentId: 'one',
  paragraphIndex: paragraph,
  kind: AnnotationKind.bookmark,
  quote: 'Paragraph $paragraph',
  createdAt: DateTime.utc(2026),
);

Widget Function(Widget) _openFold({bool reduceMotion = false}) =>
    (reader) => Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reduceMotion,
          displayFeatures: const [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(_fold, 0, 0, 900),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        ),
        child: reader,
      ),
    );

Future<HostedReader> _open(
  WidgetTester tester, {
  List<Annotation> marks = const [],
  TargetPlatform platform = TargetPlatform.android,
  bool reduceMotion = false,
}) => openHostedReader(
  tester,
  segments: _segments,
  size: const Size(840, 900),
  settings: const ReaderSettings(),
  platform: platform,
  initialAnnotations: marks,
  wrap: _openFold(reduceMotion: reduceMotion),
);

/// The paragraphs starting on the left and on the right leaf.
({List<int> left, List<int> right}) _leaves(WidgetTester tester) {
  final left = <int>[];
  final right = <int>[];
  for (final element in find.byType(SelectableText).evaluate()) {
    final text = (element.widget as SelectableText).textSpan!.toPlainText();
    final match = RegExp(r'^\D*Paragraph (\d+) holds').firstMatch(text);
    if (match == null) continue;
    final index = int.parse(match.group(1)!);
    (tester.getRect(find.byWidget(element.widget)).left < _fold ? left : right)
        .add(index);
  }
  return (left: left, right: right);
}

void main() {
  setUpAll(loadReaderTestFonts);
  group('follow-ups', ribbonFollowUps);

  testWidgets('no ribbon without a bookmark on the spread', (tester) async {
    await _open(tester, marks: [_bookmark(59)]);
    expect(_leaves(tester).right, isNotEmpty);
    expect(_ribbon, findsNothing);
  });

  testWidgets('a bookmark on the left leaf shows it at the spine', (
    tester,
  ) async {
    await _open(tester, marks: [_bookmark(1)]);
    expect(_leaves(tester).left, contains(1));
    expect(_ribbon, findsOneWidget);
    expect(tester.getCenter(_ribbon).dx, closeTo(_fold, 10));
  });

  testWidgets('C18: 18 dp wide on a zero-width fold, at least 8 dp clear of '
      'the text on both leaves', (tester) async {
    await _open(tester, marks: [_bookmark(1)]);
    final ribbon = tester.getRect(_ribbon);
    expect(ribbon.width, 18);
    expect(ribbon.center.dx, closeTo(_fold, 0.5));
    var leftText = double.negativeInfinity;
    var rightText = double.infinity;
    for (final element in find.byType(SelectableText).evaluate()) {
      final rect = tester.getRect(find.byWidget(element.widget));
      if (rect.left < _fold) {
        leftText = math.max(leftText, rect.right);
      } else {
        rightText = math.min(rightText, rect.left);
      }
    }
    expect(leftText.isFinite, isTrue);
    expect(rightText.isFinite, isTrue);
    expect(ribbon.left - leftText, greaterThanOrEqualTo(8));
    expect(rightText - ribbon.right, greaterThanOrEqualTo(8));
  });

  group('C18: clear of the margin marks', () {
    const narrowFold = 350.0;
    final mark = find.byKey(const ValueKey<String>('paragraph-bookmark-mark'));

    Future<void> openNarrow(
      WidgetTester tester, {
      List<Annotation> marks = const [],
      TextDirection direction = TextDirection.ltr,
      double fold = narrowFold,
      ReaderMargins margins = ReaderMargins.narrow,
    }) => openHostedReader(
      tester,
      segments: _segments,
      size: Size(fold * 2, 900),
      settings: ReaderSettings(margins: margins),
      initialAnnotations: marks,
      wrap: (reader) => Builder(
        builder: (context) => Directionality(
          textDirection: direction,
          child: MediaQuery(
            data: MediaQuery.of(context).copyWith(
              displayFeatures: [
                ui.DisplayFeature(
                  bounds: Rect.fromLTWH(fold, 0, 0, 900),
                  type: ui.DisplayFeatureType.fold,
                  state: ui.DisplayFeatureState.postureFlat,
                ),
              ],
            ),
            child: reader,
          ),
        ),
      ),
    );

    /// Every paragraph that starts on [side] of the fold, by its index.
    List<int> startsOn(
      WidgetTester tester, {
      required bool right,
      double fold = narrowFold,
    }) => [
      for (final element in find.byType(SelectableText).evaluate())
        if (RegExp(r'^\D*Paragraph (\d+) holds').firstMatch(
              (element.widget as SelectableText).textSpan!.toPlainText(),
            )
            case final match?)
          if ((tester.getRect(find.byWidget(element.widget)).left >= fold) ==
              right)
            int.parse(match.group(1)!),
    ];

    /// The ribbon never covers a mark, and keeps 8 dp clear of it unless
    /// it is already at its 8 dp floor.
    void expectClear(WidgetTester tester, {required double width}) {
      final ribbon = tester.getRect(_ribbon);
      expect(ribbon.width, width);
      for (final element in mark.evaluate()) {
        final markRect = tester.getRect(find.byWidget(element.widget));
        final gap = markRect.left >= ribbon.right
            ? markRect.left - ribbon.right
            : ribbon.left - markRect.right;
        final reason = 'ribbon $ribbon, mark $markRect';
        expect(gap, greaterThan(0), reason: reason);
        if (ribbon.width > 8) {
          expect(gap, greaterThanOrEqualTo(8), reason: reason);
        }
      }
    }

    testWidgets('default margins on the Duo spread: still 18 dp, 8 dp clear '
        'of the right leaf\'s marks', (tester) async {
      await openNarrow(tester, fold: _fold, margins: ReaderMargins.normal);
      final right = startsOn(tester, right: true, fold: _fold);
      expect(right, isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await openNarrow(
        tester,
        fold: _fold,
        margins: ReaderMargins.normal,
        marks: [for (final p in right) _bookmark(p, id: 'bm-r$p')],
      );
      expect(mark, findsWidgets);
      expectClear(tester, width: 18);
    });

    testWidgets('a 700 wide spread with Narrow margins keeps the ribbon off '
        'the right leaf\'s marks', (tester) async {
      await openNarrow(tester);
      final right = startsOn(tester, right: true);
      expect(right, isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await openNarrow(
        tester,
        marks: [for (final p in right) _bookmark(p, id: 'bm-r$p')],
      );
      expect(mark, findsWidgets);
      expect(_ribbon, findsOneWidget);
      // The marks start 5 dp past the spine, so the ribbon is at its floor.
      expectClear(tester, width: 8);
    });

    testWidgets('right to left, it keeps off the left leaf\'s marks', (
      tester,
    ) async {
      await openNarrow(tester, direction: TextDirection.rtl);
      final left = startsOn(tester, right: false);
      expect(left, isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await openNarrow(
        tester,
        direction: TextDirection.rtl,
        marks: [for (final p in left) _bookmark(p, id: 'bm-l$p')],
      );
      expect(mark, findsWidgets);
      expect(
        mark.evaluate().any(
          (e) => tester.getRect(find.byWidget(e.widget)).right <= narrowFold,
        ),
        isTrue,
        reason: 'a mark sits on the left leaf',
      );
      expectClear(tester, width: 8);
    });
  });

  testWidgets('a bookmark on the right leaf shows it too', (tester) async {
    await _open(tester);
    final right = _leaves(tester).right;
    expect(right, isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await _open(tester, marks: [_bookmark(right.last)]);
    expect(_ribbon, findsOneWidget);
  });

  testWidgets('it drops in on add and lifts out on remove, from the button', (
    tester,
  ) async {
    await _open(tester);
    expect(_ribbon, findsNothing);
    await tester.tap(find.byTooltip('Bookmark this page'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final midTop = tester.getRect(_ribbon).top;
    await tester.pumpAndSettle();
    final restTop = tester.getRect(_ribbon).top;
    expect(midTop, lessThan(restTop), reason: 'drops in from above');

    await tester.tap(find.byTooltip('Remove bookmark'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(_ribbon, findsOneWidget, reason: 'still lifting out');
    await tester.pumpAndSettle();
    expect(_ribbon, findsNothing);
  });

  testWidgets('with animations off it just appears and goes', (tester) async {
    await _open(tester, reduceMotion: true);
    await tester.tap(find.byTooltip('Bookmark this page'));
    await tester.pump();
    await tester.pump();
    final top = tester.getRect(_ribbon).top;
    await tester.pumpAndSettle();
    expect(tester.getRect(_ribbon).top, top);
    await tester.tap(find.byTooltip('Remove bookmark'));
    await tester.pump();
    await tester.pump();
    expect(_ribbon, findsNothing);
  });

  testWidgets('display only: hidden from TalkBack, a tap on it removes '
      'nothing', (tester) async {
    final handle = tester.ensureSemantics();
    final hosted = await _open(tester, marks: [_bookmark(1)]);
    expect(_ribbon, findsOneWidget);
    expect(
      tester.getSemantics(_ribbon),
      isNot(matchesSemantics(label: 'Bookmark')),
    );
    final nodes = <SemanticsNode>[];
    void visit(SemanticsNode node) {
      final rect = node.transform == null
          ? node.rect
          : MatrixUtils.transformRect(node.transform!, node.rect);
      if (rect.width < 30 && rect.overlaps(tester.getRect(_ribbon))) {
        nodes.add(node);
      }
      node.visitChildren((child) {
        visit(child);
        return true;
      });
    }

    visit(
      tester
          .binding
          .renderViews
          .first
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!,
    );
    expect(nodes, isEmpty);
    expect(
      find.ancestor(of: _ribbon, matching: find.byType(ExcludeSemantics)),
      findsWidgets,
    );
    expect(
      find.descendant(
        of: find.byType(Semantics),
        matching: find.bySemanticsLabel(RegExp('ribbon', caseSensitive: false)),
      ),
      findsNothing,
    );
    await tester.tapAt(tester.getCenter(_ribbon));
    await tester.pumpAndSettle();
    expect(hosted.annotations.items, hasLength(1));
    handle.dispose();
  });

  testWidgets('desktop spreads and single pages have no ribbon', (
    tester,
  ) async {
    await _open(tester, marks: [_bookmark(1)], platform: TargetPlatform.linux);
    expect(_ribbon, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await openHostedReader(
      tester,
      segments: _segments,
      initialAnnotations: [_bookmark(0)],
    );
    expect(_ribbon, findsNothing);
  });
}

void ribbonFollowUps() {
  testWidgets('an Android spread without a fold has no ribbon', (tester) async {
    await openHostedReader(
      tester,
      segments: _segments,
      size: const Size(1600, 1000),
      settings: const ReaderSettings(twoPages: ReaderTwoPagesMode.always),
      initialAnnotations: [_bookmark(1)],
    );
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).spread,
      isTrue,
    );
    expect(_ribbon, findsNothing);
  });

  testWidgets('a spread over a horizontal fold has no ribbon', (tester) async {
    await openHostedReader(
      tester,
      segments: _segments,
      size: const Size(1600, 1000),
      settings: const ReaderSettings(twoPages: ReaderTwoPagesMode.always),
      initialAnnotations: [_bookmark(1)],
      wrap: (reader) => Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            displayFeatures: const [
              ui.DisplayFeature(
                bounds: Rect.fromLTWH(0, 500, 1600, 0),
                type: ui.DisplayFeatureType.fold,
                state: ui.DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: reader,
        ),
      ),
    );
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).spread,
      isTrue,
    );
    expect(_ribbon, findsNothing);
  });

  testWidgets('turning onto a bookmarked spread shows the ribbon without '
      'dropping it in', (tester) async {
    await _open(tester);
    final right = _leaves(tester).right;
    await tester.pumpWidget(const SizedBox.shrink());
    // A bookmark on the second spread only.
    await _open(tester, marks: [_bookmark(right.last + 6)]);
    expect(_ribbon, findsNothing);
    final controller = tester
        .widget<CurlPageView>(find.byType(CurlPageView))
        .controller;
    await controller.animateToPage(2, fromUser: true);
    await tester.pump();
    await tester.pump();
    expect(_leaves(tester).left.contains(right.last + 6) ||
        _leaves(tester).right.contains(right.last + 6), isTrue);
    final first = tester.getRect(_ribbon).top;
    await tester.pumpAndSettle();
    expect(tester.getRect(_ribbon).top, first, reason: 'no drop on a turn');
  });

  testWidgets('the ribbon hangs below the title bar while the controls show', (
    tester,
  ) async {
    await _open(tester, marks: [_bookmark(1)]);
    final header = tester.getRect(find.byType(ReaderHeader));
    expect(tester.getRect(_ribbon).top, header.bottom);
    final page = tester.getRect(find.byType(CurlPageView));
    await tester.tapAt(Offset(page.center.dx, page.top + page.height * 0.45));
    await tester.pumpAndSettle();
    expect(find.byType(ReaderHeader), findsNothing);
    expect(tester.getRect(_ribbon).top, page.top);
  });
}
