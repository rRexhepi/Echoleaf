// Brief 40 C17 on Flutter: on an Android two-page spread with a hinge or fold
// the space from the text box to the floating player capsule equals the
// space above the text, and the box's room past its whole lines is split
// evenly above and below the text.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/reader_layout.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';

import 'reader_test_support.dart';
import 'support/fake_reader_player.dart';
import 'support/reader_host.dart';

/// The reserved strip's gap above the capsule (`_kFloatingAudioTopGap`).
const _capsuleTopGap = 8.0;

PageColumnGeometry _spread({
  double reserved = 0,
  bool android = true,
  double height = 820,
  double lineHeight = 0,
}) => computePageColumnGeometry(
  viewportWidth: 840,
  viewportHeight: height,
  spread: true,
  marginFraction: 0.08,
  avgCharWidth: 8.5,
  bottomReservedInset: reserved,
  equalSpreadInsets: android,
  capsuleTopGap: _capsuleTopGap,
  bodyLineHeight: lineHeight,
  layoutRoundingGuard: 0.5,
);

void main() {
  setUpAll(loadReaderTestFonts);

  group('the text box on an Android spread', () {
    test('with the capsule: the gap above it equals the top inset', () {
      for (final height in [820.0, 600.0]) {
        final geometry = _spread(reserved: 70, height: height);
        expect(
          geometry.bottomPadding + _capsuleTopGap,
          geometry.topPadding,
          reason: 'height $height',
        );
        expect(
          geometry.contentHeight,
          height - 70 - geometry.topPadding - geometry.bottomPadding,
        );
      }
    });

    test('without it: the gap above the progress footer equals the top '
        'inset', () {
      final geometry = _spread();
      expect(geometry.bottomPadding, geometry.topPadding);
    });

    test('desktop spreads and single pages keep their insets', () {
      expect(_spread(reserved: 70, android: false).bottomPadding, 12);
      final single = computePageColumnGeometry(
        viewportWidth: 412,
        viewportHeight: 820,
        spread: false,
        marginFraction: 0.08,
        avgCharWidth: 8.5,
        bottomReservedInset: 70,
        equalSpreadInsets: true,
        capsuleTopGap: _capsuleTopGap,
      );
      expect(single.bottomPadding, 12);
    });

    test('the room past whole lines is split above and below', () {
      final plain = _spread(reserved: 70);
      final split = _spread(reserved: 70, lineHeight: 30);
      // 820 - 24 - 16 - 70 = 710 px of box, 709.5 past the guard: 23 lines
      // of 30 px and 19.5 px over, 9 px of it above the first line.
      expect(split.topPadding, plain.topPadding + 9);
      expect(split.contentHeight, plain.contentHeight - 9);
      expect(split.bottomPadding, plain.bottomPadding);
      expect(((split.contentHeight - 0.5) / 30).floor(), 23);
      expect(
        _spread(reserved: 70, android: false, lineHeight: 30).topPadding,
        24,
      );
    });
  });

  // One reader per test: the host keeps the first one it opened.
  group('on an open Fold spread', () {
    for (final audio in [true, false]) {
      testWidgets('a plain page has equal gaps above and below the text '
          '${audio ? 'with' : 'without'} the capsule', (tester) async {
        await _openSpread(tester, audio: audio);
        for (final page in [2, 4]) {
          await _turnTo(tester, page);
          final spread = _measure(tester);
          expect(spread.capsule, audio);
          for (final leaf in spread.leaves) {
            expect(
              (leaf.top - spread.top) - (spread.bottom - leaf.bottom),
              inInclusiveRange(-3, 3),
              reason: 'page $page, $spread',
            );
          }
        }
      });
    }

    testWidgets('the first line stays put across pages and leaves', (
      tester,
    ) async {
      await _openSpread(tester);
      final tops = <double>{};
      for (final page in [2, 4, 6]) {
        await _turnTo(tester, page);
        tops.addAll([for (final leaf in _measure(tester).leaves) leaf.top]);
      }
      expect(tops, hasLength(1));
    });

    testWidgets('a page short of whole lines keeps its shortfall below the '
        'text', (tester) async {
      // Paragraph spacing leaves a page short by anything under a line: the
      // first line starts where it does on every page and the room lost
      // stays at the bottom, unless its gaps can take it at 8 px or less
      // each (C17b, reader_spread_fill_test.dart).
      await _openSpread(
        tester,
        indent: false,
        text: [
          for (var p = 0; p < 40; p++)
            [for (var i = 0; i < 25 + 11 * (p % 4); i++) 'p${p}w$i'].join(' '),
        ].join('\n\n'),
      );
      final tops = <double>{};
      var shortLeaves = 0;
      for (final page in [2, 4, 6, 8]) {
        await _turnTo(tester, page);
        final spread = _measure(tester);
        for (final leaf in spread.leaves) {
          final above = leaf.top - spread.top;
          final below = spread.bottom - leaf.bottom;
          tops.add(leaf.top);
          expect(below, greaterThanOrEqualTo(above - 3), reason: 'page $page');
          if (below > above + 3) shortLeaves++;
        }
      }
      expect(tops, hasLength(1));
      expect(shortLeaves, greaterThan(0));

      // The chapter's opening page: the heading starts at that same line,
      // not lowered to share what its page is short.
      await _turnTo(tester, 0);
      final heading = tester.getRect(
        find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == '_ChapterOpeningHeader',
        ),
      );
      expect(heading.top, closeTo(tops.single, 1));
    });
  });

  // Only the Android spread with a hinge or fold, as the Duo's, evens the
  // insets: an Android spread without one and a desktop spread with or
  // without one keep the 12 px bottom inset, so at this height the last line
  // ends 21 px above the capsule, under the 24 px top inset.
  for (final (platform, fold) in [
    (TargetPlatform.android, false),
    (TargetPlatform.linux, true),
    (TargetPlatform.linux, false),
  ]) {
    testWidgets('a ${platform.name} spread ${fold ? 'with' : 'without'} a '
        'fold keeps its insets', (tester) async {
      await _openSpread(tester, platform: platform, fold: fold);
      await _turnTo(tester, 2);
      final spread = _measure(tester);
      // The right leaf: without a fold the left one can open lower, under
      // the chapter title.
      final leaf = spread.leaves.last;
      expect(leaf.top - spread.pageTop, closeTo(24, 1));
      expect(spread.bottom - leaf.bottom, lessThan(24));
    });
  }
}

typedef _Leaf = ({double top, double bottom});

/// The text of each leaf on the shown spread, the page's top, and the edge
/// the text box ends against: the capsule's top while it floats, else the
/// page's bottom (the progress footer's top).
typedef _Spread = ({
  List<_Leaf> leaves,
  bool capsule,
  double pageTop,
  double top,
  double bottom,
});

const _foldX = 420.0;

/// Opens one chapter on an 840x872 two-page spread. With [audio] it plays,
/// so the controls hide by themselves and the capsule floats.
Future<void> _openSpread(
  WidgetTester tester, {
  TargetPlatform platform = TargetPlatform.android,
  bool fold = true,
  bool audio = true,
  bool indent = true,
  // One long paragraph: no page is short of whole lines.
  String? text,
}) async {
  final player = FakeReaderPlayer();
  addTearDown(player.dispose);
  await openHostedReader(
    tester,
    segments: [
      TextSegment(
        id: 'one',
        title: 'Chapter 1',
        text: text ?? [for (var i = 0; i < 2400; i++) 'word$i'].join(' '),
      ),
    ],
    // At this height the box's room past its whole lines is within 4 px of
    // a line.
    size: const Size(840, 872),
    settings: ReaderSettings(
      twoPages: ReaderTwoPagesMode.always,
      indent: indent,
    ),
    platform: platform,
    player: audio ? player : null,
    audioPath: audio ? '/books/host/audiobook.m4a' : null,
    wrap: (reader) => Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          displayFeatures: [
            if (fold)
              const ui.DisplayFeature(
                bounds: Rect.fromLTWH(_foldX, 0, 0, 872),
                type: ui.DisplayFeatureType.fold,
                state: ui.DisplayFeatureState.postureFlat,
              ),
          ],
        ),
        child: reader,
      ),
    ),
  );
  if (audio) {
    player.setPosition(const Duration(seconds: 1));
    await player.play();
  }
  await tester.pumpAndSettle();
}

Future<void> _turnTo(WidgetTester tester, int page) async {
  await tester
      .widget<CurlPageView>(find.byType(CurlPageView))
      .controller
      .animateToPage(page, fromUser: true);
  await tester.pumpAndSettle();
}

_Spread _measure(WidgetTester tester) {
  final page = tester.getRect(find.byType(CurlPageView));
  final left = <Rect>[];
  final right = <Rect>[];
  // The laid-out lines of each leaf's text, not its box, which fills the
  // leaf whatever the text.
  for (final editable in tester.renderObjectList<RenderEditable>(
    find.descendant(
      of: find.byType(CurlPageView),
      matching: find.byWidgetPredicate(
        (widget) => widget.runtimeType.toString() == '_Editable',
      ),
    ),
  )) {
    final boxes = editable.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: editable.plainText.length),
    );
    if (boxes.isEmpty) continue;
    final rect = MatrixUtils.transformRect(
      editable.getTransformTo(null),
      boxes.map((box) => box.toRect()).reduce((a, b) => a.expandToInclude(b)),
    );
    (rect.left < _foldX ? left : right).add(rect);
  }
  _Leaf leaf(List<Rect> rects) => (
    top: rects.map((r) => r.top).reduce((a, b) => a < b ? a : b),
    bottom: rects.map((r) => r.bottom).reduce((a, b) => a > b ? a : b),
  );
  final capsule = find.byKey(const ValueKey('reader-floating-audio-pill'));
  return (
    leaves: [leaf(left), leaf(right)],
    capsule: capsule.evaluate().isNotEmpty,
    pageTop: page.top,
    top: page.top,
    bottom: capsule.evaluate().isEmpty
        ? page.bottom
        : tester.getRect(capsule).top,
  );
}
