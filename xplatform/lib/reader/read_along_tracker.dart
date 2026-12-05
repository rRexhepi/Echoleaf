import 'dart:math' as math;
import 'dart:typed_data';

import '../alignment/aligner.dart';
import '../alignment/alignment_types.dart';
import 'paginator.dart';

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
/// resolve in O(log N) time.
class ReadAlongTracker {
  static const double _kTimeEps = 1e-6;
  static const double _kAudioStartToleranceSeconds = 0.5;
  static const int _kCutMinUnmatchedWords = 50;
  static const double _kCutPaceFactor = 3.0;
  static const double _kFallbackCutMinSecondsPerWord = 0.1;
  static const int _kMaxHeadWords = 50;
  static const double _kHeadMaxGapSeconds = 3.0;

  final Map<String, _SegmentMeta> _segmentsById;
  final List<_SegmentMeta> _nonEmptySegments;
  final List<double> _audioWordStarts;
  final Int32List _badAudioStepPrefix;
  final List<_ResolvedWordAnchor> _wordAnchors;
  final List<_SentenceSpan> _sentences;
  double? _medianSecondsPerWord;
  int _headStartAudioIndex = -1;

  ReadAlongTracker(
    AlignmentMap alignment, {
    required List<TextSegment> segments,
  }) : _segmentsById = {},
       _nonEmptySegments = [],
       _audioWordStarts = alignment.audioWordStarts,
       _badAudioStepPrefix = _buildBadAudioPrefix(alignment.audioWordStarts),
       _wordAnchors = [],
       _sentences = [] {
    _indexSegments(segments);
    _indexWordAnchors(alignment.words);
    _indexSentenceSpans(alignment.sentences);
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
      final chapterRanges = wordCount > 0
          ? sentenceWordRanges(seg.text)
          : const <WordIndexRange>[];
      final paraScoped = _buildParagraphSentenceRanges(seg.text, wordCount);
      final meta = _SegmentMeta(
        id: seg.id,
        wordCount: wordCount,
        globalOffset: globalOffset,
        chapterSentenceRanges: chapterRanges,
        paragraphRanges: paraScoped.paragraphs,
        displaySentenceRanges: paraScoped.sentences,
      );
      _segmentsById[seg.id] = meta;
      if (wordCount > 0) {
        _nonEmptySegments.add(meta);
        globalOffset += wordCount;
      }
    }
  }

  static ({List<WordIndexRange> paragraphs, List<WordIndexRange> sentences})
  _buildParagraphSentenceRanges(String text, int segmentWordCount) {
    if (segmentWordCount <= 0) {
      return (
        paragraphs: const <WordIndexRange>[],
        sentences: const <WordIndexRange>[],
      );
    }
    final paragraphs = <WordIndexRange>[];
    final sentences = <WordIndexRange>[];
    for (final para in splitSegmentParagraphsWithOffsets(text)) {
      final paraWordCount = tokenizeWords(para.text).length;
      if (paraWordCount <= 0) continue;
      final paraStart = para.startWordIndex;
      final paraEnd = math.min(segmentWordCount, paraStart + paraWordCount);
      if (paraEnd <= paraStart) continue;
      paragraphs.add(WordIndexRange(paraStart, paraEnd));

      final localSentences = sentenceWordRanges(para.text);
      if (localSentences.isEmpty) {
        sentences.add(WordIndexRange(paraStart, paraEnd));
      } else {
        for (final r in localSentences) {
          final sStart = paraStart + r.start;
          final sEnd = math.min(paraEnd, paraStart + r.end);
          if (sEnd > sStart) {
            sentences.add(WordIndexRange(sStart, sEnd));
          }
        }
      }
    }
    return (paragraphs: paragraphs, sentences: sentences);
  }

  void _indexWordAnchors(List<WordAnchor> rawWords) {
    final audioLen = _audioWordStarts.length;
    for (final w in rawWords) {
      if (w.segmentId.isEmpty || w.wordIndex < 0) continue;
      if (!w.startSeconds.isFinite || w.startSeconds < 0) continue;
      if (!w.endSeconds.isFinite) continue;

      final seg = _segmentsById[w.segmentId];
      if (seg == null || w.wordIndex >= seg.wordCount) continue;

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
          globalWordIndex: seg.globalOffset + w.wordIndex,
          startSeconds: w.startSeconds,
          endSeconds: end,
          audioIndex: audioIndex,
        ),
      );
    }

    _wordAnchors.sort((a, b) {
      final byStart = a.startSeconds.compareTo(b.startSeconds);
      if (byStart != 0) return byStart;
      final byGlobal = a.globalWordIndex.compareTo(b.globalWordIndex);
      if (byGlobal != 0) return byGlobal;
      return a.audioIndex.compareTo(b.audioIndex);
    });

    final paces = <double>[];
    for (var i = 1; i < _wordAnchors.length; i++) {
      final a = _wordAnchors[i - 1];
      final b = _wordAnchors[i];
      final bookGap = b.globalWordIndex - a.globalWordIndex;
      final timeGap = b.startSeconds - a.startSeconds;
      if (bookGap > 0 && timeGap > 0) {
        paces.add(timeGap / bookGap);
      }
    }
    if (paces.length >= 3) {
      paces.sort();
      _medianSecondsPerWord = paces[paces.length ~/ 2];
    }

    if (_wordAnchors.isNotEmpty) {
      _headStartAudioIndex = _computeHeadStartAudioIndex(_wordAnchors.first);
    }
  }

  /// Computes the earliest audio-word index before [first] that belongs to
  /// continuous narration of the opening words of [first.segmentId], stopping
  /// at pre-roll silences (> [_kHeadMaxGapSeconds]) or [_kMaxHeadWords].
  int _computeHeadStartAudioIndex(_ResolvedWordAnchor first) {
    if (first.wordIndex <= 0 || first.audioIndex <= 0) return -1;
    if (!_audioStartsMatchAnchor(first)) return -1;

    final maxSteps = math.min(
      _kMaxHeadWords,
      math.min(first.wordIndex, first.audioIndex),
    );
    var k = first.audioIndex;
    for (var step = 0; step < maxSteps; step++) {
      final prev = _audioWordStarts[k - 1];
      final curr = _audioWordStarts[k];
      if (!prev.isFinite ||
          prev < 0 ||
          prev > curr ||
          curr - prev > _kHeadMaxGapSeconds) {
        break;
      }
      k--;
    }
    return k < first.audioIndex ? k : -1;
  }

  void _indexSentenceSpans(List<SentenceAnchor> rawSentences) {
    if (rawSentences.isEmpty) return;

    final rawBySegment = <String, List<_RawSentenceAnchor>>{};
    for (final s in rawSentences) {
      if (s.segmentId.isEmpty || s.sentenceIndex < 0) continue;
      if (!s.startSeconds.isFinite || s.startSeconds < 0) continue;
      if (!s.endSeconds.isFinite) continue;
      final seg = _segmentsById[s.segmentId];
      if (seg == null || seg.chapterSentenceRanges.isEmpty) continue;
      final end = s.endSeconds >= s.startSeconds
          ? s.endSeconds
          : s.startSeconds;
      (rawBySegment[s.segmentId] ??= []).add(
        _RawSentenceAnchor(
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
      final segSentences = entry.value;
      final segWords = wordsBySegment[segId] ?? const <_ResolvedWordAnchor>[];
      final seg = _segmentsById[segId]!;
      final chapterRanges = seg.chapterSentenceRanges;
      final displayRanges = seg.displaySentenceRanges;
      final mergedBySentence = <int, (double start, double end)>{};
      final List<WordIndexRange> emitRanges;

      if (_isNativeDartSentenceIndex(segSentences, segWords, chapterRanges)) {
        emitRanges = chapterRanges;
        for (final s in segSentences) {
          _mergeTimeInterval(
            mergedBySentence,
            s.sentenceIndex,
            s.startSeconds,
            s.endSeconds,
          );
        }
      } else {
        // Imported ICU (or mismatched) sentence anchors: map only when timed
        // word anchors inside the sentence interval identify one unambiguous
        // paragraph-bounded Dart sentence. Unmatched anchors and intervals
        // that straddle multiple sentences or paragraphs are skipped so query
        // time falls back to the interpolated word's sentence.
        emitRanges = displayRanges.isNotEmpty ? displayRanges : chapterRanges;
        for (final s in segSentences) {
          final inInterval = _wordsInInterval(
            segWords,
            s.startSeconds,
            s.endSeconds,
          );
          if (inInterval.isEmpty) continue;
          int? singleDartSentence;
          var ambiguous = false;
          for (final w in inInterval) {
            final idx = _rangeIndexForWord(emitRanges, w.wordIndex);
            if (idx == null) continue;
            if (singleDartSentence == null) {
              singleDartSentence = idx;
            } else if (singleDartSentence != idx) {
              ambiguous = true;
              break;
            }
          }
          if (singleDartSentence == null || ambiguous) continue;
          _mergeTimeInterval(
            mergedBySentence,
            singleDartSentence,
            s.startSeconds,
            s.endSeconds,
          );
        }
      }

      for (final merged in mergedBySentence.entries) {
        final r = emitRanges[merged.key];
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
    }

    _sentences.sort((a, b) {
      final byStart = a.startSeconds.compareTo(b.startSeconds);
      if (byStart != 0) return byStart;
      final byEnd = a.endSeconds.compareTo(b.endSeconds);
      if (byEnd != 0) return byEnd;
      return a.startWordIndex.compareTo(b.startWordIndex);
    });
  }

  /// True when every sentence anchor's `sentenceIndex` is in bounds for Dart's
  /// `sentenceWordRanges` and agrees with all timed word anchors in its
  /// interval (also true for sentence-only maps with no word anchors).
  static bool _isNativeDartSentenceIndex(
    List<_RawSentenceAnchor> segSentences,
    List<_ResolvedWordAnchor> segWords,
    List<WordIndexRange> ranges,
  ) {
    for (final s in segSentences) {
      if (s.sentenceIndex >= ranges.length) return false;
      if (segWords.isEmpty) continue;
      final inInterval = _wordsInInterval(
        segWords,
        s.startSeconds,
        s.endSeconds,
      );
      if (inInterval.isEmpty) continue;
      final target = ranges[s.sentenceIndex];
      final allInTarget = inInterval.every(
        (w) => w.wordIndex >= target.start && w.wordIndex < target.end,
      );
      if (!allInTarget) return false;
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

  static int? _rangeIndexForWord(List<WordIndexRange> ranges, int wordIdx) {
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

    final first = _wordAnchors.first;
    if (t < first.startSeconds) {
      return _headWordHighlight(first, t);
    }

    final idx = _lastWordAnchorAtOrBefore(t);
    final prev = _wordAnchors[idx];
    if (idx == _wordAnchors.length - 1) {
      return _tailWordHighlight(prev, t);
    }

    final next = _wordAnchors[idx + 1];
    final timeSpan = next.startSeconds - prev.startSeconds;
    final bookSpan = next.globalWordIndex - prev.globalWordIndex;
    if (timeSpan <= 0 || bookSpan <= 0) {
      return _singleWord(prev.segmentId, prev.wordIndex);
    }

    if (_isLikelyCut(prev, next, bookSpan, timeSpan)) {
      return _cutWordHighlight(prev, next, bookSpan, t);
    }

    final fraction = _intervalFraction(prev, next, t, timeSpan);
    final offset = (fraction * bookSpan).floor().clamp(0, bookSpan - 1);
    if (prev.segmentId == next.segmentId) {
      return _singleWord(prev.segmentId, prev.wordIndex + offset);
    }

    final resolved = _fromGlobalWord(prev.globalWordIndex + offset);
    if (resolved != null) {
      return _singleWord(resolved.segmentId, resolved.wordIndex);
    }
    return _singleWord(prev.segmentId, prev.wordIndex);
  }

  ReadAlongHighlight? _headWordHighlight(_ResolvedWordAnchor first, double t) {
    if (_headStartAudioIndex < 0 ||
        t < _audioWordStarts[_headStartAudioIndex]) {
      return null;
    }
    final k = _lastAudioStartAtOrBefore(
      t,
      _headStartAudioIndex,
      first.audioIndex - 1,
    );
    final wordIndex = (first.wordIndex - (first.audioIndex - k)).clamp(
      0,
      first.wordIndex - 1,
    );
    return _singleWord(first.segmentId, wordIndex);
  }

  ReadAlongHighlight _tailWordHighlight(_ResolvedWordAnchor last, double t) {
    if (t > last.startSeconds && _audioStartsMatchAnchor(last)) {
      final seg = _segmentsById[last.segmentId]!;
      final remaining = (seg.wordCount - 1) - last.wordIndex;
      if (remaining > 0) {
        final maxAudioIdx = math.min(
          _audioWordStarts.length - 1,
          last.audioIndex + remaining,
        );
        if (maxAudioIdx > last.audioIndex &&
            _isValidAudioSlice(last.audioIndex, maxAudioIdx)) {
          final k = _lastAudioStartAtOrBefore(t, last.audioIndex, maxAudioIdx);
          final delta = (k - last.audioIndex).clamp(0, remaining);
          return _singleWord(last.segmentId, last.wordIndex + delta);
        }
      }
    }
    return _singleWord(last.segmentId, last.wordIndex);
  }

  /// Advances 1:1 through reliable `audioWordStarts` during an abridged cut
  /// (bounded to the current segment and strictly before [next]), then jumps
  /// across the omitted text once playback reaches [next.startSeconds].
  ReadAlongHighlight _cutWordHighlight(
    _ResolvedWordAnchor prev,
    _ResolvedWordAnchor next,
    int bookSpan,
    double t,
  ) {
    if (_hasReliableAudioSlice(prev, next) &&
        t >= _audioWordStarts[prev.audioIndex]) {
      final audioSpan = next.audioIndex - prev.audioIndex;
      final segRemaining =
          (_segmentsById[prev.segmentId]!.wordCount - 1) - prev.wordIndex;
      var maxDelta = math.min(bookSpan - 1, audioSpan - 1);
      if (prev.segmentId != next.segmentId) {
        maxDelta = math.min(maxDelta, segRemaining);
      }
      if (maxDelta > 0) {
        final k = _lastAudioStartAtOrBefore(
          t,
          prev.audioIndex,
          next.audioIndex - 1,
        );
        final delta = (k - prev.audioIndex).clamp(0, maxDelta);
        return _singleWord(prev.segmentId, prev.wordIndex + delta);
      }
    }
    return _singleWord(prev.segmentId, prev.wordIndex);
  }

  ReadAlongHighlight? _sentenceHighlightAt(
    double t,
    ReadAlongHighlight? wordHit,
  ) {
    final sIdx = _lastSentenceSpanAtOrBefore(t);
    if (sIdx >= 0) {
      final span = _sentences[sIdx];
      if (t <= span.endSeconds) {
        if (wordHit == null) {
          final bounded = _constrainToParagraph(
            span.segmentId,
            span.startWordIndex,
            span.endWordIndex,
            span.startWordIndex,
          );
          return ReadAlongHighlight(
            segmentId: span.segmentId,
            wordIndex: bounded.start,
            startWordIndex: bounded.start,
            endWordIndex: bounded.end,
          );
        }
        if (wordHit.segmentId == span.segmentId &&
            wordHit.wordIndex >= span.startWordIndex &&
            wordHit.wordIndex <= span.endWordIndex) {
          // Use the timed span only when the tracked word lies inside its
          // paragraph-constrained range so page-follow and underline always
          // agree; otherwise fall through to the tracked word's display
          // sentence.
          final bounded = _constrainToParagraph(
            span.segmentId,
            span.startWordIndex,
            span.endWordIndex,
            wordHit.wordIndex,
          );
          if (wordHit.wordIndex >= bounded.start &&
              wordHit.wordIndex <= bounded.end) {
            return ReadAlongHighlight(
              segmentId: span.segmentId,
              wordIndex: wordHit.wordIndex,
              startWordIndex: bounded.start,
              endWordIndex: bounded.end,
            );
          }
        }
      }
    }

    if (wordHit != null) {
      final seg = _segmentsById[wordHit.segmentId];
      if (seg != null) {
        final display = seg.displaySentenceRanges;
        final displayIdx = _rangeIndexForWord(display, wordHit.wordIndex);
        if (displayIdx != null) {
          final r = display[displayIdx];
          if (r.end > r.start) {
            return ReadAlongHighlight(
              segmentId: wordHit.segmentId,
              wordIndex: wordHit.wordIndex,
              startWordIndex: r.start,
              endWordIndex: r.end - 1,
            );
          }
        }
        final chapterIdx = _rangeIndexForWord(
          seg.chapterSentenceRanges,
          wordHit.wordIndex,
        );
        if (chapterIdx != null) {
          final r = seg.chapterSentenceRanges[chapterIdx];
          if (r.end > r.start) {
            final bounded = _constrainToParagraph(
              wordHit.segmentId,
              r.start,
              r.end - 1,
              wordHit.wordIndex,
            );
            return ReadAlongHighlight(
              segmentId: wordHit.segmentId,
              wordIndex: wordHit.wordIndex,
              startWordIndex: bounded.start,
              endWordIndex: bounded.end,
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
      final bounded = _constrainToParagraph(
        span.segmentId,
        span.startWordIndex,
        span.endWordIndex,
        span.startWordIndex,
      );
      return ReadAlongHighlight(
        segmentId: span.segmentId,
        wordIndex: bounded.start,
        startWordIndex: bounded.start,
        endWordIndex: bounded.end,
      );
    }
    return null;
  }

  /// Intersects a sentence paint range `[startWord, endWord]` with the
  /// original paragraph containing the active word so headings/bylines without
  /// terminal punctuation never merge with adjacent prose paragraphs.
  ({int start, int end}) _constrainToParagraph(
    String segmentId,
    int startWord,
    int endWord,
    int activeWord,
  ) {
    final paraRanges = _segmentsById[segmentId]?.paragraphRanges;
    if (paraRanges == null || paraRanges.isEmpty) {
      return (start: startWord, end: endWord);
    }
    final probe = activeWord.clamp(startWord, endWord);
    final pIdx = _rangeIndexForWord(paraRanges, probe);
    if (pIdx == null) return (start: startWord, end: endWord);
    final p = paraRanges[pIdx];
    final clampedStart = math.max(startWord, p.start);
    final clampedEnd = math.min(endWord, p.end - 1);
    if (clampedEnd < clampedStart) {
      return (start: startWord, end: endWord);
    }
    return (start: clampedStart, end: clampedEnd);
  }

  bool _isLikelyCut(
    _ResolvedWordAnchor prev,
    _ResolvedWordAnchor next,
    int bookSpan,
    double timeSpan,
  ) {
    if (bookSpan - 1 <= _kCutMinUnmatchedWords) return false;

    final pace = timeSpan / bookSpan;
    final median = _medianSecondsPerWord;
    if (median != null && median > 0) {
      return pace < median / _kCutPaceFactor ||
          pace > median * _kCutPaceFactor;
    }

    if (_hasReliableAudioSlice(prev, next)) {
      final audioSpan = next.audioIndex - prev.audioIndex;
      return audioSpan < bookSpan / _kCutPaceFactor ||
          audioSpan > bookSpan * _kCutPaceFactor;
    }

    return pace < _kFallbackCutMinSecondsPerWord;
  }

  double _intervalFraction(
    _ResolvedWordAnchor prev,
    _ResolvedWordAnchor next,
    double t,
    double timeSpan,
  ) {
    final ap = prev.audioIndex;
    final af = next.audioIndex;
    if (_hasReliableAudioSlice(prev, next) &&
        t >= _audioWordStarts[ap] &&
        t < _audioWordStarts[af]) {
      final k = _lastAudioStartAtOrBefore(t, ap, af - 1);
      final dt = _audioWordStarts[k + 1] - _audioWordStarts[k];
      final sub = dt > 0
          ? ((t - _audioWordStarts[k]) / dt).clamp(0.0, 1.0)
          : 0.0;
      return (((k - ap) + sub) / (af - ap)).clamp(0.0, 1.0);
    }
    return ((t - prev.startSeconds) / timeSpan).clamp(0.0, 1.0);
  }

  bool _audioStartsMatchAnchor(_ResolvedWordAnchor anchor) {
    final idx = anchor.audioIndex;
    if (idx < 0 || idx >= _audioWordStarts.length) return false;
    final start = _audioWordStarts[idx];
    return start.isFinite &&
        start >= 0 &&
        (start - anchor.startSeconds).abs() <= _kAudioStartToleranceSeconds;
  }

  bool _hasReliableAudioSlice(
    _ResolvedWordAnchor prev,
    _ResolvedWordAnchor next,
  ) =>
      prev.audioIndex >= 0 &&
      next.audioIndex > prev.audioIndex &&
      _isValidAudioSlice(prev.audioIndex, next.audioIndex) &&
      _audioStartsMatchAnchor(prev) &&
      _audioStartsMatchAnchor(next);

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
  final List<WordIndexRange> chapterSentenceRanges;
  final List<WordIndexRange> paragraphRanges;
  final List<WordIndexRange> displaySentenceRanges;

  const _SegmentMeta({
    required this.id,
    required this.wordCount,
    required this.globalOffset,
    required this.chapterSentenceRanges,
    required this.paragraphRanges,
    required this.displaySentenceRanges,
  });
}

class _ResolvedWordAnchor {
  final String segmentId;
  final int wordIndex;
  final int globalWordIndex;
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
  final int sentenceIndex;
  final double startSeconds;
  final double endSeconds;

  const _RawSentenceAnchor({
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
