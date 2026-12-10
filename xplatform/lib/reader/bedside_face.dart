import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../alignment/aligner.dart' show isWordSeparatorCodeUnit;
import '../alignment/alignment_types.dart';
import '../audio/audio_coordinator.dart';
import '../audio/audio_player.dart';
import '../audio/audiobook_chapters.dart';
import '../persistence/library_storage.dart';
import '../platform/form_factor.dart';
import '../theme.dart';
import 'read_along_tracker.dart';
import 'reader_settings.dart';
import 'reader_theme.dart';

/// Live snapshot of book + alignment state pushed from `ReaderScreen` so
/// [BedsideListeningFace] updates if alignment finishes or extends while open.
@immutable
class BedsideBookState {
  final StoredBook book;
  final AlignmentMap? alignment;
  final ReadAlongTracker? tracker;

  const BedsideBookState({
    required this.book,
    this.alignment,
    this.tracker,
  });
}

Color _dimWithContrastFloor(
  Color fg,
  Color bg,
  double amount,
  double minRatio,
) {
  final dimmed = Color.lerp(fg, bg, amount)!;
  if (readerContrastRatio(dimmed, bg) >= minRatio) return dimmed;
  if (readerContrastRatio(fg, bg) <= minRatio) return fg;
  var lo = 0.0;
  var hi = amount;
  for (var i = 0; i < 8; i++) {
    final mid = (lo + hi) / 2.0;
    if (readerContrastRatio(Color.lerp(fg, bg, mid)!, bg) >= minRatio) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return Color.lerp(fg, bg, lo)!;
}

/// Dimming-aware colour tokens for [BedsideListeningFace].
///
/// Light themes keep the reading palette; night themes deepen the canvas toward
/// black and soften ink, accent, and cover brightness while enforcing a WCAG
/// contrast floor so low-contrast custom dark themes stay legible.
@immutable
class BedsidePalette {
  final Color background;
  final Color surface;
  final Color sentenceInk;
  final Color litWordInk;
  final Color litWordBackground;
  final Color secondaryInk;
  final Color accent;
  final Color onAccent;
  final Color track;
  final Color border;
  final Color coverScrim;
  final bool isDimmed;

  const BedsidePalette({
    required this.background,
    required this.surface,
    required this.sentenceInk,
    required this.litWordInk,
    required this.litWordBackground,
    required this.secondaryInk,
    required this.accent,
    required this.onAccent,
    required this.track,
    required this.border,
    required this.coverScrim,
    required this.isDimmed,
  });

  factory BedsidePalette.fromReaderPalette(ReaderPalette palette) {
    if (!palette.isDark) {
      return BedsidePalette(
        background: palette.background,
        surface: readerSurfaceChrome(palette),
        sentenceInk: palette.ink.withValues(alpha: 0.88),
        litWordInk: palette.wordInk,
        litWordBackground: palette.word,
        secondaryInk: palette.muted,
        accent: palette.accent,
        onAccent: palette.onAccent,
        track: palette.line,
        border: palette.line,
        coverScrim: Colors.transparent,
        isDimmed: false,
      );
    }

    final bg = Color.lerp(palette.background, Colors.black, 0.55)!;
    final surface = Color.lerp(bg, readerSurfaceChrome(palette), 0.38)!;
    final accent = _dimWithContrastFloor(palette.accent, bg, 0.25, 3.0);
    final onAccent = readerContrastRatio(bg, accent) >= 4.5
        ? bg
        : readerBestContrastColor(accent);
    final line = Color.alphaBlend(palette.line.withValues(alpha: 0.42), bg);
    final litWordBg = Color.lerp(palette.word, bg, 0.38)!;
    final sentenceInk = _dimWithContrastFloor(palette.ink, bg, 0.36, 4.5);
    final litWordInk = _dimWithContrastFloor(
      palette.wordInk,
      litWordBg,
      0.12,
      4.5,
    );
    final secondaryInk = _dimWithContrastFloor(palette.muted, bg, 0.34, 4.5);

    return BedsidePalette(
      background: bg,
      surface: surface,
      sentenceInk: sentenceInk,
      litWordInk: litWordInk,
      litWordBackground: litWordBg,
      secondaryInk: secondaryInk,
      accent: accent,
      onAccent: onAccent,
      track: line,
      border: line,
      coverScrim: Colors.black.withValues(alpha: 0.34),
      isDimmed: true,
    );
  }
}

/// Active sentence split around the currently spoken word.
@immutable
class BedsideSentenceSlice {
  final String before;
  final String? activeWord;
  final String after;

  const BedsideSentenceSlice({
    required this.before,
    required this.activeWord,
    required this.after,
  });

  String get fullText => '$before${activeWord ?? ''}$after';
}

/// Live chapter (or book-level fallback) progress shown on the bedside face.
@immutable
class BedsideChapterProgress {
  final String label;
  final double fraction;
  final int? percent;
  final Duration elapsed;
  final Duration? remaining;
  final bool isChapterScoped;

  const BedsideChapterProgress({
    required this.label,
    required this.fraction,
    required this.percent,
    required this.elapsed,
    required this.remaining,
    required this.isChapterScoped,
  });
}

/// Cached aligned-chapter timeline derived once from [AudiobookChapterLoader].
@immutable
class BedsideAlignedTimeline {
  final List<AudiobookChapter> chapters;
  final double? maxAlignedEndSeconds;
  final bool hasUnalignedTrailingSegments;

  const BedsideAlignedTimeline({
    required this.chapters,
    required this.maxAlignedEndSeconds,
    required this.hasUnalignedTrailingSegments,
  });

  factory BedsideAlignedTimeline.build(
    List<TextSegment> segments,
    AlignmentMap alignment, {
    double? durationSeconds,
  }) {
    final chapters = AudiobookChapterLoader.fromAlignment(
      segments,
      alignment,
      durationSeconds: durationSeconds,
    );

    final alignedSegIds = <String>{};
    double? reliableMaxEnd;
    double? anyMaxEnd;
    for (final w in alignment.words) {
      if (!w.startSeconds.isFinite || !w.endSeconds.isFinite || w.endSeconds < 0) {
        continue;
      }
      alignedSegIds.add(w.segmentId);
      final end = math.max(w.startSeconds, w.endSeconds);
      anyMaxEnd = anyMaxEnd == null ? end : math.max(anyMaxEnd, end);
      if (w.confidence >= 0.5) {
        reliableMaxEnd = reliableMaxEnd == null ? end : math.max(reliableMaxEnd, end);
      }
    }
    for (final s in alignment.sentences) {
      if (!s.startSeconds.isFinite || !s.endSeconds.isFinite || s.endSeconds < 0) {
        continue;
      }
      alignedSegIds.add(s.segmentId);
      final end = math.max(s.startSeconds, s.endSeconds);
      anyMaxEnd = anyMaxEnd == null ? end : math.max(anyMaxEnd, end);
    }

    var lastAlignedIdx = -1;
    var lastNonEmptyIdx = -1;
    for (var i = 0; i < segments.length; i++) {
      if (segments[i].text.trim().isNotEmpty) lastNonEmptyIdx = i;
      if (alignedSegIds.contains(segments[i].id)) lastAlignedIdx = i;
    }

    return BedsideAlignedTimeline(
      chapters: chapters,
      maxAlignedEndSeconds: reliableMaxEnd ?? anyMaxEnd,
      hasUnalignedTrailingSegments:
          lastAlignedIdx >= 0 && lastNonEmptyIdx > lastAlignedIdx,
    );
  }

  /// True when [positionSeconds] is past the end of a partial alignment
  /// frontier (either unaligned chapters follow or audio continues well past
  /// the last aligned anchor).
  bool isPastPartialFrontier(double positionSeconds, {double? totalSeconds}) {
    final maxEnd = maxAlignedEndSeconds;
    if (maxEnd == null || positionSeconds <= maxEnd + 2.0) return false;
    return hasUnalignedTrailingSegments ||
        (totalSeconds != null && totalSeconds > maxEnd + 5.0);
  }
}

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
  if (start >= 0) spans.add((start: start, end: text.length));
  return spans;
}

String _collapseSeparators(String raw) {
  if (raw.isEmpty) return raw;
  final buf = StringBuffer();
  var inSep = false;
  for (var i = 0; i < raw.length; i++) {
    final cu = raw.codeUnitAt(i);
    if (isWordSeparatorCodeUnit(cu)) {
      if (!inSep) {
        buf.write(' ');
        inSep = true;
      }
    } else {
      buf.writeCharCode(cu);
      inSep = false;
    }
  }
  return buf.toString();
}

/// Extracts the active sentence from [segments] for [sentenceHighlight],
/// isolating [activeWordIndex] when word-level timing is present. Reuses
/// [precomputedSpans] when provided to avoid re-tokenizing on every word tick.
BedsideSentenceSlice? extractBedsideSentence({
  required List<TextSegment> segments,
  required ReadAlongHighlight? sentenceHighlight,
  int? activeWordIndex,
  List<({int start, int end})>? precomputedSpans,
}) {
  if (sentenceHighlight == null || segments.isEmpty) return null;
  TextSegment? segment;
  for (final s in segments) {
    if (s.id == sentenceHighlight.segmentId) {
      segment = s;
      break;
    }
  }
  if (segment == null || segment.text.isEmpty) return null;

  final spans = precomputedSpans ?? _wordCharSpans(segment.text);
  if (spans.isEmpty) return null;

  final startWord = sentenceHighlight.startWordIndex.clamp(0, spans.length - 1);
  final endWord = sentenceHighlight.endWordIndex.clamp(
    startWord,
    spans.length - 1,
  );
  final sStart = spans[startWord].start;
  final sEnd = spans[endWord].end;
  if (sEnd <= sStart) return null;

  if (activeWordIndex != null &&
      activeWordIndex >= startWord &&
      activeWordIndex <= endWord) {
    final w = spans[activeWordIndex];
    return BedsideSentenceSlice(
      before: _collapseSeparators(segment.text.substring(sStart, w.start)),
      activeWord: segment.text.substring(w.start, w.end),
      after: _collapseSeparators(segment.text.substring(w.end, sEnd)),
    );
  }
  return BedsideSentenceSlice(
    before: _collapseSeparators(segment.text.substring(sStart, sEnd)),
    activeWord: null,
    after: '',
  );
}

/// Formats a live sleep countdown as `mm:ss` (or `h:mm:ss`), ceiling partial
/// seconds so `00:01` stays visible until the timer fires.
String formatBedsideSleepCountdown(Duration remaining) {
  final ms = remaining.inMilliseconds;
  if (ms <= 0) return '00:00';
  return formatDuration(Duration(seconds: (ms / 1000.0).ceil()));
}

/// Resolves live chapter progress from [audioChapters] (sidecar/embedded/
/// coordinator), cached [alignedTimeline] (derived via [AudiobookChapterLoader]),
/// or overall audiobook [duration] as a safe fallback.
BedsideChapterProgress resolveBedsideChapterProgress({
  required Duration position,
  required Duration? duration,
  required List<AudiobookChapter> audioChapters,
  BedsideAlignedTimeline? alignedTimeline,
  int? activeWordIndex,
  int? activeSegmentWordCount,
  String bookTitle = '',
}) {
  final safePos = position < Duration.zero ? Duration.zero : position;
  final posSec = safePos.inMicroseconds / Duration.microsecondsPerSecond;
  final totalSec =
      (duration != null && duration > Duration.zero)
          ? duration.inMicroseconds / Duration.microsecondsPerSecond
          : null;

  BedsideChapterProgress fromSpan(
    String label,
    double start,
    double? end, {
    required bool chapterScoped,
  }) {
    if (end != null && end > start) {
      final span = end - start;
      final elapsed = (posSec - start).clamp(0.0, span);
      final frac = (elapsed / span).clamp(0.0, 1.0);
      return BedsideChapterProgress(
        label: label,
        fraction: frac,
        percent: (frac * 100).round().clamp(0, 100),
        elapsed: Duration(milliseconds: (elapsed * 1000).round()),
        remaining: Duration(milliseconds: ((span - elapsed) * 1000).round()),
        isChapterScoped: chapterScoped,
      );
    }
    return BedsideChapterProgress(
      label: label,
      fraction: 0.0,
      percent: null,
      elapsed: Duration(
        milliseconds: (math.max(0.0, posSec - start) * 1000).round(),
      ),
      remaining: null,
      isChapterScoped: chapterScoped,
    );
  }

  // 1. Real audio chapters (chapters.json, embedded M4B, or coordinator list).
  if (audioChapters.isNotEmpty) {
    final active = currentChapterAt(audioChapters, posSec) ?? audioChapters.first;
    final idx = audioChapters.indexOf(active).clamp(0, audioChapters.length - 1);
    final end =
        idx + 1 < audioChapters.length
            ? audioChapters[idx + 1].startSeconds
            : totalSec;
    final title = active.title.trim().isNotEmpty
        ? active.title.trim()
        : 'Chapter ${idx + 1}';
    return fromSpan(title, active.startSeconds, end, chapterScoped: true);
  }

  // 2. Confidence/outlier-filtered aligned ebook chapters.
  if (alignedTimeline != null &&
      alignedTimeline.chapters.isNotEmpty &&
      !alignedTimeline.isPastPartialFrontier(posSec, totalSeconds: totalSec)) {
    final chapters = alignedTimeline.chapters;
    final active = currentChapterAt(chapters, posSec);
    if (active != null) {
      final idx = chapters.indexOf(active).clamp(0, chapters.length - 1);
      final title = active.title.trim().isNotEmpty
          ? active.title.trim()
          : 'Chapter ${idx + 1}';
      if (idx + 1 < chapters.length) {
        return fromSpan(
          title,
          active.startSeconds,
          chapters[idx + 1].startSeconds,
          chapterScoped: true,
        );
      }
      if (!alignedTimeline.hasUnalignedTrailingSegments) {
        return fromSpan(
          title,
          active.startSeconds,
          totalSec,
          chapterScoped: true,
        );
      }
      // Last aligned chapter with later unaligned chapters: chapter end time
      // is unknown, so use honest word progress inside the chapter instead of
      // inflating progress against the partial alignment frontier.
      if (activeWordIndex != null &&
          activeSegmentWordCount != null &&
          activeSegmentWordCount > 0) {
        final frac = ((activeWordIndex + 1) / activeSegmentWordCount).clamp(
          0.0,
          1.0,
        );
        return BedsideChapterProgress(
          label: title,
          fraction: frac,
          percent: (frac * 100).round().clamp(0, 100),
          elapsed: Duration(
            milliseconds:
                (math.max(0.0, posSec - active.startSeconds) * 1000).round(),
          ),
          remaining: null,
          isChapterScoped: true,
        );
      }
    }
  }

  // 3. Whole-book fallback (unaligned, audio-only, or past partial frontier).
  final label = bookTitle.trim().isNotEmpty ? bookTitle.trim() : 'Audiobook';
  return fromSpan(label, 0.0, totalSec, chapterScoped: false);
}

/// Landscape-first bedside listening face reachable from any phone without
/// locking screen orientation. Reuses the caller's audio [player] and optional
/// [coordinator] without altering playback ownership.
class BedsideListeningFace extends StatefulWidget {
  final StoredBook book;
  final InkAndEchoAudioPlayer player;
  final AudioCoordinator? coordinator;
  final AlignmentMap? alignment;
  final ReadAlongTracker? tracker;
  final ValueListenable<BedsideBookState>? bookStateListenable;
  final List<AudiobookChapter> audioChapters;
  final AudiobookChapterLoader? chapterLoader;
  final ValueChanged<ReadAlongHighlight>? onSpokenHighlightChanged;
  final VoidCallback? onPlaybackPaused;
  final VoidCallback? onClose;

  const BedsideListeningFace({
    super.key,
    required this.book,
    required this.player,
    this.coordinator,
    this.alignment,
    this.tracker,
    this.bookStateListenable,
    this.audioChapters = const [],
    this.chapterLoader,
    this.onSpokenHighlightChanged,
    this.onPlaybackPaused,
    this.onClose,
  });

  @override
  State<BedsideListeningFace> createState() => _BedsideListeningFaceState();
}

class _BedsideListeningFaceState extends State<BedsideListeningFace> {
  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'bedside_root');
  final ScrollController _sentenceScrollController = ScrollController();

  late StoredBook _book;
  AlignmentMap? _alignment;
  ReadAlongTracker? _tracker;
  BedsideAlignedTimeline? _alignedTimeline;

  // Cached per-chapter word spans so per-word ticks never re-tokenize.
  String? _cachedSpanSegId;
  String? _cachedSpanSegText;
  List<({int start, int end})> _cachedWordSpans = const [];

  // Cached cover existence so per-word rebuilds never call File.existsSync().
  String? _checkedCoverPath;
  bool _coverFileExists = false;

  // Loaded desktop audio chapters (when coordinator == null).
  List<AudiobookChapter> _loadedAudioChapters = const [];
  int _chapterLoadToken = 0;

  StreamSubscription<Duration>? _posSub;
  Duration _initialPosition = Duration.zero;
  Duration _position = Duration.zero;
  bool _wasPlaying = false;
  bool _playbackMoved = false;
  ReadAlongHighlight? _sentenceHighlight;
  int? _activeWordIndex;
  ({String segmentId, int wordIndex})? _lastReportedAnchor;

  // Scroll-to-word tracking.
  ({String segId, int start, int end})? _lastScrolledSentence;
  ({
    String segId,
    int word,
    double width,
    double height,
    TextScaler scaler,
    TextStyle baseStyle,
    TextStyle litStyle,
    TextAlign align,
    TextDirection dir,
  })?
  _lastScrolledWordLayout;
  bool _scrollScheduled = false;
  VoidCallback? _pendingScrollAction;

  bool get _isOwner =>
      widget.coordinator == null || widget.coordinator!.isLoaded(_book.id);

  List<AudiobookChapter> get _audioChapters {
    final c = widget.coordinator?.chapters;
    if (c != null && c.isNotEmpty) return c;
    if (widget.audioChapters.isNotEmpty) return widget.audioChapters;
    return _loadedAudioChapters;
  }

  @override
  void initState() {
    super.initState();
    _syncFromSources();
    _initialPosition = widget.player.position;
    _position = _initialPosition;
    _wasPlaying = widget.player.isPlaying;
    _playbackMoved = _wasPlaying;
    _recomputeHighlight(_position, notifyReader: false);
    widget.player.addListener(_onAudioChanged);
    widget.coordinator?.addListener(_onAudioChanged);
    widget.bookStateListenable?.addListener(_onBookStateChanged);
    _syncStream();
    _loadDesktopChaptersIfNeeded();
  }

  @override
  void didUpdateWidget(covariant BedsideListeningFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_onAudioChanged);
      _posSub?.cancel();
      _posSub = null;
      _wasPlaying = widget.player.isPlaying;
      widget.player.addListener(_onAudioChanged);
    }
    if (oldWidget.coordinator != widget.coordinator) {
      oldWidget.coordinator?.removeListener(_onAudioChanged);
      widget.coordinator?.addListener(_onAudioChanged);
    }
    if (oldWidget.bookStateListenable != widget.bookStateListenable) {
      oldWidget.bookStateListenable?.removeListener(_onBookStateChanged);
      widget.bookStateListenable?.addListener(_onBookStateChanged);
    }
    final prevAudioPath = _book.audioPath;
    final prevAlign = _alignment;
    _syncFromSources();
    if (_book.audioPath != prevAudioPath ||
        !identical(_alignment, prevAlign) ||
        oldWidget.chapterLoader != widget.chapterLoader) {
      _loadedAudioChapters = const [];
      _loadDesktopChaptersIfNeeded();
    }
    _position = widget.player.position;
    _recomputeHighlight(_position, notifyReader: false);
    _syncStream();
  }

  @override
  void dispose() {
    _posSub?.cancel();
    widget.player.removeListener(_onAudioChanged);
    widget.coordinator?.removeListener(_onAudioChanged);
    widget.bookStateListenable?.removeListener(_onBookStateChanged);
    _sentenceScrollController.dispose();
    _rootFocusNode.dispose();
    super.dispose();
  }

  void _syncFromSources() {
    final live = widget.bookStateListenable?.value;
    final nextBook = live?.book ?? widget.book;
    final nextAlignment = live != null ? live.alignment : widget.alignment;
    final nextTracker = live != null ? live.tracker : widget.tracker;
    final segmentsChanged = !identical(nextBook.segments, _initialized ? _book.segments : null);
    final alignChanged = !identical(nextAlignment, _alignment);

    _book = nextBook;
    _alignment = nextAlignment;
    _initialized = true;

    if (segmentsChanged) {
      _cachedSpanSegId = null;
      _cachedSpanSegText = null;
      _cachedWordSpans = const [];
    }
    if (nextTracker != null) {
      _tracker = nextTracker;
    } else if (alignChanged || segmentsChanged || _tracker == null) {
      _tracker =
          (_alignment != null && _book.segments.isNotEmpty)
              ? ReadAlongTracker(_alignment!, segments: _book.segments)
              : null;
    }
    if (alignChanged || segmentsChanged) {
      final dur = widget.player.duration;
      final durSec =
          (dur != null && dur > Duration.zero)
              ? dur.inMicroseconds / Duration.microsecondsPerSecond
              : null;
      _alignedTimeline =
          (_alignment != null && _book.segments.isNotEmpty)
              ? BedsideAlignedTimeline.build(
                  _book.segments,
                  _alignment!,
                  durationSeconds: durSec,
                )
              : null;
    }
    _syncCoverExistence();
  }

  bool _initialized = false;

  void _syncCoverExistence() {
    final path = _book.coverPath;
    if (path == _checkedCoverPath) return;
    _checkedCoverPath = path;
    _coverFileExists =
        path != null && path.trim().isNotEmpty && File(path).existsSync();
  }

  void _loadDesktopChaptersIfNeeded() {
    if (widget.coordinator != null ||
        widget.audioChapters.isNotEmpty ||
        widget.chapterLoader == null ||
        _book.audioPath == null) {
      return;
    }
    final token = ++_chapterLoadToken;
    final dur = widget.player.duration;
    final durSec =
        (dur != null && dur > Duration.zero)
            ? dur.inMicroseconds / Duration.microsecondsPerSecond
            : null;
    unawaited(
      widget.chapterLoader!.loadFor(_book, durationSeconds: durSec).then((
        chapters,
      ) {
        if (!mounted || token != _chapterLoadToken) return;
        if (chapters.isEmpty && _loadedAudioChapters.isEmpty) return;
        setState(() => _loadedAudioChapters = chapters);
      }),
    );
  }

  void _onBookStateChanged() {
    if (!mounted) return;
    final prevAudioPath = _book.audioPath;
    final prevAlign = _alignment;
    _syncFromSources();
    if (_book.audioPath != prevAudioPath || !identical(_alignment, prevAlign)) {
      _loadDesktopChaptersIfNeeded();
    }
    _recomputeHighlight(_position, notifyReader: _playbackMoved);
    _syncStream();
    setState(() {});
  }

  void _syncStream() {
    if (_isOwner && widget.player.isPlaying && _tracker != null) {
      _posSub ??= widget.player.createReadAlongPositionStream().listen((pos) {
        if (!mounted || !_isOwner) return;
        _playbackMoved = true;
        final prevSentence = _sentenceHighlight;
        final prevWord = _activeWordIndex;
        _position = pos;
        _recomputeHighlight(pos, notifyReader: true);
        if (_sentenceHighlight != prevSentence || _activeWordIndex != prevWord) {
          setState(() {});
        }
      });
    } else {
      _posSub?.cancel();
      _posSub = null;
    }
  }

  void _onAudioChanged() {
    if (!mounted) return;
    final wasPlaying = _wasPlaying;
    final isPlaying = widget.player.isPlaying;
    _wasPlaying = isPlaying;
    final pos = widget.player.position;
    if (isPlaying ||
        (pos - _initialPosition).abs() >= const Duration(milliseconds: 250)) {
      _playbackMoved = true;
    }
    _position = pos;
    _recomputeHighlight(_position, notifyReader: _playbackMoved);
    if (wasPlaying && !isPlaying && _playbackMoved && _isOwner) {
      widget.onPlaybackPaused?.call();
    }
    _syncStream();
    setState(() {});
  }

  List<({int start, int end})> _spansForSegment(String segmentId) {
    TextSegment? seg;
    for (final s in _book.segments) {
      if (s.id == segmentId) {
        seg = s;
        break;
      }
    }
    if (seg == null) return const [];
    if (_cachedSpanSegId == seg.id && identical(_cachedSpanSegText, seg.text)) {
      return _cachedWordSpans;
    }
    _cachedSpanSegId = seg.id;
    _cachedSpanSegText = seg.text;
    _cachedWordSpans = _wordCharSpans(seg.text);
    return _cachedWordSpans;
  }

  void _recomputeHighlight(Duration pos, {required bool notifyReader}) {
    final tracker = _tracker;
    if (!_isOwner || tracker == null || _book.segments.isEmpty) {
      _sentenceHighlight = null;
      _activeWordIndex = null;
      return;
    }
    final sec = pos.inMicroseconds / Duration.microsecondsPerSecond;
    final dur = widget.player.duration;
    final totalSec =
        (dur != null && dur > Duration.zero)
            ? dur.inMicroseconds / Duration.microsecondsPerSecond
            : null;
    if (_alignedTimeline != null &&
        _alignedTimeline!.isPastPartialFrontier(sec, totalSeconds: totalSec)) {
      _sentenceHighlight = null;
      _activeWordIndex = null;
      return;
    }
    final sentence = tracker.highlightAt(
      positionSeconds: sec,
      playbackRate: widget.player.rate,
      mode: ReadAlongMode.sentence,
    );
    _sentenceHighlight = sentence;
    final hasWords = _alignment == null || _alignment!.words.isNotEmpty;
    if (sentence == null || !hasWords) {
      _activeWordIndex = null;
    } else {
      final word = tracker.highlightAt(
        positionSeconds: sec,
        playbackRate: widget.player.rate,
        mode: ReadAlongMode.word,
      );
      _activeWordIndex =
          (word != null &&
                  word.segmentId == sentence.segmentId &&
                  word.wordIndex >= sentence.startWordIndex &&
                  word.wordIndex <= sentence.endWordIndex)
              ? word.wordIndex
              : null;
    }
    if (notifyReader && sentence != null) {
      final anchorWord = _activeWordIndex ?? sentence.wordIndex;
      final anchor = (segmentId: sentence.segmentId, wordIndex: anchorWord);
      if (_lastReportedAnchor != anchor) {
        _lastReportedAnchor = anchor;
        widget.onSpokenHighlightChanged?.call(
          ReadAlongHighlight(
            segmentId: sentence.segmentId,
            wordIndex: anchorWord,
            startWordIndex: sentence.startWordIndex,
            endWordIndex: sentence.endWordIndex,
          ),
        );
      }
    }
  }

  void _scheduleScrollActiveWord({
    required ReadAlongHighlight highlight,
    required BedsideSentenceSlice slice,
    required TextStyle baseStyle,
    required TextStyle litStyle,
    required TextAlign textAlign,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required double maxWidth,
    required double viewportHeight,
  }) {
    if (maxWidth <= 0 || viewportHeight <= 0) return;
    final sentenceKey = (
      segId: highlight.segmentId,
      start: highlight.startWordIndex,
      end: highlight.endWordIndex,
    );
    final wordKey = (
      segId: highlight.segmentId,
      word: _activeWordIndex ?? -1,
      width: maxWidth.roundToDouble(),
      height: viewportHeight.roundToDouble(),
      scaler: textScaler,
      baseStyle: baseStyle,
      litStyle: litStyle,
      align: textAlign,
      dir: textDirection,
    );
    final sentenceChanged = _lastScrolledSentence != sentenceKey;
    if (!sentenceChanged && _lastScrolledWordLayout == wordKey) return;
    _lastScrolledSentence = sentenceKey;
    _lastScrolledWordLayout = wordKey;

    _pendingScrollAction = () {
      if (!mounted || !_sentenceScrollController.hasClients) return;
      final pos = _sentenceScrollController.position;
      if (pos.maxScrollExtent <= 0) {
        if (pos.pixels != 0) _sentenceScrollController.jumpTo(0);
        return;
      }
      if (slice.activeWord == null) {
        if (sentenceChanged && pos.pixels != 0) {
          _sentenceScrollController.jumpTo(0);
        }
        return;
      }
      final painter = TextPainter(
        text: TextSpan(
          style: baseStyle,
          children: [
            if (slice.before.isNotEmpty) TextSpan(text: slice.before),
            TextSpan(text: slice.activeWord, style: litStyle),
            if (slice.after.isNotEmpty) TextSpan(text: slice.after),
          ],
        ),
        textAlign: textAlign,
        textDirection: textDirection,
        textScaler: textScaler,
      )..layout(maxWidth: maxWidth);
      final boxes = painter.getBoxesForSelection(
        TextSelection(
          baseOffset: slice.before.length,
          extentOffset: slice.before.length + slice.activeWord!.length,
        ),
      );
      painter.dispose();
      if (boxes.isEmpty) {
        if (sentenceChanged) _sentenceScrollController.jumpTo(0);
        return;
      }
      final wordTop = boxes.first.top;
      final wordBottom = boxes.last.bottom;
      final visibleTop = pos.pixels;
      final visibleBottom = pos.pixels + pos.viewportDimension;
      const margin = 12.0;
      if (sentenceChanged ||
          wordTop < visibleTop + margin ||
          wordBottom > visibleBottom - margin) {
        final target = ((wordTop + wordBottom) / 2.0 - pos.viewportDimension / 2.0)
            .clamp(0.0, pos.maxScrollExtent);
        _sentenceScrollController.jumpTo(target);
      }
    };
    if (_scrollScheduled) return;
    _scrollScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollScheduled = false;
      final action = _pendingScrollAction;
      _pendingScrollAction = null;
      action?.call();
    });
  }

  void _close() =>
      widget.onClose != null ? widget.onClose!() : Navigator.of(context).maybePop();

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.space &&
        node.hasPrimaryFocus &&
        _isOwner &&
        widget.player.isReady) {
      unawaited(widget.player.togglePlay());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String get _title =>
      _book.title.trim().isNotEmpty ? _book.title.trim() : 'Untitled audiobook';

  @override
  Widget build(BuildContext context) {
    final outerPadding = MediaQuery.paddingOf(context);
    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    final metrics = WindowMetrics.of(context);
    return ValueListenableBuilder<ReaderSettings>(
      valueListenable: activeReaderSettings,
      builder: (context, settings, _) {
        final palette = BedsidePalette.fromReaderPalette(
          settings.resolvePalette(platformBrightness),
        );
        final isOwner = _isOwner;
        final activeSpans = (isOwner && _sentenceHighlight != null)
            ? _spansForSegment(_sentenceHighlight!.segmentId)
            : const <({int start, int end})>[];
        final sentence = isOwner
            ? extractBedsideSentence(
                segments: _book.segments,
                sentenceHighlight: _sentenceHighlight,
                activeWordIndex: _activeWordIndex,
                precomputedSpans: activeSpans.isEmpty ? null : activeSpans,
              )
            : null;
        final progress = isOwner
            ? resolveBedsideChapterProgress(
                position: _position,
                duration: widget.player.duration,
                audioChapters: _audioChapters,
                alignedTimeline: _alignedTimeline,
                activeWordIndex: _activeWordIndex ?? _sentenceHighlight?.wordIndex,
                activeSegmentWordCount: activeSpans.isEmpty ? null : activeSpans.length,
                bookTitle: _book.title,
              )
            : BedsideChapterProgress(
                label: _title,
                fraction: 0.0,
                percent: null,
                elapsed: Duration.zero,
                remaining: null,
                isChapterScoped: false,
              );

        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: appSystemUiOverlayStyle(palette.background),
          child: Focus(
            focusNode: _rootFocusNode,
            autofocus: true,
            onKeyEvent: _onKey,
            child: Scaffold(
              key: const ValueKey<String>('bedside_listening_face'),
              backgroundColor: palette.background,
              resizeToAvoidBottomInset: false,
              body: SafeArea(
                child: LayoutBuilder(
                  builder: (safeCtx, constraints) => _buildBody(
                    context: safeCtx,
                    palette: palette,
                    font: settings.font,
                    sentence: sentence,
                    progress: progress,
                    isOwner: isOwner,
                    size: constraints.biggest,
                    safeOrigin: Offset(outerPadding.left, outerPadding.top),
                    metrics: metrics,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildBody({
    required BuildContext context,
    required BedsidePalette palette,
    required ReaderFont font,
    required BedsideSentenceSlice? sentence,
    required BedsideChapterProgress progress,
    required bool isOwner,
    required Size size,
    required Offset safeOrigin,
    required WindowMetrics metrics,
  }) {
    const minPane = 140.0;
    const compactPaneWidth = 260.0;
    const creasePad = 16.0;
    final compact = metrics.isCompactHeight || size.width < 340;
    final pad = compact ? 12.0 : 22.0;

    // 1. Tabletop (horizontal half-open fold / hinge): cover + sentence above, controls below.
    final localTabletop = metrics.tabletopFold?.toLocal(
      localOrigin: safeOrigin,
      localSize: size,
    );
    if (localTabletop != null) {
      final topH = math.max(0.0, localTabletop.bounds.top - creasePad / 2);
      final bottomStart = math.min(
        size.height,
        localTabletop.bounds.bottom + creasePad / 2,
      );
      final bottomH = size.height - bottomStart;
      if (topH >= minPane && bottomH >= minPane) {
        final topCompact = topH < 240;
        final bottomCompact = bottomH < 220;
        final coverW = (size.width * 0.24).clamp(84.0, 180.0);
        return Column(
          key: const ValueKey<String>('bedside_tabletop_layout'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: topH,
              child: Padding(
                padding: EdgeInsets.all(pad),
                child: size.width >= 460
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          SizedBox(
                            width: coverW,
                            child: _coverBox(palette, compact: false),
                          ),
                          const SizedBox(width: 20),
                          Expanded(
                            child: _sentenceStage(
                              context,
                              palette,
                              font,
                              sentence,
                              isOwner: isOwner,
                              compact: topCompact,
                              centered: false,
                            ),
                          ),
                        ],
                      )
                    : _sentenceStage(
                        context,
                        palette,
                        font,
                        sentence,
                        isOwner: isOwner,
                        compact: topCompact,
                        centered: true,
                      ),
              ),
            ),
            SizedBox(height: bottomStart - topH),
            SizedBox(
              height: bottomH,
              child: Padding(
                padding: EdgeInsets.all(pad),
                child: _scrollingControls(
                  palette,
                  progress,
                  isOwner: isOwner,
                  compact: bottomCompact,
                ),
              ),
            ),
          ],
        );
      }
    }

    // 2. Side-by-side (vertical fold or wide landscape).
    final localVerticalFolds = projectFoldsToLocal(
      metrics.verticalFolds,
      localOrigin: safeOrigin,
      localSize: size,
    );
    double foldLeadPad = 0.0;
    double? foldLeftW;
    double? foldGap;
    double? foldRightW;
    double foldTrailPad = 0.0;
    FoldFreeSpan? singleSafeVerticalSlot;

    if (localVerticalFolds.isNotEmpty) {
      // Leave half the crease padding along each fold-adjacent edge.
      final rawPanes = computeFoldFreeSpans(size.width, localVerticalFolds);
      final safeSlots = <FoldFreeSpan>[];
      for (final pane in rawPanes) {
        final safeStart = pane.start > 0
            ? math.min(pane.end, pane.start + creasePad / 2)
            : pane.start;
        final safeEnd = pane.end < size.width
            ? math.max(safeStart, pane.end - creasePad / 2)
            : pane.end;
        if (safeEnd > safeStart) {
          safeSlots.add(FoldFreeSpan(start: safeStart, end: safeEnd));
        }
      }
      final usableSlots = [
        for (final slot in safeSlots)
          if (slot.length >= minPane) slot,
      ];
      if (usableSlots case [final coverSlot, final sentenceSlot, final controlsSlot]) {
        Widget pane(FoldFreeSpan slot, double padding, Widget child) => Positioned(
          left: slot.start,
          width: slot.length,
          top: 0,
          bottom: 0,
          child: Padding(padding: EdgeInsets.all(padding), child: child),
        );

        final sentenceCompact = compact || sentenceSlot.length < compactPaneWidth;
        final controlsCompact = compact || controlsSlot.length < compactPaneWidth;
        return Stack(
          key: const ValueKey<String>('bedside_vertical_fold_layout'),
          children: [
            pane(
              coverSlot,
              coverSlot.length < 220 ? 12.0 : pad,
              _coverBox(palette, compact: false),
            ),
            pane(
              sentenceSlot,
              sentenceCompact ? 12.0 : pad,
              _sentenceStage(
                context,
                palette,
                font,
                sentence,
                isOwner: isOwner,
                compact: sentenceCompact,
                centered: true,
              ),
            ),
            pane(
              controlsSlot,
              controlsCompact ? 12.0 : pad,
              _scrollingControls(
                palette,
                progress,
                isOwner: isOwner,
                compact: controlsCompact,
                wrap: true,
              ),
            ),
          ],
        );
      }
      if (usableSlots.length >= 2) {
        final leftSlot = usableSlots.first;
        final rightSlot = usableSlots.last;
        foldLeadPad = leftSlot.start;
        foldLeftW = leftSlot.length;
        foldGap = rightSlot.start - leftSlot.end;
        foldRightW = rightSlot.length;
        foldTrailPad = math.max(0.0, size.width - rightSlot.end);
      } else if (usableSlots.length == 1 && usableSlots.single.length >= compactPaneWidth) {
        singleSafeVerticalSlot = usableSlots.single;
      } else if (safeSlots.isNotEmpty) {
        final widestSlot = safeSlots.reduce(
          (a, b) => a.length >= b.length ? a : b,
        );
        return _inSingleFoldPane(
          widestSlot,
          size.width,
          _narrowFoldContent(
            palette,
            progress,
            isOwner: isOwner,
            size: Size(widestSlot.length, size.height),
            sentenceStage: _sentenceStage(
              context,
              palette,
              font,
              sentence,
              isOwner: isOwner,
              compact: true,
              centered: true,
            ),
          ),
        );
      }
    }

    final isLandscape =
        localVerticalFolds.isEmpty &&
        ((metrics.widthClass.isAtLeastMedium && size.width > size.height) ||
            (size.width >= 520 && size.width > size.height));
    if (foldLeftW != null || isLandscape) {
      final wrapControls = foldRightW != null;
      final narrowControls = foldRightW != null && foldRightW < compactPaneWidth;
      final rightCompact = compact || narrowControls;
      final rightPad = rightCompact ? 12.0 : pad;
      final rightStage = _sentenceStage(
        context,
        palette,
        font,
        sentence,
        isOwner: isOwner,
        compact: rightCompact,
        centered: false,
      );
      final rightContent = narrowControls
          ? _narrowFoldContent(
              palette,
              progress,
              isOwner: isOwner,
              size: Size(foldRightW, size.height),
              sentenceStage: rightStage,
              showCover: false,
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _topBar(
                  palette,
                  progress.label,
                  isOwner: isOwner,
                  compact: rightCompact,
                  wrap: wrapControls,
                ),
                SizedBox(height: rightCompact ? 8 : 14),
                Expanded(child: rightStage),
                SizedBox(height: rightCompact ? 8 : 14),
                _bottomDeck(
                  palette,
                  progress,
                  isOwner: isOwner,
                  compact: rightCompact,
                  wrap: wrapControls,
                ),
              ],
            );
      final leftPane = SizedBox(
        width: foldLeftW ?? (size.width * 0.28).clamp(112.0, 240.0),
        child: Padding(
          padding: EdgeInsets.all(
            foldLeftW != null ? (foldLeftW < 220 ? 12.0 : pad) : 0,
          ),
          child: _coverBox(palette, compact: false),
        ),
      );
      final rightPane = foldRightW != null
          ? SizedBox(
              width: foldRightW,
              child: narrowControls
                  ? rightContent
                  : Padding(padding: EdgeInsets.all(rightPad), child: rightContent),
            )
          : Expanded(child: rightContent);
      final row = Row(
        key: foldLeftW != null
            ? const ValueKey<String>('bedside_vertical_fold_layout')
            : null,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (foldLeadPad > 0) SizedBox(width: foldLeadPad),
          leftPane,
          SizedBox(
            width: foldGap ?? (metrics.widthClass.isAtLeastExpanded ? 28.0 : 18.0),
          ),
          rightPane,
          if (foldTrailPad > 0) SizedBox(width: foldTrailPad),
        ],
      );
      return foldLeftW != null ? row : Padding(padding: EdgeInsets.all(pad), child: row);
    }

    // 3. Stacked (portrait phone, compact/Flip cover screen, or single usable fold-free slot).
    final paneWidth = singleSafeVerticalSlot?.length ?? size.width;
    final wrapControls = singleSafeVerticalSlot != null;
    final stackedPad = (compact || paneWidth < 340) ? 12.0 : pad;
    final isCoverSize =
        metrics.isCoverOrSmallScreen || size.height < 460 || paneWidth < 340;
    final stacked = Padding(
      padding: EdgeInsets.all(stackedPad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isCoverSize)
            _topBar(
              palette,
              progress.label,
              isOwner: isOwner,
              compact: true,
              wrap: wrapControls,
              leading: paneWidth >= compactPaneWidth
                  ? SizedBox(
                      width: 34,
                      height: 50,
                      child: _BedsideCover(
                        book: _book,
                        coverExists: _coverFileExists,
                        palette: palette,
                        compact: true,
                      ),
                    )
                  : null,
            )
          else ...[
            _topBar(palette, progress.label, isOwner: isOwner, compact: false, wrap: wrapControls),
            const SizedBox(height: 16),
            Center(
              child: SizedBox(
                height: (size.height * 0.24).clamp(110.0, 210.0),
                child: _coverBox(palette, compact: false),
              ),
            ),
          ],
          SizedBox(height: isCoverSize ? 8 : 16),
          Expanded(
            child: _sentenceStage(
              context,
              palette,
              font,
              sentence,
              isOwner: isOwner,
              compact: isCoverSize,
              centered: true,
            ),
          ),
          SizedBox(height: isCoverSize ? 8 : 16),
          _bottomDeck(palette, progress, isOwner: isOwner, compact: isCoverSize, wrap: wrapControls),
        ],
      ),
    );
    return singleSafeVerticalSlot == null
        ? stacked
        : _inSingleFoldPane(singleSafeVerticalSlot, size.width, stacked);
  }

  Widget _inSingleFoldPane(FoldFreeSpan slot, double width, Widget child) => Padding(
    key: const ValueKey<String>('bedside_single_fold_pane_layout'),
    padding: EdgeInsets.only(left: slot.start, right: math.max(0.0, width - slot.end)),
    child: child,
  );

  Widget _narrowFoldContent(
    BedsidePalette palette,
    BedsideChapterProgress progress, {
    required bool isOwner,
    required Size size,
    required Widget sentenceStage,
    bool showCover = true,
  }) => SingleChildScrollView(
    primary: false,
    physics: const ClampingScrollPhysics(),
    padding: EdgeInsets.symmetric(
      // Keep a 48dp target within the pane whenever its width allows one.
      horizontal: ((size.width - 48) / 2).clamp(0.0, 12.0),
      vertical: 12,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _topBar(palette, progress.label, isOwner: isOwner, compact: true, wrap: true),
        const SizedBox(height: 8),
        if (showCover && size.width >= 34) ...[
          SizedBox(height: 50, child: _coverBox(palette, compact: true)),
          const SizedBox(height: 8),
        ],
        // The live sentence keeps its own bounded viewport for word following.
        SizedBox(height: (size.height * 0.32).clamp(90.0, 200.0), child: sentenceStage),
        const SizedBox(height: 8),
        _bottomDeck(palette, progress, isOwner: isOwner, compact: true, wrap: true),
      ],
    ),
  );

  Widget _coverBox(BedsidePalette palette, {required bool compact}) => Center(
    child: AspectRatio(
      aspectRatio: 2 / 3,
      child: _BedsideCover(
        book: _book,
        coverExists: _coverFileExists,
        palette: palette,
        compact: compact,
      ),
    ),
  );

  Widget _topBar(
    BedsidePalette palette,
    String chapterLabel, {
    required bool isOwner,
    required bool compact,
    Widget? leading,
    bool wrap = false,
  }) {
    final label = Text(
      chapterLabel,
      key: const ValueKey<String>('bedside_chapter_label'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: palette.secondaryInk,
        fontSize: compact ? 12 : 13,
        fontWeight: FontWeight.w500,
      ),
    );
    final hasCountdown = isOwner &&
        widget.player.hasSleepTimer &&
        widget.player.sleepRemaining != null;
    final countdown = hasCountdown
        ? _sleepCountdown(palette, compact: compact)
        : null;
    final close = _closeButton(palette, compact: compact);
    if (wrap) {
      return Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [?leading, label, ?countdown, close],
      );
    }
    return Row(
      children: [
        if (leading != null) ...[leading, const SizedBox(width: 10)],
        Expanded(child: label),
        if (countdown != null) ...[const SizedBox(width: 8), countdown],
        const SizedBox(width: 4),
        close,
      ],
    );
  }

  Widget _sleepCountdown(BedsidePalette palette, {required bool compact}) {
    final remaining = widget.player.sleepRemaining;
    if (!widget.player.hasSleepTimer || remaining == null) {
      return const SizedBox.shrink();
    }
    final label = formatBedsideSleepCountdown(remaining);
    return Semantics(
      label: 'Sleep timer $label remaining',
      excludeSemantics: true,
      child: Container(
        key: const ValueKey<String>('bedside_sleep_countdown_badge'),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 9 : 11,
          vertical: compact ? 4 : 5,
        ),
        decoration: BoxDecoration(
          color: palette.accent.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: palette.accent.withValues(alpha: 0.6)),
        ),
        child: Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 5,
          children: [
            Icon(Icons.bedtime_outlined, size: compact ? 13 : 14, color: palette.accent),
            Text(
              label,
              key: const ValueKey<String>('bedside_sleep_countdown'),
              style: TextStyle(
                color: palette.accent,
                fontSize: compact ? 12 : 13,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _closeButton(BedsidePalette palette, {required bool compact}) {
    final visualSize = compact ? 36.0 : 38.0;
    return Semantics(
      button: true,
      enabled: true,
      label: 'Exit bedside',
      onTap: _close,
      excludeSemantics: true,
      child: Tooltip(
        message: 'Exit bedside',
        child: Material(
          key: const ValueKey<String>('bedside_close_button'),
          color: Colors.transparent,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _close,
            child: SizedBox(
              width: 48,
              height: 48,
              child: Center(
                child: Container(
                  width: visualSize,
                  height: visualSize,
                  decoration: BoxDecoration(
                    color: palette.surface,
                    shape: BoxShape.circle,
                    border: Border.all(color: palette.border),
                  ),
                  child: Icon(
                    Icons.close,
                    size: compact ? 18 : 20,
                    color: palette.secondaryInk,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sentenceStage(
    BuildContext context,
    BedsidePalette palette,
    ReaderFont font,
    BedsideSentenceSlice? sentence, {
    required bool isOwner,
    required bool compact,
    required bool centered,
  }) {
    final textAlign = centered ? TextAlign.center : TextAlign.start;
    final align = centered ? Alignment.center : Alignment.centerLeft;

    if (!isOwner) {
      final other = widget.coordinator?.loadedTitle.trim() ?? '';
      return Align(
        alignment: align,
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              Text(
                other.isNotEmpty ? '“$other” is active' : 'Another audiobook is active',
                textAlign: textAlign,
                style: TextStyle(
                  color: palette.sentenceInk,
                  fontFamily: font.family,
                  fontFamilyFallback: font.fallbackFamilies,
                  fontSize: compact ? 18 : 24,
                  height: 1.35,
                  fontWeight: FontWeight.w500,
                ),
              ),
              if (widget.coordinator != null) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () => unawaited(
                    widget.coordinator!.switchToBook(_book, autoPlay: true),
                  ),
                  icon: Icon(Icons.play_arrow, color: palette.accent, size: 18),
                  label: Text(
                    'Play this audiobook',
                    style: TextStyle(color: palette.sentenceInk),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (sentence == null) {
      final author = _book.author.trim();
      final hint = _book.segments.isEmpty
          ? (widget.player.isPlaying ? 'Listening' : 'Paused')
          : _alignment == null
          ? 'Align audio to follow the live sentence'
          : (widget.player.isPlaying ? 'Listening…' : 'Paused');
      return Align(
        alignment: align,
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: Column(
            key: const ValueKey<String>('bedside_fallback_stage'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              Text(
                _title,
                textAlign: textAlign,
                maxLines: compact ? 2 : 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.sentenceInk,
                  fontFamily: font.family,
                  fontFamilyFallback: font.fallbackFamilies,
                  fontSize: compact ? 20 : 28,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (author.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  author,
                  textAlign: textAlign,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: palette.secondaryInk, fontSize: compact ? 13 : 16),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                hint,
                textAlign: textAlign,
                style: TextStyle(
                  color: palette.secondaryInk,
                  fontSize: compact ? 12 : 14,
                  fontStyle: FontStyle.italic,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final len = sentence.fullText.length;
    final fontSize = compact
        ? (len > 140 ? 17.0 : (len > 80 ? 19.0 : 22.0))
        : (len > 180 ? 22.0 : (len > 100 ? 25.0 : 30.0));
    final baseStyle = TextStyle(
      color: palette.sentenceInk,
      fontFamily: font.family,
      fontFamilyFallback: font.fallbackFamilies,
      fontSize: fontSize,
      height: 1.38,
    );
    final litStyle = baseStyle.copyWith(
      color: palette.litWordInk,
      fontWeight: FontWeight.w600,
      backgroundColor: palette.litWordBackground,
    );
    final highlight = _sentenceHighlight;

    return LayoutBuilder(
      builder: (stageCtx, stageConstraints) {
        var effectiveBaseStyle = DefaultTextStyle.of(stageCtx).style.merge(baseStyle);
        if (MediaQuery.boldTextOf(stageCtx)) {
          effectiveBaseStyle = effectiveBaseStyle.merge(
            const TextStyle(fontWeight: FontWeight.bold),
          );
        }
        final effectiveLitStyle = effectiveBaseStyle.merge(litStyle);
        if (highlight != null) {
          _scheduleScrollActiveWord(
            highlight: highlight,
            slice: sentence,
            baseStyle: effectiveBaseStyle,
            litStyle: effectiveLitStyle,
            textAlign: textAlign,
            textDirection: Directionality.of(stageCtx),
            textScaler: MediaQuery.textScalerOf(stageCtx),
            maxWidth: stageConstraints.maxWidth,
            viewportHeight: stageConstraints.maxHeight,
          );
        }
        return Align(
          alignment: align,
          child: SingleChildScrollView(
            key: const ValueKey<String>('bedside_sentence_scroll'),
            controller: _sentenceScrollController,
            physics: const ClampingScrollPhysics(),
            child: Text.rich(
              TextSpan(
                style: baseStyle,
                children: [
                  if (sentence.before.isNotEmpty) TextSpan(text: sentence.before),
                  if (sentence.activeWord != null)
                    TextSpan(text: sentence.activeWord, style: litStyle),
                  if (sentence.after.isNotEmpty) TextSpan(text: sentence.after),
                ],
              ),
              key: const ValueKey<String>('bedside_active_sentence'),
              textAlign: textAlign,
            ),
          ),
        );
      },
    );
  }

  Widget _scrollingControls(
    BedsidePalette palette,
    BedsideChapterProgress progress, {
    required bool isOwner,
    required bool compact,
    bool wrap = false,
  }) => LayoutBuilder(
    builder: (_, constraints) => SingleChildScrollView(
      primary: wrap ? false : null,
      physics: const ClampingScrollPhysics(),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _topBar(
              palette,
              progress.label,
              isOwner: isOwner,
              compact: compact,
              wrap: wrap,
            ),
            const SizedBox(height: 8),
            _bottomDeck(palette, progress, isOwner: isOwner, compact: compact, wrap: wrap),
          ],
        ),
      ),
    ),
  );

  Widget _bottomDeck(
    BedsidePalette palette,
    BedsideChapterProgress progress, {
    required bool isOwner,
    required bool compact,
    bool wrap = false,
  }) {
    final canControl = isOwner && widget.player.isReady;
    final playing = isOwner && widget.player.isPlaying;
    final pct = progress.percent != null ? '${progress.percent}%' : null;
    final timeText = progress.remaining != null
        ? '-${formatDuration(progress.remaining!)}'
        : formatDuration(progress.elapsed);
    final playSize = compact ? 48.0 : 58.0;
    final onPlayTap = canControl ? () => unawaited(widget.player.togglePlay()) : null;
    final progressLabel = Text(
      progress.isChapterScoped ? 'Chapter progress' : 'Progress',
      maxLines: wrap ? 2 : 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: palette.secondaryInk, fontSize: compact ? 11 : 12),
    );
    final progressTime = Text(
      pct != null ? '$pct · $timeText' : timeText,
      key: const ValueKey<String>('bedside_chapter_progress_text'),
      style: TextStyle(
        color: palette.secondaryInk,
        fontSize: compact ? 11 : 12,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (wrap)
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            spacing: 8,
            children: [progressLabel, progressTime],
          )
        else
          Row(children: [Expanded(child: progressLabel), const SizedBox(width: 8), progressTime]),
        SizedBox(height: compact ? 4 : 6),
        Semantics(
          label: pct != null ? 'Chapter progress $pct' : 'Playback progress',
          value: pct ?? timeText,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: SizedBox(
              key: const ValueKey<String>('bedside_chapter_progress_bar'),
              height: compact ? 4 : 5,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ColoredBox(color: palette.track),
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: progress.fraction.clamp(0.0, 1.0),
                    child: ColoredBox(color: palette.accent),
                  ),
                ],
              ),
            ),
          ),
        ),
        SizedBox(height: compact ? 10 : 14),
        Center(
          child: Semantics(
            button: true,
            enabled: canControl,
            label: playing ? 'Pause' : 'Play',
            onTap: onPlayTap,
            excludeSemantics: true,
            child: Tooltip(
              message: playing ? 'Pause' : 'Play',
              child: Material(
                key: const ValueKey<String>('bedside_play_pause_button'),
                color: canControl
                    ? palette.accent
                    : palette.accent.withValues(alpha: 0.45),
                shape: const CircleBorder(),
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: onPlayTap,
                  child: SizedBox(
                    width: playSize,
                    height: playSize,
                    child: Icon(
                      playing ? Icons.pause : Icons.play_arrow,
                      size: compact ? 26 : 32,
                      color: palette.onAccent,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _BedsideCover extends StatelessWidget {
  final StoredBook book;
  final bool coverExists;
  final BedsidePalette palette;
  final bool compact;

  const _BedsideCover({
    required this.book,
    required this.coverExists,
    required this.palette,
    required this.compact,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(compact ? 6 : 12);
    final coverPath = book.coverPath;

    Widget fallback() => ColoredBox(
      color: palette.surface,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(compact ? 4 : 12),
          child: compact
              ? Icon(Icons.menu_book_outlined, size: 18, color: palette.secondaryInk)
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.headphones_outlined, size: 30, color: palette.secondaryInk),
                    if (book.title.trim().isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        book.title.trim(),
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.sentenceInk,
                          fontSize: 13,
                          height: 1.25,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ],
                ),
        ),
      ),
    );

    return DecoratedBox(
      key: const ValueKey<String>('bedside_cover_art'),
      decoration: BoxDecoration(
        borderRadius: radius,
        border: Border.all(color: palette.border),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (coverExists && coverPath != null)
              Image.file(
                File(coverPath),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => fallback(),
              )
            else
              fallback(),
            if (palette.isDimmed)
              IgnorePointer(
                child: ColoredBox(
                  key: const ValueKey<String>('bedside_cover_dim_scrim'),
                  color: palette.coverScrim,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
