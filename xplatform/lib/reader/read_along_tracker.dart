import 'dart:math' as math;
import 'dart:typed_data';

import '../alignment/aligner.dart';
import '../alignment/alignment_types.dart';

/// User-selected read-along highlighting granularity while an aligned
/// audiobook plays.
enum ReadAlongMode {
  off,
  word,
  sentence;

  /// Parses a stored enum [name], defaulting to [ReadAlongMode.sentence] when
  /// unset or unrecognized.
  static ReadAlongMode parse(String? raw) => ReadAlongMode.values.firstWhere(
    (v) => v.name == raw,
    orElse: () => ReadAlongMode.sentence,
  );
}

/// Active read-along highlight in segment-local, zero-based word coordinates.
///
/// [wordIndex] is the current spoken word used for page-follow.
/// [startWordIndex] and [endWordIndex] are the inclusive paint range within
/// [segmentId] (`startWordIndex == endWordIndex == wordIndex` in word mode).
class ReadAlongHighlight {
  final String segmentId;
  final int wordIndex;
  final int startWordIndex;
  final int endWordIndex;

  const ReadAlongHighlight({
    required this.segmentId,
    required this.wordIndex,
    required this.startWordIndex,
    required this.endWordIndex,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReadAlongHighlight &&
          segmentId == other.segmentId &&
          wordIndex == other.wordIndex &&
          startWordIndex == other.startWordIndex &&
          endWordIndex == other.endWordIndex;

  @override
  int get hashCode =>
      Object.hash(segmentId, wordIndex, startWordIndex, endWordIndex);

  @override
  String toString() =>
      'ReadAlongHighlight(segmentId: $segmentId, wordIndex: $wordIndex, '
      'startWordIndex: $startWordIndex, endWordIndex: $endWordIndex)';
}

/// Maps audiobook playback position to the active word or sentence highlight
/// using an [AlignmentMap] and the book's [TextSegment]s.
///
/// Queries are pure and stateless so arbitrary seeks and playback-rate changes
/// resolve cleanly in O(log N) time.
class ReadAlongTracker {
  static const double _kTimeEps = 1e-6;
  static const double _kAudioStartToleranceSeconds = 0.5;
  static const int _kCutMinWords = 50;
  static const double _kCutMinSecondsPerWord = 0.05;

  final bool _hasSegments;
  final Map<String, _SegmentMeta> _segmentsById;
  final List<_SegmentMeta> _nonEmptySegments;
  final List<double> _audioWordStarts;
  final Int32List _badAudioStepPrefix;
  final List<_ResolvedWordAnchor> _wordAnchors;
  final List<_SentenceSpan> _sentences;

  ReadAlongTracker(
    AlignmentMap alignment, {
    List<TextSegment> segments = const [],
  }) : _hasSegments = segments.isNotEmpty,
       _segmentsById = {},
       _nonEmptySegments = [],
       _audioWordStarts = alignment.audioWordStarts,
       _badAudioStepPrefix = _buildBadAudioPrefix(alignment.audioWordStarts),
       _wordAnchors = [],
       _sentences = [] {
    _indexSegments(segments);
    _indexWordAnchors(alignment.words);
    _indexSentenceSpans(alignment);
  }

  /// Resolves the active highlight at [positionSeconds] (in source audio
  /// seconds) for [mode].
  ///
  /// [outputLatencySeconds] is subtracted after scaling by [playbackRate]
  /// (`effectiveTime = max(0, positionSeconds - outputLatencySeconds * rate)`),
  /// matching iOS read-along timing compensation.
  ReadAlongHighlight? highlightAt({
    required double positionSeconds,
    required double playbackRate,
    required ReadAlongMode mode,
    double outputLatencySeconds = 0,
  }) {
    if (mode == ReadAlongMode.off) return null;
    if (!positionSeconds.isFinite || positionSeconds < 0) return null;

    final effectiveRate =
        (playbackRate.isFinite && playbackRate > 0) ? playbackRate : 1.0;
    final effectiveLatency =
        (outputLatencySeconds.isFinite && outputLatencySeconds > 0)
        ? outputLatencySeconds
        : 0.0;
    final t = math.max(0.0, positionSeconds - effectiveLatency * effectiveRate);

    final wordHit = _wordHighlightAt(t);
    if (mode == ReadAlongMode.word) return wordHit;

    return _sentenceHighlightAt(t, wordHit);
  }

  void _indexSegments(List<TextSegment> segments) {
    var globalOffset = 0;
    for (final seg in segments) {
      if (seg.id.isEmpty || _segmentsById.containsKey(seg.id)) continue;
      final wordCount = tokenizeWords(seg.text).length;
      final ranges = wordCount > 0
          ? sentenceWordRanges(seg.text)
          : const <WordIndexRange>[];
      final meta = _SegmentMeta(
        id: seg.id,
        wordCount: wordCount,
        globalOffset: globalOffset,
        sentenceRanges: ranges,
      );
      _segmentsById[seg.id] = meta;
      if (wordCount > 0) {
        _nonEmptySegments.add(meta);
        globalOffset += wordCount;
      }
    }
  }

  void _indexWordAnchors(List<WordAnchor> rawWords) {
    final audioLen = _audioWordStarts.length;
    for (final w in rawWords) {
      if (w.segmentId.isEmpty || w.wordIndex < 0) continue;
      if (!w.startSeconds.isFinite || w.startSeconds < 0) continue;
      if (!w.endSeconds.isFinite) continue;

      int? globalWordIndex;
      if (_hasSegments) {
        final seg = _segmentsById[w.segmentId];
        if (seg == null || w.wordIndex >= seg.wordCount) continue;
        globalWordIndex = seg.globalOffset + w.wordIndex;
      }

      final end = w.endSeconds >= w.startSeconds
          ? w.endSeconds
          : w.startSeconds;
      final audioIndex = (w.audioIndex >= 0 && w.audioIndex < audioLen)
          ? w.audioIndex
          : -1;
      _wordAnchors.add(
        _ResolvedWordAnchor(
          segmentId: w.segmentId,
          wordIndex: w.wordIndex,
          globalWordIndex: globalWordIndex,
          startSeconds: w.startSeconds,
          endSeconds: end,
          audioIndex: audioIndex,
        ),
      );
    }

    _wordAnchors.sort((a, b) {
      final byStart = a.startSeconds.compareTo(b.startSeconds);
      if (byStart != 0) return byStart;
      final ga = a.globalWordIndex;
      final gb = b.globalWordIndex;
      if (ga != null && gb != null) {
        final byGlobal = ga.compareTo(gb);
        if (byGlobal != 0) return byGlobal;
      }
      final byWord = a.wordIndex.compareTo(b.wordIndex);
      if (byWord != 0) return byWord;
      return a.audioIndex.compareTo(b.audioIndex);
    });
  }

  void _indexSentenceSpans(AlignmentMap alignment) {
    if (alignment.sentences.isEmpty) return;

    final rawBySegment = <String, List<_RawSentenceAnchor>>{};
    for (final s in alignment.sentences) {
      if (s.segmentId.isEmpty || s.sentenceIndex < 0) continue;
      if (!s.startSeconds.isFinite || s.startSeconds < 0) continue;
      if (!s.endSeconds.isFinite) continue;
      if (_hasSegments) {
        final seg = _segmentsById[s.segmentId];
        if (seg == null || seg.wordCount == 0) continue;
      }
      final end = s.endSeconds >= s.startSeconds
          ? s.endSeconds
          : s.startSeconds;
      (rawBySegment[s.segmentId] ??= []).add(
        _RawSentenceAnchor(
          segmentId: s.segmentId,
          sentenceIndex: s.sentenceIndex,
          startSeconds: s.startSeconds,
          endSeconds: end,
        ),
      );
    }
    if (rawBySegment.isEmpty) return;

    final wordsBySegment = <String, List<_ResolvedWordAnchor>>{};
    for (final w in _wordAnchors) {
      (wordsBySegment[w.segmentId] ??= []).add(w);
    }

    for (final entry in rawBySegment.entries) {
      final segId = entry.key;
      final rawSentences = entry.value;
      final segWords = wordsBySegment[segId] ?? const <_ResolvedWordAnchor>[];
      final ranges = _segmentsById[segId]?.sentenceRanges;

      if (ranges != null && ranges.isNotEmpty) {
        final usesDirectIndex = _usesDirectSentenceIndex(
          rawSentences,
          segWords,
          ranges,
          alignment.modelIdentifier,
        );
        final mergedByDartSentence = <int, (double start, double end)>{};

        if (usesDirectIndex) {
          for (final s in rawSentences) {
            if (s.sentenceIndex >= ranges.length) continue;
            _mergeTimeInterval(
              mergedByDartSentence,
              s.sentenceIndex,
              s.startSeconds,
              s.endSeconds,
            );
          }
        } else {
          // Apple-imported (ICU) or mismatched sentence index space: never
          // index into Dart sentenceWordRanges by sentenceIndex. Map only via
          // timed word anchors inside each imported sentence interval.
          for (final s in rawSentences) {
            final inInterval = _wordsInInterval(
              segWords,
              s.startSeconds,
              s.endSeconds,
            );
            if (inInterval.isEmpty) continue;
            final dartSentence = _bestDartSentenceForWords(inInterval, ranges);
            if (dartSentence == null) continue;
            _mergeTimeInterval(
              mergedByDartSentence,
              dartSentence,
              s.startSeconds,
              s.endSeconds,
            );
          }
        }

        for (final merged in mergedByDartSentence.entries) {
          final r = ranges[merged.key];
          if (r.end <= r.start) continue;
          _sentences.add(
            _SentenceSpan(
              segmentId: segId,
              startWordIndex: r.start,
              endWordIndex: r.end - 1,
              startSeconds: merged.value.$1,
              endSeconds: merged.value.$2,
            ),
          );
        }
      } else if (!_hasSegments) {
        for (final s in rawSentences) {
          final inInterval = _wordsInInterval(
            segWords,
            s.startSeconds,
            s.endSeconds,
          );
          if (inInterval.isEmpty) continue;
          var minWord = inInterval.first.wordIndex;
          var maxWord = minWord;
          for (var i = 1; i < inInterval.length; i++) {
            final wi = inInterval[i].wordIndex;
            if (wi < minWord) minWord = wi;
            if (wi > maxWord) maxWord = wi;
          }
          _sentences.add(
            _SentenceSpan(
              segmentId: segId,
              startWordIndex: minWord,
              endWordIndex: maxWord,
              startSeconds: s.startSeconds,
              endSeconds: s.endSeconds,
            ),
          );
        }
      }
    }

    _sentences.sort((a, b) {
      final byStart = a.startSeconds.compareTo(b.startSeconds);
      if (byStart != 0) return byStart;
      final byEnd = a.endSeconds.compareTo(b.endSeconds);
      if (byEnd != 0) return byEnd;
      return a.startWordIndex.compareTo(b.startWordIndex);
    });
  }

  static bool _usesDirectSentenceIndex(
    List<_RawSentenceAnchor> rawSentences,
    List<_ResolvedWordAnchor> segWords,
    List<WordIndexRange> ranges,
    String modelIdentifier,
  ) {
    // Apple WhisperKit alignments use ICU sentence boundaries, which diverge
    // from Dart's sentenceWordRanges.
    if (modelIdentifier.startsWith('openai_whisper')) return false;

    for (final s in rawSentences) {
      if (s.sentenceIndex >= ranges.length) return false;
    }

    if (segWords.isNotEmpty) {
      for (final s in rawSentences) {
        final inInterval = _wordsInInterval(
          segWords,
          s.startSeconds,
          s.endSeconds,
        );
        if (inInterval.isEmpty) continue;
        final target = ranges[s.sentenceIndex];
        final anyInTarget = inInterval.any(
          (w) => w.wordIndex >= target.start && w.wordIndex < target.end,
        );
        if (!anyInTarget) return false;
      }
    }

    return true;
  }

  static void _mergeTimeInterval(
    Map<int, (double start, double end)> map,
    int key,
    double start,
    double end,
  ) {
    final prev = map[key];
    if (prev == null) {
      map[key] = (start, end);
    } else {
      map[key] = (math.min(prev.$1, start), math.max(prev.$2, end));
    }
  }

  static List<_ResolvedWordAnchor> _wordsInInterval(
    List<_ResolvedWordAnchor> segWords,
    double startSeconds,
    double endSeconds,
  ) {
    if (segWords.isEmpty) return const [];
    final minStart = startSeconds - _kTimeEps;
    final maxEnd = endSeconds + _kTimeEps;

    // Binary search for first word with startSeconds >= minStart.
    var lo = 0;
    var hi = segWords.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (segWords[mid].startSeconds < minStart) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }

    final exact = <_ResolvedWordAnchor>[];
    final byStart = <_ResolvedWordAnchor>[];
    for (var i = lo; i < segWords.length; i++) {
      final w = segWords[i];
      if (w.startSeconds > maxEnd) break;
      byStart.add(w);
      if (w.endSeconds <= maxEnd) {
        exact.add(w);
      }
    }
    return exact.isNotEmpty ? exact : byStart;
  }

  static int? _bestDartSentenceForWords(
    List<_ResolvedWordAnchor> words,
    List<WordIndexRange> ranges,
  ) {
    final counts = <int, int>{};
    for (final w in words) {
      final idx = _sentenceIndexForWord(ranges, w.wordIndex);
      if (idx != null) {
        counts[idx] = (counts[idx] ?? 0) + 1;
      }
    }
    if (counts.isEmpty) return null;
    int? bestIdx;
    var bestCount = -1;
    for (final entry in counts.entries) {
      if (entry.value > bestCount ||
          (entry.value == bestCount &&
              (bestIdx == null || entry.key < bestIdx))) {
        bestIdx = entry.key;
        bestCount = entry.value;
      }
    }
    return bestIdx;
  }

  static int? _sentenceIndexForWord(List<WordIndexRange> ranges, int wordIdx) {
    var lo = 0;
    var hi = ranges.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final r = ranges[mid];
      if (wordIdx < r.start) {
        hi = mid - 1;
      } else if (wordIdx >= r.end) {
        lo = mid + 1;
      } else {
        return mid;
      }
    }
    return null;
  }

  ReadAlongHighlight? _wordHighlightAt(double t) {
    if (_wordAnchors.isEmpty) return null;
    if (t < _wordAnchors.first.startSeconds) return null;

    final idx = _lastWordAnchorAtOrBefore(t);
    final prev = _wordAnchors[idx];

    if (idx == _wordAnchors.length - 1) {
      return _tailWordHighlight(prev, t);
    }

    final next = _wordAnchors[idx + 1];
    final timeSpan = next.startSeconds - prev.startSeconds;
    if (timeSpan <= 0) {
      return _singleWord(prev.segmentId, prev.wordIndex);
    }

    final fraction = _intervalFraction(prev, next, t, timeSpan);

    if (prev.segmentId == next.segmentId) {
      final bookSpan = next.wordIndex - prev.wordIndex;
      if (bookSpan <= 0) {
        return _singleWord(prev.segmentId, prev.wordIndex);
      }
      if (_isLikelyCut(bookSpan, timeSpan)) {
        return _singleWord(prev.segmentId, prev.wordIndex);
      }
      final offset = (fraction * bookSpan).floor().clamp(0, bookSpan - 1);
      return _singleWord(prev.segmentId, prev.wordIndex + offset);
    }

    if (_hasSegments &&
        prev.globalWordIndex != null &&
        next.globalWordIndex != null) {
      final bookSpan = next.globalWordIndex! - prev.globalWordIndex!;
      if (bookSpan <= 0 || _isLikelyCut(bookSpan, timeSpan)) {
        return _singleWord(prev.segmentId, prev.wordIndex);
      }
      final offset = (fraction * bookSpan).floor().clamp(0, bookSpan - 1);
      final resolved = _fromGlobalWord(prev.globalWordIndex! + offset);
      if (resolved != null) {
        return _singleWord(resolved.segmentId, resolved.wordIndex);
      }
    }

    // Without segment word counts we cannot infer where prev's chapter ends.
    return _singleWord(prev.segmentId, prev.wordIndex);
  }

  ReadAlongHighlight _tailWordHighlight(_ResolvedWordAnchor last, double t) {
    if (_hasSegments && t > last.startSeconds && last.audioIndex >= 0) {
      final seg = _segmentsById[last.segmentId];
      if (seg != null) {
        final remaining = (seg.wordCount - 1) - last.wordIndex;
        if (remaining > 0) {
          final maxAudioIdx = math.min(
            _audioWordStarts.length - 1,
            last.audioIndex + remaining,
          );
          if (maxAudioIdx > last.audioIndex &&
              _isValidAudioSlice(last.audioIndex, maxAudioIdx) &&
              (_audioWordStarts[last.audioIndex] - last.startSeconds).abs() <=
                  _kAudioStartToleranceSeconds) {
            final k = _lastAudioStartAtOrBefore(
              t,
              last.audioIndex,
              maxAudioIdx,
            );
            final delta = (k - last.audioIndex).clamp(0, remaining);
            return _singleWord(last.segmentId, last.wordIndex + delta);
          }
        }
      }
    }
    return _singleWord(last.segmentId, last.wordIndex);
  }

  ReadAlongHighlight? _sentenceHighlightAt(
    double t,
    ReadAlongHighlight? wordHit,
  ) {
    final sIdx = _lastSentenceSpanAtOrBefore(t);
    if (sIdx >= 0) {
      final span = _sentences[sIdx];
      if (t <= span.endSeconds) {
        final wi = (wordHit != null && wordHit.segmentId == span.segmentId)
            ? wordHit.wordIndex.clamp(span.startWordIndex, span.endWordIndex)
            : span.startWordIndex;
        return ReadAlongHighlight(
          segmentId: span.segmentId,
          wordIndex: wi,
          startWordIndex: span.startWordIndex,
          endWordIndex: span.endWordIndex,
        );
      }
    }

    if (wordHit != null) {
      final ranges = _segmentsById[wordHit.segmentId]?.sentenceRanges;
      if (ranges != null && ranges.isNotEmpty) {
        final rangeIdx = _sentenceIndexForWord(ranges, wordHit.wordIndex);
        if (rangeIdx != null) {
          final r = ranges[rangeIdx];
          if (r.end > r.start) {
            return ReadAlongHighlight(
              segmentId: wordHit.segmentId,
              wordIndex: wordHit.wordIndex,
              startWordIndex: r.start,
              endWordIndex: r.end - 1,
            );
          }
        }
      }
      return wordHit;
    }

    // Sentence-only map (no word anchors): hold the most recent sentence once
    // past pre-roll.
    if (sIdx >= 0) {
      final span = _sentences[sIdx];
      return ReadAlongHighlight(
        segmentId: span.segmentId,
        wordIndex: span.startWordIndex,
        startWordIndex: span.startWordIndex,
        endWordIndex: span.endWordIndex,
      );
    }
    return null;
  }

  double _intervalFraction(
    _ResolvedWordAnchor prev,
    _ResolvedWordAnchor next,
    double t,
    double timeSpan,
  ) {
    final ap = prev.audioIndex;
    final af = next.audioIndex;
    if (ap >= 0 &&
        af > ap &&
        _isValidAudioSlice(ap, af) &&
        (_audioWordStarts[ap] - prev.startSeconds).abs() <=
            _kAudioStartToleranceSeconds &&
        (_audioWordStarts[af] - next.startSeconds).abs() <=
            _kAudioStartToleranceSeconds &&
        t >= _audioWordStarts[ap] &&
        t < _audioWordStarts[af]) {
      final k = _lastAudioStartAtOrBefore(t, ap, af - 1);
      final dt = _audioWordStarts[k + 1] - _audioWordStarts[k];
      final sub = dt > 0 ? ((t - _audioWordStarts[k]) / dt).clamp(0.0, 1.0) : 0.0;
      return (((k - ap) + sub) / (af - ap)).clamp(0.0, 1.0);
    }
    return ((t - prev.startSeconds) / timeSpan).clamp(0.0, 1.0);
  }

  static bool _isLikelyCut(int bookSpan, double timeSpan) =>
      bookSpan > _kCutMinWords &&
      (timeSpan / bookSpan) < _kCutMinSecondsPerWord;

  bool _isValidAudioSlice(int startIdx, int endIdx) {
    if (startIdx < 0 ||
        endIdx >= _audioWordStarts.length ||
        startIdx >= endIdx) {
      return false;
    }
    final first = _audioWordStarts[startIdx];
    if (!first.isFinite || first < 0) return false;
    return _badAudioStepPrefix[endIdx] - _badAudioStepPrefix[startIdx] == 0;
  }

  int _lastAudioStartAtOrBefore(double t, int lo, int hi) {
    var left = lo;
    var right = hi;
    var best = lo;
    while (left <= right) {
      final mid = (left + right) >> 1;
      if (_audioWordStarts[mid] <= t) {
        best = mid;
        left = mid + 1;
      } else {
        right = mid - 1;
      }
    }
    return best;
  }

  int _lastWordAnchorAtOrBefore(double t) {
    var lo = 0;
    var hi = _wordAnchors.length - 1;
    var best = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_wordAnchors[mid].startSeconds <= t) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }

  int _lastSentenceSpanAtOrBefore(double t) {
    if (_sentences.isEmpty || t < _sentences.first.startSeconds) return -1;
    var lo = 0;
    var hi = _sentences.length - 1;
    var best = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (_sentences[mid].startSeconds <= t) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }

  ({String segmentId, int wordIndex})? _fromGlobalWord(int globalWord) {
    if (_nonEmptySegments.isEmpty || globalWord < 0) return null;
    var lo = 0;
    var hi = _nonEmptySegments.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final seg = _nonEmptySegments[mid];
      if (globalWord < seg.globalOffset) {
        hi = mid - 1;
      } else if (globalWord >= seg.globalOffset + seg.wordCount) {
        lo = mid + 1;
      } else {
        return (segmentId: seg.id, wordIndex: globalWord - seg.globalOffset);
      }
    }
    return null;
  }

  static ReadAlongHighlight _singleWord(String segmentId, int wordIndex) =>
      ReadAlongHighlight(
        segmentId: segmentId,
        wordIndex: wordIndex,
        startWordIndex: wordIndex,
        endWordIndex: wordIndex,
      );

  static Int32List _buildBadAudioPrefix(List<double> starts) {
    final n = starts.length;
    if (n == 0) return Int32List(0);
    final prefix = Int32List(n);
    var badCount = 0;
    for (var i = 1; i < n; i++) {
      final prev = starts[i - 1];
      final curr = starts[i];
      if (!prev.isFinite ||
          prev < 0 ||
          !curr.isFinite ||
          curr < 0 ||
          curr < prev) {
        badCount++;
      }
      prefix[i] = badCount;
    }
    return prefix;
  }
}

class _SegmentMeta {
  final String id;
  final int wordCount;
  final int globalOffset;
  final List<WordIndexRange> sentenceRanges;

  const _SegmentMeta({
    required this.id,
    required this.wordCount,
    required this.globalOffset,
    required this.sentenceRanges,
  });
}

class _ResolvedWordAnchor {
  final String segmentId;
  final int wordIndex;
  final int? globalWordIndex;
  final double startSeconds;
  final double endSeconds;
  final int audioIndex;

  const _ResolvedWordAnchor({
    required this.segmentId,
    required this.wordIndex,
    required this.globalWordIndex,
    required this.startSeconds,
    required this.endSeconds,
    required this.audioIndex,
  });
}

class _RawSentenceAnchor {
  final String segmentId;
  final int sentenceIndex;
  final double startSeconds;
  final double endSeconds;

  const _RawSentenceAnchor({
    required this.segmentId,
    required this.sentenceIndex,
    required this.startSeconds,
    required this.endSeconds,
  });
}

class _SentenceSpan {
  final String segmentId;
  final int startWordIndex;
  final int endWordIndex;
  final double startSeconds;
  final double endSeconds;

  const _SentenceSpan({
    required this.segmentId,
    required this.startWordIndex,
    required this.endWordIndex,
    required this.startSeconds,
    required this.endSeconds,
  });
}
