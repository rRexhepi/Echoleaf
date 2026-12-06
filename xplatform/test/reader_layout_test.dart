import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/import/epub_reader_presentation.dart';
import 'package:ink_and_echo/reader/paginator.dart';
import 'package:ink_and_echo/reader/reader_layout.dart';
import 'package:ink_and_echo/reader/reader_settings.dart'
    show isCompactReaderContext;

void main() {
  group('Spread comfort rule (45+ avg chars per column, phone stays single)', () {
    // Realistic Literata 19 pt average glyph width (~0.47 * 19 = 8.93 px) and
    // 18 pt (~8.46 px). Exact boundary tests also exercise TextPainter below.
    const literata19Avg = 8.93;
    const literata18Avg = 8.46;
    const normalMargin = 0.08;
    const wideMargin = 0.12;
    const narrowMargin = 0.06;
    const collapsedRailWidth = 65.0; // 64px rail + 1px divider
    const expandedRailWidth = 281.0; // 280px sidebar + 1px divider
    const progressBarHeight = 46.0;

    test('phone portrait (412x915) and phone landscape (915x412) stay single', () {
      expect(
        shouldUseSpread(
          viewportWidth: 412,
          viewportHeight: 915 - progressBarHeight,
          screenSize: const Size(412, 915),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: literata18Avg,
        ),
        isFalse,
      );

      // Even with narrow margins and tiny 14pt font, phone landscape MUST stay
      // single-page (PLAN.md item 8 / Brief 21 item 8).
      expect(
        shouldUseSpread(
          viewportWidth: 915,
          viewportHeight: 412 - progressBarHeight,
          screenSize: const Size(915, 412),
          isMobilePlatform: true,
          marginFraction: narrowMargin,
          avgCharWidth: 6.5,
        ),
        isFalse,
      );

      // Large phone landscape (Pixel 9 Pro XL 997x448): shortestSide < 600.
      expect(
        shouldUseSpread(
          viewportWidth: 997,
          viewportHeight: 448 - progressBarHeight,
          screenSize: const Size(997, 448),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: literata18Avg,
        ),
        isFalse,
      );
    });

    test('representative tablet and desktop widths (1024x768, 1280x800, 1920x1080)', () {
      // 1024x768 immersive (bars hidden): leaf=512, 8% margin=41 -> 427px / 8.93 = 47.8 chars >= 45.
      expect(
        shouldUseSpread(
          viewportWidth: 1024,
          viewportHeight: 768 - progressBarHeight,
          screenSize: const Size(1024, 768),
          isMobilePlatform: false,
          marginFraction: normalMargin,
          avgCharWidth: literata19Avg,
        ),
        isTrue,
      );

      // 1024x768 with expanded 281px sidebar rail: post-rail=743 -> leaf=371 -> single!
      expect(
        shouldUseSpread(
          viewportWidth: 1024 - expandedRailWidth,
          viewportHeight: 768 - progressBarHeight,
          screenSize: const Size(1024, 768),
          isMobilePlatform: false,
          marginFraction: normalMargin,
          avgCharWidth: literata19Avg,
        ),
        isFalse,
      );

      // 1280x800 immersive, collapsed rail, and expanded rail at default 19pt normal margins.
      for (final postRailW in [
        1280.0,
        1280.0 - collapsedRailWidth,
        1280.0 - expandedRailWidth,
      ]) {
        expect(
          shouldUseSpread(
            viewportWidth: postRailW,
            viewportHeight: 800 - progressBarHeight,
            screenSize: const Size(1280, 800),
            isMobilePlatform: false,
            marginFraction: normalMargin,
            avgCharWidth: literata19Avg,
          ),
          isTrue,
          reason: '1280x800 postRailW=$postRailW should spread at 19pt normal margins',
        );
      }

      // 1280x800 with expanded rail + wide (12%) margins drops below 45 chars -> single!
      expect(
        shouldUseSpread(
          viewportWidth: 1280 - expandedRailWidth,
          viewportHeight: 800 - progressBarHeight,
          screenSize: const Size(1280, 800),
          isMobilePlatform: false,
          marginFraction: wideMargin,
          avgCharWidth: literata19Avg,
        ),
        isFalse,
      );

      // 1920x1080 spreads comfortably at 19pt, and drops to single at huge 32pt + 1.5x scale.
      expect(
        shouldUseSpread(
          viewportWidth: 1920 - collapsedRailWidth,
          viewportHeight: 1080 - progressBarHeight,
          screenSize: const Size(1920, 1080),
          isMobilePlatform: false,
          marginFraction: normalMargin,
          avgCharWidth: literata19Avg,
        ),
        isTrue,
      );
      expect(
        shouldUseSpread(
          viewportWidth: 1920 - collapsedRailWidth,
          viewportHeight: 1080 - progressBarHeight,
          screenSize: const Size(1920, 1080),
          isMobilePlatform: false,
          marginFraction: wideMargin,
          avgCharWidth: 22.0, // ~32pt * 1.5x accessibility scale
        ),
        isFalse,
      );
    });

    test('short wide desktop window still spreads even when phone of like size stays single', () {
      const shortWideSize = Size(1100, 420);
      expect(
        shouldUseSpread(
          viewportWidth: 1100 - collapsedRailWidth,
          viewportHeight: 420 - progressBarHeight - 80,
          screenSize: shortWideSize,
          isMobilePlatform: false,
          marginFraction: normalMargin,
          avgCharWidth: literata19Avg,
        ),
        isTrue,
      );
      expect(
        shouldUseSpread(
          viewportWidth: 1100,
          viewportHeight: 420 - progressBarHeight,
          screenSize: shortWideSize,
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: literata18Avg,
        ),
        isFalse,
      );
    });

    test('tablet (1180x820) spreads at 19pt and drops to single when font size increases', () {
      expect(
        shouldUseSpread(
          viewportWidth: 1180,
          viewportHeight: 820 - progressBarHeight,
          screenSize: const Size(1180, 820),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: literata19Avg,
        ),
        isTrue,
      );

      // Large font (~28pt -> ~13.1px avg char width): 493 / 13.1 = 37.6 chars < 45 -> single.
      expect(
        shouldUseSpread(
          viewportWidth: 1180,
          viewportHeight: 820 - progressBarHeight,
          screenSize: const Size(1180, 820),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: 13.1,
        ),
        isFalse,
      );
    });

    test('exact 45.0 character boundary flips spread cleanly', () {
      // viewportWidth = 1000 -> leaf = 500, normal margin 8% = 40 each -> textW = 500 - 80 - 3 = 417.
      const textWidth = 417.0;
      const exactAvg = textWidth / kMinSpreadCharsPerColumn; // 45.0 chars
      expect(
        shouldUseSpread(
          viewportWidth: 1000,
          viewportHeight: 700,
          screenSize: const Size(1000, 700),
          isMobilePlatform: false,
          marginFraction: normalMargin,
          avgCharWidth: exactAvg,
        ),
        isTrue,
      );
      expect(
        shouldUseSpread(
          viewportWidth: 1000,
          viewportHeight: 700,
          screenSize: const Size(1000, 700),
          isMobilePlatform: false,
          marginFraction: normalMargin,
          avgCharWidth: exactAvg + 0.05, // < 45 chars
        ),
        isFalse,
      );
    });

    testWidgets('isCompactReaderContext uses Theme platform so tests simulate phone vs desktop', (tester) async {
      bool? compactResult;
      Future<bool> probe(TargetPlatform platform, Size size) async {
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(size: size),
            child: Theme(
              data: ThemeData(platform: platform),
              child: Builder(
                builder: (ctx) {
                  compactResult = isCompactReaderContext(ctx);
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        return compactResult!;
      }

      // Android/iOS phones (portrait & landscape) are compact.
      expect(await probe(TargetPlatform.android, const Size(412, 915)), isTrue);
      expect(await probe(TargetPlatform.android, const Size(915, 412)), isTrue);
      expect(await probe(TargetPlatform.iOS, const Size(390, 844)), isTrue);
      // Android tablet (shortestSide >= 600) is NOT compact.
      expect(await probe(TargetPlatform.android, const Size(1024, 768)), isFalse);
      // Desktop platforms are NOT compact even when short/narrow.
      expect(await probe(TargetPlatform.windows, const Size(915, 412)), isFalse);
      expect(await probe(TargetPlatform.linux, const Size(500, 700)), isFalse);
    });
  });

  group('Column geometry, margins, 65-char cap, and TextPainter metrics', () {
    test('390px phone with normal 8% margins matches mockup 31px padding', () {
      final geom = computePageColumnGeometry(
        viewportWidth: 390,
        viewportHeight: 798,
        spread: false,
        marginFraction: 0.08,
        avgCharWidth: 8.5,
      );
      expect(geom.horizontalPadding, 31.0);
      expect(geom.contentWidth, 390.0 - 62.0);
      expect(geom.horizontalPadding * 2 + geom.contentWidth, lessThanOrEqualTo(geom.leafWidth));
    });

    test('wide single-page and 1920px spread cap line length at ~65 characters and center', () {
      const avgChar = 9.0;
      final wideSingle = computePageColumnGeometry(
        viewportWidth: 1280,
        viewportHeight: 754,
        spread: false,
        marginFraction: 0.08,
        avgCharWidth: avgChar,
      );
      expect(wideSingle.estimatedCharsPerLine, closeTo(65.0, 0.5));
      expect(wideSingle.horizontalPadding, greaterThan(1280 * 0.08));
      expect(
        wideSingle.horizontalPadding * 2 + wideSingle.contentWidth,
        lessThanOrEqualTo(wideSingle.leafWidth),
      );

      final desktopSpread = computePageColumnGeometry(
        viewportWidth: 1920,
        viewportHeight: 1034,
        spread: true,
        marginFraction: 0.08,
        avgCharWidth: avgChar,
      );
      expect(desktopSpread.leafWidth, 960.0);
      expect(desktopSpread.estimatedCharsPerLine, closeTo(65.0, 0.5));
      expect(
        desktopSpread.horizontalPadding * 2 + desktopSpread.contentWidth,
        lessThanOrEqualTo(desktopSpread.leafWidth),
      );
    });

    testWidgets('measureAverageCharWidth scales monotonically with font size and textScaler', (tester) async {
      final w14 = measureAverageCharWidth(
        style: readerBodyTextStyle(fontFamily: 'Literata', fontSize: 14, lineSpacing: 1.5),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      );
      final w18 = measureAverageCharWidth(
        style: readerBodyTextStyle(fontFamily: 'Literata', fontSize: 18, lineSpacing: 1.5),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      );
      final w18Scaled = measureAverageCharWidth(
        style: readerBodyTextStyle(fontFamily: 'Literata', fontSize: 18, lineSpacing: 1.5),
        textDirection: TextDirection.ltr,
        textScaler: const TextScaler.linear(1.3),
      );
      final w32 = measureAverageCharWidth(
        style: readerBodyTextStyle(fontFamily: 'Literata', fontSize: 32, lineSpacing: 1.5),
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      );

      expect(w14, greaterThan(0));
      expect(w18, greaterThan(w14));
      expect(w18Scaled, greaterThan(w18));
      expect(w32, greaterThan(w18Scaled));
    });
  });

  group('Chapter openings, covers, front matter, and filename sanitization', () {
    test('detects filename-like segment titles while preserving human titles', () {
      expect(
        isFilenameLikeTitle('ToKillAMockingbird', bookTitle: 'To Kill a Mockingbird'),
        isTrue,
      );
      expect(
        isFilenameLikeTitle('TOKILLAMOCKINGBIRD', bookTitle: 'To Kill a Mockingbird'),
        isTrue,
      );
      expect(isFilenameLikeTitle('ch01_split_000'), isTrue);
      expect(isFilenameLikeTitle('OEBPS/Text/Section0001.xhtml'), isTrue);
      expect(isFilenameLikeTitle('chapter_02.html'), isTrue);
      expect(isFilenameLikeTitle('text001'), isTrue);

      expect(isFilenameLikeTitle('The Selfish Giant', bookTitle: 'The Selfish Giant'), isFalse);
      expect(isFilenameLikeTitle('Chapter 1'), isFalse);
      expect(isFilenameLikeTitle('CHAPTER I'), isFalse);
      expect(isFilenameLikeTitle('Loomings', bookTitle: 'Moby-Dick'), isFalse);
      expect(isFilenameLikeTitle('McDonald'), isFalse);
      expect(isFilenameLikeTitle('IV'), isFalse);
      expect(isFilenameLikeTitle('Dracula', bookTitle: 'Dracula'), isFalse);
    });

    test('Windows To Kill a Mockingbird repro: cover image + copyright front matter + no filename kicker', () {
      final segments = [
        const TextSegment(id: 'cover', title: 'Cover', text: 'Cover'),
        const TextSegment(
          id: 'titlepage',
          title: 'ToKillAMockingbird',
          text: 'ToKillAMockingbird\n\n1960\n\nTO KILL A MOCKINGBIRD\n\n'
              'by Harper Lee\n\nCopyright (C) 1960 by Harper Lee\n\n'
              'Published by arrangement with the author.',
        ),
        const TextSegment(
          id: 'ch01_split_000',
          title: 'ToKillAMockingbird',
          text: 'Chapter 1\n\nWhen he was nearly thirteen, my brother Jem got '
              'his arm badly broken at the elbow.',
        ),
      ];

      final coverOpening = resolveChapterOpening(
        segments: segments,
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(segments[0].text),
        bookTitle: 'To Kill a Mockingbird',
        bookAuthor: 'Harper Lee',
      );
      expect(coverOpening.kind, ReaderSegmentKind.cover);
      expect(coverOpening.isCover, isTrue);
      expect(coverOpening.headerLabel, 'To Kill a Mockingbird');
      expect(coverOpening.headerLabel.toLowerCase(), isNot('cover'));

      final copyrightOpening = resolveChapterOpening(
        segments: segments,
        segmentIndex: 1,
        paragraphs: splitSegmentParagraphsWithOffsets(segments[1].text),
        bookTitle: 'To Kill a Mockingbird',
        bookAuthor: 'Harper Lee',
      );
      expect(copyrightOpening.kind, ReaderSegmentKind.frontMatter);
      expect(copyrightOpening.hasHeader, isFalse);
      expect(copyrightOpening.allowsDropCap, isFalse);
      expect(copyrightOpening.skippedLeadingParagraphs, 0);
      expect(copyrightOpening.headerLabel, 'To Kill a Mockingbird');
      expect(copyrightOpening.headerLabel.toUpperCase(), isNot(contains('TOKILLAMOCKINGBIRD')));

      final ch1Opening = resolveChapterOpening(
        segments: segments,
        segmentIndex: 2,
        paragraphs: splitSegmentParagraphsWithOffsets(segments[2].text),
        bookTitle: 'To Kill a Mockingbird',
        bookAuthor: 'Harper Lee',
      );
      expect(ch1Opening.kind, ReaderSegmentKind.chapter);
      expect(ch1Opening.chapterNumber, 1);
      expect(ch1Opening.title, 'Chapter 1');
      expect(ch1Opening.kicker, isNull);
      expect(ch1Opening.byline, 'Harper Lee');
      expect(ch1Opening.skippedLeadingParagraphs, 1); // avoids duplicating "Chapter 1"
      expect(ch1Opening.headerLabel, 'Chapter 1');
    });

    test('cover heuristic never hides a real prose chapter misnamed Cover', () {
      final prose = List.generate(40, (i) => 'word$i').join(' ');
      final segments = [
        TextSegment(id: 'seg0', title: 'Cover', text: prose),
      ];
      final opening = resolveChapterOpening(
        segments: segments,
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(prose),
        bookTitle: 'Spy Novel',
        bookAuthor: 'Author',
      );
      expect(opening.isCover, isFalse);
    });

    test('The Selfish Giant demo book opening strips duplicate title/byline while preserving exact word offsets', () async {
      final epub = File('../App/DemoBook/demo-book.epub');
      expect(epub.existsSync(), isTrue);
      final book = await const EPUBImporter().importBook(epub);
      final seg = book.segments.single;
      final paragraphs = splitSegmentParagraphsWithOffsets(seg.text);

      final opening = resolveChapterOpening(
        segments: book.segments,
        segmentIndex: 0,
        paragraphs: paragraphs,
        bookTitle: book.title,
        bookAuthor: book.author,
      );

      expect(opening.kind, ReaderSegmentKind.chapter);
      expect(opening.kicker, 'CHAPTER 1');
      expect(opening.title, 'The Selfish Giant');
      expect(opening.byline, 'Oscar Wilde');
      expect(opening.showOrnament, isTrue);
      expect(opening.skippedLeadingParagraphs, 2);
      expect(opening.firstBodyParagraphIndex, 2);
      expect(paragraphs[2].text, startsWith('Every afternoon'));

      // Paginate starting at firstBodyParagraphIndex and verify exact original
      // paragraphIndex & tokenizeWords startWordIndex are preserved!
      final pages = paginateByMeasuredHeightWithOffsets(
        paragraphs: paragraphs,
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 320,
          bodyRowWidth: 320,
          availableHeight: 520,
          firstPageAvailableHeight: 320,
          paragraphSpacing: 0,
        ),
        lineUnit: 27,
        startParagraphIndex: opening.firstBodyParagraphIndex,
        measureChunk: (text, pIdx, chunkCharOffset, width) {
          final lines = (text.length / 42).ceil().clamp(1, 100);
          return lines * 27.0;
        },
      );

      expect(pages, isNotEmpty);
      final firstItem = pages.first.items.first;
      expect(firstItem.paragraphIndex, 2);
      expect(firstItem.startWordIndex, paragraphs[2].startWordIndex);
      expect(firstItem.startWordIndex, 6); // words 0..5 are "The Selfish Giant by Oscar Wilde"
      expect(firstItem.text, startsWith('Every afternoon'));

      // Word anchor 0 (opening narration of title) still resolves cleanly to page 0!
      expect(pageIndexForWord(pages, 0), 0);
      expect(pageIndexForWord(pages, 6), 0);
    });

    test('splits Chapter N: Subtitle into kicker + title and only shows byline on chapter 1', () {
      final segments = [
        const TextSegment(
          id: 'ch1',
          title: 'Chapter 1: Loomings',
          text: 'Call me Ishmael.\n\nSome years ago.',
        ),
        const TextSegment(
          id: 'ch2',
          title: 'Chapter 2: The Carpet-Bag',
          text: 'I stuffed a shirt or two into my old carpet-bag.',
        ),
      ];

      final ch1 = resolveChapterOpening(
        segments: segments,
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(segments[0].text),
        bookTitle: 'Moby-Dick',
        bookAuthor: 'Herman Melville',
      );
      expect(ch1.kicker, 'CHAPTER 1');
      expect(ch1.title, 'Loomings');
      expect(ch1.byline, 'Herman Melville');
      expect(ch1.skippedLeadingParagraphs, 0);

      final ch2 = resolveChapterOpening(
        segments: segments,
        segmentIndex: 1,
        paragraphs: splitSegmentParagraphsWithOffsets(segments[1].text),
        bookTitle: 'Moby-Dick',
        bookAuthor: 'Herman Melville',
      );
      expect(ch2.kicker, 'CHAPTER 2');
      expect(ch2.title, 'The Carpet-Bag');
      expect(ch2.byline, isNull);
    });

    test('does not misclassify narrative titles containing front-matter or part substrings', () {
      final chapterTitles = [
        'The Discovery',
        'Recovery',
        'Notes from Underground',
        'Index of Fear',
        'Discontents',
        'Book of Shadows',
        'Book of the Dead',
        'Part of the Plan',
        'Section of the Wall',
        'Section Mid',
        'Part Mix',
        'Book Civil',
        'Volume Dim',
        'SECTION MID',
        'PART MIX',
        'BOOK CIVIL',
        'VOLUME DIM',
        'Part IIII',
        'The Publisher',
      ];
      final segments = [
        for (var i = 0; i < chapterTitles.length; i++)
          TextSegment(
            id: 'ch$i',
            title: chapterTitles[i],
            text: 'First prose paragraph of ${chapterTitles[i]}.\n\nSecond paragraph.',
          ),
      ];

      for (var i = 0; i < segments.length; i++) {
        final paragraphs = splitSegmentParagraphsWithOffsets(segments[i].text);
        final opening = resolveChapterOpening(
          segments: segments,
          segmentIndex: i,
          paragraphs: paragraphs,
          bookTitle: 'Anthology',
          bookAuthor: 'Author',
        );
        expect(
          opening.kind,
          ReaderSegmentKind.chapter,
          reason: '"${chapterTitles[i]}" must stay a chapter, not ${opening.kind}',
        );
        expect(opening.chapterNumber, i + 1);
        expect(opening.title, chapterTitles[i]);
        expect(opening.kicker, 'CHAPTER ${i + 1}');
        expect(opening.skippedLeadingParagraphs, 0);
        expect(opening.firstBodyParagraphIndex, 0);
      }
    });

    test('still classifies genuine anchored publisher front-matter and numbered part headings', () {
      final frontMatterTitles = [
        'Preface',
        'Preface: Second Edition',
        "Author's Preface",
        "Translator's Foreword",
        'Introduction',
        'Introduction: How It Began',
        'Prologue',
        'Prologue: The Storm',
        'Epilogue',
        'Epilogue — Ten Years Later',
        'Afterword',
        'Afterword — On Translation',
        'Interlude: The Garden',
        'Dedication',
        'Acknowledgments',
        'Table of Contents',
        'Contents',
        'Title Page',
        'Half Title',
        'Copyright',
        'Notes',
        'Endnotes',
        "Translator's Note",
        'Bibliography',
        'Glossary',
        'Index',
        'Appendix A: Chronology',
        'About the Author',
        'Also by Harper Lee',
        'Praise for Dune',
        'Colophon',
        'Cast of Characters',
      ];
      for (final title in frontMatterTitles) {
        final seg = TextSegment(id: 'fm', title: title, text: 'Some front matter text.');
        final opening = resolveChapterOpening(
          segments: [seg],
          segmentIndex: 0,
          paragraphs: splitSegmentParagraphsWithOffsets(seg.text),
          bookTitle: 'Test Book',
          bookAuthor: 'Author',
        );
        expect(
          opening.kind,
          ReaderSegmentKind.frontMatter,
          reason: '"$title" should be classified as frontMatter',
        );
        expect(opening.skippedLeadingParagraphs, 0);
      }

      final partTitles = [
        ('Part I', null, 'Part I'),
        ('Part 2: The Crossing', 'PART 2', 'The Crossing'),
        ('Part One — Winter', 'PART ONE', 'Winter'),
        ('Book I', null, 'Book I'),
        ('Book the First: Recalled to Life', 'BOOK THE FIRST', 'Recalled to Life'),
        ('Volume II', null, 'Volume II'),
        ('Section 3', null, 'Section 3'),
      ];
      for (final (rawTitle, expectedKicker, expectedTitle) in partTitles) {
        final seg = TextSegment(
          id: 'part',
          title: rawTitle,
          text: '$rawTitle\n\nPart opener text.',
        );
        final opening = resolveChapterOpening(
          segments: [seg],
          segmentIndex: 0,
          paragraphs: splitSegmentParagraphsWithOffsets(seg.text),
          bookTitle: 'Test Book',
          bookAuthor: 'Author',
        );
        expect(opening.kind, ReaderSegmentKind.part, reason: '"$rawTitle" should be a part');
        expect(opening.kicker, expectedKicker);
        expect(opening.title, expectedTitle);
      }
    });

    test('never promotes or hides arbitrary short first prose, epigraphs, datelines, or ornaments when metadata is missing or filename-like', () {
      final cases = [
        (
          label: 'epigraph without period',
          firstLine: 'All hope abandon, ye who enter here',
          secondLine: 'He stepped across the threshold and looked around.',
        ),
        (
          label: 'dateline',
          firstLine: 'London, October 1886',
          secondLine: 'Fog pressed against the tall narrow panes.',
        ),
        (
          label: 'ornament',
          firstLine: '* * *',
          secondLine: 'The bells rang twice across the river.',
        ),
        (
          label: 'short unpunctuated prose line',
          firstLine: 'Call me Ishmael',
          secondLine: 'Some years ago, having little or no money in my purse.',
        ),
        (
          label: 'prose sentence starting with chapter prefix and colon',
          firstLine: 'Chapter 1: He closed the door.',
          secondLine: 'Nobody spoke for a full minute.',
        ),
      ];

      for (final c in cases) {
        final seg = TextSegment(
          id: 'ch01_split_000',
          title: 'ToKillAMockingbird',
          text: '${c.firstLine}\n\n${c.secondLine}',
        );
        final paragraphs = splitSegmentParagraphsWithOffsets(seg.text);
        final opening = resolveChapterOpening(
          segments: [seg],
          segmentIndex: 0,
          paragraphs: paragraphs,
          bookTitle: 'To Kill a Mockingbird',
          bookAuthor: 'Harper Lee',
        );

        expect(opening.kind, ReaderSegmentKind.chapter, reason: c.label);
        expect(opening.title, 'Chapter 1', reason: c.label);
        expect(opening.kicker, isNull, reason: c.label);
        expect(opening.skippedLeadingParagraphs, 0, reason: c.label);
        expect(opening.firstBodyParagraphIndex, 0, reason: c.label);

        // Paginating from firstBodyParagraphIndex keeps paragraph 0 and word 0
        // intact so read-along highlighting still finds every word.
        final pages = paginateByMeasuredHeightWithOffsets(
          paragraphs: paragraphs,
          geometry: const MeasuredPageGeometry(
            firstRowWidth: 320,
            bodyRowWidth: 320,
            availableHeight: 500,
            firstPageAvailableHeight: 360,
            paragraphSpacing: 0,
          ),
          lineUnit: 27,
          startParagraphIndex: opening.firstBodyParagraphIndex,
          measureChunk: (text, pIdx, chunkCharOffset, width) => 27.0,
        );
        expect(pages, isNotEmpty, reason: c.label);
        expect(pages.first.items.first.paragraphIndex, 0, reason: c.label);
        expect(pages.first.items.first.startWordIndex, 0, reason: c.label);
        expect(pages.first.items.first.text, c.firstLine, reason: c.label);
        expect(pages.first.items[1].paragraphIndex, 1, reason: c.label);
        expect(
          pages.first.items[1].startWordIndex,
          paragraphs[1].startWordIndex,
          reason: c.label,
        );
      }
    });

    test('still recognizes unmistakable explicit chapter heading when metadata is filename-like and preserves body offsets', () {
      const seg = TextSegment(
        id: 'ch02_split_000',
        title: 'ch02_split_000.xhtml',
        text: 'Chapter II: The Storm\n\nRain hammered the iron roof all night.',
      );
      final paragraphs = splitSegmentParagraphsWithOffsets(seg.text);
      final opening = resolveChapterOpening(
        segments: const [seg],
        segmentIndex: 0,
        paragraphs: paragraphs,
        bookTitle: 'Harbor Tale',
        bookAuthor: 'Author',
      );

      expect(opening.kind, ReaderSegmentKind.chapter);
      expect(opening.kicker, 'CHAPTER II');
      expect(opening.title, 'The Storm');
      expect(opening.skippedLeadingParagraphs, 1);
      expect(opening.firstBodyParagraphIndex, 1);

      final pages = paginateByMeasuredHeightWithOffsets(
        paragraphs: paragraphs,
        geometry: const MeasuredPageGeometry(
          firstRowWidth: 320,
          bodyRowWidth: 320,
          availableHeight: 500,
          firstPageAvailableHeight: 360,
          paragraphSpacing: 0,
        ),
        lineUnit: 27,
        startParagraphIndex: opening.firstBodyParagraphIndex,
        measureChunk: (text, pIdx, chunkCharOffset, width) => 27.0,
      );
      expect(pages.first.items.single.paragraphIndex, 1);
      expect(pages.first.items.single.startWordIndex, paragraphs[1].startWordIndex);
      expect(pages.first.items.single.startWordIndex, 4);
      expect(pages.first.items.single.text, 'Rain hammered the iron roof all night.');
    });

    test('paragraphDisplayFlags handles indent, continuation, front matter, and optional drop cap', () {
      const chapterOpening = ChapterOpeningData(
        kind: ReaderSegmentKind.chapter,
        chapterNumber: 1,
        kicker: 'CHAPTER 1',
        title: 'The Selfish Giant',
        showOrnament: true,
        skippedLeadingParagraphs: 2,
        headerLabel: 'Chapter 1 · The Selfish Giant',
      );
      const frontMatterOpening = ChapterOpeningData(
        kind: ReaderSegmentKind.frontMatter,
        headerLabel: 'Preface',
      );

      // First body paragraph: never indented; dropCap only when setting is ON.
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 2,
          chunkCharOffset: 0,
          opening: chapterOpening,
          settingsIndent: true,
          settingsDropCap: false,
        ),
        (indent: false, dropCap: false),
      );
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 2,
          chunkCharOffset: 0,
          opening: chapterOpening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: true),
      );

      // Continuation chunk of any paragraph: never indented, never dropCap.
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 3,
          chunkCharOffset: 42,
          opening: chapterOpening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: false),
      );

      // Subsequent fresh paragraph: indented iff settingsIndent is true.
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 3,
          chunkCharOffset: 0,
          opening: chapterOpening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: true, dropCap: false),
      );
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 3,
          chunkCharOffset: 0,
          opening: chapterOpening,
          settingsIndent: false,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: false),
      );

      // Front matter never receives a drop cap even when dropCap is enabled.
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 0,
          chunkCharOffset: 0,
          opening: frontMatterOpening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: false),
      );
    });
  });

  group('Measured chapter opening and word-anchor reflow across typography settings', () {
    testWidgets('measureChapterOpening compresses topSpace on short viewports and stays consistent', (tester) async {
      const opening = ChapterOpeningData(
        kind: ReaderSegmentKind.chapter,
        chapterNumber: 1,
        kicker: 'CHAPTER 1',
        title: 'The Selfish Giant',
        byline: 'Oscar Wilde',
        showOrnament: true,
        headerLabel: 'Chapter 1 · The Selfish Giant',
      );
      final titleStyle = readerOpeningTitleTextStyle(
        fontFamily: 'Literata',
        bodyFontSize: 18,
      );
      final bylineStyle = readerOpeningBylineTextStyle(
        fontFamily: 'Literata',
        bodyFontSize: 18,
      );

      final tall = measureChapterOpening(
        opening: opening,
        contentWidth: 340,
        availableHeight: 780,
        lineUnit: 27,
        effectiveKickerStyle: kChapterKickerTextStyle,
        effectiveTitleStyle: titleStyle,
        effectiveBylineStyle: bylineStyle,
        effectiveOrnamentStyle: kChapterOrnamentTextStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      );
      expect(tall.topSpace, kOpeningTopMax);
      expect(tall.totalHeight, greaterThan(tall.topSpace));
      expect(tall.totalHeight, lessThan(780 - 54));

      final short = measureChapterOpening(
        opening: opening,
        contentWidth: 340,
        availableHeight: 200,
        lineUnit: 27,
        effectiveKickerStyle: kChapterKickerTextStyle,
        effectiveTitleStyle: titleStyle,
        effectiveBylineStyle: bylineStyle,
        effectiveOrnamentStyle: kChapterOrnamentTextStyle,
        textDirection: TextDirection.ltr,
        textScaler: TextScaler.noScaling,
      );
      expect(short.topSpace, kOpeningCompactTop);
      expect(short.totalHeight, lessThan(tall.totalHeight));
    });

    testWidgets('re-paginating across size, line spacing, margins, and indent preserves exact word anchor', (tester) async {
      final paragraphs = [
        for (var p = 0; p < 16; p++)
          SegmentParagraph(
            text: List.generate(45, (w) => 'p${p}w$w').join(' '),
            startWordIndex: p * 45,
          ),
      ];
      const opening = ChapterOpeningData(
        kind: ReaderSegmentKind.chapter,
        chapterNumber: 1,
        kicker: 'CHAPTER 1',
        title: 'Reflow Check',
        showOrnament: true,
        headerLabel: 'Chapter 1 · Reflow Check',
      );

      List<ReaderPage> paginateFor({
        required double fontSize,
        required double lineSpacing,
        required double marginFraction,
        required bool indent,
        required double viewportWidth,
        required double viewportHeight,
      }) {
        final style = readerBodyTextStyle(
          fontFamily: 'Literata',
          fontSize: fontSize,
          lineSpacing: lineSpacing,
        );
        final avgChar = measureAverageCharWidth(
          style: style,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
        );
        final geom = computePageColumnGeometry(
          viewportWidth: viewportWidth,
          viewportHeight: viewportHeight,
          spread: false,
          marginFraction: marginFraction,
          avgCharWidth: avgChar,
        );
        final lineTp = TextPainter(
          text: TextSpan(text: 'Ag', style: style),
          textDirection: TextDirection.ltr,
        )..layout();
        final lineUnit = lineTp.height;
        lineTp.dispose();

        final openLayout = measureChapterOpening(
          opening: opening,
          contentWidth: geom.contentWidth,
          availableHeight: geom.contentHeight,
          lineUnit: lineUnit,
          effectiveKickerStyle: kChapterKickerTextStyle,
          effectiveTitleStyle: readerOpeningTitleTextStyle(
            fontFamily: 'Literata',
            bodyFontSize: fontSize,
          ),
          effectiveBylineStyle: readerOpeningBylineTextStyle(
            fontFamily: 'Literata',
            bodyFontSize: fontSize,
          ),
          effectiveOrnamentStyle: kChapterOrnamentTextStyle,
          textDirection: TextDirection.ltr,
          textScaler: TextScaler.noScaling,
        );

        return paginateByMeasuredHeightWithOffsets(
          paragraphs: paragraphs,
          geometry: MeasuredPageGeometry(
            firstRowWidth: geom.contentWidth,
            bodyRowWidth: geom.contentWidth,
            availableHeight: geom.contentHeight - 0.5,
            firstPageAvailableHeight:
                (geom.contentHeight - 0.5 - openLayout.totalHeight)
                    .clamp(0.0, double.infinity),
            paragraphSpacing: readerParagraphSpacing(
              fontSize: fontSize,
              indent: indent,
            ),
          ),
          lineUnit: lineUnit,
          measureChunk: (text, pIdx, chunkCharOffset, width) {
            final flags = paragraphDisplayFlags(
              paragraphIndex: pIdx,
              chunkCharOffset: chunkCharOffset,
              opening: opening,
              settingsIndent: indent,
              settingsDropCap: false,
            );
            final display = flags.indent ? '\u00A0$text' : text;
            final tp = TextPainter(
              text: TextSpan(text: display, style: style),
              textDirection: TextDirection.ltr,
            )..layout(maxWidth: width - kReaderEditableCaretMargin);
            final h = tp.height;
            tp.dispose();
            return h;
          },
        );
      }

      const anchorWord = 310; // Mid-chapter anchor.
      final configs = [
        (size: 18.0, line: 1.5, margin: 0.08, indent: true),
        (size: 24.0, line: 1.7, margin: 0.12, indent: false),
        (size: 14.0, line: 1.2, margin: 0.06, indent: true),
        (size: 32.0, line: 2.0, margin: 0.08, indent: false),
        (size: 18.0, line: 1.5, margin: 0.08, indent: true),
      ];

      int? firstPassPage;
      for (var i = 0; i < configs.length; i++) {
        final c = configs[i];
        final pages = paginateFor(
          fontSize: c.size,
          lineSpacing: c.line,
          marginFraction: c.margin,
          indent: c.indent,
          viewportWidth: 412,
          viewportHeight: 869,
        );
        final pageIdx = pageIndexForWord(pages, anchorWord);
        final page = pages[pageIdx];
        expect(page.firstWordIndex, lessThanOrEqualTo(anchorWord));
        expect(page.lastWordIndex, greaterThanOrEqualTo(anchorWord));
        if (i == 0) {
          firstPassPage = pageIdx;
        } else if (i == configs.length - 1) {
          expect(pageIdx, firstPassPage);
        }
      }
    });
  });

  group('Front/back-matter classification, narrative layout, and part tokens', () {
    test('declared EPUB body/backmatter does not turn structural titles into chapters or inflate numbering', () {
      final segments = [
        const TextSegment(
          id: 's0',
          title: 'Cover',
          text: 'Cover',
        ),
        const TextSegment(
          id: 's1',
          title: 'For Friends',
          text: 'To everyone who helped.',
        ),
        const TextSegment(
          id: 's2',
          title: 'Prologue: The Storm',
          text: 'Rain battered the glass.\n\nNobody moved from the hearth.',
        ),
        const TextSegment(
          id: 's3',
          title: 'A Quiet Morning',
          text: 'The kettle whistled softly in the kitchen.\n\nDaylight broke.',
        ),
        const TextSegment(
          id: 's4',
          title: 'The Departure',
          text: 'Bags stood lined up by the porch door.\n\nThe train left at nine.',
        ),
        const TextSegment(id: 's5', title: 'Epilogue', text: 'Ten years later they returned.\n\nThe garden had grown wild.'),
        const TextSegment(id: 's6', title: 'Colophon', text: 'Set in Literata and printed in London.'),
        const TextSegment(id: 's7', title: 'Endnotes', text: '1. See archival letter dated May 1902.'),
        const TextSegment(id: 's8', title: 'Appendix A: Timeline', text: '1899: Arrival at the coast.'),
        const TextSegment(id: 's9', title: 'Glossary', text: 'Aft: toward the stern of a vessel.'),
        const TextSegment(id: 's10', title: 'Index', text: 'Albatross, 14, 29.'),
        const TextSegment(id: 's11', title: 'Back Matter', text: 'Additional archival material.'),
      ];

      // Explicit cover & frontMatter preserved; generic bodymatter/backmatter
      // declarations on structural titles must NOT promote them to chapters.
      final presentation = <String, ReaderSectionPresentation>{
        's0': const ReaderSectionPresentation(
          kind: ReaderSectionKind.cover,
          hasDeclaredKind: true,
        ),
        's1': const ReaderSectionPresentation(
          kind: ReaderSectionKind.frontMatter,
          hasDeclaredKind: true,
        ),
        for (var i = 2; i < segments.length; i++)
          segments[i].id: const ReaderSectionPresentation(
            kind: ReaderSectionKind.body,
            hasDeclaredKind: true,
          ),
      };

      ChapterOpeningData open(int i) => resolveChapterOpening(
            segments: segments,
            segmentIndex: i,
            paragraphs: splitSegmentParagraphsWithOffsets(segments[i].text),
            bookTitle: 'Sea Chronicles',
            bookAuthor: 'Jane Author',
            readerPresentation: presentation,
          );

      expect(open(0).kind, ReaderSegmentKind.cover);
      expect(open(1).kind, ReaderSegmentKind.frontMatter);
      expect(open(1).usesStructuredFrontMatterLayout, isTrue);

      // Prologue stays frontMatter (no CHAPTER kicker, no drop cap, narrative layout).
      final prologue = open(2);
      expect(prologue.kind, ReaderSegmentKind.frontMatter);
      expect(prologue.hasHeader, isFalse);
      expect(prologue.allowsDropCap, isFalse);
      expect(prologue.usesStructuredFrontMatterLayout, isFalse);

      // Real chapters keep exact 1-based numbering (not inflated by Prologue/backmatter).
      final ch1 = open(3);
      expect(ch1.kind, ReaderSegmentKind.chapter);
      expect(ch1.chapterNumber, 1);
      expect(ch1.kicker, 'CHAPTER 1');
      expect(ch1.allowsDropCap, isTrue);

      final ch2 = open(4);
      expect(ch2.kind, ReaderSegmentKind.chapter);
      expect(ch2.chapterNumber, 2);
      expect(ch2.kicker, 'CHAPTER 2');

      // Epilogue + backmatter structural sections never become chapters.
      final epilogue = open(5);
      expect(epilogue.kind, ReaderSegmentKind.frontMatter);
      expect(epilogue.hasHeader, isFalse);
      expect(epilogue.allowsDropCap, isFalse);
      expect(epilogue.usesStructuredFrontMatterLayout, isFalse);

      for (var i = 6; i < segments.length; i++) {
        final back = open(i);
        expect(back.kind, ReaderSegmentKind.frontMatter, reason: segments[i].title);
        expect(back.kicker, isNull, reason: segments[i].title);
        expect(back.hasHeader, isFalse, reason: segments[i].title);
        expect(back.allowsDropCap, isFalse, reason: segments[i].title);
        expect(back.usesStructuredFrontMatterLayout, isTrue, reason: segments[i].title);
      }

      // Explicit body declaration still protects a real chapter titled "Cover".
      const proseCover = TextSegment(
        id: 'c0',
        title: 'Cover',
        text: 'He ducked behind the stone wall for cover as the wind howled.',
      );
      final coverChapter = resolveChapterOpening(
        segments: const [proseCover],
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(proseCover.text),
        bookTitle: 'Sea Chronicles',
        bookAuthor: 'Jane Author',
        readerPresentation: const {
          'c0': ReaderSectionPresentation(
            kind: ReaderSectionKind.body,
            hasDeclaredKind: true,
          ),
        },
      );
      expect(coverChapter.kind, ReaderSegmentKind.chapter);
      expect(coverChapter.chapterNumber, 1);
    });

    test('narrative prologues/epilogues/interludes retain Aa justify and indent on ordinary paragraphs while keeping publisher styles and chapter-only drop caps', () {
      const prologueSeg = TextSegment(
        id: 'p0',
        title: 'Prologue: The Storm',
        text: 'Prologue: The Storm\n\n'
            'A short epigraph\n\n'
            'First ordinary paragraph after the heading.\n\n'
            'Second ordinary paragraph should indent and justify.',
      );
      final opening = resolveChapterOpening(
        segments: const [prologueSeg],
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(prologueSeg.text),
        bookTitle: 'Sea Chronicles',
        bookAuthor: 'Jane Author',
        readerPresentation: const {
          'p0': ReaderSectionPresentation(
            kind: ReaderSectionKind.frontMatter,
            hasDeclaredKind: true,
            paragraphs: {
              0: ReaderParagraphPresentation(isHeading: true, isCentered: true),
              1: ReaderParagraphPresentation(isItalic: true, isCentered: true),
            },
          ),
        },
      );

      expect(opening.kind, ReaderSegmentKind.frontMatter);
      expect(opening.usesStructuredFrontMatterLayout, isFalse);
      expect(opening.allowsDropCap, isFalse);

      // Paragraph 0 (heading) & 1 (centered italic epigraph): no indent, no justify, no drop cap.
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 0,
          chunkCharOffset: 0,
          opening: opening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: false),
      );
      expect(opening.shouldJustifyParagraph(0, settingsJustify: true), isFalse);
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 1,
          chunkCharOffset: 0,
          opening: opening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: false),
      );
      expect(opening.shouldJustifyParagraph(1, settingsJustify: true), isFalse);

      // Ordinary prose paragraphs 2 & 3 retain Aa justify and indent, with dropCap false.
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 2,
          chunkCharOffset: 0,
          opening: opening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: true, dropCap: false),
      );
      expect(opening.shouldJustifyParagraph(2, settingsJustify: true), isTrue);
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 3,
          chunkCharOffset: 0,
          opening: opening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: true, dropCap: false),
      );
      expect(opening.shouldJustifyParagraph(3, settingsJustify: true), isTrue);

      // Plain prologue with heading directly followed by first prose paragraph:
      // first prose paragraph right after a heading omits first-line indent,
      // subsequent ordinary paragraphs indent, and neither gets a drop cap.
      const plainPrologue = TextSegment(
        id: 'p1',
        title: 'Interlude',
        text: 'Interlude\n\nOpening paragraph of interlude.\n\nSecond paragraph of interlude.',
      );
      final interludeOpening = resolveChapterOpening(
        segments: const [plainPrologue],
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(plainPrologue.text),
        bookTitle: 'Sea Chronicles',
        bookAuthor: 'Jane Author',
        readerPresentation: const {
          'p1': ReaderSectionPresentation(
            kind: ReaderSectionKind.frontMatter,
            hasDeclaredKind: true,
            paragraphs: {
              0: ReaderParagraphPresentation(isHeading: true),
            },
          ),
        },
      );
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 1,
          chunkCharOffset: 0,
          opening: interludeOpening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: false),
      );
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 2,
          chunkCharOffset: 0,
          opening: interludeOpening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: true, dropCap: false),
      );
      expect(interludeOpening.shouldJustifyParagraph(1, settingsJustify: true), isTrue);
      expect(interludeOpening.shouldJustifyParagraph(2, settingsJustify: true), isTrue);

      // Short structural dedication keeps structured layout (no indent, no justify).
      const dedication = TextSegment(
        id: 'd0',
        title: 'Dedication',
        text: 'For the quiet reader.\n\nLondon, 1901.',
      );
      final dedOpening = resolveChapterOpening(
        segments: const [dedication],
        segmentIndex: 0,
        paragraphs: splitSegmentParagraphsWithOffsets(dedication.text),
        bookTitle: 'Sea Chronicles',
        bookAuthor: 'Jane Author',
      );
      expect(dedOpening.usesStructuredFrontMatterLayout, isTrue);
      expect(
        paragraphDisplayFlags(
          paragraphIndex: 1,
          chunkCharOffset: 0,
          opening: dedOpening,
          settingsIndent: true,
          settingsDropCap: true,
        ),
        (indent: false, dropCap: false),
      );
      expect(dedOpening.shouldJustifyParagraph(1, settingsJustify: true), isFalse);
    });

    test('parses compound number words and decimal tokens cleanly without mid-token splits', () {
      ChapterOpeningData openTitle(String title) {
        final seg = TextSegment(
          id: 's0',
          title: title,
          text: '$title\n\nBody paragraph text follows here.',
        );
        return resolveChapterOpening(
          segments: [seg],
          segmentIndex: 0,
          paragraphs: splitSegmentParagraphsWithOffsets(seg.text),
          bookTitle: 'Novel',
          bookAuthor: 'Author',
        );
      }

      // Compound number words stay intact as whole tokens.
      final p21 = openTitle('Part Twenty-One');
      expect(p21.kind, ReaderSegmentKind.part);
      expect(p21.kicker, isNull);
      expect(p21.title, 'Part Twenty-One');

      final p21Space = openTitle('Part Twenty One');
      expect(p21Space.kind, ReaderSegmentKind.part);
      expect(p21Space.kicker, isNull);
      expect(p21Space.title, 'Part Twenty One');

      final p21Sub = openTitle('Part Twenty-One: The Reckoning');
      expect(p21Sub.kind, ReaderSegmentKind.part);
      expect(p21Sub.kicker, 'PART TWENTY-ONE');
      expect(p21Sub.title, 'The Reckoning');

      final p21Ord = openTitle('Part Twenty-First — Finale');
      expect(p21Ord.kind, ReaderSegmentKind.part);
      expect(p21Ord.kicker, 'PART TWENTY-FIRST');
      expect(p21Ord.title, 'Finale');

      // Decimal volume/section tokens stay intact as whole tokens.
      final vol12 = openTitle('Vol. 1.2');
      expect(vol12.kind, ReaderSegmentKind.part);
      expect(vol12.kicker, isNull);
      expect(vol12.title, 'Vol. 1.2');

      final vol12Sub = openTitle('Vol. 1.2: Finale');
      expect(vol12Sub.kind, ReaderSegmentKind.part);
      expect(vol12Sub.kicker, 'VOL. 1.2');
      expect(vol12Sub.title, 'Finale');

      final sec23 = openTitle('Section 2.3. Overview');
      expect(sec23.kind, ReaderSegmentKind.part);
      expect(sec23.kicker, 'SECTION 2.3');
      expect(sec23.title, 'Overview');

      // Malformed/non-number hyphenated or multi-dot titles preserve full title
      // as chapters instead of splitting mid-token.
      for (final preserved in const [
        'Part Twenty-Foo',
        'Vol. 1.2.3',
        'Vol. 1.2a',
        'Part IV-A',
        'Chapter 1.2.3',
        'Chapter Twenty-Foo',
      ]) {
        final o = openTitle(preserved);
        expect(o.kind, ReaderSegmentKind.chapter, reason: preserved);
        expect(o.title, preserved, reason: preserved);
      }

      // Legacy chapter separators and compound part separators work cleanly.
      final chapRomanDash = openTitle('CHAPTER I.—The Period');
      expect(chapRomanDash.kind, ReaderSegmentKind.chapter);
      expect(chapRomanDash.kicker, 'CHAPTER I');
      expect(chapRomanDash.title, 'The Period');

      final chapTightDot = openTitle('Chapter 5.Title');
      expect(chapTightDot.kind, ReaderSegmentKind.chapter);
      expect(chapTightDot.kicker, 'CHAPTER 5');
      expect(chapTightDot.title, 'Title');

      final chapWordTightDot = openTitle('Chapter One.Title');
      expect(chapWordTightDot.kind, ReaderSegmentKind.chapter);
      expect(chapWordTightDot.kicker, 'CHAPTER ONE');
      expect(chapWordTightDot.title, 'Title');

      final partRomanDash = openTitle('Part I.—Title');
      expect(partRomanDash.kind, ReaderSegmentKind.part);
      expect(partRomanDash.kicker, 'PART I');
      expect(partRomanDash.title, 'Title');

      final volDecimalDash = openTitle('Vol. 1.2.—Finale');
      expect(volDecimalDash.kind, ReaderSegmentKind.part);
      expect(volDecimalDash.kicker, 'VOL. 1.2');
      expect(volDecimalDash.title, 'Finale');

      // Chapter headings with compound words or decimals also avoid mid-token splits.
      final ch21 = openTitle('Chapter Twenty-One');
      expect(ch21.kind, ReaderSegmentKind.chapter);
      expect(ch21.kicker, isNull);
      expect(ch21.title, 'Chapter Twenty-One');

      final ch21Sub = openTitle('Chapter Twenty-One: Dawn');
      expect(ch21Sub.kind, ReaderSegmentKind.chapter);
      expect(ch21Sub.kicker, 'CHAPTER TWENTY-ONE');
      expect(ch21Sub.title, 'Dawn');

      final ch21Dash = openTitle('Chapter Twenty-One.—Dawn');
      expect(ch21Dash.kind, ReaderSegmentKind.chapter);
      expect(ch21Dash.kicker, 'CHAPTER TWENTY-ONE');
      expect(ch21Dash.title, 'Dawn');
    });

    test('narrative front-matter adds consistent gap after styled paragraphs under book indent with paginator parity', () {
      const prologueSeg = TextSegment(
        id: 'p0',
        title: 'Prologue',
        text: 'Prologue\n\nA centered epigraph.\n\nFirst prose.\n\nSecond prose.',
      );
      final paragraphs = splitSegmentParagraphsWithOffsets(prologueSeg.text);
      final opening = resolveChapterOpening(
        segments: const [prologueSeg],
        segmentIndex: 0,
        paragraphs: paragraphs,
        bookTitle: 'Sea Chronicles',
        bookAuthor: 'Jane Author',
        readerPresentation: const {
          'p0': ReaderSectionPresentation(
            kind: ReaderSectionKind.frontMatter,
            hasDeclaredKind: true,
            paragraphs: {
              0: ReaderParagraphPresentation(isHeading: true, isCentered: true),
              1: ReaderParagraphPresentation(isItalic: true, isCentered: true),
            },
          ),
        },
      );

      // Book-indent mode (`baseSpacing: 0.0`): styled rows 0 and 1 get 0.5em
      // (9.0 px at 18pt), ordinary prose rows 2 and 3 keep 0.0.
      expect(
        readerParagraphSpacingAfter(
          opening: opening,
          paragraphIndex: 0,
          fontSize: 18.0,
          baseSpacing: 0.0,
        ),
        9.0,
      );
      expect(
        readerParagraphSpacingAfter(
          opening: opening,
          paragraphIndex: 1,
          fontSize: 18.0,
          baseSpacing: 0.0,
        ),
        9.0,
      );
      expect(
        readerParagraphSpacingAfter(
          opening: opening,
          paragraphIndex: 2,
          fontSize: 18.0,
          baseSpacing: 0.0,
        ),
        0.0,
      );
      // Spaced mode (`baseSpacing: 13.5`) stays uniform across all rows.
      expect(
        readerParagraphSpacingAfter(
          opening: opening,
          paragraphIndex: 0,
          fontSize: 18.0,
          baseSpacing: 13.5,
        ),
        13.5,
      );

      // Measured pagination parity: each row is 20px tall; page height 48px
      // cannot fit row 0 (20) + styled gap (9) + row 1 (20) = 49 > 48, so row 1
      // moves to page 2 (and no trailing gap is charged after row 0 as last on page 1).
      // Whereas at 49px it fits row 0 + 9 + row 1 exactly, and at 40px page 2
      // fits ordinary prose row 2 (20) + 0 + row 3 (20) = 40 without extra gap.
      final tightPages = paginateByMeasuredHeightWithOffsets(
        paragraphs: paragraphs,
        geometry: MeasuredPageGeometry(
          firstRowWidth: 300,
          bodyRowWidth: 300,
          availableHeight: 48.0,
          paragraphSpacing: 0.0,
          spacingAfterParagraph: (prevIdx) => readerParagraphSpacingAfter(
            opening: opening,
            paragraphIndex: prevIdx,
            fontSize: 18.0,
            baseSpacing: 0.0,
          ),
        ),
        lineUnit: 20.0,
        measureChunk: (_, _, _, _) => 20.0,
      );
      expect(tightPages.length, 3);
      expect(tightPages[0].items.map((e) => e.paragraphIndex), [0]);
      expect(tightPages[1].items.map((e) => e.paragraphIndex), [1]);
      expect(tightPages[2].items.map((e) => e.paragraphIndex), [2, 3]);

      final exactPages = paginateByMeasuredHeightWithOffsets(
        paragraphs: paragraphs,
        geometry: MeasuredPageGeometry(
          firstRowWidth: 300,
          bodyRowWidth: 300,
          availableHeight: 49.0,
          paragraphSpacing: 0.0,
          spacingAfterParagraph: (prevIdx) => readerParagraphSpacingAfter(
            opening: opening,
            paragraphIndex: prevIdx,
            fontSize: 18.0,
            baseSpacing: 0.0,
          ),
        ),
        lineUnit: 20.0,
        measureChunk: (_, _, _, _) => 20.0,
      );
      expect(exactPages.length, 2);
      expect(exactPages[0].items.map((e) => e.paragraphIndex), [0, 1]);
      expect(exactPages[1].items.map((e) => e.paragraphIndex), [2, 3]);
    });

    test('readerPresentationHasEffectiveChanges skips generic body-only scans with no effective diff', () {
      const segments = [
        TextSegment(id: 's0', title: 'Chapter 1', text: 'Chapter 1\n\nLong opening prose.'),
        TextSegment(id: 's1', title: 'Colophon', text: 'Colophon\n\nPrinted in London.'),
      ];

      // Generic declared body/backmatter matching existing kinds with no
      // front-matter paragraph hints -> no repagination needed.
      expect(
        readerPresentationHasEffectiveChanges(
          segments: segments,
          bookTitle: 'Test Book',
          current: const {},
          candidate: const {
            's0': ReaderSectionPresentation(
              kind: ReaderSectionKind.body,
              hasDeclaredKind: true,
            ),
            's1': ReaderSectionPresentation(
              kind: ReaderSectionKind.body,
              hasDeclaredKind: true,
            ),
          },
        ),
        isFalse,
      );

      // Adding front-matter paragraph hints on Colophon IS an effective change.
      expect(
        readerPresentationHasEffectiveChanges(
          segments: segments,
          bookTitle: 'Test Book',
          current: const {},
          candidate: const {
            's1': ReaderSectionPresentation(
              kind: ReaderSectionKind.frontMatter,
              hasDeclaredKind: true,
              paragraphs: {0: ReaderParagraphPresentation(isHeading: true)},
            ),
          },
        ),
        isTrue,
      );

      // Changing a segment's resolved kind IS an effective change.
      expect(
        readerPresentationHasEffectiveChanges(
          segments: const [
            TextSegment(id: 's0', title: 'For You', text: 'Dedicated to friends.'),
          ],
          bookTitle: 'Test Book',
          current: const {},
          candidate: const {
            's0': ReaderSectionPresentation(
              kind: ReaderSectionKind.frontMatter,
              hasDeclaredKind: true,
            ),
          },
        ),
        isTrue,
      );
    });
  });
}
