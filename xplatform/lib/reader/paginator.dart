import '../alignment/aligner.dart';

// Mirrors `_wordSeparatorCodeUnits` in `alignment/aligner.dart` (the 26 BMP
// whitespace/newline scalars matching Foundation's `.whitespacesAndNewlines`;
// includes U+0085 NEL and U+200B ZWSP, excludes U+FEFF BOM). Keeping paragraph
// splitting, pagination word budgets, and char-span lookups on this exact set
// guarantees page word offsets match `tokenizeWords(segment.text)` 1:1.
const _kWordSeparatorCodeUnits = <int>{
  0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x0085, 0x00A0, 0x1680,
  0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008,
  0x2009, 0x200A, 0x200B, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000,
};

bool isWordSeparatorCodeUnit(int codeUnit) =>
    _kWordSeparatorCodeUnits.contains(codeUnit);

/// Split a chapter's raw text into display paragraphs while preserving the exact
/// `tokenizeWords(text)` sequence and word indices.
///
/// Blank lines (two or more line breaks separated only by word separators)
/// start a new paragraph; single internal line breaks collapse to a single
/// space; leading/trailing word separators are trimmed without stripping
/// non-separator characters such as U+FEFF.
List<String> splitSegmentParagraphs(String text) {
  final paragraphs = <String>[];
  final buffer = StringBuffer();
  String? pendingSep;

  void flushParagraph() {
    if (buffer.isNotEmpty) {
      paragraphs.add(buffer.toString());
      buffer.clear();
    }
    pendingSep = null;
  }

  var i = 0;
  final n = text.length;
  while (i < n) {
    if (isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
      final runStart = i;
      var lineBreaks = 0;
      while (i < n && isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
        final cu = text.codeUnitAt(i);
        if (cu == 0x000A) {
          lineBreaks++;
        } else if (cu == 0x000D) {
          lineBreaks++;
          if (i + 1 < n && text.codeUnitAt(i + 1) == 0x000A) {
            i++;
          }
        }
        i++;
      }
      if (lineBreaks >= 2) {
        flushParagraph();
      } else if (buffer.isNotEmpty) {
        pendingSep = lineBreaks == 1 ? ' ' : text.substring(runStart, i);
      }
    } else {
      final wordStart = i;
      while (i < n && !isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
        i++;
      }
      if (pendingSep != null) {
        buffer.write(pendingSep);
        pendingSep = null;
      }
      buffer.write(text.substring(wordStart, i));
    }
  }
  flushParagraph();
  return paragraphs;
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

/// Word-budget paginator. Mirrors the Apple build's split: ~170 words per
/// single page on desktop, ~110 words per page on mobile. When a paragraph
/// would push the running word count past the budget, close the page on the
/// nearest sentence boundary.
///
/// Output: list of [ReaderPage], each containing a list of paragraph strings
/// (and parallel [items] with segment-local word offsets) to render in order.
/// Sentence-level overflow keeps the same paragraph straddling two pages, with
/// continuation flags so the renderer can omit indentation on the continuation.
class ReaderPage {
  final List<String> paragraphs;
  final List<PagedParagraph> items;
  final bool startsContinuation;
  final bool endsContinuation;

  const ReaderPage({
    required this.paragraphs,
    this.items = const [],
    this.startsContinuation = false,
    this.endsContinuation = false,
  });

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

class Paginator {
  final int wordsPerPage;

  const Paginator({this.wordsPerPage = 170});

  /// `paragraphs` are already paragraph-split + soft-wrap-collapsed (via
  /// [splitSegmentParagraphs]).
  List<ReaderPage> paginate(List<String> paragraphs) {
    if (paragraphs.isEmpty) return const [];
    final pages = <ReaderPage>[];
    final current = <PagedParagraph>[];
    var currentWords = 0;
    var startsContinuation = false;

    void flush({required bool endsContinuation}) {
      if (current.isEmpty) return;
      final items = List<PagedParagraph>.unmodifiable(current);
      pages.add(ReaderPage(
        paragraphs: List<String>.unmodifiable(items.map((e) => e.text)),
        items: items,
        startsContinuation: startsContinuation,
        endsContinuation: endsContinuation,
      ));
      current.clear();
      currentWords = 0;
      startsContinuation = endsContinuation;
    }

    var segmentWordOffset = 0;
    for (var pIdx = 0; pIdx < paragraphs.length; pIdx++) {
      var remaining = paragraphs[pIdx];
      var chunkWordOffset = 0;
      while (true) {
        final remainingWords = _wordCount(remaining);
        if (currentWords + remainingWords <= wordsPerPage) {
          current.add(PagedParagraph(
            text: remaining,
            paragraphIndex: pIdx,
            startWordIndex: segmentWordOffset,
            wordCount: remainingWords,
            chunkWordOffset: chunkWordOffset,
          ));
          segmentWordOffset += remainingWords;
          currentWords += remainingWords;
          break;
        }
        // Try to split on a sentence boundary so the page closes cleanly.
        final budgetLeft = wordsPerPage - currentWords;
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
              wordCount: remainingWords,
              chunkWordOffset: chunkWordOffset,
            ));
            segmentWordOffset += remainingWords;
            currentWords += remainingWords;
            break;
          }
          flush(endsContinuation: false);
          continue;
        }
        final (head, tail) = split;
        final headWords = _wordCount(head);
        current.add(PagedParagraph(
          text: head,
          paragraphIndex: pIdx,
          startWordIndex: segmentWordOffset,
          wordCount: headWords,
          chunkWordOffset: chunkWordOffset,
        ));
        segmentWordOffset += headWords;
        chunkWordOffset += headWords;
        flush(endsContinuation: true);
        remaining = tail;
      }
    }
    flush(endsContinuation: false);
    return pages;
  }
}

int _wordCount(String s) => tokenizeWords(s).length;

String _trimWordSeparators(String s) {
  var start = 0;
  var end = s.length;
  while (start < end && isWordSeparatorCodeUnit(s.codeUnitAt(start))) {
    start++;
  }
  while (end > start && isWordSeparatorCodeUnit(s.codeUnitAt(end - 1))) {
    end--;
  }
  return s.substring(start, end);
}

/// Split `p` so that `head` ends at a sentence boundary and contains at
/// most `maxWords` words. Returns null if no usable boundary is reachable
/// (e.g. paragraph is one giant sentence longer than the budget).
(String head, String tail)? _splitOnSentence(
  String p, {
  required int maxWords,
}) {
  if (maxWords <= 0) return null;
  final boundaries = <int>[];
  for (var i = 0; i < p.length; i++) {
    final ch = p[i];
    if (ch == '.' || ch == '!' || ch == '?') {
      var j = i + 1;
      while (j < p.length &&
          (p[j] == '"' ||
              p[j] == "'" ||
              p[j] == '”' ||
              p[j] == '’' ||
              p[j] == ')')) {
        j++;
      }
      if (j >= p.length || isWordSeparatorCodeUnit(p.codeUnitAt(j))) {
        boundaries.add(j);
      }
    }
  }
  if (boundaries.isEmpty) return null;

  int? bestEnd;
  for (final end in boundaries) {
    final head = p.substring(0, end);
    final w = _wordCount(head);
    if (w == 0) continue;
    if (w <= maxWords) {
      bestEnd = end;
    } else {
      break;
    }
  }
  if (bestEnd == null) return null;
  final head = _trimWordSeparators(p.substring(0, bestEnd));
  final tail = _trimWordSeparators(p.substring(bestEnd));
  if (head.isEmpty || tail.isEmpty) return null;
  return (head, tail);
}
