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
}
