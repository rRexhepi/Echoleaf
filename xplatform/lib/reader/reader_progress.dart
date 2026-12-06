part of 'reader_screen.dart';

const _kReaderProgressHeight = 46.0;
const _kReadingWordsPerMinute = 230;

class _ReaderProgressFooter extends StatefulWidget {
  const _ReaderProgressFooter({
    required this.segments,
    required this.alignment,
    required this.segmentIndex,
    required this.wordIndex,
    required this.chapterPage,
    required this.chapterPages,
    this.resolvePageProgress,
    required this.palette,
    required this.margin,
    required this.player,
  });

  final List<TextSegment> segments;
  final AlignmentMap? alignment;
  final int segmentIndex;
  final int wordIndex;
  final int chapterPage;
  final int chapterPages;
  final ({int page, int pages}) Function()? resolvePageProgress;
  final ReaderPalette palette;
  final double margin;
  final InkAndEchoAudioPlayer? player;

  @override
  State<_ReaderProgressFooter> createState() => _ReaderProgressFooterState();
}

class _ReaderProgressFooterState extends State<_ReaderProgressFooter> {
  late List<int> _wordOffsets;
  late Map<String, _ChapterAudioBounds> _audioBySegment;
  bool _showPage = false;

  @override
  void initState() {
    super.initState();
    _wordOffsets = _bookWordOffsets(widget.segments);
    _audioBySegment = _chapterAudioBounds(widget.alignment);
  }

  @override
  void didUpdateWidget(covariant _ReaderProgressFooter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.segments, widget.segments)) {
      _wordOffsets = _bookWordOffsets(widget.segments);
    }
    if (!identical(oldWidget.alignment, widget.alignment)) {
      _audioBySegment = _chapterAudioBounds(widget.alignment);
    }
  }

  void _toggle() => setState(() => _showPage = !_showPage);

  @override
  Widget build(BuildContext context) {
    final bounds = _audioBySegment[widget.segments[widget.segmentIndex].id];
    final player = widget.player;
    if (_showPage || bounds == null || player == null) {
      return _buildFooter(context, bounds);
    }
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) => _buildFooter(context, bounds),
    );
  }

  Widget _buildFooter(BuildContext context, _ChapterAudioBounds? bounds) {
    final startWord = _wordOffsets[widget.segmentIndex];
    final wordCount = _wordOffsets[widget.segmentIndex + 1] - startWord;
    final word = widget.wordIndex.clamp(0, wordCount);
    final totalWords = _wordOffsets.last;
    final fraction = totalWords == 0 ? 0.0 : (startWord + word) / totalWords;
    final percent = (fraction * 100).round();
    final resolvedPages = _showPage ? widget.resolvePageProgress?.call() : null;
    final chapterPage = resolvedPages?.page ?? widget.chapterPage;
    final chapterPages = resolvedPages?.pages ?? widget.chapterPages;
    final label = _showPage
        ? 'Page $chapterPage of $chapterPages'
        : '${_minutesLeft(bounds, word, wordCount)} min left in chapter';
    final colors = widget.palette;
    final scaledLabelSize = MediaQuery.textScalerOf(context).scale(12.0);
    final compactSpacing = scaledLabelSize > 16.0;
    final innerVerticalPadding = compactSpacing ? 1.0 : 4.0;
    final barGap = compactSpacing ? 3.0 : 5.0;

    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: _kReaderProgressHeight),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final inset = constraints.maxWidth * widget.margin;
          return Padding(
            padding: EdgeInsets.symmetric(horizontal: inset),
            child: Center(
              heightFactor: 1.0,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 1440),
                child: Semantics(
                  button: true,
                  label: _showPage
                      ? '$label in chapter, $percent percent of book'
                      : '$label, $percent percent of book',
                  onTap: _toggle,
                  excludeSemantics: true,
                  child: InkWell(
                    onTap: _toggle,
                    excludeFromSemantics: true,
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: innerVerticalPadding,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          DefaultTextStyle.merge(
                            style: TextStyle(color: colors.muted, fontSize: 12),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            child: Row(
                              children: [
                                Expanded(child: Text(label)),
                                const SizedBox(width: 8),
                                Text('$percent%'),
                              ],
                            ),
                          ),
                          SizedBox(height: barGap),
                          LinearProgressIndicator(
                            value: fraction,
                            minHeight: 2,
                            color: colors.accent,
                            backgroundColor: colors.line,
                            borderRadius: BorderRadius.circular(2),
                            stopIndicatorRadius: 0,
                            trackGap: 0,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  int _minutesLeft(_ChapterAudioBounds? bounds, int word, int wordCount) {
    if (bounds == null) {
      return ((wordCount - word) / _kReadingWordsPerMinute).ceil();
    }

    final player = widget.player;
    final position = (player?.position.inMilliseconds ?? 0) / 1000;
    final chapterFraction = wordCount == 0 ? 0.0 : word / wordCount;
    final duration = bounds.end - bounds.start;
    final isListeningInChapter =
        player?.isPlaying == true &&
        player?.isReady == true &&
        position >= bounds.start &&
        position <= bounds.end;
    final remaining = isListeningInChapter
        ? bounds.end - position
        : duration * (1 - chapterFraction);
    final rate = player?.rate ?? 1.0;
    return (remaining / (rate > 0 ? rate : 1) / 60).ceil();
  }
}

List<int> _bookWordOffsets(List<TextSegment> segments) {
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

typedef _ChapterAudioBounds = ({double start, double end});

Map<String, _ChapterAudioBounds> _chapterAudioBounds(AlignmentMap? map) {
  final result = <String, _ChapterAudioBounds>{};
  if (map == null) return result;

  void record(String id, double start, double end) {
    if (!start.isFinite || !end.isFinite || start < 0 || end <= start) return;
    final bounds = result[id];
    result[id] = (
      start: bounds == null ? start : math.min(bounds.start, start),
      end: bounds == null ? end : math.max(bounds.end, end),
    );
  }

  for (final anchor in map.words) {
    record(anchor.segmentId, anchor.startSeconds, anchor.endSeconds);
  }
  for (final anchor in map.sentences) {
    record(anchor.segmentId, anchor.startSeconds, anchor.endSeconds);
  }
  return result;
}
