// Brief 40 C18: the theme's bookmark everywhere the reader shows one: the
// spine ribbon on a spread, the paragraph margin mark, and the top-bar
// button's filled state.
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';

import 'reader_test_support.dart';
import 'support/reader_host.dart';

const _fold = 420.0;
final _ribbon = find.byKey(const ValueKey<String>('reader-spine-ribbon'));
final _mark = find.byKey(const ValueKey<String>('paragraph-bookmark-mark'));

final _segments = [
  TextSegment(
    id: 'one',
    title: 'Chapter 1',
    text: [
      for (var i = 0; i < 40; i++)
        'Paragraph $i holds a few plain words that wrap across the page so '
            'the spread has text on both leaves.',
    ].join('\n\n'),
  ),
];

final _marks = [
  Annotation(
    id: 'bm-1',
    segmentId: 'one',
    paragraphIndex: 1,
    kind: AnnotationKind.bookmark,
    quote: 'Paragraph 1',
    createdAt: DateTime.utc(2026),
  ),
];

Widget _openFold(Widget reader) => Builder(
  builder: (context) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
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

const _customColors = CustomReaderThemeColors(
  page: Color(0xFFF4EFE6),
  text: Color(0xFF1F1A14),
  bookmarkTip: ReaderBookmarkTip.leaf,
  bookmarkColor: Color(0xFF2E4A7A),
  bookmarkFinish: ReaderBookmarkFinish.gilt,
);

ReaderSettings _settings(ReaderTheme theme) => ReaderSettings(
  theme: theme,
  customColors: theme == ReaderTheme.custom ? _customColors : null,
);

void main() {
  setUpAll(loadReaderTestFonts);

  for (final theme in [
    ReaderTheme.paper,
    ReaderTheme.sage,
    ReaderTheme.midnight,
    ReaderTheme.custom,
  ]) {
    final expected = _settings(theme).resolvePalette(Brightness.light).bookmark;

    testWidgets('${theme.label}: the spine ribbon and the margin mark are '
        '${expected.accessibilityDescription}', (tester) async {
      await openHostedReader(
        tester,
        segments: _segments,
        size: const Size(840, 900),
        settings: _settings(theme),
        initialAnnotations: _marks,
        wrap: _openFold,
      );
      expect(_ribbon, findsOneWidget);
      expect(tester.widget<ReaderBookmarkRibbon>(_ribbon).style, expected);
      expect(_mark, findsOneWidget);
      final mark = tester.widget<ReaderBookmarkRibbon>(_mark);
      expect(mark.style, expected);
      expect(mark.size, const Size(8, 13));
    });

    testWidgets('${theme.label}: the filled top-bar button keeps the system '
        'glyph in the bookmark colour', (tester) async {
      await openHostedReader(
        tester,
        segments: _segments,
        settings: _settings(theme).copyWith(twoPages: ReaderTwoPagesMode.never),
        initialAnnotations: _marks,
      );
      final glyph = find.descendant(
        of: find.byTooltip('Remove bookmark'),
        matching: find.byIcon(Icons.bookmark),
      );
      expect(glyph, findsOneWidget);
      expect(tester.widget<Icon>(glyph).color, expected.color);
    });
  }

  testWidgets('a bookmark row in All annotations draws the theme ribbon', (
    tester,
  ) async {
    await openHostedReader(
      tester,
      segments: _segments,
      settings: _settings(
        ReaderTheme.sage,
      ).copyWith(twoPages: ReaderTwoPagesMode.never),
      initialAnnotations: _marks,
    );
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All annotations'));
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: find.byType(ReaderBookmarkRibbon),
      matching: find.byType(ListTile),
    );
    expect(row, findsOneWidget);
    final ribbon = tester.widget<ReaderBookmarkRibbon>(
      find.descendant(of: row, matching: find.byType(ReaderBookmarkRibbon)),
    );
    expect(ribbon.style, ReaderBookmarkStyle.paleSage);
  });

  testWidgets('the margin mark keeps its "Bookmarked" label', (tester) async {
    final semantics = tester.ensureSemantics();
    await openHostedReader(
      tester,
      segments: _segments,
      initialAnnotations: _marks,
    );
    expect(
      find.descendant(of: find.bySemanticsLabel('Bookmarked'), matching: _mark),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('Increase Contrast draws the mark flat', (tester) async {
    await openHostedReader(
      tester,
      segments: _segments,
      initialAnnotations: _marks,
      wrap: (reader) => Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(highContrast: true),
          child: reader,
        ),
      ),
    );
    final painter =
        tester
                .widget<CustomPaint>(
                  find.descendant(
                    of: _mark,
                    matching: find.byType(CustomPaint),
                  ),
                )
                .painter!
            as ReaderBookmarkPainter;
    expect(painter.plain, isTrue);
    expect(painter.style.finish, ReaderBookmarkFinish.silk);
  });
}
