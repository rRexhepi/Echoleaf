import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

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

/// Dimming-aware colour tokens for [BedsideListeningFace].
///
/// Light themes keep the reading palette; dark/night themes deepen the canvas
/// toward black and soften ink, accent, and cover brightness for bedside use.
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
    final accent = Color.lerp(palette.accent, bg, 0.25)!;
    final onAccent = readerContrastRatio(bg, accent) >= 4.5
        ? bg
        : readerBestContrastColor(accent);
    final line = Color.alphaBlend(palette.line.withValues(alpha: 0.42), bg);

    return BedsidePalette(
      background: bg,
      surface: surface,
      sentenceInk: Color.lerp(palette.ink, bg, 0.36)!,
      litWordInk: Color.lerp(palette.wordInk, bg, 0.12)!,
      litWordBackground: Color.lerp(palette.word, bg, 0.38)!,
      secondaryInk: Color.lerp(palette.muted, bg, 0.34)!,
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
/// isolating [activeWordIndex] when word-level timing is present.
BedsideSentenceSlice? extractBedsideSentence({
  required List<TextSegment> segments,
  required ReadAlongHighlight? sentenceHighlight,
  int? activeWordIndex,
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

  final spans = _wordCharSpans(segment.text);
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

String _chapterLabelFor(
  TextSegment segment,
  int index,
  int fallbackSegmentIndex,
  String fallbackChapterLabel,
) {
  if (index == fallbackSegmentIndex && fallbackChapterLabel.trim().isNotEmpty) {
    return fallbackChapterLabel.trim();
  }
  final raw = (segment.title ?? '').trim();
  if (raw.isEmpty ||
      raw.toLowerCase() == 'cover' ||
      raw.endsWith('.xhtml') ||
      raw.endsWith('.html') ||
      raw.endsWith('.htm')) {
    return 'Chapter ${index + 1}';
  }
  return raw;
}

/// Resolves live chapter progress from [audioChapters], aligned [segments], or
/// overall audio [duration] as a safe fallback.
BedsideChapterProgress resolveBedsideChapterProgress({
  required Duration position,
  required Duration? duration,
  required List<AudiobookChapter> audioChapters,
  required List<TextSegment> segments,
  required AlignmentMap? alignment,
  String? activeSegmentId,
  int fallbackSegmentIndex = 0,
  String fallbackChapterLabel = '',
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
      elapsed: Duration(milliseconds: (math.max(0.0, posSec - start) * 1000).round()),
      remaining: null,
      isChapterScoped: chapterScoped,
    );
  }

  // 1. Audio chapters (stitched chapters.json, embedded M4B, or coordinator list).
  if (audioChapters.isNotEmpty) {
    final active = currentChapterAt(audioChapters, posSec) ?? audioChapters.first;
    final idx = audioChapters.indexOf(active).clamp(0, audioChapters.length - 1);
    final end =
        idx + 1 < audioChapters.length
            ? audioChapters[idx + 1].startSeconds
            : totalSec;
    final title =
        active.title.trim().isNotEmpty ? active.title.trim() : 'Chapter ${idx + 1}';
    return fromSpan(title, active.startSeconds, end, chapterScoped: true);
  }

  // 2. Aligned ebook segment bounds.
  if (alignment != null && segments.isNotEmpty) {
    final bounds = <String, ({double start, double end})>{};
    void record(String id, double s, double e) {
      if (!s.isFinite || !e.isFinite || s < 0 || e <= s) return;
      final prev = bounds[id];
      bounds[id] = (
        start: prev == null ? s : math.min(prev.start, s),
        end: prev == null ? e : math.max(prev.end, e),
      );
    }
    for (final w in alignment.words) {
      record(w.segmentId, w.startSeconds, w.endSeconds);
    }
    for (final s in alignment.sentences) {
      record(s.segmentId, s.startSeconds, s.endSeconds);
    }

    var segIdx = activeSegmentId == null
        ? -1
        : segments.indexWhere((s) => s.id == activeSegmentId);
    if (segIdx < 0 && bounds.isNotEmpty) {
      for (var i = 0; i < segments.length; i++) {
        final b = bounds[segments[i].id];
        if (b == null) continue;
        if (posSec >= b.start - 0.05 && posSec <= b.end + 0.05) {
          segIdx = i;
          break;
        }
        if (b.start <= posSec + 0.05) segIdx = i;
      }
    }
    if (segIdx < 0) segIdx = fallbackSegmentIndex.clamp(0, segments.length - 1);
    final seg = segments[segIdx];
    final b = bounds[seg.id];
    if (b != null) {
      final label = _chapterLabelFor(
        seg,
        segIdx,
        fallbackSegmentIndex,
        fallbackChapterLabel,
      );
      return fromSpan(label, b.start, b.end, chapterScoped: true);
    }
  }

  // 3. Audiobook-level progress or missing-duration fallback.
  final label = fallbackChapterLabel.trim().isNotEmpty
      ? fallbackChapterLabel.trim()
      : (bookTitle.trim().isNotEmpty ? bookTitle.trim() : 'Audiobook');
  return fromSpan(label, 0.0, totalSec, chapterScoped: false);
}

/// Landscape-first bedside listening face reachable from any phone without
/// locking screen orientation. Reuses the caller's audio [player] and optional
/// [coordinator] without altering playback ownership or reader anchors.
class BedsideListeningFace extends StatefulWidget {
  final StoredBook book;
  final InkAndEchoAudioPlayer player;
  final AudioCoordinator? coordinator;
  final AlignmentMap? alignment;
  final ReadAlongTracker? tracker;
  final List<AudiobookChapter> audioChapters;
  final String fallbackChapterLabel;
  final int fallbackSegmentIndex;
  final VoidCallback? onClose;

  const BedsideListeningFace({
    super.key,
    required this.book,
    required this.player,
    this.coordinator,
    this.alignment,
    this.tracker,
    this.audioChapters = const [],
    this.fallbackChapterLabel = '',
    this.fallbackSegmentIndex = 0,
    this.onClose,
  });

  @override
  State<BedsideListeningFace> createState() => _BedsideListeningFaceState();
}

class _BedsideListeningFaceState extends State<BedsideListeningFace> {
  ReadAlongTracker? _tracker;
  StreamSubscription<Duration>? _posSub;
  Duration _position = Duration.zero;
  ReadAlongHighlight? _sentenceHighlight;
  int? _activeWordIndex;

  bool get _isOwner =>
      widget.coordinator == null || widget.coordinator!.isLoaded(widget.book.id);

  List<AudiobookChapter> get _chapters {
    final c = widget.coordinator?.chapters;
    return (c != null && c.isNotEmpty) ? c : widget.audioChapters;
  }

  @override
  void initState() {
    super.initState();
    _initTracker();
    _position = widget.player.position;
    _recomputeHighlight(_position);
    widget.player.addListener(_onAudioChanged);
    widget.coordinator?.addListener(_onAudioChanged);
    _syncStream();
  }

  @override
  void didUpdateWidget(covariant BedsideListeningFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.player != widget.player) {
      oldWidget.player.removeListener(_onAudioChanged);
      _posSub?.cancel();
      _posSub = null;
      widget.player.addListener(_onAudioChanged);
    }
    if (oldWidget.coordinator != widget.coordinator) {
      oldWidget.coordinator?.removeListener(_onAudioChanged);
      widget.coordinator?.addListener(_onAudioChanged);
    }
    if (!identical(oldWidget.book.segments, widget.book.segments) ||
        !identical(oldWidget.alignment, widget.alignment) ||
        !identical(oldWidget.tracker, widget.tracker)) {
      _initTracker();
    }
    _position = widget.player.position;
    _recomputeHighlight(_position);
    _syncStream();
  }

  @override
  void dispose() {
    _posSub?.cancel();
    widget.player.removeListener(_onAudioChanged);
    widget.coordinator?.removeListener(_onAudioChanged);
    super.dispose();
  }

  void _initTracker() {
    _tracker =
        widget.tracker ??
        (widget.alignment != null && widget.book.segments.isNotEmpty
            ? ReadAlongTracker(widget.alignment!, segments: widget.book.segments)
            : null);
  }

  void _syncStream() {
    if (_isOwner && widget.player.isPlaying && _tracker != null) {
      _posSub ??= widget.player.createReadAlongPositionStream().listen((pos) {
        if (!mounted || !_isOwner) return;
        final prevSentence = _sentenceHighlight;
        final prevWord = _activeWordIndex;
        _position = pos;
        _recomputeHighlight(pos);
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
    _position = widget.player.position;
    _recomputeHighlight(_position);
    _syncStream();
    setState(() {});
  }

  void _recomputeHighlight(Duration pos) {
    final tracker = _tracker;
    if (!_isOwner || tracker == null || widget.book.segments.isEmpty) {
      _sentenceHighlight = null;
      _activeWordIndex = null;
      return;
    }
    final sec = pos.inMicroseconds / Duration.microsecondsPerSecond;
    final sentence = tracker.highlightAt(
      positionSeconds: sec,
      playbackRate: widget.player.rate,
      mode: ReadAlongMode.sentence,
    );
    _sentenceHighlight = sentence;
    final hasWords = widget.alignment == null || widget.alignment!.words.isNotEmpty;
    if (sentence == null || !hasWords) {
      _activeWordIndex = null;
      return;
    }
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

  void _close() =>
      widget.onClose != null ? widget.onClose!() : Navigator.of(context).maybePop();

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.space &&
        _isOwner &&
        widget.player.isReady) {
      unawaited(widget.player.togglePlay());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String get _title =>
      widget.book.title.trim().isNotEmpty ? widget.book.title.trim() : 'Untitled audiobook';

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
        final sentence = isOwner
            ? extractBedsideSentence(
                segments: widget.book.segments,
                sentenceHighlight: _sentenceHighlight,
                activeWordIndex: _activeWordIndex,
              )
            : null;
        final progress = isOwner
            ? resolveBedsideChapterProgress(
                position: _position,
                duration: widget.player.duration,
                audioChapters: _chapters,
                segments: widget.book.segments,
                alignment: widget.alignment,
                activeSegmentId: _sentenceHighlight?.segmentId,
                fallbackSegmentIndex: widget.fallbackSegmentIndex,
                fallbackChapterLabel: widget.fallbackChapterLabel,
                bookTitle: widget.book.title,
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
            autofocus: true,
            onKeyEvent: _onKey,
            child: Scaffold(
              key: const ValueKey<String>('bedside_listening_face'),
              backgroundColor: palette.background,
              resizeToAvoidBottomInset: false,
              body: SafeArea(
                child: LayoutBuilder(
                  builder: (_, constraints) => _buildBody(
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
                child: LayoutBuilder(
                  builder: (_, bc) => SingleChildScrollView(
                    physics: const ClampingScrollPhysics(),
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: bc.maxHeight),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _topBar(palette, progress.label, isOwner: isOwner, compact: bottomCompact),
                          const SizedBox(height: 8),
                          _bottomDeck(palette, progress, isOwner: isOwner, compact: bottomCompact),
                        ],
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

    // 2. Side-by-side (vertical fold or wide landscape).
    final localVertical = metrics.primaryVerticalFold?.toLocal(
      localOrigin: safeOrigin,
      localSize: size,
    );
    double? foldLeftW;
    double? foldGap;
    double? foldRightW;
    if (localVertical != null) {
      final leftW = math.max(0.0, localVertical.bounds.left - creasePad / 2);
      final rightStart = math.min(
        size.width,
        localVertical.bounds.right + creasePad / 2,
      );
      final rightW = size.width - rightStart;
      if (leftW >= minPane && rightW >= minPane) {
        foldLeftW = leftW;
        foldGap = rightStart - leftW;
        foldRightW = rightW;
      }
    }

    final isLandscape =
        (metrics.widthClass.isAtLeastMedium && size.width > size.height) ||
        (size.width >= 520 && size.width > size.height);
    if (foldLeftW != null || isLandscape) {
      final rightContent = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _topBar(palette, progress.label, isOwner: isOwner, compact: compact),
          SizedBox(height: compact ? 8 : 14),
          Expanded(
            child: _sentenceStage(
              palette,
              font,
              sentence,
              isOwner: isOwner,
              compact: compact,
              centered: false,
            ),
          ),
          SizedBox(height: compact ? 8 : 14),
          _bottomDeck(palette, progress, isOwner: isOwner, compact: compact),
        ],
      );
      final leftPane = SizedBox(
        width: foldLeftW ?? (size.width * 0.28).clamp(112.0, 240.0),
        child: Padding(
          padding: EdgeInsets.all(foldLeftW != null ? pad : 0),
          child: _coverBox(palette, compact: false),
        ),
      );
      final rightPane = foldRightW != null
          ? SizedBox(
              width: foldRightW,
              child: Padding(padding: EdgeInsets.all(pad), child: rightContent),
            )
          : Expanded(child: rightContent);
      final row = Row(
        key: foldLeftW != null
            ? const ValueKey<String>('bedside_vertical_fold_layout')
            : null,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          leftPane,
          SizedBox(
            width: foldGap ?? (metrics.widthClass.isAtLeastExpanded ? 28.0 : 18.0),
          ),
          rightPane,
        ],
      );
      return foldLeftW != null ? row : Padding(padding: EdgeInsets.all(pad), child: row);
    }

    // 3. Stacked (portrait phone or compact/Flip cover screen).
    final isCoverSize = metrics.isCoverOrSmallScreen || size.height < 460 || size.width < 340;
    return Padding(
      padding: EdgeInsets.all(pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isCoverSize)
            _topBar(
              palette,
              progress.label,
              isOwner: isOwner,
              compact: true,
              leading: size.width >= 260
                  ? SizedBox(
                      width: 34,
                      height: 50,
                      child: _BedsideCover(
                        book: widget.book,
                        palette: palette,
                        compact: true,
                      ),
                    )
                  : null,
            )
          else ...[
            _topBar(palette, progress.label, isOwner: isOwner, compact: false),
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
              palette,
              font,
              sentence,
              isOwner: isOwner,
              compact: isCoverSize,
              centered: true,
            ),
          ),
          SizedBox(height: isCoverSize ? 8 : 16),
          _bottomDeck(palette, progress, isOwner: isOwner, compact: isCoverSize),
        ],
      ),
    );
  }

  Widget _coverBox(BedsidePalette palette, {required bool compact}) => Center(
    child: AspectRatio(
      aspectRatio: 2 / 3,
      child: _BedsideCover(book: widget.book, palette: palette, compact: compact),
    ),
  );

  Widget _topBar(
    BedsidePalette palette,
    String chapterLabel, {
    required bool isOwner,
    required bool compact,
    Widget? leading,
  }) => Row(
    children: [
      if (leading != null) ...[leading, const SizedBox(width: 10)],
      Expanded(
        child: Text(
          chapterLabel,
          key: const ValueKey<String>('bedside_chapter_label'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: palette.secondaryInk,
            fontSize: compact ? 12 : 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      if (isOwner &&
          widget.player.hasSleepTimer &&
          widget.player.sleepRemaining != null) ...[
        const SizedBox(width: 8),
        _sleepCountdown(palette, compact: compact),
      ],
      const SizedBox(width: 8),
      _closeButton(palette, compact: compact),
    ],
  );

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
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.bedtime_outlined, size: compact ? 13 : 14, color: palette.accent),
            const SizedBox(width: 5),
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
    final size = compact ? 32.0 : 38.0;
    return Semantics(
      button: true,
      label: 'Exit bedside',
      excludeSemantics: true,
      child: Tooltip(
        message: 'Exit bedside',
        child: Material(
          key: const ValueKey<String>('bedside_close_button'),
          color: palette.surface,
          shape: CircleBorder(side: BorderSide(color: palette.border)),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _close,
            child: SizedBox(
              width: size,
              height: size,
              child: Icon(Icons.close, size: compact ? 17 : 20, color: palette.secondaryInk),
            ),
          ),
        ),
      ),
    );
  }

  Widget _sentenceStage(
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
                    widget.coordinator!.switchToBook(widget.book, autoPlay: true),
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
      final author = widget.book.author.trim();
      final hint = widget.book.segments.isEmpty
          ? (widget.player.isPlaying ? 'Listening' : 'Paused')
          : widget.alignment == null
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

    return Align(
      alignment: align,
      child: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: Text.rich(
          TextSpan(
            style: baseStyle,
            children: [
              if (sentence.before.isNotEmpty) TextSpan(text: sentence.before),
              if (sentence.activeWord != null)
                TextSpan(
                  text: sentence.activeWord,
                  style: baseStyle.copyWith(
                    color: palette.litWordInk,
                    fontWeight: FontWeight.w600,
                    backgroundColor: palette.litWordBackground,
                  ),
                ),
              if (sentence.after.isNotEmpty) TextSpan(text: sentence.after),
            ],
          ),
          key: const ValueKey<String>('bedside_active_sentence'),
          textAlign: textAlign,
        ),
      ),
    );
  }

  Widget _bottomDeck(
    BedsidePalette palette,
    BedsideChapterProgress progress, {
    required bool isOwner,
    required bool compact,
  }) {
    final canControl = isOwner && widget.player.isReady;
    final playing = isOwner && widget.player.isPlaying;
    final pct = progress.percent != null ? '${progress.percent}%' : null;
    final timeText = progress.remaining != null
        ? '-${formatDuration(progress.remaining!)}'
        : formatDuration(progress.elapsed);
    final playSize = compact ? 46.0 : 58.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                progress.isChapterScoped ? 'Chapter progress' : 'Progress',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: palette.secondaryInk, fontSize: compact ? 11 : 12),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              pct != null ? '$pct · $timeText' : timeText,
              key: const ValueKey<String>('bedside_chapter_progress_text'),
              style: TextStyle(
                color: palette.secondaryInk,
                fontSize: compact ? 11 : 12,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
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
            label: playing ? 'Pause' : 'Play',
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
                  onTap: canControl ? () => unawaited(widget.player.togglePlay()) : null,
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
  final BedsidePalette palette;
  final bool compact;

  const _BedsideCover({
    required this.book,
    required this.palette,
    required this.compact,
  });

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(compact ? 6 : 12);
    final coverPath = book.coverPath;
    final hasFile = coverPath != null &&
        coverPath.trim().isNotEmpty &&
        File(coverPath).existsSync();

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
            if (hasFile)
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
