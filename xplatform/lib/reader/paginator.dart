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

  const PagedParagraph({
    required this.text,
    required this.paragraphIndex,
    required this.startWordIndex,
    required this.wordCount,
    this.chunkWordOffset = 0,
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

  const ReaderPage({
    required this.items,
    this.startsContinuation = false,
    this.endsContinuation = false,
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
        endsContinuation = false;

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
      while (true) {
        if (currentBudgetWords + remainingBudgetWords <= wordsPerPage) {
          current.add(PagedParagraph(
            text: remaining,
            paragraphIndex: pIdx,
            startWordIndex: segmentWordOffset,
            wordCount: remainingTokens,
            chunkWordOffset: chunkWordOffset,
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
            ));
            currentBudgetWords += remainingBudgetWords;
            break;
          }
          flush(endsContinuation: false);
          continue;
        }
        final (head, tail, headBudgetWords, gapDroppedTokens) = split;
        final headTokens = tokenizeWords(head).length;
        current.add(PagedParagraph(
          text: head,
          paragraphIndex: pIdx,
          startWordIndex: segmentWordOffset,
          wordCount: headTokens,
          chunkWordOffset: chunkWordOffset,
        ));
        segmentWordOffset += headTokens + gapDroppedTokens;
        chunkWordOffset += headTokens + gapDroppedTokens;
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
(String head, String tail, int headBudgetWords, int gapDroppedTokens)?
    _splitOnSentence(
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
  final gapDropped = _leadingDroppedTokens(rawTail);
  return (head, tail, bestBudgetWords, gapDropped);
}

bool _isWs(String ch) =>
    ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r';
