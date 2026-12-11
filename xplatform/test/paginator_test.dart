import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/reader/paginator.dart';

void main() {
  group('Paginator', () {
    test('keeps short chapters on a single page', () {
      final pages = const Paginator(wordsPerPage: 100).paginate(const [
        'Alpha beta gamma delta epsilon zeta.',
        'Eta theta iota kappa.',
      ]);
      expect(pages.length, 1);
      expect(pages.single.paragraphs.length, 2);
      expect(pages.single.items.length, 2);
      expect(pages.single.items[0].startWordIndex, 0);
      expect(pages.single.items[0].wordCount, 6);
      expect(pages.single.items[1].startWordIndex, 6);
      expect(pages.single.items[1].wordCount, 4);
      expect(pages.single.firstWordIndex, 0);
      expect(pages.single.lastWordIndex, 9);
    });

    test('breaks paragraphs at sentence boundaries when over budget', () {
      const long =
          'The chronometer chimed twice in the conservatory. Pemberton acknowledged the summons and proceeded toward the marble staircase. Aurelia waited beside the harpsichord, sleeves rustling against the silk drapery as candlelight glittered in the prisms.';
      final pages = const Paginator(wordsPerPage: 12).paginate([long]);
      expect(pages.length, greaterThan(1));
      // First page should not end mid-sentence
      final firstPageText = pages.first.paragraphs.last;
      expect(
        firstPageText.endsWith('.') ||
            firstPageText.endsWith('?') ||
            firstPageText.endsWith('!'),
        isTrue,
        reason: 'page should end on a sentence boundary',
      );
    });

    test('marks continuations across pages with exact chunk word offsets', () {
      const long =
          'A. B. C. D. E. F. G. H. I. J. K. L. M. N. O. P. Q. R. S. T.';
      final pages = const Paginator(wordsPerPage: 6).paginate([long]);
      expect(pages.length, greaterThan(1));
      final tokens = tokenizeWords(long);
      var expectedStart = 0;
      for (var i = 0; i < pages.length; i++) {
        if (i > 0) expect(pages[i].startsContinuation, isTrue);
        if (i < pages.length - 1) expect(pages[i].endsContinuation, isTrue);
        expect(pages[i].items.length, 1);
        final item = pages[i].items.single;
        expect(item.paragraphIndex, 0);
        expect(item.startWordIndex, expectedStart);
        expect(item.chunkWordOffset, expectedStart);
        final chunkTokens = tokenizeWords(item.text);
        expect(item.wordCount, chunkTokens.length);
        expect(
          chunkTokens,
          tokens.sublist(expectedStart, expectedStart + item.wordCount),
        );
        expectedStart += item.wordCount;
      }
      expect(expectedStart, tokens.length);
    });

    test('empty input produces no pages', () {
      expect(const Paginator().paginate(const []), isEmpty);
    });

    test('a giant single-sentence paragraph still produces a page', () {
      final words = List.generate(300, (i) => 'word$i').join(' ');
      final pages = const Paginator(wordsPerPage: 50).paginate(['$words.']);
      expect(pages, isNotEmpty);
      expect(pages.single.items.single.startWordIndex, 0);
      expect(pages.single.items.single.wordCount, 300);
    });

    test('splitSegmentParagraphsWithOffsets preserves legacy trim/layout while matching tokenizeWords offsets on BOM, ZWSP, NEL and lone CR', () {
      const raw =
          '\uFEFF\n\n  First\u00A0sentence.\nSoft\u0085wrapped\u200Bword.  \r\n\r\n'
          '\uFEFFAttached bom.\n\n\uFEFF Detached bom.\n\n'
          'Lone\r\rcr stays one paragraph.\n\n'
          'Repeated line.\n\nRepeated line.\n\n'
          'Sentence one here. Sentence two follows. Sentence three closes\u3000it.';
      final expectedTokens = tokenizeWords(raw);
      final slices = splitSegmentParagraphsWithOffsets(raw);
      final pages = const Paginator(wordsPerPage: 5).paginateWithOffsets(slices);

      // Leading/standalone BOM is trimmed out of displayed text (preserving
      // legacy chunk-local annotation offsets), and lone \r\r does not split.
      expect(slices.first.text, 'First\u00A0sentence. Soft\u0085wrapped\u200Bword.');
      expect(slices.first.startWordIndex, 1); // after standalone U+FEFF token 0
      expect(slices[1].text, 'Attached bom.');
      expect(slices[2].text, 'Detached bom.');
      expect(slices[3].text, 'Lone\r\rcr stays one paragraph.');

      // Every displayed word maps to its exact index in tokenizeWords(raw).
      for (final page in pages) {
        expect(page.items.length, page.paragraphs.length);
        for (var i = 0; i < page.items.length; i++) {
          final item = page.items[i];
          expect(item.text, page.paragraphs[i]);
          final itemTokens = tokenizeWords(item.text);
          expect(item.wordCount, itemTokens.length);
          for (var w = 0; w < itemTokens.length; w++) {
            final expected = expectedTokens[item.startWordIndex + w];
            // Attached BOM ("\uFEFFAttached") stays token-aligned to "Attached".
            expect(
              expected == itemTokens[w] || expected == '\uFEFF${itemTokens[w]}',
              isTrue,
              reason:
                  'word ${item.startWordIndex + w}: expected $expected, got ${itemTokens[w]}',
            );
          }
        }
      }

      // Repeated paragraphs get distinct paragraph indices and word offsets.
      final repeated = [
        for (final page in pages)
          for (final item in page.items)
            if (item.text == 'Repeated line.') item,
      ];
      expect(repeated.length, 2);
      expect(repeated[0].paragraphIndex, isNot(repeated[1].paragraphIndex));
      expect(repeated[0].startWordIndex, lessThan(repeated[1].startWordIndex));
    });

    test('ZWSP preserves legacy word-budget page breaks while tracking exact tokenizeWords count', () {
      // 3 whitespace-separated tokens (fits budget=3), but 5 tokenizeWords tokens.
      const text = 'one\u200Btwo three\u200Bfour five.';
      final pages = const Paginator(wordsPerPage: 3)
          .paginateWithOffsets(splitSegmentParagraphsWithOffsets(text));
      expect(pages.length, 1);
      expect(pages.single.items.single.startWordIndex, 0);
      expect(pages.single.items.single.wordCount, 5);
    });

    test('charSpanForWordRange returns exact single-word and multi-word spans', () {
      const text = 'One two\u200Bthree, four! Five.';
      // Words: [0]="One", [1]="two", [2]="three,", [3]="four!", [4]="Five."
      final w0 = charSpanForWordRange(text, 0, 0)!;
      expect(text.substring(w0.start, w0.end), 'One');

      final w2 = charSpanForWordRange(text, 2, 2)!;
      expect(text.substring(w2.start, w2.end), 'three,');

      final sentence = charSpanForWordRange(text, 0, 3)!;
      expect(text.substring(sentence.start, sentence.end), 'One two\u200Bthree, four!');

      expect(charSpanForWordRange(text, -1, 0), isNull);
      expect(charSpanForWordRange(text, 99, 99), isNull);
    });

    test('U+0085 NEL matches legacy \\s+ pagination budget while keeping tokenizeWords offsets exact', () {
      // Dart RegExp(r'\s') does not treat U+0085 (NEL) as whitespace, so
      // legacy pagination counts "First\u0085word" as 1 budget word while
      // tokenizeWords (matching Foundation .whitespacesAndNewlines) splits it
      // into 2 alignment tokens ("First", "word").
      const raw =
          'First\u0085word sentence. Second\u0085word sentence. Third sentence.';
      final rawTokens = tokenizeWords(raw);
      expect(rawTokens, [
        'First',
        'word',
        'sentence.',
        'Second',
        'word',
        'sentence.',
        'Third',
        'sentence.',
      ]);

      final paragraphs = splitSegmentParagraphsWithOffsets(raw);
      // Budget = 4 legacy \s+ words: first two sentences are 2 + 2 = 4 budget
      // words and must stay together on page 0; third sentence spills to page 1.
      final pages =
          const Paginator(wordsPerPage: 4).paginateWithOffsets(paragraphs);
      expect(pages.length, 2);
      expect(
        pages[0].paragraphs,
        ['First\u0085word sentence. Second\u0085word sentence.'],
      );
      expect(pages[0].items.single.startWordIndex, 0);
      expect(pages[0].items.single.wordCount, 6);
      expect(pages[1].paragraphs, ['Third sentence.']);
      expect(pages[1].items.single.startWordIndex, 6);
      expect(pages[1].items.single.wordCount, 2);

      // Verify every paged token maps 1:1 to rawTokens.
      for (final page in pages) {
        for (final item in page.items) {
          final tokens = tokenizeWords(item.text);
          expect(item.wordCount, tokens.length);
          for (var i = 0; i < tokens.length; i++) {
            expect(tokens[i], rawTokens[item.startWordIndex + i]);
          }
        }
      }
    });

    test('whole-book EPUB fixture pagination matches tokenizeWords 1:1 across mobile and desktop budgets', () async {
      final epub = File('test/fixtures/sample.epub');
      if (!epub.existsSync()) return;

      final book = await const EPUBImporter().importBook(epub);
      var totalWordsChecked = 0;

      for (final seg in book.segments) {
        final rawTokens = tokenizeWords(seg.text);
        final paragraphs = splitSegmentParagraphsWithOffsets(seg.text);
        for (final budget in const [110, 170]) {
          final pages =
              Paginator(wordsPerPage: budget).paginateWithOffsets(paragraphs);
          for (final page in pages) {
            for (final item in page.items) {
              final chunkTokens = tokenizeWords(item.text);
              expect(item.wordCount, chunkTokens.length);
              for (var w = 0; w < chunkTokens.length; w++) {
                final raw = rawTokens[item.startWordIndex + w];
                expect(
                  raw == chunkTokens[w] || raw == '\uFEFF${chunkTokens[w]}',
                  isTrue,
                  reason:
                      'segment ${seg.id} budget $budget word ${item.startWordIndex + w}',
                );
              }
              if (budget == 110 && item.wordCount > 0) {
                final firstSpan = charSpanForWordRange(item.text, 0, 0);
                final lastSpan = charSpanForWordRange(
                  item.text,
                  item.wordCount - 1,
                  item.wordCount - 1,
                );
                expect(firstSpan, isNotNull);
                expect(lastSpan, isNotNull);
                expect(
                  item.text.substring(firstSpan!.start, firstSpan.end),
                  chunkTokens.first,
                );
                expect(
                  item.text.substring(lastSpan!.start, lastSpan.end),
                  chunkTokens.last,
                );
              }
            }
          }
          if (budget == 110) totalWordsChecked += rawTokens.length;
        }
      }
      expect(totalWordsChecked, greaterThan(50000));
    });
  });

  group('paginateByMeasuredHeight', () {
    // Deterministic fake measurer: wraps words greedily by character count
    // against `width` (10 px per character, 10 px per space) with fixed
    // `lineUnit` height per wrapped line.
    double fakeMeasure(String text, double width, {double lineUnit = 20.0}) {
      if (text.isEmpty || width <= 0) return lineUnit;
      final words = tokenizeWords(text);
      if (words.isEmpty) return lineUnit;
      final maxChars = (width / 10.0).floor().clamp(1, 1000000);
      var lines = 1;
      var lineChars = 0;
      for (final w in words) {
        final wLen = w.length;
        if (lineChars == 0) {
          lines += ((wLen - 1) ~/ maxChars);
          lineChars = ((wLen - 1) % maxChars) + 1;
        } else if (lineChars + 1 + wLen <= maxChars) {
          lineChars += 1 + wLen;
        } else {
          lines += 1 + ((wLen - 1) ~/ maxChars);
          lineChars = ((wLen - 1) % maxChars) + 1;
        }
      }
      return lines * lineUnit;
    }

    test('fills pages up to availableHeight and respects paragraph spacing and kicker height', () {
      // Width 200 -> 20 chars/line. Each paragraph is 1 line (20 px).
      // Spacing = 10 px.
      // Page 0 has firstPageAvailableHeight = 50 -> fits 2 rows (20 + 10 + 20 = 50).
      // Page 1+ has availableHeight = 80 -> fits 3 rows (20 + 10 + 20 + 10 + 20 = 80).
      final paragraphs = [for (var i = 0; i < 8; i++) 'Short line $i.'];
      final pages = paginateByMeasuredHeight(
        paragraphs: paragraphs,
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 200,
          bodyRowWidth: 200,
          availableHeight: 80,
          firstPageAvailableHeight: 50,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );

      expect(pages.length, 3);
      expect(pages[0].paragraphs.length, 2);
      expect(pages[1].paragraphs.length, 3);
      expect(pages[2].paragraphs.length, 3);
      expect(pages[0].startsContinuation, isFalse);
      expect(pages[0].endsContinuation, isFalse);
      expect(pages[1].startsContinuation, isFalse);
    });

    test('splits straddling paragraphs at word boundary with exact offsets and continuation flags', () {
      // 100 px width -> 10 chars/line. Each 4-char word ("w000") + space fits
      // 2 words per line (9 chars). 3 lines = 60 px = 6 words per page.
      final words = [for (var i = 0; i < 15; i++) 'w${i.toString().padLeft(3, '0')}'];
      final longPara = words.join(' ');
      final pages = paginateByMeasuredHeight(
        paragraphs: [longPara],
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 100,
          bodyRowWidth: 100,
          availableHeight: 60,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );

      expect(pages.length, 3);
      expect(pages[0].startsContinuation, isFalse);
      expect(pages[0].endsContinuation, isTrue);
      expect(pages[0].items.single.wordCount, 6);
      expect(pages[0].items.single.startWordIndex, 0);
      expect(pages[0].items.single.chunkWordOffset, 0);

      expect(pages[1].startsContinuation, isTrue);
      expect(pages[1].endsContinuation, isTrue);
      expect(pages[1].items.single.wordCount, 6);
      expect(pages[1].items.single.startWordIndex, 6);
      expect(pages[1].items.single.chunkWordOffset, 6);

      expect(pages[2].startsContinuation, isTrue);
      expect(pages[2].endsContinuation, isFalse);
      expect(pages[2].items.single.wordCount, 3);
      expect(pages[2].items.single.startWordIndex, 12);
      expect(pages[2].items.single.chunkWordOffset, 12);

      final reconstructed = [
        for (final p in pages)
          for (final item in p.items) ...tokenizeWords(item.text),
      ];
      expect(reconstructed, words);
    });

    test('preserves leading U+200B separator in split head chunk so chunkCharOffset and word offsets stay exact', () {
      const source =
          '\u200BThe man walked down the road toward the old stone bridge today.';
      final slices = splitSegmentParagraphsWithOffsets(source);
      expect(slices.single.text, source);

      final pages = paginateByMeasuredHeightWithOffsets(
        paragraphs: slices,
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 100,
          bodyRowWidth: 100,
          availableHeight: 40,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );

      expect(pages.length, greaterThan(1));
      final head = pages.first.items.single;
      expect(head.chunkCharOffset, 0);
      expect(head.text.startsWith('\u200B'), isTrue);
      expect(head.startWordIndex, 0);
      expect(head.chunkWordOffset, 0);

      final expectedTokens = tokenizeWords(source);
      var expectedWord = 0;
      for (final p in pages) {
        final item = p.items.single;
        expect(
          source.substring(
            item.chunkCharOffset,
            item.chunkCharOffset + item.text.length,
          ),
          item.text,
        );
        expect(item.startWordIndex, expectedWord);
        expect(item.chunkWordOffset, expectedWord);
        final chunkTokens = tokenizeWords(item.text);
        expect(item.wordCount, chunkTokens.length);
        expect(
          chunkTokens,
          expectedTokens.sublist(expectedWord, expectedWord + item.wordCount),
        );
        expectedWord += item.wordCount;
      }
      expect(expectedWord, expectedTokens.length);

      // Selecting "man" on the head chunk aligns identically in chunk and
      // source-paragraph coordinates.
      final localStart = head.text.indexOf('man');
      expect(localStart, 5);
      expect(
        source.substring(
          head.chunkCharOffset + localStart,
          head.chunkCharOffset + localStart + 3,
        ),
        'man',
      );
    });

    test('enforces 1.5-line orphan guard on non-empty pages', () {
      // availableHeight = 70, lineUnit = 20, minHeadHeight = 30 (1.5 lines).
      // First paragraph takes 2 lines (40 px). Spacing = 10 px -> 20 px left
      // (only 1 line < 30 px minHeadHeight).
      // A multi-line second paragraph must be pushed whole to page 1 rather
      // than stranding a 1-line orphan at the bottom of page 0.
      final p0 = 'aaaa bbbb cccc dddd'; // 2 lines (40 px) at width 100
      final p1 = 'eeee ffff gggg hhhh iiii jjjj'; // 3 lines (60 px)
      final pages = paginateByMeasuredHeight(
        paragraphs: [p0, p1],
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 100,
          bodyRowWidth: 100,
          availableHeight: 70,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );

      expect(pages.length, 2);
      expect(pages[0].paragraphs, [p0]);
      expect(pages[0].endsContinuation, isFalse);
      expect(pages[1].paragraphs, [p1]);
      expect(pages[1].startsContinuation, isFalse);

      // Conversely, a 1-line whole paragraph DOES fit in that remaining 20 px!
      final shortP1 = 'eeee ffff'; // 1 line (20 px)
      final pagesShort = paginateByMeasuredHeight(
        paragraphs: [p0, shortP1],
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 100,
          bodyRowWidth: 100,
          availableHeight: 70,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );
      expect(pagesShort.length, 1);
      expect(pagesShort.single.paragraphs, [p0, shortP1]);
    });

    group('fold spread leaves (brief 40 C17b)', () {
      // Width 100 holds 10 characters: two 4-letter words a line, 20 px.
      String lines(int n, String letter) =>
          [for (var i = 0; i < 2 * n; i++) letter * 4].join(' ');

      List<ReaderPage> paginate(
        List<String> paragraphs, {
        double available = 100,
        double? firstPage,
        double spacing = 0,
        bool oneLineHeads = false,
        bool keepLastLines = false,
        double maxGapStretch = 0,
      }) =>
          paginateByMeasuredHeight(
            paragraphs: paragraphs,
            geometry: MeasuredPageGeometry(
              firstRowWidth: 100,
              bodyRowWidth: 100,
              availableHeight: available,
              firstPageAvailableHeight: firstPage,
              paragraphSpacing: spacing,
              oneLineHeads: oneLineHeads,
              keepLastLines: keepLastLines,
              maxGapStretch: maxGapStretch,
            ),
            lineUnit: 20,
            measure: fakeMeasure,
          );

      test("a paragraph's first line may end a page when it fits whole", () {
        // 20 px left under a two-line paragraph and its 10 px gap.
        final p0 = lines(2, 'a');
        final p1 = lines(3, 'b');
        final spread = paginate([p0, p1], available: 70, spacing: 10,
            oneLineHeads: true);
        expect(spread[0].paragraphs, [p0, lines(1, 'b')]);
        expect(spread[0].endsContinuation, isTrue);
        expect(spread[1].paragraphs.single.split(' '), hasLength(4));
        // Elsewhere the 1.5-line guard moves it on whole.
        final single = paginate([p0, p1], available: 70, spacing: 10);
        expect(single[0].paragraphs, [p0]);
        expect(single[1].paragraphs, [p1]);
      });

      test("a paragraph's last line never starts a page alone", () {
        // Three of four lines fit: the split moves a line back.
        final p0 = lines(1, 'a');
        final p1 = lines(4, 'b');
        final spread = paginate([p0, p1], available: 80, keepLastLines: true);
        expect(spread[0].paragraphs[1].split(' '), hasLength(4));
        expect(spread[1].paragraphs.single.split(' '), hasLength(4));
        final single = paginate([p0, p1], available: 80);
        expect(single[1].paragraphs.single.split(' '), hasLength(2));

        // A two-line paragraph with room for one line moves on whole.
        final p2 = lines(4, 'c');
        final short = lines(2, 'd');
        final whole = paginate([p2, short], keepLastLines: true,
            oneLineHeads: true);
        expect(whole[0].paragraphs, [p2]);
        expect(whole[1].paragraphs, [short]);

        // A paragraph longer than a page never leaves one line behind.
        final long = paginate([lines(11, 'e')], keepLastLines: true);
        for (final page in long) {
          expect(fakeMeasure(page.paragraphs.single, 100),
              greaterThanOrEqualTo(40));
        }
        expect(paginate([lines(11, 'e')]).last.paragraphs.single
            .split(' '), hasLength(2));
      });

      test('a full page spreads its room above the last whole line into '
          'its paragraph gaps', () {
        // 110 px holds five whole lines and 10 px over. Four one-line
        // paragraphs, then a two-line one that moves on whole: 20 px left
        // above the fifth line, over three gaps.
        final paragraphs = [
          for (final letter in ['a', 'b', 'c', 'd']) lines(1, letter),
          lines(2, 'e'),
        ];
        final pages = paginate(paragraphs, available: 110,
            oneLineHeads: true, keepLastLines: true, maxGapStretch: 8);
        expect(pages, hasLength(2));
        expect(pages[0].paragraphs, hasLength(4));
        expect(pages[0].gapStretch, closeTo(20 / 3, 1e-9));
        // The page that ends the chapter keeps its room below, even when its
        // gaps could take it.
        expect(pages[1].gapStretch, 0);
        final ending = paginate([...paragraphs, lines(1, 'f'), lines(1, 'g')],
            available: 110, oneLineHeads: true, keepLastLines: true,
            maxGapStretch: 20);
        expect(ending, hasLength(2));
        expect(ending[0].gapStretch, closeTo(20 / 3, 1e-9));
        expect(ending[1].paragraphs, hasLength(3));
        expect(ending[1].gapStretch, 0);
        // Off the spread nothing stretches.
        expect(
          paginate(paragraphs, available: 110, oneLineHeads: true,
                  keepLastLines: true)
              .first
              .gapStretch,
          0,
        );
      });

      test('with stretching on, a page packs only down to its last whole '
          'line', () {
        // 110 px holds five whole lines and 10 px over. One-line paragraphs
        // 7.5 px apart: the fourth would end at 102.5 px, below the fifth
        // line's end, so it moves on.
        final paragraphs = [
          for (final letter in ['a', 'b', 'c', 'd', 'e']) lines(1, letter),
        ];
        final spread = paginate(paragraphs, available: 110, spacing: 7.5,
            oneLineHeads: true, keepLastLines: true, maxGapStretch: 8);
        expect(spread[0].paragraphs, hasLength(3));
        final single = paginate(paragraphs, available: 110, spacing: 7.5);
        expect(single[0].paragraphs, hasLength(4));
      });

      test('a page that would need more than the most per gap, or has no '
          'gap, keeps its room below', () {
        // Three one-line paragraphs; the three-line one would leave its
        // last line alone and a one-line head is too short here, so it
        // moves on: 40 px left above the fifth line, 20 px a gap.
        final three = paginate(
          [lines(1, 'a'), lines(1, 'b'), lines(1, 'c'), lines(3, 'd')],
          available: 110, keepLastLines: true, maxGapStretch: 8);
        expect(three[0].paragraphs, hasLength(3));
        expect(three[0].gapStretch, 0);
        final stretched = paginate(
          [lines(1, 'a'), lines(1, 'b'), lines(1, 'c'), lines(3, 'd')],
          available: 110, keepLastLines: true, maxGapStretch: 20);
        expect(stretched[0].gapStretch, closeTo(20, 1e-9));
        // One paragraph across pages: no gap to take it.
        final one = paginate([lines(11, 'e')], available: 110,
            keepLastLines: true, maxGapStretch: 8);
        expect(one.map((page) => page.gapStretch), everyElement(0));
      });

      test('the opening page ends at the same whole line as the others', () {
        // 110 px holds five lines and 10 px over; the opening takes 35 px, so
        // the fifth line ends 65 px into page 0's 75 px.
        final paragraphs = [
          lines(1, 'a'),
          lines(1, 'b'),
          lines(2, 'c'),
          lines(4, 'd'),
        ];
        final pages = paginate(paragraphs, available: 110, firstPage: 75,
            oneLineHeads: true, keepLastLines: true, maxGapStretch: 8);
        expect(pages[0].paragraphs, hasLength(2));
        // 40 px used, 25 px to the fifth line's end, over one gap: too much.
        expect(pages[0].gapStretch, 0);
        final roomier = paginate(
          [lines(1, 'a'), lines(1, 'b'), lines(1, 'c'), lines(4, 'd')],
          available: 110, firstPage: 75, oneLineHeads: true,
          keepLastLines: true, maxGapStretch: 8);
        // 60 px used, 5 px over two gaps.
        expect(roomier[0].paragraphs, hasLength(3));
        expect(roomier[0].gapStretch, closeTo(2.5, 1e-9));
      });
    });

    test('always makes progress even when a single token exceeds page height or availableHeight <= 0', () {
      final giantToken = 'A' * 120; // 12 lines = 240 px at width 100
      final pages = paginateByMeasuredHeight(
        paragraphs: ['$giantToken tail'],
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 100,
          bodyRowWidth: 100,
          availableHeight: 40,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );

      expect(pages.length, 2);
      expect(pages[0].items.single.text, giantToken);
      expect(pages[0].items.single.wordCount, 1);
      expect(pages[0].endsContinuation, isTrue);
      expect(pages[1].items.single.text, 'tail');
      expect(pages[1].items.single.startWordIndex, 1);
      expect(pages[1].startsContinuation, isTrue);
      expect(pages[1].endsContinuation, isFalse);

      // Degenerate zero height still terminates with 1 word per page.
      final zeroPages = paginateByMeasuredHeight(
        paragraphs: const ['one two three'],
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 100,
          bodyRowWidth: 100,
          availableHeight: 0,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );
      expect(zeroPages.length, 3);
      expect(zeroPages.map((p) => p.items.single.text).toList(), ['one', 'two', 'three']);
    });

    test('uses bounded prefix probes without measuring entire remaining tail of a huge paragraph', () {
      // 2,000-word paragraph on a page that fits ~20 words (10 lines * 2 words).
      final huge = List.generate(2000, (i) => 'w${i.toString().padLeft(4, '0')}').join(' ');
      var maxWordsMeasured = 0;
      var measureCalls = 0;

      final pages = paginateByMeasuredHeight(
        paragraphs: [huge],
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 110,
          bodyRowWidth: 110,
          availableHeight: 200,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: (text, width) {
          measureCalls++;
          final count = tokenizeWords(text).length;
          if (count > maxWordsMeasured) maxWordsMeasured = count;
          return fakeMeasure(text, width);
        },
      );

      expect(pages.length, greaterThan(50));
      // Bounded probe must stay tiny compared to the 2,000-word paragraph tail.
      expect(maxWordsMeasured, lessThan(200));
      expect(measureCalls, lessThan(pages.length * 10));

      // Verify exact word conservation.
      var expectedWord = 0;
      for (final p in pages) {
        final item = p.items.single;
        expect(item.startWordIndex, expectedWord);
        expect(item.chunkWordOffset, expectedWord);
        expectedWord += item.wordCount;
      }
      expect(expectedWord, 2000);
    });

    test('extraHeight reserves space for inline notes without overflowing', () {
      final pages = paginateByMeasuredHeight(
        paragraphs: const ['Line one', 'Line two', 'Line three'],
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 200,
          bodyRowWidth: 200,
          availableHeight: 80,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
        // Paragraph 0 carries a 50 px note on its head chunk -> row 0 takes
        // 70 px total, leaving no room for paragraph 1 (10 + 20 = 30 px > 10).
        extraHeight: (text, pIdx, chunkCharOffset, width) =>
            (pIdx == 0 && chunkCharOffset == 0) ? 50.0 : 0.0,
      );

      expect(pages.length, 2);
      expect(pages[0].paragraphs, ['Line one']);
      expect(pages[1].paragraphs, ['Line two', 'Line three']);
    });

    test('matches tokenizeWords 1:1 on BOM, ZWSP, NEL, non-breaking spaces and sample.epub', () async {
      const tricky =
          '\uFEFF\n\n  First\u00A0sentence.\nSoft\u0085wrapped\u200Bword.  \r\n\r\n'
          '\uFEFFAttached bom.\n\n\u200B\n\n'
          'Alpha beta gamma delta epsilon zeta eta theta iota kappa.';
      final rawTokens = tokenizeWords(tricky);
      final slices = splitSegmentParagraphsWithOffsets(tricky);
      final pages = paginateByMeasuredHeightWithOffsets(
        paragraphs: slices,
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 140,
          bodyRowWidth: 140,
          availableHeight: 60,
          paragraphSpacing: 10,
        ),
        lineUnit: 20,
        measure: fakeMeasure,
      );

      for (final page in pages) {
        for (final item in page.items) {
          final chunkTokens = tokenizeWords(item.text);
          expect(item.wordCount, chunkTokens.length);
          for (var w = 0; w < chunkTokens.length; w++) {
            final raw = rawTokens[item.startWordIndex + w];
            expect(
              raw == chunkTokens[w] || raw == '\uFEFF${chunkTokens[w]}',
              isTrue,
            );
          }
        }
      }

      final epub = File('test/fixtures/sample.epub');
      if (!epub.existsSync()) return;
      final book = await const EPUBImporter().importBook(epub);
      var checked = 0;
      for (final seg in book.segments) {
        final segTokens = tokenizeWords(seg.text);
        final segParagraphs = splitSegmentParagraphsWithOffsets(seg.text);
        final segPages = paginateByMeasuredHeightWithOffsets(
          paragraphs: segParagraphs,
          geometry: const MeasuredPageGeometry(
            firstRowWidth: 320,
            bodyRowWidth: 320,
            availableHeight: 500,
            firstPageAvailableHeight: 460,
            paragraphSpacing: 14,
          ),
          lineUnit: 25,
          measure: (t, w) => fakeMeasure(t, w, lineUnit: 25),
        );
        for (final page in segPages) {
          for (final item in page.items) {
            final tokens = tokenizeWords(item.text);
            expect(item.wordCount, tokens.length);
            for (var w = 0; w < tokens.length; w++) {
              final raw = segTokens[item.startWordIndex + w];
              expect(
                raw == tokens[w] || raw == '\uFEFF${tokens[w]}',
                isTrue,
                reason: 'seg ${seg.id} word ${item.startWordIndex + w}',
              );
            }
          }
        }
        checked += segTokens.length;
      }
      expect(checked, greaterThan(50000));
    });

    test('legacyPageToFirstWordIndex and pageIndexForWord migrate old page numbers accurately', () {
      final paragraphs = [
        for (var i = 0; i < 40; i++)
          'Paragraph $i contains ten distinct words right here for testing.',
      ];
      final rawText = paragraphs.join('\n\n');
      final legacyMobile = const Paginator(wordsPerPage: 110)
          .paginateWithOffsets(splitSegmentParagraphsWithOffsets(rawText));
      expect(legacyMobile.length, greaterThan(3));

      for (var p = 0; p < legacyMobile.length; p++) {
        final migrated = legacyPageToFirstWordIndex(
          rawText,
          pageInChapter: p,
          legacyWordsPerPage: 110,
        );
        expect(migrated, legacyMobile[p].firstWordIndex);
      }

      // Out-of-range legacy page clamps to the last legacy page.
      expect(
        legacyPageToFirstWordIndex(
          rawText,
          pageInChapter: 999,
          legacyWordsPerPage: 110,
        ),
        legacyMobile.last.firstWordIndex,
      );
      expect(
        legacyPageToFirstWordIndex(
          rawText,
          pageInChapter: 0,
          legacyWordsPerPage: 110,
        ),
        0,
      );

      // Mapping migrated word into denser measured pages lands on the exact
      // page holding that word.
      final measured = paginateByMeasuredHeightWithOffsets(
        paragraphs: splitSegmentParagraphsWithOffsets(rawText),
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 350,
          bodyRowWidth: 350,
          availableHeight: 500,
          paragraphSpacing: 14,
        ),
        lineUnit: 25,
        measure: (t, w) => fakeMeasure(t, w, lineUnit: 25),
      );
      final targetWord = legacyMobile[2].firstWordIndex!;
      final newPageIdx = pageIndexForWord(measured, targetWord);
      expect(measured[newPageIdx].firstWordIndex, lessThanOrEqualTo(targetWord));
      expect(measured[newPageIdx].lastWordIndex, greaterThanOrEqualTo(targetWord));
    });

    test('PaginationCache retains recent geometries and evicts LRU', () {
      final cache = PaginationCache(maxGeometries: 2);
      const pA = [ReaderPage.emptySection()];
      const pB = [ReaderPage.emptySection(), ReaderPage.emptySection()];
      const pC = [ReaderPage.emptySection()];

      cache.put('portrait', 'ch1', pA);
      cache.put('landscape', 'ch1', pB);
      // Touch portrait so landscape becomes LRU.
      expect(cache.get('portrait', 'ch1'), same(pA));

      cache.put('scaled', 'ch1', pC);
      expect(cache.get('portrait', 'ch1'), same(pA));
      expect(cache.get('scaled', 'ch1'), same(pC));
      expect(cache.get('landscape', 'ch1'), isNull);

      cache.invalidateAll();
      expect(cache.get('portrait', 'ch1'), isNull);
    });
  });
}
