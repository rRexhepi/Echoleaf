// Brief 40 C17 on Flutter: on an Android two-page spread the space from the
// text box to the floating player capsule equals the space above the text.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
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
}) => computePageColumnGeometry(
  viewportWidth: 840,
  viewportHeight: height,
  spread: true,
  marginFraction: 0.08,
  avgCharWidth: 8.5,
  bottomReservedInset: reserved,
  equalSpreadInsets: android,
  capsuleTopGap: _capsuleTopGap,
);

void main() {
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
  });

  testWidgets('on an open Fold spread both leaves start level and end at '
      'least the top inset above the capsule', (tester) async {
    await loadReaderTestFonts();
    final player = FakeReaderPlayer();
    addTearDown(player.dispose);
    await openHostedReader(
      tester,
      segments: [
        TextSegment(
          id: 'one',
          title: 'Chapter 1',
          // One long paragraph, so the leftover below the last line is less
          // than one line.
          text: [for (var i = 0; i < 900; i++) 'word$i'].join(' '),
        ),
      ],
      // At this height the leftover is within 4 px of a line, so the old
      // 12 px bottom inset would fit one more line and end it 21 px above
      // the capsule, under the 24 px top inset.
      size: const Size(840, 872),
      settings: const ReaderSettings(),
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      wrap: (reader) => Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            displayFeatures: const [
              ui.DisplayFeature(
                bounds: Rect.fromLTWH(420, 0, 0, 872),
                type: ui.DisplayFeatureType.fold,
                state: ui.DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: reader,
        ),
      ),
    );
    final pager = find.byType(CurlPageView);
    // Past the chapter opening, then the controls hide by themselves.
    await tester.widget<CurlPageView>(pager).controller.animateToPage(
      2,
      fromUser: true,
    );
    await tester.pumpAndSettle();
    player.setPosition(const Duration(seconds: 1));
    await player.play();
    await tester.pumpAndSettle();
    final capsule = find.byKey(const ValueKey('reader-floating-audio-pill'));
    expect(capsule, findsOneWidget);

    final page = tester.getRect(pager);
    final left = <Rect>[];
    final right = <Rect>[];
    for (final element in find.byType(SelectableText).evaluate()) {
      final rect = tester.getRect(find.byWidget(element.widget));
      (rect.left < 420 ? left : right).add(rect);
    }
    double top(List<Rect> rects) =>
        rects.map((r) => r.top).reduce((a, b) => a < b ? a : b);
    double bottom(List<Rect> rects) =>
        rects.map((r) => r.bottom).reduce((a, b) => a > b ? a : b);
    expect(top(left), top(right));
    final topInset = top(left) - page.top;
    final capsuleTop = tester.getRect(capsule).top;
    for (final leaf in [left, right]) {
      expect(capsuleTop - bottom(leaf), greaterThanOrEqualTo(topInset - 0.5));
    }
  });
}
