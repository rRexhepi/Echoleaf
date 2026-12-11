import 'dart:math' as math;

import '../alignment/aligner.dart';

final RegExp _kParagraphBreakRe = RegExp(r'\n\s*\n');
final RegExp _kSoftWrapRe = RegExp(r'\s*\n\s*');
final RegExp _kWhitespaceRunRe = RegExp(r'\s+');
final RegExp _kLeadingWhitespaceRe = RegExp(r'^\s*');

/// A display-normalized paragraph alongside its exact 0-based starting word
/// index in `tokenizeWords(segment.text)`.
class SegmentParagraph {
  final String text;
  final int startWordIndex;

  const SegmentParagraph({
    required this.text,
    required this.startWordIndex,
  });
}

/// Split a chapter's raw text into display paragraphs using the exact legacy
/// blank-line / soft-wrap / trim rules (preserving existing page breaks and
/// chunk-local annotation offsets) while tracking each paragraph's exact
/// 0-based `tokenizeWords(text)` offset — even when leading/standalone BOM
/// (`U+FEFF`) characters are trimmed out of display text.
List<SegmentParagraph> splitSegmentParagraphsWithOffsets(String text) {
  final result = <SegmentParagraph>[];
  var wordCursor = 0;
  var sliceStart = 0;

  void consumeSlice(int start, int end) {
    final raw = text.substring(start, end);
    final rawTokenCount = tokenizeWords(raw).length;
    final normalized = raw.replaceAll(_kSoftWrapRe, ' ').trim();
    if (normalized.isNotEmpty) {
      final leadingDropped = _leadingDroppedTokens(raw);
      result.add(SegmentParagraph(
        text: normalized,
        startWordIndex: wordCursor + leadingDropped,
      ));
    }
    wordCursor += rawTokenCount;
  }

  for (final match in _kParagraphBreakRe.allMatches(text)) {
    consumeSlice(sliceStart, match.start);
    wordCursor += tokenizeWords(text.substring(match.start, match.end)).length;
    sliceStart = match.end;
  }
  consumeSlice(sliceStart, text.length);
  return result;
}

/// Convenience helper returning only the normalized paragraph strings.
List<String> splitSegmentParagraphs(String text) =>
    splitSegmentParagraphsWithOffsets(text)
        .map((p) => p.text)
        .toList(growable: false);

/// Number of `tokenizeWords` tokens stripped before the first non-`\s`
/// character of [raw]. Handles BOM (`U+FEFF`), which Dart's `.trim()` strips
/// while `tokenizeWords` treats as a non-separator character.
int _leadingDroppedTokens(String raw) {
  final leading = _kLeadingWhitespaceRe.firstMatch(raw)?.group(0) ?? '';
  if (leading.isEmpty) return 0;
  final prefixTokens = tokenizeWords(leading).length;
  if (prefixTokens == 0) return 0;
  if (leading.length < raw.length &&
      !isWordSeparatorCodeUnit(raw.codeUnitAt(leading.length - 1))) {
    // Final non-separator char in `leading` (e.g. BOM in "\uFEFFHello") was
    // part of the first retained word token rather than a separate token.
    return prefixTokens - 1;
  }
  return prefixTokens;
}

/// Character span `[start, end)` in [text] covering the inclusive local word
/// range `[startWord, endWord]` as tokenized by `tokenizeWords`.
///
/// For a multi-word range (e.g. a sentence), the span runs continuously from
/// the first character of [startWord] through the last character of [endWord],
/// including the separating spaces between them.
({int start, int end})? charSpanForWordRange(
  String text,
  int startWord,
  int endWord,
) {
  if (startWord < 0 || endWord < startWord) return null;
  var wordIdx = 0;
  int? spanStart;
  int? spanEnd;
  var i = 0;
  final n = text.length;
  while (i < n) {
    if (isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
      i++;
      continue;
    }
    final wordStart = i;
    while (i < n && !isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
      i++;
    }
    final wordEnd = i;
    if (wordIdx == startWord) {
      spanStart = wordStart;
    }
    if (wordIdx >= startWord && wordIdx <= endWord) {
      spanEnd = wordEnd;
      if (wordIdx == endWord) {
        return (start: spanStart!, end: spanEnd);
      }
    }
    wordIdx++;
  }
  if (spanStart != null && spanEnd != null) {
    return (start: spanStart, end: spanEnd);
  }
  return null;
}

/// One paragraph chunk rendered on a [ReaderPage], carrying its exact
/// chapter-relative word offset so read-along highlighting and tap-to-play
/// stay exact across repeated paragraphs and cross-page paragraph splits.
class PagedParagraph {
  final String text;

  /// 0-based index of the source paragraph within the chapter.
  final int paragraphIndex;

  /// 0-based segment-local word index of the first word in [text], matching
  /// `tokenizeWords(segment.text)`.
  final int startWordIndex;

  /// Number of `tokenizeWords` tokens in [text]. Zero for synthetic
  /// placeholders such as `(empty section)`.
  final int wordCount;

  /// 0-based word offset of this chunk within its source paragraph.
  final int chunkWordOffset;

  /// 0-based UTF-16 code-unit offset of [text] within its normalized source
  /// paragraph (`splitSegmentParagraphsWithOffsets(segment.text)[paragraphIndex].text`).
  final int chunkCharOffset;

  const PagedParagraph({
    required this.text,
    required this.paragraphIndex,
    required this.startWordIndex,
    required this.wordCount,
    this.chunkWordOffset = 0,
    this.chunkCharOffset = 0,
  });

  /// Inclusive segment-local index of the last word in [text], or
  /// `startWordIndex - 1` when [wordCount] is zero.
  int get endWordIndex => startWordIndex + wordCount - 1;
}

/// Word-budget paginator output page. [items] is the canonical list of
/// paragraph chunks with exact segment-local word offsets; [paragraphs] is a
/// derived view of their display text.
class ReaderPage {
  final List<PagedParagraph> items;
  final bool startsContinuation;
  final bool endsContinuation;

  /// Extra room added under every paragraph but the page's last, so the
  /// page's text ends at the last whole line its box holds
  /// ([MeasuredPageGeometry.maxGapStretch]). `0` everywhere else.
  final double gapStretch;

  const ReaderPage({
    required this.items,
    this.startsContinuation = false,
    this.endsContinuation = false,
    this.gapStretch = 0.0,
  });

  /// Synthetic placeholder page for an empty chapter section. `wordCount` is 0
  /// so read-along highlighting and page follow never target it.
  const ReaderPage.emptySection()
      : items = const [
          PagedParagraph(
            text: '(empty section)',
            paragraphIndex: 0,
            startWordIndex: 0,
            wordCount: 0,
          ),
        ],
        startsContinuation = false,
        endsContinuation = false,
        gapStretch = 0.0;

  List<String> get paragraphs =>
      [for (final item in items) item.text];

  /// Segment-local word index of the first real word on this page, or `null`
  /// for synthetic/empty pages.
  int? get firstWordIndex {
    for (final item in items) {
      if (item.wordCount > 0) return item.startWordIndex;
    }
    return null;
  }

  /// Inclusive segment-local word index of the last real word on this page, or
  /// `null` for synthetic/empty pages.
  int? get lastWordIndex {
    for (var i = items.length - 1; i >= 0; i--) {
      if (items[i].wordCount > 0) return items[i].endWordIndex;
    }
    return null;
  }
}

/// Word-budget paginator. Mirrors the Apple build's split: ~170 words per
/// single page on desktop, ~110 words per page on mobile. When a paragraph
/// would push the running word count past the budget, close the page on the
/// nearest sentence boundary.
class Paginator {
  final int wordsPerPage;

  const Paginator({this.wordsPerPage = 170});

  /// Paginates plain paragraph strings (sequential `tokenizeWords` offsets).
  List<ReaderPage> paginate(List<String> paragraphs) {
    if (paragraphs.isEmpty) return const [];
    final slices = <SegmentParagraph>[];
    var offset = 0;
    for (final p in paragraphs) {
      slices.add(SegmentParagraph(text: p, startWordIndex: offset));
      offset += tokenizeWords(p).length;
    }
    return paginateWithOffsets(slices);
  }

  /// Paginates [SegmentParagraph] entries carrying exact `tokenizeWords` start
  /// offsets while keeping page-break budgets identical to the legacy `\s+`
  /// word counter so existing books keep stable page breaks and annotations.
  List<ReaderPage> paginateWithOffsets(List<SegmentParagraph> paragraphs) {
    if (paragraphs.isEmpty) return const [];
    final pages = <ReaderPage>[];
    final current = <PagedParagraph>[];
    var currentBudgetWords = 0;
    var startsContinuation = false;

    void flush({required bool endsContinuation}) {
      if (current.isEmpty) return;
      pages.add(ReaderPage(
        items: List<PagedParagraph>.unmodifiable(current),
        startsContinuation: startsContinuation,
        endsContinuation: endsContinuation,
      ));
      current.clear();
      currentBudgetWords = 0;
      startsContinuation = endsContinuation;
    }

    for (var pIdx = 0; pIdx < paragraphs.length; pIdx++) {
      final entry = paragraphs[pIdx];
      var remaining = entry.text;
      var remainingBudgetWords = _budgetWordCount(remaining);
      var remainingTokens = tokenizeWords(remaining).length;
      var segmentWordOffset = entry.startWordIndex;
      var chunkWordOffset = 0;
      var chunkCharOffset = 0;
      while (true) {
        if (currentBudgetWords + remainingBudgetWords <= wordsPerPage) {
          current.add(PagedParagraph(
            text: remaining,
            paragraphIndex: pIdx,
            startWordIndex: segmentWordOffset,
            wordCount: remainingTokens,
            chunkWordOffset: chunkWordOffset,
            chunkCharOffset: chunkCharOffset,
          ));
          currentBudgetWords += remainingBudgetWords;
          break;
        }
        // Try to split on a sentence boundary so the page closes cleanly.
        final budgetLeft = wordsPerPage - currentBudgetWords;
        final split = _splitOnSentence(
          remaining,
          maxWords: budgetLeft > 0 ? budgetLeft : 1,
        );
        if (split == null) {
          // No reachable boundary. If page is non-empty, close it and try
          // again on a fresh page. If page is already empty (giant single-
          // sentence paragraph), force it on its own page.
          if (current.isEmpty) {
            current.add(PagedParagraph(
              text: remaining,
              paragraphIndex: pIdx,
              startWordIndex: segmentWordOffset,
              wordCount: remainingTokens,
              chunkWordOffset: chunkWordOffset,
              chunkCharOffset: chunkCharOffset,
            ));
            currentBudgetWords += remainingBudgetWords;
            break;
          }
          flush(endsContinuation: false);
          continue;
        }
        final (head, tail, headBudgetWords, gapDroppedTokens, tailLocalOffset) =
            split;
        final headTokens = tokenizeWords(head).length;
        current.add(PagedParagraph(
          text: head,
          paragraphIndex: pIdx,
          startWordIndex: segmentWordOffset,
          wordCount: headTokens,
          chunkWordOffset: chunkWordOffset,
          chunkCharOffset: chunkCharOffset,
        ));
        segmentWordOffset += headTokens + gapDroppedTokens;
        chunkWordOffset += headTokens + gapDroppedTokens;
        chunkCharOffset += tailLocalOffset;
        remainingBudgetWords -= headBudgetWords;
        remainingTokens -= headTokens + gapDroppedTokens;
        flush(endsContinuation: true);
        remaining = tail;
      }
    }
    flush(endsContinuation: false);
    return pages;
  }
}

int _budgetWordCount(String s) =>
    s.split(_kWhitespaceRunRe).where((w) => w.isNotEmpty).length;

/// Matches Dart `RegExp(r'\s')` single-code-unit whitespace so incremental
/// budget counting matches `_budgetWordCount` identically in O(maxWords).
/// Note: `U+0085` (NEL) is NOT matched by Dart's `\s` (unlike
/// `_kWordSeparatorCodeUnits` / `tokenizeWords`), so it is intentionally
/// omitted here to preserve legacy `\s+` page-break budgets.
bool _isDartWhitespace(int cu) =>
    cu == 0x0020 ||
    (cu >= 0x0009 && cu <= 0x000D) ||
    cu == 0x00A0 ||
    cu == 0x1680 ||
    (cu >= 0x2000 && cu <= 0x200A) ||
    cu == 0x2028 ||
    cu == 0x2029 ||
    cu == 0x202F ||
    cu == 0x205F ||
    cu == 0x3000 ||
    cu == 0xFEFF;

/// Split `p` so that `head` ends at a sentence boundary and contains at
/// most `maxWords` budget words. Scans incrementally from the left and stops
/// once `maxWords` is exceeded (O(maxWords) instead of O(p.length)).
(String head, String tail, int headBudgetWords, int gapDroppedTokens,
    int tailLocalOffset)? _splitOnSentence(
  String p, {
  required int maxWords,
}) {
  if (maxWords <= 0) return null;
  int? bestEnd;
  var bestBudgetWords = 0;
  var budgetWords = 0;
  var inWord = false;
  final n = p.length;

  for (var i = 0; i < n; i++) {
    final cu = p.codeUnitAt(i);
    if (_isDartWhitespace(cu)) {
      inWord = false;
      continue;
    }
    if (!inWord) {
      inWord = true;
      budgetWords++;
      if (budgetWords > maxWords) break;
    }
    if (cu == 0x2E /* . */ || cu == 0x21 /* ! */ || cu == 0x3F /* ? */) {
      var j = i + 1;
      while (j < n &&
          (p[j] == '"' ||
              p[j] == "'" ||
              p[j] == '”' ||
              p[j] == '’' ||
              p[j] == ')')) {
        j++;
      }
      if (j >= n || _isWs(p[j])) {
        bestEnd = j;
        bestBudgetWords = budgetWords;
        i = j - 1;
      }
    }
  }
  if (bestEnd == null) return null;
  final rawHead = p.substring(0, bestEnd);
  final rawTail = p.substring(bestEnd);
  final head = rawHead.trim();
  final tail = rawTail.trim();
  if (head.isEmpty || tail.isEmpty) return null;
  final leadingTrimmed = _kLeadingWhitespaceRe.firstMatch(rawTail)?.group(0)?.length ?? 0;
  final gapDropped = _leadingDroppedTokens(rawTail);
  return (head, tail, bestBudgetWords, gapDropped, bestEnd + leadingTrimmed);
}

bool _isWs(String ch) =>
    ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';

/// Per-page layout budget handed to [paginateByMeasuredHeight].
/// All values are in logical pixels. Mirrors `App/MeasuredPagination.swift`.
class MeasuredPageGeometry {
  /// Width passed to the measurer for the first paragraph on a page.
  final double firstRowWidth;

  /// Width passed to the measurer for subsequent paragraphs on a page.
  final double bodyRowWidth;

  /// Vertical height available for stacked paragraphs on pages `>= 1`
  /// (page surface minus card border, page padding, and footer).
  final double availableHeight;

  /// Vertical height available on page 0 of a chapter, which may reserve space
  /// for a wrapped chapter kicker. Defaults to [availableHeight].
  final double firstPageAvailableHeight;

  /// Vertical gap between stacked paragraphs on the same page.
  final double paragraphSpacing;

  /// Optional per-paragraph override returning the vertical gap placed after
  /// source [previousParagraphIndex] when another row follows it on the same
  /// page. Defaults to [paragraphSpacing] when omitted; never applied after
  /// the last row on a page.
  final double Function(int previousParagraphIndex)? spacingAfterParagraph;

  /// The leaves of a fold spread (brief 40 C17b) take three rules that every
  /// other layout leaves off:
  ///
  /// [oneLineHeads]: a paragraph's first line may end a page on its own when
  /// it fits whole, instead of the 1.5-line orphan guard.
  final bool oneLineHeads;

  /// [keepLastLines]: a paragraph's last line never starts the next page
  /// alone; the split moves one line back, or the whole paragraph moves on.
  final bool keepLastLines;

  /// [maxGapStretch]: when above 0, pages pack only down to the last whole
  /// line their box holds, and a page that does not end its chapter and has
  /// at least one paragraph gap spreads the room left above that line into
  /// those gaps, when that takes at most this much per gap
  /// ([ReaderPage.gapStretch]).
  final double maxGapStretch;

  const MeasuredPageGeometry({
    required this.firstRowWidth,
    required this.bodyRowWidth,
    required this.availableHeight,
    double? firstPageAvailableHeight,
    required this.paragraphSpacing,
    this.spacingAfterParagraph,
    this.oneLineHeads = false,
    this.keepLastLines = false,
    this.maxGapStretch = 0.0,
  }) : firstPageAvailableHeight = firstPageAvailableHeight ?? availableHeight;
}

/// Callback returning the rendered height of [text] laid out at [width].
typedef MeasureTextHeight = double Function(String text, double width);

/// Context-aware height measurement callback for
/// [paginateByMeasuredHeightWithOffsets]. Receives the source
/// [paragraphIndex] and UTF-16 [chunkCharOffset] so callers can apply exact
/// first-line indents and chapter-opening drop caps identically to the
/// renderer.
typedef MeasureParagraphChunkHeight = double Function(
  String text,
  int paragraphIndex,
  int chunkCharOffset,
  double width,
);

/// Optional callback returning extra vertical height (e.g. an inline note box)
/// rendered beneath [text] for source paragraph [paragraphIndex] starting at
/// [chunkCharOffset] in the source paragraph at [width].
typedef MeasureExtraRowHeight = double Function(
  String text,
  int paragraphIndex,
  int chunkCharOffset,
  double width,
);

List<({int start, int end})> _wordCharSpans(String text) {
  final spans = <({int start, int end})>[];
  var start = -1;
  for (var i = 0; i < text.length; i++) {
    if (isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
      if (start >= 0) {
        spans.add((start: start, end: i));
        start = -1;
      }
    } else if (start < 0) {
      start = i;
    }
  }
  if (start >= 0) {
    spans.add((start: start, end: text.length));
  }
  return spans;
}

/// Pure greedy height-packer taking plain paragraph strings (sequential
/// `tokenizeWords` offsets). Mirrors Swift's `paginateByMeasuredHeight`.
List<ReaderPage> paginateByMeasuredHeight({
  required List<String> paragraphs,
  required MeasuredPageGeometry geometry,
  required double lineUnit,
  required MeasureTextHeight measure,
  MeasureExtraRowHeight? extraHeight,
}) {
  if (paragraphs.isEmpty) return const [];
  final slices = <SegmentParagraph>[];
  var offset = 0;
  for (final p in paragraphs) {
    slices.add(SegmentParagraph(text: p, startWordIndex: offset));
    offset += tokenizeWords(p).length;
  }
  return paginateByMeasuredHeightWithOffsets(
    paragraphs: slices,
    geometry: geometry,
    lineUnit: lineUnit,
    measure: measure,
    extraHeight: extraHeight,
  );
}

/// Pure greedy height-packer preserving exact `tokenizeWords` offsets from
/// [splitSegmentParagraphsWithOffsets].
///
/// Rules (matching `App/MeasuredPagination.swift`):
/// - Pack paragraphs until the remaining vertical space cannot fit the next
///   paragraph.
/// - Split a straddling paragraph at the largest word boundary that fits, using
///   bounded galloping prefix probes so huge paragraphs never re-measure their
///   entire remaining tail on every page.
/// - Orphan guard: do not split a paragraph unless the head chunk is at least
///   `1.5 * lineUnit` tall; otherwise flush the page (when non-empty) and retry
///   the paragraph on a fresh page. With [MeasuredPageGeometry.oneLineHeads]
///   one whole line is enough.
/// - With [MeasuredPageGeometry.keepLastLines], a split never leaves a
///   paragraph's last line alone at the top of the next page.
/// - With [MeasuredPageGeometry.maxGapStretch], pages that do not end the
///   chapter may carry a [ReaderPage.gapStretch].
/// - Progress guarantee: on an already-empty page, always place at least 1 word
///   even if a single token exceeds the page height.
List<ReaderPage> paginateByMeasuredHeightWithOffsets({
  required List<SegmentParagraph> paragraphs,
  required MeasuredPageGeometry geometry,
  required double lineUnit,
  MeasureTextHeight? measure,
  MeasureParagraphChunkHeight? measureChunk,
  MeasureExtraRowHeight? extraHeight,
  int startParagraphIndex = 0,
}) {
  assert(
    measure != null || measureChunk != null,
    'Either measure or measureChunk must be provided.',
  );
  if (paragraphs.isEmpty || startParagraphIndex >= paragraphs.length) {
    return const [];
  }
  final firstIdx = math.max(0, startParagraphIndex);

  final pages = <ReaderPage>[];
  final current = <PagedParagraph>[];
  var used = 0.0;
  var startsContinuation = false;
  // Any head of one word or more is at least one whole line tall.
  final minHeadHeight =
      geometry.oneLineHeads ? 0.5 * lineUnit : 1.5 * lineUnit;
  // How far the box's last whole line sits above its bottom; on page 0 the
  // chapter opening takes its room from the top, so the same line ends the
  // same distance above the bottom there.
  // With [MeasuredPageGeometry.maxGapStretch] pages pack only to that line,
  // so a full page never ends below it and every stretched page ends on it.
  final levelSlack = geometry.maxGapStretch > 0 &&
          lineUnit > 0 &&
          geometry.availableHeight >= lineUnit
      ? geometry.availableHeight -
          (geometry.availableHeight / lineUnit).floor() * lineUnit
      : 0.0;

  /// The height the current page packs its rows into.
  double pageLimit() =>
      (pages.isEmpty
          ? geometry.firstPageAvailableHeight
          : geometry.availableHeight) -
      levelSlack;

  double gapStretchFor() {
    if (geometry.maxGapStretch <= 0 || current.length < 2) return 0.0;
    final leftover = pageLimit() - used;
    if (leftover <= 0) return 0.0;
    final perGap = leftover / (current.length - 1);
    return perGap <= geometry.maxGapStretch ? perGap : 0.0;
  }

  void flush({required bool endsContinuation, bool endsChapter = false}) {
    if (current.isEmpty) return;
    pages.add(ReaderPage(
      items: List<PagedParagraph>.unmodifiable(current),
      startsContinuation: startsContinuation,
      endsContinuation: endsContinuation,
      gapStretch: endsChapter ? 0.0 : gapStretchFor(),
    ));
    current.clear();
    used = 0.0;
    startsContinuation = endsContinuation;
  }

  void place({
    required int paragraphIndex,
    required String text,
    required int startWordIndex,
    required int wordCount,
    required int chunkWordOffset,
    required int chunkCharOffset,
    required double height,
    required double spacing,
  }) {
    current.add(PagedParagraph(
      text: text,
      paragraphIndex: paragraphIndex,
      startWordIndex: startWordIndex,
      wordCount: wordCount,
      chunkWordOffset: chunkWordOffset,
      chunkCharOffset: chunkCharOffset,
    ));
    used += spacing + height;
  }

  double measureText(
    String text,
    int pIdx,
    int chunkCharOffset,
    double width,
  ) =>
      measureChunk != null
          ? measureChunk(text, pIdx, chunkCharOffset, width)
          : measure!(text, width);

  double measureItem(
    String text,
    int pIdx,
    int chunkCharOffset,
    double width,
  ) {
    final base = measureText(text, pIdx, chunkCharOffset, width);
    if (extraHeight == null) return base;
    return base + extraHeight(text, pIdx, chunkCharOffset, width);
  }

  for (var pIdx = firstIdx; pIdx < paragraphs.length; pIdx++) {
    final entry = paragraphs[pIdx];
    final rawText = entry.text;
    if (rawText.isEmpty) continue;
    final spans = _wordCharSpans(rawText);

    // Zero-token spacer paragraph (e.g. lone ZWSP): preserve as an unsplittable
    // 0-word item matching legacy `Paginator` and row-key invariants.
    if (spans.isEmpty) {
      var firstOnPage = current.isEmpty;
      var width = firstOnPage ? geometry.firstRowWidth : geometry.bodyRowWidth;
      var spacing = firstOnPage
          ? 0.0
          : (geometry.spacingAfterParagraph?.call(current.last.paragraphIndex) ??
              geometry.paragraphSpacing);
      final pageHeight = pageLimit();
      var h = measureItem(rawText, pIdx, 0, width);
      if (!firstOnPage && used + spacing + h > pageHeight) {
        flush(endsContinuation: false);
        firstOnPage = true;
        width = geometry.firstRowWidth;
        spacing = 0.0;
        h = measureItem(rawText, pIdx, 0, width);
      }
      place(
        paragraphIndex: pIdx,
        text: rawText,
        startWordIndex: entry.startWordIndex,
        wordCount: 0,
        chunkWordOffset: 0,
        chunkCharOffset: 0,
        height: h,
        spacing: spacing,
      );
      continue;
    }

    final totalTok = spans.length;
    var startTok = 0;

    while (startTok < totalTok) {
      final firstOnPage = current.isEmpty;
      final width = firstOnPage ? geometry.firstRowWidth : geometry.bodyRowWidth;
      final spacing = firstOnPage
          ? 0.0
          : (geometry.spacingAfterParagraph?.call(current.last.paragraphIndex) ??
              geometry.paragraphSpacing);
      final pageHeight = pageLimit();
      final available = pageHeight - used - spacing;
      final remaining = totalTok - startTok;
      final chunkCharOffset = startTok == 0 ? 0 : spans[startTok].start;

      String sliceTokens(int endTok) {
        if (startTok == 0 && endTok == totalTok) return rawText;
        return rawText.substring(chunkCharOffset, spans[endTok - 1].end);
      }

      if (available <= 0) {
        if (!firstOnPage) {
          flush(endsContinuation: false);
          continue;
        }
        final headText = sliceTokens(startTok + 1);
        final h = measureItem(headText, pIdx, chunkCharOffset, width);
        place(
          paragraphIndex: pIdx,
          text: headText,
          startWordIndex: entry.startWordIndex + startTok,
          wordCount: 1,
          chunkWordOffset: startTok,
          chunkCharOffset: chunkCharOffset,
          height: h,
          spacing: spacing,
        );
        startTok += 1;
        flush(endsContinuation: startTok < totalTok);
        continue;
      }

      // Bounded prefix probe: estimate an upper-ish word count for `available`
      // and gallop upward until we bracket the overflow, so multi-page
      // paragraphs never repeatedly measure their entire remaining tail.
      final estimatedLines =
          lineUnit > 0 ? math.max(1, (available / lineUnit).ceil()) : 1;
      final initialStep = math.max(16, math.min(256, estimatedLines * 10));

      var lo = 1;
      var hi = remaining;
      var best = 0;
      var bestHeight = 0.0;
      var fitsAll = false;

      if (remaining <= initialStep) {
        final fullHeight =
            measureItem(sliceTokens(totalTok), pIdx, chunkCharOffset, width);
        if (fullHeight <= available) {
          fitsAll = true;
          best = remaining;
          bestHeight = fullHeight;
        } else {
          hi = remaining - 1;
        }
      } else {
        var step = initialStep;
        while (true) {
          final probe = math.min(remaining, step);
          final h = measureItem(
            sliceTokens(startTok + probe),
            pIdx,
            chunkCharOffset,
            width,
          );
          if (h <= available) {
            best = probe;
            bestHeight = h;
            if (probe == remaining) {
              fitsAll = true;
              break;
            }
            lo = probe + 1;
            step = probe * 2;
          } else {
            hi = probe - 1;
            break;
          }
        }
      }

      if (fitsAll) {
        place(
          paragraphIndex: pIdx,
          text: sliceTokens(totalTok),
          startWordIndex: entry.startWordIndex + startTok,
          wordCount: remaining,
          chunkWordOffset: startTok,
          chunkCharOffset: chunkCharOffset,
          height: bestHeight,
          spacing: spacing,
        );
        startTok = totalTok;
        continue;
      }

      // If the page is non-empty and the remaining vertical room is already
      // below the orphan threshold, no split chunk can pass `minHeadHeight` —
      // flush immediately without running binary search.
      if (!firstOnPage && available < minHeadHeight) {
        flush(endsContinuation: false);
        continue;
      }

      while (lo <= hi) {
        final mid = (lo + hi) >> 1;
        final h = measureItem(
          sliceTokens(startTok + mid),
          pIdx,
          chunkCharOffset,
          width,
        );
        if (h <= available) {
          best = mid;
          bestHeight = h;
          lo = mid + 1;
        } else {
          hi = mid - 1;
        }
      }

      var headWords = best;
      var headHeight = bestHeight;
      final leavesTail = (startTok + headWords) < totalTok;

      // Keep a paragraph's last line off the top of the next page: when the
      // rest is one line, end this page a line earlier.
      if (geometry.keepLastLines && headWords >= 1 && leavesTail) {
        final tailTok = startTok + headWords;
        // One line never holds this many words on a leaf, so a longer rest
        // is measured only that far.
        final probeEnd = math.min(totalTok, tailTok + 64);
        final tailOffset = spans[tailTok].start;
        final tailHeight = measureText(
          rawText.substring(tailOffset, spans[probeEnd - 1].end),
          pIdx,
          tailOffset,
          geometry.firstRowWidth,
        );
        if (tailHeight < 1.5 * lineUnit) {
          final limit = headHeight - 0.5 * lineUnit;
          var shorter = 0;
          var shorterHeight = 0.0;
          var l = 1;
          var h = headWords - 1;
          while (l <= h) {
            final mid = (l + h) >> 1;
            final mh = measureItem(
              sliceTokens(startTok + mid),
              pIdx,
              chunkCharOffset,
              width,
            );
            if (mh <= limit) {
              shorter = mid;
              shorterHeight = mh;
              l = mid + 1;
            } else {
              h = mid - 1;
            }
          }
          if (shorter >= 1) {
            headWords = shorter;
            headHeight = shorterHeight;
          } else if (!firstOnPage) {
            // A two-line paragraph: it moves on whole.
            headWords = 0;
          }
        }
      }

      if (headWords >= 1 && headHeight >= minHeadHeight && leavesTail) {
        final headText = sliceTokens(startTok + headWords);
        place(
          paragraphIndex: pIdx,
          text: headText,
          startWordIndex: entry.startWordIndex + startTok,
          wordCount: headWords,
          chunkWordOffset: startTok,
          chunkCharOffset: chunkCharOffset,
          height: headHeight,
          spacing: spacing,
        );
        startTok += headWords;
        flush(endsContinuation: true);
      } else if (!firstOnPage) {
        flush(endsContinuation: false);
      } else {
        final k = math.max(headWords, 1);
        final headText = sliceTokens(startTok + k);
        final h = k == headWords
            ? headHeight
            : measureItem(headText, pIdx, chunkCharOffset, width);
        place(
          paragraphIndex: pIdx,
          text: headText,
          startWordIndex: entry.startWordIndex + startTok,
          wordCount: k,
          chunkWordOffset: startTok,
          chunkCharOffset: chunkCharOffset,
          height: h,
          spacing: spacing,
        );
        startTok += k;
        flush(endsContinuation: startTok < totalTok);
      }
    }
  }

  flush(endsContinuation: false, endsChapter: true);
  return pages;
}

/// Bounded LRU cache of paginated chapters keyed by `(geometryKey, segmentKey)`.
/// Keeps recent geometry signatures (e.g. portrait, landscape, chrome-hidden)
/// warm so orientation and scale round-trips hit cache without unbounded growth.
class PaginationCache {
  final int maxGeometries;
  final Map<Object, Map<String, List<ReaderPage>>> _byGeometry = {};

  PaginationCache({this.maxGeometries = 4});

  List<ReaderPage>? get(Object geometryKey, String segmentKey) {
    final bucket = _byGeometry.remove(geometryKey);
    if (bucket == null) return null;
    _byGeometry[geometryKey] = bucket;
    return bucket[segmentKey];
  }

  void put(Object geometryKey, String segmentKey, List<ReaderPage> pages) {
    final bucket = _byGeometry.remove(geometryKey) ?? <String, List<ReaderPage>>{};
    _byGeometry[geometryKey] = bucket;
    bucket[segmentKey] = pages;
    while (_byGeometry.length > maxGeometries) {
      _byGeometry.remove(_byGeometry.keys.first);
    }
  }

  void invalidateAll() => _byGeometry.clear();
}

/// Converts a legacy saved [pageInChapter] (from the fixed word-budget
/// [Paginator] with [legacyWordsPerPage]: 110 mobile, 170 desktop) into the
/// segment-local `tokenizeWords` index of that legacy page's first word.
int legacyPageToFirstWordIndex(
  String segmentText, {
  required int pageInChapter,
  required int legacyWordsPerPage,
}) {
  if (pageInChapter <= 0) return 0;
  final paragraphs = splitSegmentParagraphsWithOffsets(segmentText);
  if (paragraphs.isEmpty) return 0;
  final legacyPages =
      Paginator(wordsPerPage: legacyWordsPerPage).paginateWithOffsets(paragraphs);
  if (legacyPages.isEmpty) return 0;
  final clamped = pageInChapter.clamp(0, legacyPages.length - 1);
  for (var i = clamped; i >= 0; i--) {
    final first = legacyPages[i].firstWordIndex;
    if (first != null) return first;
  }
  return 0;
}

/// Returns the 0-based page index in [pages] holding [wordIndex] (largest page
/// whose `firstWordIndex <= wordIndex`), or `null` when [pages] has no words.
int? pageIndexForWordOrNull(List<ReaderPage> pages, int wordIndex) {
  if (pages.isEmpty) return null;
  var lo = 0;
  var hi = pages.length - 1;
  var best = -1;
  var sawNull = false;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final start = pages[mid].firstWordIndex;
    if (start == null) {
      sawNull = true;
      break;
    }
    if (start <= wordIndex) {
      best = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (!sawNull) {
    if (best >= 0) return best;
    // wordIndex is smaller than the first page's firstWordIndex (e.g. leading
    // dropped BOM token): land on page 0.
    return pages.first.firstWordIndex != null ? 0 : null;
  }
  int? firstWordPage;
  int? linearBest;
  for (var i = 0; i < pages.length; i++) {
    final start = pages[i].firstWordIndex;
    if (start == null) continue;
    firstWordPage ??= i;
    if (start <= wordIndex) {
      linearBest = i;
    }
  }
  return linearBest ?? firstWordPage;
}

/// Returns the 0-based page index in [pages] holding [wordIndex], defaulting to
/// `0` when [pages] is empty or has no words.
int pageIndexForWord(List<ReaderPage> pages, int wordIndex) {
  if (pages.isEmpty || wordIndex <= 0) return 0;
  return pageIndexForWordOrNull(pages, wordIndex) ?? 0;
}
