import 'package:flutter/foundation.dart'
    show LicenseRegistry, debugDefaultTargetPlatformOverride;
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/reader/en_us_hyphenation_patterns.dart';
import 'package:ink_and_echo/reader/paragraph_typography.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';

List<({ReadAlongLayerPainter word, ReadAlongLayerPainter sentence})>
    _findReadAlongPainters(WidgetTester tester) {
  final out = <({ReadAlongLayerPainter word, ReadAlongLayerPainter sentence})>[];
  for (final cp in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    final bg = cp.painter;
    final fg = cp.foregroundPainter;
    if (bg is ReadAlongLayerPainter && fg is ReadAlongLayerPainter) {
      out.add((word: bg, sentence: fg));
    }
  }
  return out;
}

List<SoftHyphenOverlayPainter> _findSoftHyphenPainters(WidgetTester tester) {
  final out = <SoftHyphenOverlayPainter>[];
  for (final cp in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    final fg = cp.foregroundPainter;
    if (fg is SoftHyphenOverlayPainter) {
      out.add(fg);
    }
  }
  return out;
}

Widget _wrapHarness(
  Widget child, {
  double width = 340,
  Brightness brightness = Brightness.light,
}) =>
    MaterialApp(
      theme: brightness == Brightness.dark
          ? ThemeData.dark(useMaterial3: true)
          : ThemeData.light(useMaterial3: true),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    );

void main() {
  group('ParagraphTypography transforms and UTF-16 mappings', () {
    const baseStyle = TextStyle(fontSize: 18.0, height: 1.5);

    test('identity mode preserves source text and O(1) mapping', () {
      final typo = ParagraphTypography(
        'Every afternoon the children played.',
        style: baseStyle,
        justify: false,
        indent: false,
        dropCap: false,
      );
      expect(typo.isIdentityMapping, isTrue);
      expect(typo.textAlign, TextAlign.start);
      expect(typo.displayText, typo.sourceText);
      expect(typo.hasIndent, isFalse);
      expect(typo.hasDropCap, isFalse);
      expect(typo.hasSoftHyphens, isFalse);
      expect(typo.span.toPlainText(), typo.sourceText);
      expect(typo.sourceRangeToDisplay(6, 15), (start: 6, end: 15));
      expect(typo.displayRangeToSource(6, 15), (start: 6, end: 15));
      expect(typo.copySourceTextForDisplayRange(6, 15), 'afternoon');
    });

    test(
      'justify inserts offline English soft hyphens and preserves clean source copy',
      () {
        const source =
            'After the seven years were over he had said all that he had to say, '
            'for his conversation was limited, and he determined to return to his '
            'peach-trees in the spring-time.';
        final typo = ParagraphTypography(
          source,
          style: baseStyle,
          justify: true,
          indent: false,
          dropCap: false,
        );
        expect(typo.textAlign, TextAlign.justify);
        expect(typo.hasSoftHyphens, isTrue);
        expect(typo.displayText.contains(kSoftHyphenChar), isTrue);
        expect(typo.displayText.contains('-$kSoftHyphenChar'), isFalse);
        expect(typo.displayText.contains('$kSoftHyphenChar-'), isFalse);

        expect(
          typo.copySourceTextForDisplayRange(0, typo.displayText.length),
          source,
        );

        final wordRe = RegExp(r'\S+');
        for (final m in wordRe.allMatches(source)) {
          final dRange = typo.sourceRangeToDisplay(m.start, m.end);
          final back = typo.displayRangeToSource(dRange.start, dRange.end);
          expect(back, (start: m.start, end: m.end));
          expect(
            typo.copySourceTextForDisplayRange(dRange.start, dRange.end),
            source.substring(m.start, m.end),
          );
        }
      },
    );

    test(
      'indent prepends transparent indent placeholder without polluting copied text or word spans',
      () {
        const source = 'One day the Giant came back from his conversation.';
        final typo = ParagraphTypography(
          source,
          style: baseStyle,
          justify: true,
          indent: true,
          dropCap: false,
        );
        expect(typo.hasIndent, isTrue);
        expect(typo.displayText.startsWith(kIndentPlaceholderChar), isTrue);
        expect(typo.sourceToDisplayStart(0), 1);
        expect(typo.displayRangeToSource(0, 1), (start: 0, end: 0));
        expect(typo.copySourceTextForDisplayRange(0, 1), '');
        final oneDisplay = typo.sourceRangeToDisplay(0, 3);
        expect(oneDisplay, (start: 1, end: 4));
        expect(typo.displayRangeToSource(0, 4), (start: 0, end: 3));
        expect(typo.copySourceTextForDisplayRange(0, 4), 'One');
        expect(
          typo.copySourceTextForDisplayRange(0, typo.displayText.length),
          source,
        );
      },
    );

    test(
      'dropCap disables indent, styles opening glyph inline, and keeps exact offsets',
      () {
        const source = '“Every afternoon, internationalization happened.”';
        final typo = ParagraphTypography(
          source,
          style: baseStyle,
          justify: true,
          indent: true,
          dropCap: true,
          dropCapColor: const Color(0xFF8B5A2B),
        );
        expect(typo.hasDropCap, isTrue);
        expect(typo.hasIndent, isFalse);
        final children = typo.span.children!;
        expect(children.length, 2);
        final firstSpan = children.first as TextSpan;
        expect(firstSpan.text, '“E');
        expect(firstSpan.style!.fontSize, closeTo(18.0 * 2.4, 0.001));
        expect(firstSpan.style!.color, const Color(0xFF8B5A2B));
        expect(typo.span.toPlainText(), typo.displayText);
        expect(
          typo.copySourceTextForDisplayRange(0, typo.displayText.length),
          source,
        );
      },
    );

    test(
      'composeSpans preserves drop cap, indent, and soft hyphens under manual range highlights',
      () {
        const source = 'Every afternoon the children played in the garden.';
        final typo = ParagraphTypography(
          source,
          style: baseStyle,
          justify: true,
          indent: false,
          dropCap: true,
          dropCapColor: const Color(0xFF8B5A2B),
        );
        const hlColor = Color(0x668BC34A);
        final spans = typo.composeSpans(const [
          (start: 0, end: 11, color: hlColor),
        ]);
        final composed = TextSpan(style: baseStyle, children: spans);
        expect(composed.toPlainText(), typo.displayText);
        expect(spans.first.text, 'E');
        expect(spans.first.style!.fontSize, closeTo(18.0 * 2.4, 0.001));
        expect(spans.first.style!.backgroundColor, hlColor);
      },
    );

    test('TextPainter measures indent consistently in start and justify modes', () {
      const source =
          'One day the Giant came back to visit his friend the Cornish ogre '
          'and stayed with him for seven long years in the castle.';
      final startTypo = ParagraphTypography(
        source,
        style: baseStyle,
        justify: false,
        indent: true,
        dropCap: false,
      );
      final justifyTypo = ParagraphTypography(
        source,
        style: baseStyle,
        justify: true,
        indent: true,
        dropCap: false,
      );

      final tpStart = TextPainter(
        text: startTypo.span,
        textAlign: startTypo.textAlign,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 300);

      final tpJustify = TextPainter(
        text: justifyTypo.span,
        textAlign: justifyTypo.textAlign,
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 300);

      final xStart = tpStart
          .getBoxesForSelection(
            const TextSelection(baseOffset: 1, extentOffset: 2),
          )
          .first
          .left;
      final xJustify = tpJustify
          .getBoxesForSelection(
            const TextSelection(baseOffset: 1, extentOffset: 2),
          )
          .first
          .left;

      expect(xStart, greaterThan(15.0));
      expect(xJustify, closeTo(xStart, 4.0));

      tpStart.dispose();
      tpJustify.dispose();
    });
  });

  group('Read-along painting, descender-routed underline, palettes, and visible soft hyphens', () {
    testWidgets(
      'sentence underline is 2 logical px below baseline and skips descenders',
      (tester) async {
        // First sentence has no descenders; second sentence has multiple descenders.
        const noDescenders = 'The cat sat on the mat.';
        const withDescenders = 'Big dogs jump quickly, paying joy.';

        await tester.pumpWidget(
          _wrapHarness(
            const ReaderParagraphRowTestHarness(
              text: noDescenders,
              wordCount: 6,
              readAlongMode: ReadAlongMode.sentence,
              highlight: ReadAlongHighlight(
                segmentId: 'seg-1',
                wordIndex: 0,
                startWordIndex: 0,
                endWordIndex: 5,
              ),
              palette: ReaderPalette.paper,
            ),
            width: 520,
          ),
        );
        await tester.pump();

        expect(kReadAlongSentenceUnderlineWidth, 2.0);
        final plainPainter = _findReadAlongPainters(tester).single.sentence;
        final plainBox = tester.getSize(find.byType(SelectableText));
        final plainSegments =
            plainPainter.computeSentenceUnderlineSegments(plainBox);
        expect(plainSegments.length, 1);

        // Verify underline sits strictly below the line's baseline.
        final plainTp = TextPainter(
          text: plainPainter.typography.span,
          textAlign: plainPainter.typography.textAlign,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: plainBox.width - 3.0);
        final lineMetrics = plainTp.computeLineMetrics().single;
        expect(plainSegments.single.y, greaterThan(lineMetrics.baseline));
        expect(
          plainSegments.single.y,
          lessThanOrEqualTo(lineMetrics.baseline + lineMetrics.descent),
        );
        plainTp.dispose();

        // Now render a sentence with descenders (`g, j, p, q, y, ,`): underline
        // must split into multiple segments routed around the descender boxes.
        await tester.pumpWidget(
          _wrapHarness(
            const ReaderParagraphRowTestHarness(
              text: withDescenders,
              wordCount: 6,
              readAlongMode: ReadAlongMode.sentence,
              highlight: ReadAlongHighlight(
                segmentId: 'seg-1',
                wordIndex: 0,
                startWordIndex: 0,
                endWordIndex: 5,
              ),
              palette: ReaderPalette.dark,
            ),
            width: 760,
            brightness: Brightness.dark,
          ),
        );
        await tester.pump();

        final descPainter = _findReadAlongPainters(tester).single.sentence;
        final descBox = tester.getSize(find.byType(SelectableText));
        final descSegments =
            descPainter.computeSentenceUnderlineSegments(descBox);
        expect(descSegments.length, greaterThan(3));
        expect(descPainter.activePaintColor, ReaderPalette.dark.underline);
      },
    );

    testWidgets(
      'paints exact ReaderPalette word and underline tokens across all eleven concrete themes',
      (tester) async {
        const themes = [
          ReaderPalette.paper,
          ReaderPalette.white,
          ReaderPalette.sepia,
          ReaderPalette.sage,
          ReaderPalette.mist,
          ReaderPalette.blush,
          ReaderPalette.slate,
          ReaderPalette.midnight,
          ReaderPalette.amberNight,
          ReaderPalette.dark,
          ReaderPalette.black,
        ];

        for (final palette in themes) {
          await tester.pumpWidget(
            _wrapHarness(
              ReaderParagraphRowTestHarness(
                text: 'Soft green grass.',
                wordCount: 3,
                readAlongMode: ReadAlongMode.word,
                highlight: const ReadAlongHighlight(
                  segmentId: 'seg-1',
                  wordIndex: 1,
                  startWordIndex: 1,
                  endWordIndex: 1,
                ),
                palette: palette,
                justify: true,
                indent: true,
              ),
              brightness:
                  palette.isDark ? Brightness.dark : Brightness.light,
            ),
          );
          await tester.pump();

          final wordPainters = _findReadAlongPainters(tester).single;
          expect(wordPainters.word.activeHighlightedText, 'green');
          expect(wordPainters.word.activePaintColor, palette.word);
          expect(wordPainters.sentence.activeHighlightedText, isNull);

          await tester.pumpWidget(
            _wrapHarness(
              ReaderParagraphRowTestHarness(
                text: 'Soft green grass.',
                wordCount: 3,
                readAlongMode: ReadAlongMode.sentence,
                highlight: const ReadAlongHighlight(
                  segmentId: 'seg-1',
                  wordIndex: 1,
                  startWordIndex: 0,
                  endWordIndex: 2,
                ),
                palette: palette,
                justify: true,
                indent: true,
              ),
              brightness:
                  palette.isDark ? Brightness.dark : Brightness.light,
            ),
          );
          await tester.pump();

          final sentPainters = _findReadAlongPainters(tester).single;
          expect(sentPainters.sentence.activeHighlightedText, 'Soft green grass.');
          expect(sentPainters.sentence.activePaintColor, palette.underline);
          expect(sentPainters.word.activeHighlightedText, isNull);
        }
      },
    );

    testWidgets(
      'foreground word overlay activates over manual range highlight even with indent and soft hyphens',
      (tester) async {
        const source = 'His conversation was remarkably delightful.';
        await tester.pumpWidget(
          _wrapHarness(
            const ReaderParagraphRowTestHarness(
              text: source,
              wordCount: 5,
              readAlongMode: ReadAlongMode.word,
              highlight: ReadAlongHighlight(
                segmentId: 'seg-1',
                wordIndex: 1,
                startWordIndex: 1,
                endWordIndex: 1,
              ),
              rangeHighlights: [
                (start: 4, end: 16, color: HighlightColor.sage),
              ],
              palette: ReaderPalette.sepia,
              justify: true,
              indent: true,
            ),
          ),
        );
        await tester.pump();

        final painters = _findReadAlongPainters(tester).single;
        expect(painters.word.activeHighlightedText, isNull);
        expect(painters.sentence.isForegroundWordOverlayActive, isTrue);
        expect(painters.sentence.activeHighlightedText, 'conversation');
        expect(painters.sentence.activePaintColor, ReaderPalette.sepia.word);
        expect(painters.sentence.activeWordInkColor, isNull);
      },
    );

    testWidgets(
      'distinct custom wordInk paints opaque pill and recolored word glyphs in foreground even over overlapping manual highlights while keeping SelectableText identity intact',
      (tester) async {
        // Load real bundled Literata so active word glyph boxes have genuine
        // serif strokes and open counter space (unlike Flutter's solid-block
        // Ahem test font).
        await tester.runAsync(() async {
          final loader = FontLoader(ReaderFont.literata.family);
          final bytes = File(ReaderFont.literata.fontAssetPaths.first)
              .readAsBytesSync();
          loader.addFont(Future.value(ByteData.sublistView(bytes)));
          await loader.load();
        });

        for (final custom in const [
          CustomReaderThemeColors(
            page: Color(0xFFFFFFFF),
            text: Color(0xFF666666),
          ),
          CustomReaderThemeColors(
            page: Color(0xFF000000),
            text: Color(0xFF777777),
          ),
        ]) {
          final palette = custom.derivePalette();
          expect(palette.hasDistinctWordInk, isTrue);
          expect(
            readerContrastRatio(palette.wordInk, palette.word),
            greaterThanOrEqualTo(4.5),
          );

          // Cover both a non-overlapping manual highlight (`Soft`) AND a
          // manual highlight directly overlapping the active word (`green`).
          for (final rangeHighlights in const [
            [(start: 0, end: 4, color: HighlightColor.sage)],
            [(start: 5, end: 10, color: HighlightColor.sage)],
          ]) {
            await tester.pumpWidget(
              _wrapHarness(
                ReaderParagraphRowTestHarness(
                  text: 'Soft green grass.',
                  wordCount: 3,
                  readAlongMode: ReadAlongMode.word,
                  highlight: const ReadAlongHighlight(
                    segmentId: 'seg-1',
                    wordIndex: 1,
                    startWordIndex: 1,
                    endWordIndex: 1,
                  ),
                  rangeHighlights: rangeHighlights,
                  palette: palette,
                  bodyStyle: TextStyle(
                    fontFamily: ReaderFont.literata.family,
                    fontSize: 20,
                    height: 1.5,
                  ),
                  justify: false,
                  indent: false,
                ),
                brightness: palette.isDark ? Brightness.dark : Brightness.light,
              ),
            );
            await tester.pump();

            final selectableBefore =
                tester.element(find.byType(SelectableText));
            final painters = _findReadAlongPainters(tester).single;
            expect(painters.word.activeHighlightedText, isNull);
            expect(painters.sentence.isForegroundWordOverlayActive, isTrue);
            expect(painters.sentence.activeHighlightedText, 'green');
            expect(painters.sentence.activePaintColor, palette.word);
            expect(painters.sentence.activeWordInkColor, palette.wordInk);

            // Compute the exact glyph box of `green` (excluding the 2 px
            // rounded pill margins) so we verify both tint AND recolored
            // wordInk pixels inside the actual glyph bounds.
            final size = tester.getSize(find.byType(SelectableText));
            final layoutTp = TextPainter(
              text: painters.sentence.typography.span,
              textAlign: painters.sentence.typography.textAlign,
              textDirection: painters.sentence.textDirection,
              textScaler: painters.sentence.textScaler,
              locale: painters.sentence.locale,
              textHeightBehavior: painters.sentence.textHeightBehavior,
            )..layout(maxWidth: size.width);
            final activeSpan = painters.sentence.typography
                .sourceRangeToDisplay(5, 10);
            final glyphBoxes = layoutTp.getBoxesForSelection(
              TextSelection(
                baseOffset: activeSpan.start,
                extentOffset: activeSpan.end,
              ),
            );
            layoutTp.dispose();
            expect(glyphBoxes, isNotEmpty);

            final imgW = size.width.ceil().clamp(1, 2000);
            final imgH = size.height.ceil().clamp(1, 2000);
            final byteData = await tester.runAsync(() async {
              final recorder = ui.PictureRecorder();
              final canvas = Canvas(recorder);
              painters.sentence.paint(canvas, size);
              final picture = recorder.endRecording();
              final image = await picture.toImage(imgW, imgH);
              final data = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              picture.dispose();
              image.dispose();
              return data;
            });
            expect(byteData, isNotNull);

            final bytes = byteData!.buffer.asUint8List();
            final wordArgb = palette.word.toARGB32();
            final wordR = (wordArgb >> 16) & 0xFF;
            final wordG = (wordArgb >> 8) & 0xFF;
            final wordB = wordArgb & 0xFF;
            final inkArgb = palette.wordInk.toARGB32();
            final inkR = (inkArgb >> 16) & 0xFF;
            final inkG = (inkArgb >> 8) & 0xFF;
            final inkB = inkArgb & 0xFF;

            // Scan strictly INSIDE the active word's original glyph box
            // (inset by 1 px horizontally from box.left/right, avoiding the
            // outer 2 px pill margin).
            var sawWordTintInsideGlyphBox = false;
            var sawWordInkInsideGlyphBox = false;
            for (final box in glyphBoxes) {
              final x0 = (box.left + 1).floor().clamp(0, imgW - 1);
              final x1 = (box.right - 1).floor().clamp(x0, imgW - 1);
              final y0 = box.top.floor().clamp(0, imgH - 1);
              final y1 = (box.bottom - 1).floor().clamp(y0, imgH - 1);
              for (var y = y0; y <= y1; y++) {
                for (var x = x0; x <= x1; x++) {
                  final idx = (y * imgW + x) * 4;
                  final r = bytes[idx];
                  final g = bytes[idx + 1];
                  final b = bytes[idx + 2];
                  final a = bytes[idx + 3];
                  if (a < 250) continue;
                  if ((r - wordR).abs() <= 2 &&
                      (g - wordG).abs() <= 2 &&
                      (b - wordB).abs() <= 2) {
                    sawWordTintInsideGlyphBox = true;
                  }
                  if ((r - inkR).abs() <= 2 &&
                      (g - inkG).abs() <= 2 &&
                      (b - inkB).abs() <= 2) {
                    sawWordInkInsideGlyphBox = true;
                  }
                }
              }
            }
            expect(
              sawWordTintInsideGlyphBox,
              isTrue,
              reason:
                  'Expected opaque word tint inside glyph box for ${custom.toStorageString()} overlap=${rangeHighlights.first.start}',
            );
            expect(
              sawWordInkInsideGlyphBox,
              isTrue,
              reason:
                  'Expected recolored wordInk glyph pixels inside glyph box for ${custom.toStorageString()} overlap=${rangeHighlights.first.start}',
            );

            // Advancing to the next word preserves the SelectableText element.
            await tester.pumpWidget(
              _wrapHarness(
                ReaderParagraphRowTestHarness(
                  text: 'Soft green grass.',
                  wordCount: 3,
                  readAlongMode: ReadAlongMode.word,
                  highlight: const ReadAlongHighlight(
                    segmentId: 'seg-1',
                    wordIndex: 2,
                    startWordIndex: 2,
                    endWordIndex: 2,
                  ),
                  rangeHighlights: rangeHighlights,
                  palette: palette,
                  justify: false,
                  indent: false,
                ),
                brightness: palette.isDark ? Brightness.dark : Brightness.light,
              ),
            );
            await tester.pump();
            expect(
              identical(
                selectableBefore,
                tester.element(find.byType(SelectableText)),
              ),
              isTrue,
            );
          }
        }
      },
    );

    testWidgets(
      'visible line-end hyphen overlay paints only when a U+00AD boundary wraps across lines',
      (tester) async {
        const source = 'Short internationalization word.';

        // Narrow width forces "internationalization" to break at a soft hyphen.
        await tester.pumpWidget(
          _wrapHarness(
            const ReaderParagraphRowTestHarness(
              text: source,
              wordCount: 3,
              readAlongMode: ReadAlongMode.off,
              justify: true,
              indent: false,
            ),
            width: 190,
          ),
        );
        await tester.pump();

        final narrowPainter = _findSoftHyphenPainters(tester).single;
        final narrowSize = tester.getSize(find.byType(SelectableText));
        final narrowHyphens =
            narrowPainter.computeLineEndHyphenOffsets(narrowSize);
        expect(narrowHyphens, isNotEmpty);

        // Wide width keeps the whole sentence on one line -> zero hyphens.
        await tester.pumpWidget(
          _wrapHarness(
            const ReaderParagraphRowTestHarness(
              text: source,
              wordCount: 3,
              readAlongMode: ReadAlongMode.off,
              justify: true,
              indent: false,
            ),
            width: 800,
          ),
        );
        await tester.pump();

        final widePainter = _findSoftHyphenPainters(tester).single;
        final wideSize = tester.getSize(find.byType(SelectableText));
        final wideHyphens = widePainter.computeLineEndHyphenOffsets(wideSize);
        expect(wideHyphens, isEmpty);
      },
    );
  });

  group('Paragraph interactions, zero reserved width, desktop hover/right-click, touch selection, and accessibility', () {
    testWidgets(
      'reserves zero width for row button at rest and reveals floating hover trigger on desktop pointer hover',
      (tester) async {
        final actions = <String>[];
        await tester.pumpWidget(
          _wrapHarness(
            ReaderParagraphRowTestHarness(
              text: 'Every afternoon the children played in the Giant’s garden.',
              wordCount: 9,
              onAction: (type, {color, id}) => actions.add(type),
            ),
            width: 340,
          ),
        );
        await tester.pump();

        // No per-row `⋯` button visible at rest.
        expect(find.byIcon(Icons.more_horiz), findsNothing);
        // SelectableText spans the full 340 px row width (no 28 px gutter).
        final widthAtRest = tester.getSize(find.byType(SelectableText)).width;
        expect(widthAtRest, closeTo(340.0, 0.5));

        // Hover pointer over paragraph -> floating `⋯` appears without
        // shrinking SelectableText width.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(find.byType(SelectableText)));
        await tester.pump();

        expect(find.byIcon(Icons.more_horiz), findsOneWidget);
        expect(
          tester.getSize(find.byType(SelectableText)).width,
          closeTo(widthAtRest, 0.01),
        );

        // Tapping hover `⋯` opens the paragraph menu.
        await tester.tap(find.byIcon(Icons.more_horiz));
        await tester.pumpAndSettle();

        expect(find.text('Play from Here'), findsOneWidget);
        expect(find.text('Highlight'), findsOneWidget);
        expect(find.text('Add Note…'), findsOneWidget);
        expect(find.text('Copy Paragraph'), findsOneWidget);
        expect(find.text('Bookmark'), findsOneWidget);

        await tester.tap(find.text('Play from Here'));
        await tester.pumpAndSettle();
        expect(actions, ['play']);

        // Moving pointer away hides hover `⋯`.
        await mouse.moveTo(const Offset(1, 1));
        await tester.pump();
        expect(find.byIcon(Icons.more_horiz), findsNothing);
      },
    );

    testWidgets(
      'desktop right-click opens paragraph menu, preserves existing remove/bookmark, and copies clean source text',
      (tester) async {
        String? copied;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
        });

        const source = 'Internationalization conversation in the garden.';
        final actions = <String>[];
        final existing = [
          Annotation(
            id: 'bm-1',
            segmentId: 'seg-1',
            paragraphIndex: 0,
            kind: AnnotationKind.bookmark,
            quote: source,
            createdAt: DateTime.utc(2026),
          ),
        ];

        await tester.pumpWidget(
          _wrapHarness(
            ReaderParagraphRowTestHarness(
              text: source,
              wordCount: 5,
              justify: true,
              indent: true,
              existingAnnotations: existing,
              onAction: (type, {color, id}) =>
                  actions.add(id == null ? type : '$type:$id'),
            ),
            width: 340,
          ),
        );
        await tester.pump();

        // Right-click on the paragraph with no selection active.
        final center = tester.getCenter(find.byType(SelectableText));
        final mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await mouse.down(center);
        await mouse.up();
        await tester.pumpAndSettle();

        expect(find.text('Play from Here'), findsOneWidget);
        expect(find.text('Remove Bookmark'), findsOneWidget);
        expect(find.text('Bookmark'), findsNothing);

        // Copy strips soft hyphens and synthetic indent.
        await tester.tap(find.text('Copy Paragraph'));
        await tester.pumpAndSettle();
        expect(copied, source);
        expect(copied!.contains(kSoftHyphenChar), isFalse);
        expect(copied!.contains(kIndentPlaceholderChar), isFalse);
        expect(actions, ['copy']);

        // Right-click again and remove existing bookmark.
        await mouse.down(center);
        await mouse.up();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Remove Bookmark'));
        await tester.pumpAndSettle();
        expect(actions, ['copy', 'removeBookmarks']);
      },
    );

    testWidgets(
      'in-text selection maps display offsets back to clean source range highlights and keeps paragraph actions accessible',
      (tester) async {
        const source = 'His conversation was remarkably delightful.';
        final selActions =
            <({String type, int start, int end, String quote, HighlightColor? color})>[];
        final paraActions = <String>[];

        await tester.pumpWidget(
          _wrapHarness(
            ReaderParagraphRowTestHarness(
              text: source,
              wordCount: 5,
              justify: true,
              indent: true,
              onAction: (type, {color, id}) => paraActions.add(type),
              onSelectionAction: (type, start, end, quote, color) {
                selActions.add((
                  type: type,
                  start: start,
                  end: end,
                  quote: quote,
                  color: color,
                ));
              },
            ),
            width: 340,
          ),
        );
        await tester.pump();

        // Compute display span for "conversation" (source [4, 16)) under
        // indent + soft-hyphenation, select it in EditableText, and show the
        // selection context menu.
        final typo = ParagraphTypography(
          source,
          style: const TextStyle(fontSize: 18.0, height: 1.5),
          justify: true,
          indent: true,
          dropCap: false,
        );
        final dSpan = typo.sourceRangeToDisplay(4, 16);
        expect(dSpan.end - dSpan.start, greaterThan(12)); // contains U+00AD

        final editableState =
            tester.state<EditableTextState>(find.byType(EditableText));
        editableState.userUpdateTextEditingValue(
          editableState.textEditingValue.copyWith(
            selection: TextSelection(
              baseOffset: dSpan.start,
              extentOffset: dSpan.end,
            ),
          ),
          SelectionChangedCause.drag,
        );
        editableState.showToolbar();
        await tester.pumpAndSettle();

        // A dragged selection gets the range menu: Highlight, Add Note…, Copy.
        expect(find.text('Play from Here'), findsNothing);
        expect(find.text('Highlight'), findsOneWidget);
        expect(find.text('Add Note…'), findsOneWidget);
        expect(find.text('Copy'), findsOneWidget);
        expect(find.text('Copy Paragraph'), findsNothing);
        expect(find.text('Bookmark'), findsNothing);

        // Open Highlight, tap the sage swatch -> highlights exact clean
        // source range [4, 16)!
        await tester.tap(find.text('Highlight'));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Highlight Sage'));
        await tester.pumpAndSettle();

        expect(selActions.length, 1);
        expect(selActions.single.type, 'highlight');
        expect(selActions.single.start, 4);
        expect(selActions.single.end, 16);
        expect(selActions.single.quote, 'conversation');
        expect(selActions.single.color, HighlightColor.sage);
      },
    );

    testWidgets(
      'touch long-press opens paragraph menu on Android while keeping in-text selection functional',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          final actions = <String>[];
          await tester.pumpWidget(
            _wrapHarness(
              ReaderParagraphRowTestHarness(
                text: 'Soft green grass in the garden.',
                wordCount: 6,
                onAction: (type, {color, id}) => actions.add(type),
              ),
              width: 340,
            ),
          );
          await tester.pump();

          // Long-press on the text on Android -> SelectableText selects the word
          // and opens our Echoleaf paragraph menu: Play from Here / Highlight /
          // Add Note… / Bookmark / Copy Paragraph.
          await tester.longPress(find.byType(SelectableText));
          await tester.pumpAndSettle();

          final editable =
              tester.state<EditableTextState>(find.byType(EditableText));
          expect(editable.textEditingValue.selection.isCollapsed, isFalse);
          expect(find.text('Play from Here'), findsOneWidget);
          expect(find.text('Highlight'), findsOneWidget);
          expect(find.text('Add Note…'), findsOneWidget);
          expect(find.text('Copy Paragraph'), findsOneWidget);

          await tester.tap(find.text('Play from Here'));
          await tester.pumpAndSettle();
          expect(actions, ['play']);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets('Select text exposes native range actions until focus leaves', (
      tester,
    ) async {
      const source = 'One day the Giant came back from his conversation.';
      await tester.pumpWidget(
        _wrapHarness(
          const ReaderParagraphRowTestHarness(text: source, wordCount: 9),
        ),
      );

      String? copied;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });

      Iterable<SemanticsNode> paragraphStops() =>
          tester.semantics.simulatedAccessibilityTraversal().where(
            (node) => node.label == source || node.value == source,
          );

      final readingStop = paragraphStops().single;
      expect(readingStop.label, source);
      final selectId = CustomSemanticsAction.getIdentifier(
        const CustomSemanticsAction(label: 'Select text'),
      );
      expect(
        readingStop.getSemanticsData().customSemanticsActionIds,
        contains(selectId),
      );
      readingStop.owner!.performAction(
        readingStop.id,
        SemanticsAction.customAction,
        selectId,
      );
      await tester.pumpAndSettle();

      final selectingStop = paragraphStops().single;
      final selectingData = selectingStop.getSemanticsData();
      expect(selectingData.flagsCollection.isTextField, isTrue);
      expect(selectingData.flagsCollection.isReadOnly, isTrue);
      expect(selectingData.flagsCollection.isFocused, ui.Tristate.isTrue);
      expect(selectingData.hasAction(SemanticsAction.setSelection), isTrue);
      selectingStop.owner!.performAction(
        selectingStop.id,
        SemanticsAction.setSelection,
        {'base': 0, 'extent': 7},
      );
      await tester.pumpAndSettle();

      final selectedStop = paragraphStops().single;
      final selectedData = selectedStop.getSemanticsData();
      expect(
        selectedData.textSelection,
        const TextSelection(baseOffset: 0, extentOffset: 7),
      );
      expect(
        selectedData.hasAction(SemanticsAction.moveCursorForwardByCharacter),
        isTrue,
      );
      expect(
        selectedData.hasAction(SemanticsAction.moveCursorForwardByWord),
        isTrue,
      );
      expect(selectedData.hasAction(SemanticsAction.copy), isTrue);
      selectedStop.owner!.performAction(selectedStop.id, SemanticsAction.copy);
      await tester.pumpAndSettle();
      expect(copied, 'One day');

      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pumpAndSettle();

      final restoredStop = paragraphStops().single;
      expect(restoredStop.label, source);
      expect(restoredStop.value, isEmpty);
      expect(
        restoredStop.getSemanticsData().customSemanticsActionIds,
        contains(selectId),
      );
    });

    testWidgets(
      'keyboard shortcut and screen-reader custom semantic actions trigger Play from here, Highlight, Add note, Copy, and menu',
      (tester) async {
        final semanticsHandle = tester.ensureSemantics();
        try {
          String? copied;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          });
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(SystemChannels.platform, null);
          });

          const source = 'One day the Giant came back from his conversation.';
          final actions = <String>[];

          await tester.pumpWidget(
            _wrapHarness(
              ReaderParagraphRowTestHarness(
                text: source,
                wordCount: 9,
                justify: true,
                indent: true,
                onAction: (type, {color, id}) => actions.add(type),
              ),
              width: 340,
            ),
          );
          await tester.pump();

          // Locate the SemanticsNode carrying our customSemanticsActions.
          SemanticsNode? rowNode;
          void visit(SemanticsNode node) {
            final data = node.getSemanticsData();
            if (data.customSemanticsActionIds != null &&
                data.customSemanticsActionIds!.isNotEmpty) {
              rowNode ??= node;
            }
            node.visitChildren((child) {
              visit(child);
              return true;
            });
          }

          final semanticsOwner = tester
              .binding.renderViews.first.owner!.semanticsOwner!;
          visit(semanticsOwner.rootSemanticsNode!);
          expect(rowNode, isNotNull);

          final actionIds =
              rowNode!.getSemanticsData().customSemanticsActionIds!;
          final byLabel = <String, int>{};
          for (final id in actionIds) {
            final action = CustomSemanticsAction.getAction(id);
            if (action?.label != null) {
              byLabel[action!.label!] = id;
            }
          }
          // The paragraph menu's order, Copy Paragraph last (C2).
          expect(byLabel.keys.toList(), [
            'Paragraph actions',
            'Select text',
            'Play from Here',
            'Highlight',
            'Add Note…',
            'Bookmark',
            'Copy Paragraph',
          ]);

          final owner = semanticsOwner;
          owner.performAction(
            rowNode!.id,
            SemanticsAction.customAction,
            byLabel['Play from Here'],
          );
          owner.performAction(
            rowNode!.id,
            SemanticsAction.customAction,
            byLabel['Highlight'],
          );
          owner.performAction(
            rowNode!.id,
            SemanticsAction.customAction,
            byLabel['Add Note…'],
          );
          owner.performAction(
            rowNode!.id,
            SemanticsAction.customAction,
            byLabel['Copy Paragraph'],
          );
          await tester.pump();

          expect(actions, ['play', 'highlight', 'note', 'copy']);
          expect(copied, source);

          // Open menu via semantic action and dismiss with Escape.
          owner.performAction(
            rowNode!.id,
            SemanticsAction.customAction,
            byLabel['Paragraph actions'],
          );
          await tester.pumpAndSettle();
          expect(find.text('Play from Here'), findsOneWidget);
          expect(find.bySemanticsLabel('Play from Here'), findsOneWidget);

          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(find.text('Play from Here'), findsNothing);
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'mounted selection menu card holds its own token across focus loss and dismisses on outside tap or Escape without leaking taps',
      (tester) async {
        final activeTokens = <Object>{};
        var bodyTaps = 0;
        var paragraphTaps = 0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => bodyTaps++,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: const EdgeInsets.all(40),
                    child: SizedBox(
                      width: 340,
                      child: ReaderParagraphRowTestHarness(
                        text: 'One two three four.',
                        wordCount: 4,
                        onSelectionActiveChanged: (token, active) {
                          if (active) {
                            activeTokens.add(token);
                          } else {
                            activeTokens.remove(token);
                          }
                        },
                        onTap: () => paragraphTaps++,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(activeTokens, isEmpty);

        // Long-press on the short line (center is past end of text -> may have
        // collapsed selection, yet selection card mounts and MUST hold follow).
        await tester.longPress(find.byType(SelectableText));
        await tester.pumpAndSettle();
        expect(find.text('Play from Here'), findsOneWidget);
        expect(activeTokens, isNotEmpty);

        // Outside tap at (5, 5) dismisses the card, clears all hold tokens,
        // and consumes the tap so the underlying body never sees it.
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(find.text('Play from Here'), findsNothing);
        expect(activeTokens, isEmpty);
        expect(bodyTaps, 0);
        expect(paragraphTaps, 0);

        // Native selection without toolbar still holds on its own token;
        // showing toolbar adds a second independent hold token; hiding toolbar
        // releases only the overlay token while selection stays held.
        final editable =
            tester.state<EditableTextState>(find.byType(EditableText));
        editable.userUpdateTextEditingValue(
          editable.textEditingValue.copyWith(
            selection: const TextSelection(baseOffset: 0, extentOffset: 3),
          ),
          SelectionChangedCause.longPress,
        );
        await tester.pump();
        expect(activeTokens.length, 1);

        editable.showToolbar();
        await tester.pumpAndSettle();
        expect(find.text('Play from Here'), findsOneWidget);
        expect(activeTokens.length, 2);

        // Escape dismisses the overlay card and releases hold tokens.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Play from Here'), findsNothing);
        expect(activeTokens, isEmpty);

        // Subsequent normal tap on the paragraph fires onTap as expected.
        await tester.tap(find.byType(SelectableText));
        await tester.pump();
        expect(paragraphTaps, 1);
      },
    );

    test(
      'bundles hyph-en-us Kuiken notice asset and registers it once in LicenseRegistry',
      () async {
        TestWidgetsFlutterBinding.ensureInitialized();

        final bundled =
            await rootBundle.loadString(kEnUsHyphenationNoticeAssetPath);
        expect(
          bundled,
          contains('Copyright (C) 1990, 2004, 2005 Gerard D.C. Kuiken'),
        );
        expect(
          bundled,
          contains(
            'Copying and distribution of this file, with or without modification,',
          ),
        );

        registerBundledFontLicenses();
        registerHyphenationPatternLicense();
        registerBundledFontLicenses();
        expect(isHyphenationPatternLicenseRegistered, isTrue);

        final entries = await LicenseRegistry.licenses.toList();
        final matching = entries
            .where((e) => e.packages.contains(kEnUsHyphenationLicensePackage))
            .toList();
        expect(matching.length, 1);
        final text = matching.single.paragraphs.map((p) => p.text).join('\n');
        expect(
          text,
          contains('Copyright (C) 1990, 2004, 2005 Gerard D.C. Kuiken'),
        );
        expect(text, contains('ushyphmax.tex'));
      },
    );

    testWidgets(
      'paragraph menu rows use system UI TextStyle without empty fontFamily hack and preserve visual weight',
      (tester) async {
        await tester.pumpWidget(
          _wrapHarness(
            const ReaderParagraphRowTestHarness(
              text: 'Every afternoon the children played in the garden.',
              wordCount: 8,
              bodyStyle: TextStyle(
                fontFamily: 'Literata',
                fontSize: 18.0,
                height: 1.5,
              ),
            ),
            width: 340,
          ),
        );
        await tester.pump();

        await tester.longPress(find.byType(SelectableText));
        await tester.pumpAndSettle();

        final playText = tester.widget<Text>(find.text('Play from Here'));
        final copyText = tester.widget<Text>(find.text('Copy Paragraph'));
        expect(playText.style?.fontFamily, isNot(''));
        expect(playText.style?.fontFamily, isNot('Literata'));
        expect(playText.style?.fontSize, 15);
        expect(playText.style?.fontWeight, FontWeight.w600);
        expect(copyText.style?.fontFamily, isNot(''));
        expect(copyText.style?.fontFamily, isNot('Literata'));
        expect(copyText.style?.fontSize, 15);
        expect(copyText.style?.fontWeight, FontWeight.w400);
      },
    );
  });
}
