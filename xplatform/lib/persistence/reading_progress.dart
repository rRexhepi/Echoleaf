import '../alignment/aligner.dart' show isWordSeparatorCodeUnit;
import '../alignment/alignment_types.dart';

/// Builds cumulative word offsets for [segments] using the shared aligner
/// tokenizer boundaries (`isWordSeparatorCodeUnit`), returning a list of length
/// `segments.length + 1` where `offsets[i]` is the 0-based book-global index of
/// segment `i`'s first word and `offsets.last` is the total book word count.
List<int> bookWordOffsets(List<TextSegment> segments) {
  final offsets = <int>[0];
  var total = 0;
  for (final segment in segments) {
    final text = segment.text;
    var insideWord = false;
    for (var i = 0; i < text.length; i++) {
      final isWord = !isWordSeparatorCodeUnit(text.codeUnitAt(i));
      if (isWord && !insideWord) total++;
      insideWord = isWord;
    }
    offsets.add(total);
  }
  return offsets;
}

/// Counts total tokenized words across [segments] using the shared aligner
/// word separator definition.
int countBookWords(List<TextSegment> segments) => bookWordOffsets(segments).last;

/// Converts a `(segmentIndex, wordIndex)` pair into a 0-based book-global word
/// index using the shared tokenizer.
int globalWordIndexFor(
  List<TextSegment> segments, {
  required int segmentIndex,
  required int wordIndex,
  List<int>? wordOffsets,
}) {
  if (segments.isEmpty) return 0;
  final offsets = wordOffsets ?? bookWordOffsets(segments);
  final segIdx = segmentIndex.clamp(0, segments.length - 1);
  final segStart = offsets[segIdx];
  final segWordCount = offsets[segIdx + 1] - segStart;
  final clampedLocal = wordIndex.clamp(0, segWordCount);
  return segStart + clampedLocal;
}

/// Maps a 0-based book-global word index back to `(segmentIndex, wordIndex)` in
/// [segments], skipping zero-word segments and clamping out-of-range inputs.
({int segmentIndex, int wordIndex}) segmentPositionForGlobalWord(
  List<TextSegment> segments,
  int globalWordIndex, {
  List<int>? wordOffsets,
}) {
  if (segments.isEmpty) return (segmentIndex: 0, wordIndex: 0);
  final offsets = wordOffsets ?? bookWordOffsets(segments);
  final total = offsets.last;
  if (total <= 0) return (segmentIndex: 0, wordIndex: 0);

  if (globalWordIndex <= 0) {
    for (var i = 0; i < segments.length; i++) {
      if (offsets[i + 1] > offsets[i]) {
        return (segmentIndex: i, wordIndex: 0);
      }
    }
    return (segmentIndex: 0, wordIndex: 0);
  }

  if (globalWordIndex >= total) {
    for (var i = segments.length - 1; i >= 0; i--) {
      final segLen = offsets[i + 1] - offsets[i];
      if (segLen > 0) {
        return (segmentIndex: i, wordIndex: segLen - 1);
      }
    }
    return (segmentIndex: segments.length - 1, wordIndex: 0);
  }

  var lo = 0;
  var hi = segments.length - 1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    final start = offsets[mid];
    final end = offsets[mid + 1];
    if (globalWordIndex < start) {
      hi = mid - 1;
    } else if (globalWordIndex >= end) {
      lo = mid + 1;
    } else {
      return (segmentIndex: mid, wordIndex: globalWordIndex - start);
    }
  }
  return (segmentIndex: 0, wordIndex: 0);
}

/// Whole reading percent `0..100` using exact integer truncation
/// (`clamped * 100 ~/ total`) so values like `29 / 100` never suffer floating
/// point drift and values before the end never round prematurely to `100`.
///
/// Falls back to `currentPage / totalPages` ONLY when the book has no text
/// words (`totalWordCount == 0` or `null`) and a positive `totalPages` is
/// known (e.g., a textless PDF). Returns `null` when unopened or unknown.
int? computeReadingPercent({
  int? globalWordIndex,
  int? totalWordCount,
  int? currentPage,
  int? totalPages,
}) {
  if (totalWordCount != null && totalWordCount > 0) {
    if (globalWordIndex == null) return null;
    final clamped = globalWordIndex.clamp(0, totalWordCount);
    return (clamped * 100) ~/ totalWordCount;
  }
  if ((totalWordCount == null || totalWordCount == 0) &&
      totalPages != null &&
      totalPages > 0 &&
      currentPage != null) {
    final clamped = currentPage.clamp(0, totalPages);
    return (clamped * 100) ~/ totalPages;
  }
  return null;
}

/// Truncates [dt] to UTC millisecond wire precision so freshness comparisons
/// and re-exports remain idempotent across platforms.
DateTime truncateToUtcMillis(DateTime dt) => DateTime.fromMillisecondsSinceEpoch(
  dt.toUtc().millisecondsSinceEpoch,
  isUtc: true,
);

/// Formats [dt] as UTC ISO 8601 with exactly three fractional digits
/// (e.g. `2026-12-07T13:15:00.123Z`).
String iso8601UtcMillis(DateTime dt) {
  final u = truncateToUtcMillis(dt);
  String pad(int n, int width) => n.toString().padLeft(width, '0');
  return '${pad(u.year, 4)}-${pad(u.month, 2)}-${pad(u.day, 2)}'
      'T${pad(u.hour, 2)}:${pad(u.minute, 2)}:${pad(u.second, 2)}'
      '.${pad(u.millisecond, 3)}Z';
}
