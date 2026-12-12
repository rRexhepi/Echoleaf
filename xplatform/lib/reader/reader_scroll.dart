part of 'reader_screen.dart';

// ---------------------------------------------------------------------------
// Brief 21: Continuous scroll reading mode & smooth read-along follow.
//
// Reuses layout's `_ReaderPageMetrics`, `_chapterOpeningForSegment`,
// `_ReaderCoverPage`, `_ChapterOpeningHeader`, `_buildReaderParagraphRow`,
// `computePageColumnGeometry`, `paragraphDisplayFlags`, `_ParagraphTypography`,
// and `_CachedParagraphLayout` directly — zero duplicated typography, margin,
// cover, or chapter-opening classification logic.
// ---------------------------------------------------------------------------

const double _kScrollComfortTopFraction = 0.16;
const double _kScrollComfortBottomFraction = 0.68;
const double _kScrollFollowTargetFraction = 0.30;
const double _kScrollRetargetThresholdPx = 16.0;
const double _kScrollBoundaryEpsilonPx = 2.0;

/// One continuous source paragraph in a chapter alongside its exact source
/// index (`splitSegmentParagraphsWithOffsets`) and segment-local word range.
class _ScrollParagraphEntry {
  final int paragraphIndex;
  final SegmentParagraph paragraph;
  final int wordCount;

  const _ScrollParagraphEntry({
    required this.paragraphIndex,
    required this.paragraph,
    required this.wordCount,
  });

  int get startWordIndex => paragraph.startWordIndex;

  PagedParagraph toPagedParagraph() => PagedParagraph(
        text: paragraph.text,
        paragraphIndex: paragraphIndex,
        startWordIndex: startWordIndex,
        wordCount: wordCount,
      );
}

/// Lazily constructed per-segment index for scroll mode. Only built for the
/// chapter actually being viewed or followed (bounded LRU in
/// [_ReaderScrollState.segmentDataCache]).
class _ScrollSegmentData {
  final String segmentId;
  final ChapterOpeningData opening;
  final List<_ScrollParagraphEntry> bodyParagraphs;

  const _ScrollSegmentData({
    required this.segmentId,
    required this.opening,
    required this.bodyParagraphs,
  });

  bool get isCover => opening.isCover;
  bool get hasOpening => opening.hasHeader;
  int get bodyBaseIndex => hasOpening ? 1 : 0;

  /// Linear items: optional chapter opening + continuous body paragraphs +
  /// chapter navigation footer.
  int get linearItemCount => bodyBaseIndex + bodyParagraphs.length + 1;
  int get footerItemIndex => bodyBaseIndex + bodyParagraphs.length;

  /// Binary-searches [bodyParagraphs] for the body index covering [wordIndex].
  /// Returns `-1` when [bodyParagraphs] is empty.
  int bodyIndexForWord(int wordIndex) {
    final n = bodyParagraphs.length;
    if (n == 0) return -1;
    if (wordIndex <= bodyParagraphs.first.startWordIndex) return 0;
    var lo = 0;
    var hi = n - 1;
    var best = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (bodyParagraphs[mid].startWordIndex <= wordIndex) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }
}

/// Bounded LRU cache of single-paragraph `TextPainter`s driven through the
/// shared [ParagraphTypography] + `_CachedParagraphLayout.createTextPainter`
/// path, used ONLY for exact line-level anchor and follow calculations.
class _ScrollLineMeasurer {
  static const int _maxEntries = 6;

  final Map<Object, ({TextPainter painter, ParagraphTypography typography})>
      _cache = {};
  final List<Object> _lru = [];

  ({TextPainter painter, ParagraphTypography typography}) _layoutFor({
    required String segmentId,
    required int paragraphIndex,
    required String text,
    required ChapterOpeningData opening,
    required _ReaderPageMetrics metrics,
    required double boxWidth,
  }) {
    final flags = paragraphDisplayFlags(
      paragraphIndex: paragraphIndex,
      chunkCharOffset: 0,
      opening: opening,
      settingsIndent: metrics.indent,
      settingsDropCap: metrics.dropCap,
    );
    final presentation = opening.presentationForParagraph(paragraphIndex);
    final effectiveJustify = opening.shouldJustifyParagraph(
      paragraphIndex,
      settingsJustify: metrics.justify,
    );
    final widthKey = (boxWidth * 2).round();
    final key = (
      segmentId,
      paragraphIndex,
      text.length,
      widthKey,
      effectiveJustify,
      flags.indent,
      flags.dropCap,
      presentation,
      metrics,
    );
    final existing = _cache[key];
    if (existing != null) {
      _lru.remove(key);
      _lru.add(key);
      return existing;
    }
    final typography = ParagraphTypography(
      text,
      style: metrics.effectiveBodyStyle,
      justify: effectiveJustify,
      indent: flags.indent,
      dropCap: flags.dropCap,
      presentation: presentation,
    );
    final tp = _CachedParagraphLayout.createTextPainter(
      span: typography.span,
      textAlign: typography.textAlign,
      textDirection: metrics.textDirection,
      textScaler: metrics.textScaler,
      locale: metrics.locale,
      textHeightBehavior: metrics.textHeightBehavior,
      boxWidth: boxWidth,
    );
    final record = (painter: tp, typography: typography);
    _cache[key] = record;
    _lru.add(key);
    while (_lru.length > _maxEntries) {
      final oldest = _lru.removeAt(0);
      _cache.remove(oldest)?.painter.dispose();
    }
    return record;
  }

  /// Measures the vertical `[top, bottom]` pixel bounds (relative to the top
  /// of the paragraph's text) and 0-based line index of [localWordIndex], or
  /// the full `[localWordIndex .. endLocalWordIndex]` range when
  /// [endLocalWordIndex] is supplied (e.g. multi-line sentence read-along).
  ({double top, double bottom, int lineIndex}) measureWordLine({
    required String segmentId,
    required int paragraphIndex,
    required String text,
    required int localWordIndex,
    int? endLocalWordIndex,
    required ChapterOpeningData opening,
    required _ReaderPageMetrics metrics,
    required double boxWidth,
  }) {
    final entry = _layoutFor(
      segmentId: segmentId,
      paragraphIndex: paragraphIndex,
      text: text,
      opening: opening,
      metrics: metrics,
      boxWidth: boxWidth,
    );
    final tp = entry.painter;
    final fallbackLineH = tp.preferredLineHeight;
    final startWord = math.max(0, localWordIndex);
    final endWord = math.max(startWord, endLocalWordIndex ?? startWord);
    if (text.isEmpty || (startWord == 0 && endWord == 0)) {
      return (top: 0.0, bottom: fallbackLineH, lineIndex: 0);
    }
    final span = charSpanForWordRange(text, startWord, endWord);
    if (span == null) {
      final h = tp.height;
      final top = math.max(0.0, h - fallbackLineH);
      return (
        top: top,
        bottom: math.max(fallbackLineH, h),
        lineIndex: fallbackLineH > 0 ? (top / fallbackLineH).round() : 0,
      );
    }
    final displayRange =
        entry.typography.sourceRangeToDisplay(span.start, span.end);
    final boxes = tp.getBoxesForSelection(
      TextSelection(
        baseOffset: displayRange.start,
        extentOffset: displayRange.end,
      ),
    );
    if (boxes.isNotEmpty) {
      var top = boxes.first.top;
      var bottom = boxes.first.bottom;
      for (var i = 1; i < boxes.length; i++) {
        if (boxes[i].top < top) top = boxes[i].top;
        if (boxes[i].bottom > bottom) bottom = boxes[i].bottom;
      }
      final lineIndex = fallbackLineH > 0 ? (top / fallbackLineH).round() : 0;
      return (top: top, bottom: bottom, lineIndex: lineIndex);
    }
    final caret = tp.getOffsetForCaret(
      TextPosition(offset: displayRange.start),
      Rect.zero,
    );
    final lineIndex =
        fallbackLineH > 0 ? (caret.dy / fallbackLineH).round() : 0;
    return (
      top: caret.dy,
      bottom: caret.dy + fallbackLineH,
      lineIndex: lineIndex,
    );
  }

  /// Inverse of [measureWordLine]: returns the 0-based local word index at
  /// vertical offset [clipY] from the top of the paragraph.
  int wordIndexAtVerticalOffset({
    required String segmentId,
    required int paragraphIndex,
    required String text,
    required int wordCount,
    required double clipY,
    required ChapterOpeningData opening,
    required _ReaderPageMetrics metrics,
    required double boxWidth,
  }) {
    if (text.isEmpty || wordCount <= 0 || clipY <= 0) return 0;
    final entry = _layoutFor(
      segmentId: segmentId,
      paragraphIndex: paragraphIndex,
      text: text,
      opening: opening,
      metrics: metrics,
      boxWidth: boxWidth,
    );
    final tp = entry.painter;
    final lineH = tp.preferredLineHeight;
    final probeY = (clipY + lineH * 0.35)
        .clamp(0.0, math.max(0.0, tp.height - 1.0))
        .toDouble();
    final textPos = tp.getPositionForOffset(Offset(0, probeY));
    final sourceOffset = entry.typography.displayToSource(textPos.offset);
    return _scrollWordIndexAtCharOffset(text, sourceOffset)
        .clamp(0, wordCount - 1);
  }

  /// Returns the 0-based local index of the last word on the bottom-most line
  /// that begins above [clipY] from the top of the paragraph's text.
  int lastWordIndexAtVerticalOffset({
    required String segmentId,
    required int paragraphIndex,
    required String text,
    required int wordCount,
    required double clipY,
    required ChapterOpeningData opening,
    required _ReaderPageMetrics metrics,
    required double boxWidth,
  }) {
    if (text.isEmpty || wordCount <= 0 || clipY <= 0) return 0;
    final entry = _layoutFor(
      segmentId: segmentId,
      paragraphIndex: paragraphIndex,
      text: text,
      opening: opening,
      metrics: metrics,
      boxWidth: boxWidth,
    );
    final tp = entry.painter;
    final probeY = (clipY - 1.0)
        .clamp(0.0, math.max(0.0, tp.height - 1.0))
        .toDouble();
    final linePos = tp.getPositionForOffset(Offset(0, probeY));
    final lineRange = tp.getLineBoundary(linePos);
    final displayEnd = lineRange.end > lineRange.start
        ? lineRange.end
        : tp.getPositionForOffset(Offset(tp.width, probeY)).offset;
    var sourceEnd = entry.typography.displayToSource(displayEnd);
    while (sourceEnd > 0 &&
        isWordSeparatorCodeUnit(text.codeUnitAt(sourceEnd - 1))) {
      sourceEnd--;
    }
    if (sourceEnd <= 0) return 0;
    return _scrollWordIndexAtCharOffset(text, sourceEnd - 1)
        .clamp(0, wordCount - 1);
  }

  void clear() {
    for (final entry in _cache.values) {
      entry.painter.dispose();
    }
    _cache.clear();
    _lru.clear();
  }
}

int _scrollWordIndexAtCharOffset(String text, int charOffset) {
  if (text.isEmpty || charOffset <= 0) return 0;
  final n = text.length;
  final clamped = charOffset.clamp(0, n);
  var wordIdx = 0;
  var i = 0;
  while (i < n) {
    if (isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
      i++;
      continue;
    }
    while (i < n && !isWordSeparatorCodeUnit(text.codeUnitAt(i))) {
      i++;
    }
    if (i > clamped) return wordIdx;
    wordIdx++;
  }
  return math.max(0, wordIdx - 1);
}

/// Tracks only currently active body paragraphs in the scroll
/// view so visibility queries and smooth follow never retain off-screen rows.
class _ScrollParagraphRegistry {
  final Map<int, _ScrollParagraphSlotState> _slots = {};

  void attach(int bodyIdx, _ScrollParagraphSlotState slot) {
    _slots[bodyIdx] = slot;
  }

  void detach(int bodyIdx, _ScrollParagraphSlotState slot) {
    if (identical(_slots[bodyIdx], slot)) {
      _slots.remove(bodyIdx);
    }
  }

  BuildContext? contextFor(int bodyIdx, {required bool textOnly}) {
    final slot = _slots[bodyIdx];
    return textOnly ? slot?.textKey.currentContext : slot?.context;
  }

  Iterable<int> get bodyIndices => _slots.keys;

  void clear() => _slots.clear();
}

/// Self-contained scroll controller & bookkeeping owned by `_ReaderScreenState`.
class _ReaderScrollState {
  final offsetChanges = ValueNotifier<int>(0);
  late ScrollController controller = _createController(0);
  final GlobalKey viewportKey = GlobalKey(debugLabel: 'reader-scroll-viewport');
  final _ScrollParagraphRegistry paragraphRegistry = _ScrollParagraphRegistry();
  final _ScrollLineMeasurer lineMeasurer = _ScrollLineMeasurer();
  final Map<String, _ScrollSegmentData> segmentDataCache = {};
  final PaginationCache pageProgressCache = PaginationCache();
  final ValueNotifier<int> progressRevision = ValueNotifier<int>(0);
  int _lastReportedSegment = -1;
  int _lastReportedWord = -1;

  int sessionId = 0;
  Key centerSliverKey = const ValueKey<int>(0);
  int centerItemIndex = 0;
  int? configuredSegmentIndex;
  int? pendingAnchorWord;
  double pendingAlignFraction = 0.0;
  bool needsControllerReanchor = true;

  _ReaderPageMetrics? activeMetrics;
  double columnHorizontalPadding = 0.0;
  double columnContentWidth = 0.0;
  double viewportHeight = 0.0;
  double bottomReservedInset = 0.0;

  double get usableViewportHeight =>
      math.max(0.0, viewportHeight - bottomReservedInset);

  // Smooth follow & user-interaction tracking.
  int followGen = 0;
  int? activeProgrammaticGen;
  bool followInFlight = false;
  double? followTargetOffset;
  ({String segmentId, int paragraphIndex, int lineIndex})? followTargetLine;
  bool isUserDragging = false;
  bool userScrollPendingPersist = false;

  /// The reader's own scrolling since the book opened (C1).
  double userScrolledDistance = 0.0;

  /// The current segment's first list item, to measure its live distance
  /// from the viewport top (brief 40 C9 4.1).
  final GlobalKey firstItemKey = GlobalKey(debugLabel: 'reader-scroll-first');
  bool postFrameAnchorScheduled = false;
  int? pendingManualFlipGen;

  bool get isProgrammaticScroll => activeProgrammaticGen != null;

  ScrollController _createController(double offset) =>
      ScrollController(initialScrollOffset: offset)
        ..addListener(_advanceOffsetRevision);

  void _advanceOffsetRevision() => offsetChanges.value++;

  void cancelFollow() {
    followGen++;
    activeProgrammaticGen = null;
    followInFlight = false;
    followTargetOffset = null;
    followTargetLine = null;
  }

  void prepareForAnchor({
    required int segmentIndex,
    required int wordIndex,
    double alignFraction = 0.0,
  }) {
    cancelFollow();
    pendingManualFlipGen = null;
    isUserDragging = false;
    userScrollPendingPersist = false;
    configuredSegmentIndex = segmentIndex;
    pendingAnchorWord = wordIndex;
    pendingAlignFraction = alignFraction;
    needsControllerReanchor = true;
  }

  void swapController({
    required double initialScrollOffset,
    required int nextCenterItemIndex,
  }) {
    final old = controller;
    cancelFollow();
    pendingManualFlipGen = null;
    isUserDragging = false;
    userScrollPendingPersist = false;
    sessionId++;
    centerSliverKey = ValueKey<int>(sessionId);
    centerItemIndex = nextCenterItemIndex;
    paragraphRegistry.clear();
    old.removeListener(_advanceOffsetRevision);
    controller = _createController(initialScrollOffset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      old.dispose();
    });
  }

  void recordReportedProgress({
    required int segmentIndex,
    required int wordIndex,
  }) {
    _lastReportedSegment = segmentIndex;
    _lastReportedWord = wordIndex;
  }

  void notifyProgressChanged({
    required int segmentIndex,
    required int wordIndex,
  }) {
    if (_lastReportedSegment == segmentIndex && _lastReportedWord == wordIndex) {
      return;
    }
    _lastReportedSegment = segmentIndex;
    _lastReportedWord = wordIndex;
    progressRevision.value++;
  }

  void invalidateSegments() {
    segmentDataCache.clear();
    pageProgressCache.invalidateAll();
    lineMeasurer.clear();
    needsControllerReanchor = true;
  }

  void dispose() {
    cancelFollow();
    paragraphRegistry.clear();
    lineMeasurer.clear();
    segmentDataCache.clear();
    pageProgressCache.invalidateAll();
    progressRevision.dispose();
    controller.dispose();
    offsetChanges.dispose();
  }
}

/// Lightweight slot that registers/unregisters a mounted paragraph row's
/// `BuildContext` with [_ScrollParagraphRegistry].
class _ScrollParagraphSlot extends StatefulWidget {
  final int bodyIdx;
  final _ScrollParagraphRegistry registry;
  final Widget Function(Key textKey) buildRow;

  const _ScrollParagraphSlot({
    super.key,
    required this.bodyIdx,
    required this.registry,
    required this.buildRow,
  });

  @override
  State<_ScrollParagraphSlot> createState() => _ScrollParagraphSlotState();
}

class _ScrollParagraphSlotState extends State<_ScrollParagraphSlot> {
  final textKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    widget.registry.attach(widget.bodyIdx, this);
  }

  @override
  void didUpdateWidget(covariant _ScrollParagraphSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.registry != widget.registry ||
        oldWidget.bodyIdx != widget.bodyIdx) {
      oldWidget.registry.detach(oldWidget.bodyIdx, this);
      widget.registry.attach(widget.bodyIdx, this);
    }
  }

  @override
  void activate() {
    super.activate();
    widget.registry.attach(widget.bodyIdx, this);
  }

  @override
  void deactivate() {
    widget.registry.detach(widget.bodyIdx, this);
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) => widget.buildRow(textKey);
}

/// Scroll-mode methods isolated in `reader_scroll.dart` so `reader_screen.dart`
/// carries only minimal lifecycle and routing hooks.
extension _ReaderScreenScroll on _ReaderScreenState {
  void _onReaderSettingsChanged() {
    if (!mounted) return;
    _pendingCoverUnfoldUntil = null;
    final nextScroll = activeReaderSettings.value.scroll;
    if (nextScroll == _scrollMode) return;
    _scrollMode = nextScroll;
    if (nextScroll) {
      // Pages -> Scroll: keep `_segmentIndex` and `_anchorWordIndex` exact.
      _followTurnGen++;
      _pendingFollowTurn = null;
      _scrollState.prepareForAnchor(
        segmentIndex: _segmentIndex,
        wordIndex: _anchorWordIndex,
        alignFraction: 0.0,
      );
    } else {
      // Scroll -> Pages: keep `_segmentIndex` and `_anchorWordIndex` exact and
      // ensure `_syncLayoutMetrics` re-syncs `_pageInChapter` & `_pageController`
      // even when viewport/settings haven't changed.
      _scrollState.cancelFollow();
      _needsPageSyncFromScroll = true;
    }
  }

  int? _scrollSegmentIndexForId(String segmentId) {
    if (_segmentIndexById.isEmpty && _book.segments.isNotEmpty) {
      _flushSegmentOffsets();
    }
    return _segmentIndexById[segmentId];
  }

  _ScrollSegmentData _scrollDataForSegment(int segIdx) {
    final seg = _book.segments[segIdx];
    final cached = _scrollState.segmentDataCache[seg.id];
    if (cached != null) return cached;

    final opening = _chapterOpeningForSegment(segIdx);
    final rawParagraphs = _paragraphsForSegment(seg);
    final startIdx = opening.firstBodyParagraphIndex < rawParagraphs.length
        ? opening.firstBodyParagraphIndex
        : 0;
    final body = <_ScrollParagraphEntry>[
      for (var pIdx = startIdx; pIdx < rawParagraphs.length; pIdx++)
        _ScrollParagraphEntry(
          paragraphIndex: pIdx,
          paragraph: rawParagraphs[pIdx],
          wordCount: tokenizeWords(rawParagraphs[pIdx].text).length,
        ),
    ];
    final data = _ScrollSegmentData(
      segmentId: seg.id,
      opening: opening,
      bodyParagraphs: body,
    );
    const maxCachedSegments = 8;
    _scrollState.segmentDataCache.remove(seg.id);
    _scrollState.segmentDataCache[seg.id] = data;
    while (_scrollState.segmentDataCache.length > maxCachedSegments) {
      _scrollState.segmentDataCache
          .remove(_scrollState.segmentDataCache.keys.first);
    }
    return data;
  }

  /// Resolves single-column padding and width from shared [_ReaderPageMetrics]
  /// + [computePageColumnGeometry]. Scroll mode stays single-column (~65-char
  /// cap) and keeps lines clear of any vertical fold.
  ({
    double horizontalPadding,
    double leftPadding,
    double rightPadding,
    double contentWidth,
    double viewportHeight,
  })
      _resolveScrollColumn(_ReaderPageMetrics metrics) {
    final vh = metrics.viewportHeight.toDouble();
    if (!metrics.spread) {
      return (
        horizontalPadding: metrics.horizontalPadding,
        leftPadding: metrics.leftPadding,
        rightPadding: metrics.rightPadding,
        contentWidth: metrics.contentWidth,
        viewportHeight: vh,
      );
    }
    final column = computePageColumnGeometry(
      viewportWidth: metrics.viewportWidth.toDouble(),
      viewportHeight: vh,
      spread: false,
      marginFraction: activeReaderSettings.value.margins.fraction,
      avgCharWidth: metrics.avgCharWidth,
      caretMargin: _CachedParagraphLayout._kRenderEditableCaretMargin,
      verticalFolds: metrics.verticalFolds,
    );
    return (
      horizontalPadding: column.horizontalPadding,
      leftPadding: column.leftPadding,
      rightPadding: column.rightPadding,
      contentWidth: column.contentWidth,
      viewportHeight: vh,
    );
  }

  ChapterOpeningLayout _scrollOpeningLayoutFor(
    ChapterOpeningData opening,
    _ReaderPageMetrics metrics,
    double contentWidth,
  ) {
    if (!opening.hasHeader) return ChapterOpeningLayout.zero;
    if (!metrics.spread) return metrics.openingLayoutFor(opening);
    return measureChapterOpening(
      opening: opening,
      contentWidth: contentWidth,
      availableHeight: metrics.availableHeight,
      lineUnit: metrics.lineUnit,
      effectiveKickerStyle: metrics.effectiveKickerStyle,
      effectiveTitleStyle: metrics.effectiveOpeningTitleStyle,
      effectiveBylineStyle: metrics.effectiveBylineStyle,
      effectiveOrnamentStyle: metrics.effectiveOrnamentStyle,
      textDirection: metrics.textDirection,
      textScaler: metrics.textScaler,
      locale: metrics.locale,
      textHeightBehavior: metrics.textHeightBehavior,
    );
  }

  /// Lazily resolves `(page, pages)` for the current chapter and exact
  /// `_anchorWordIndex` using measured single-column pagination matching the
  /// active scroll viewport. Called ONLY when the progress footer is in
  /// `Page X of Y` mode; never paginates other chapters or runs in the default
  /// reading-time footer mode.
  ({int page, int pages}) _resolveScrollPageProgress() {
    if (_book.segments.isEmpty) return (page: 1, pages: 1);
    final segIdx = _segmentIndex.clamp(0, _book.segments.length - 1);
    if (!_useMeasuredPagination) {
      final pages = _pagesForSegmentAt(segIdx);
      final pageIdx = pageIndexForWord(pages, _anchorWordIndex)
          .clamp(0, pages.length - 1);
      return (page: pageIdx + 1, pages: pages.length);
    }

    final metrics = _scrollState.activeMetrics ?? _activeMetrics;
    if (metrics == null) return (page: 1, pages: 1);

    final seg = _book.segments[segIdx];
    final opening = _chapterOpeningForSegment(segIdx);
    if (opening.isCover) return (page: 1, pages: 1);

    final column = _resolveScrollColumn(metrics);
    final notesSig = _notesSignatureForSegment(seg.id);
    final cacheKey = notesSig.isEmpty ? seg.id : '${seg.id}\u0001$notesSig';

    final PaginationCache cache;
    final Object geoKey;
    if (!metrics.spread) {
      cache = _paginationCache;
      geoKey = metrics;
    } else {
      cache = _scrollState.pageProgressCache;
      geoKey = (
        metrics,
        column.contentWidth.round(),
        metrics.availableHeight.round(),
      );
    }

    var pages = cache.get(geoKey, cacheKey);
    if (pages == null) {
      widget.onSegmentPaginated?.call(seg.id);
      final paragraphs = _paragraphsForSegment(seg);
      final startIdx = opening.firstBodyParagraphIndex < paragraphs.length
          ? opening.firstBodyParagraphIndex
          : 0;
      final MeasuredPageGeometry geometry;
      if (!metrics.spread) {
        geometry = metrics.geometryForChapter(opening);
      } else {
        final openingLayout = _scrollOpeningLayoutFor(
          opening,
          metrics,
          column.contentWidth,
        );
        geometry = MeasuredPageGeometry(
          firstRowWidth: column.contentWidth,
          bodyRowWidth: column.contentWidth,
          availableHeight: metrics.availableHeight,
          firstPageAvailableHeight: math.max(
            0.0,
            metrics.availableHeight - openingLayout.totalHeight,
          ),
          paragraphSpacing: metrics.paragraphSpacingFor(opening),
          spacingAfterParagraph: metrics.spacingAfterParagraphFor(opening),
        );
      }
      final measured = paginateByMeasuredHeightWithOffsets(
        paragraphs: paragraphs,
        geometry: geometry,
        lineUnit: metrics.lineUnit,
        startParagraphIndex: startIdx,
        measureChunk: (text, pIdx, chunkCharOffset, width) =>
            metrics.measureParagraphChunkHeight(
          text,
          pIdx,
          chunkCharOffset,
          width,
          opening,
        ),
        extraHeight: notesSig.isEmpty
            ? null
            : (text, pIdx, chunkCharOffset, width) =>
                metrics.measureNoteExtraHeight(
                  _annotations,
                  seg.id,
                  pIdx,
                  chunkCharOffset,
                  text.length,
                  paragraphs,
                  width,
                ),
      );
      pages = measured.isEmpty ? const [ReaderPage.emptySection()] : measured;
      cache.put(geoKey, cacheKey, pages);
    }

    final pageIdx = pageIndexForWord(pages, _anchorWordIndex)
        .clamp(0, pages.length - 1);
    return (page: pageIdx + 1, pages: pages.length);
  }

  // -------------------------------------------------------------------------
  // Main scroll surface (called from `_readerPageView` next to `CurlPageView`)
  // -------------------------------------------------------------------------

  Widget _buildReaderScrollSurface(
    BuildContext pageCtx,
    ReaderPalette palette,
    _ReaderPageMetrics metrics,
  ) {
    final column = _resolveScrollColumn(metrics);
    final prevMetrics = _scrollState.activeMetrics;
    final wasUninitialized = prevMetrics == null;
    final metricsChanged = prevMetrics != null && prevMetrics != metrics;

    _scrollState.activeMetrics = metrics;
    _scrollState.columnHorizontalPadding = column.horizontalPadding;
    _scrollState.columnContentWidth = column.contentWidth;
    _scrollState.viewportHeight = column.viewportHeight;
    _scrollState.bottomReservedInset = metrics.bottomReservedInset;

    if (_book.segments.isEmpty) {
      return ColoredBox(color: palette.background);
    }

    final segIdx = _segmentIndex.clamp(0, _book.segments.length - 1);
    final segData = _scrollDataForSegment(segIdx);
    _scrollState.recordReportedProgress(
      segmentIndex: segIdx,
      wordIndex: _anchorWordIndex,
    );

    if (_scrollState.configuredSegmentIndex != segIdx ||
        _scrollState.needsControllerReanchor ||
        metricsChanged) {
      final anchorWord = _scrollState.pendingAnchorWord ?? _anchorWordIndex;
      final alignFraction =
          metricsChanged ? 0.0 : _scrollState.pendingAlignFraction;
      _scrollState.configuredSegmentIndex = segIdx;
      _scrollState.pendingAnchorWord = null;
      _scrollState.pendingAlignFraction = 0.0;
      _scrollState.needsControllerReanchor = false;

      final target = _computeInitialScrollPlacement(
        segData: segData,
        wordIndex: anchorWord,
        alignFraction: alignFraction,
        metrics: metrics,
        contentWidth: column.contentWidth,
        viewportHeight: _scrollState.usableViewportHeight > 0
            ? _scrollState.usableViewportHeight
            : column.viewportHeight,
      );
      _scrollState.swapController(
        initialScrollOffset: target.initialScrollOffset,
        nextCenterItemIndex: target.centerItemIndex,
      );
    }

    if (wasUninitialized && _deferredFollowAfterLayout) {
      _deferredFollowAfterLayout = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollMode) {
          _syncReadAlong(allowFollow: true);
        }
      });
    }

    final Widget scrollBody = segData.isCover
        ? _buildScrollCoverSurface(
            pageCtx,
            segIdx: segIdx,
            palette: palette,
            metrics: metrics,
            leftPadding: column.leftPadding,
            rightPadding: column.rightPadding,
            viewportHeight: column.viewportHeight,
          )
        : _buildContinuousChapterScrollView(
            pageCtx,
            segIdx: segIdx,
            segData: segData,
            palette: palette,
            metrics: metrics,
            horizontalPadding: column.horizontalPadding,
            leftPadding: column.leftPadding,
            rightPadding: column.rightPadding,
            viewportHeight: column.viewportHeight,
          );

    // Keep the render boxes from _ReaderPageLayout to the scroll Viewport
    // pass-through so ReaderPageSlotConstraints carries scrollRevision to the
    // viewport before the header lays out in the same frame.
    // In reader_page_bookmarks_test.dart, see "scroll updates the button when a
    // new paragraph starts in view" and "a note crossing the viewport top does
    // not count as its paragraph".
    return ColoredBox(
      color: palette.background,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: (event) {
          if (event is PointerScrollEvent) {
            _onUserScrollPointerSignal();
          }
        },
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () {
            if (!_isFollowHeldByUi) {
              _toggleReaderChrome();
            }
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: _handleScrollNotification,
            child: KeyedSubtree(
              key: _scrollState.viewportKey,
              child: scrollBody,
            ),
          ),
        ),
      ),
    );
  }

  ({int centerItemIndex, double initialScrollOffset})
      _computeInitialScrollPlacement({
    required _ScrollSegmentData segData,
    required int wordIndex,
    required double alignFraction,
    required _ReaderPageMetrics metrics,
    required double contentWidth,
    required double viewportHeight,
  }) {
    if (segData.isCover || segData.bodyParagraphs.isEmpty || wordIndex <= 0) {
      return (centerItemIndex: 0, initialScrollOffset: 0.0);
    }
    final bodyIdx = segData.bodyIndexForWord(wordIndex);
    if (bodyIdx < 0) {
      return (centerItemIndex: 0, initialScrollOffset: 0.0);
    }
    final entry = segData.bodyParagraphs[bodyIdx];
    final localWord = math.max(0, wordIndex - entry.startWordIndex);

    // First paragraph at word 0 with a top anchor shows the chapter opening.
    if (bodyIdx == 0 && localWord == 0 && alignFraction <= 0.0) {
      return (centerItemIndex: 0, initialScrollOffset: 0.0);
    }

    final line = _scrollState.lineMeasurer.measureWordLine(
      segmentId: segData.segmentId,
      paragraphIndex: entry.paragraphIndex,
      text: entry.paragraph.text,
      localWordIndex: localWord,
      opening: segData.opening,
      metrics: metrics,
      boxWidth: contentWidth,
    );
    final desiredY = viewportHeight * alignFraction;
    final centerIdx = segData.bodyBaseIndex + bodyIdx;
    // When there is no chapter opening (`bodyBaseIndex == 0`), item 0 includes
    // `metrics.topPadding` above paragraph 0's text, so include that top inset
    // when positioning mid-paragraph 0.
    final topInset =
        (!segData.hasOpening && bodyIdx == 0) ? metrics.topPadding : 0.0;
    final rawOffset = topInset + line.top - desiredY;
    final initialOffset = centerIdx == 0 ? math.max(0.0, rawOffset) : rawOffset;
    return (centerItemIndex: centerIdx, initialScrollOffset: initialOffset);
  }

  Widget _buildScrollCoverSurface(
    BuildContext context, {
    required int segIdx,
    required ReaderPalette palette,
    required _ReaderPageMetrics metrics,
    required double leftPadding,
    required double rightPadding,
    required double viewportHeight,
  }) {
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: SingleChildScrollView(
        key: ValueKey(('reader-scroll-cover', _book.segments[segIdx].id)),
        controller: _scrollState.controller,
        physics: const ClampingScrollPhysics(),
        child: _withRoomForOverlaidControls(ConstrainedBox(
          constraints: BoxConstraints(minHeight: viewportHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SizedBox(
                height: math.max(
                  160.0,
                  viewportHeight - 96.0 - metrics.bottomReservedInset,
                ),
                child: _ReaderCoverPage(
                  book: _book,
                  palette: palette,
                  metrics: metrics,
                ),
              ),
              _buildScrollChapterNavFooter(
                context,
                segIdx: segIdx,
                palette: palette,
                leftPadding: leftPadding,
                rightPadding: rightPadding,
                viewportHeight: viewportHeight,
                bottomReservedInset: metrics.bottomReservedInset,
              ),
            ],
          ),
        )),
      ),
    );
  }

  /// [child], then the room the audio controls drawn over the page bottom
  /// take when they show, so the reader can scroll the end of the text out
  /// from under them. The room stays while they hide, so showing or hiding
  /// them moves nothing (brief 40 C1).
  Widget _withRoomForOverlaidControls(Widget child) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      child,
      ValueListenableBuilder<double>(
        valueListenable: _overlayInsets.endRoom,
        builder: (_, height, _) => SizedBox(height: height),
      ),
    ],
  );

  Widget _buildContinuousChapterScrollView(
    BuildContext context, {
    required int segIdx,
    required _ScrollSegmentData segData,
    required ReaderPalette palette,
    required _ReaderPageMetrics metrics,
    required double horizontalPadding,
    required double leftPadding,
    required double rightPadding,
    required double viewportHeight,
  }) {
    final seg = _book.segments[segIdx];
    final rawParagraphs = _paragraphsForSegment(seg);
    final openingLayout = segData.hasOpening
        ? _scrollOpeningLayoutFor(
            segData.opening,
            metrics,
            _scrollState.columnContentWidth > 0
                ? _scrollState.columnContentWidth
                : metrics.contentWidth,
          )
        : null;
    final totalItems = segData.linearItemCount;
    final centerIdx = _scrollState.centerItemIndex.clamp(0, totalItems - 1);
    final leadingCount = centerIdx;
    final trailingCount = totalItems - centerIdx;
    final cacheExtent = math.max(400.0, viewportHeight * 1.25);
    final colors = context.colors;

    Widget buildLinearItem(BuildContext ctx, int linearIdx) {
      if (openingLayout != null && linearIdx == 0) {
        return Padding(
          padding: EdgeInsets.fromLTRB(
            leftPadding,
            metrics.topPadding,
            rightPadding,
            0,
          ),
          child: _ChapterOpeningHeader(
            opening: segData.opening,
            layout: openingLayout,
            metrics: metrics,
            palette: palette,
          ),
        );
      }
      if (linearIdx == segData.footerItemIndex) {
        return _withRoomForOverlaidControls(
          _buildScrollChapterNavFooter(
            ctx,
            segIdx: segIdx,
            palette: palette,
            leftPadding: leftPadding,
            rightPadding: rightPadding,
            viewportHeight: viewportHeight,
            bottomReservedInset: metrics.bottomReservedInset,
          ),
        );
      }
      final bodyIdx = linearIdx - segData.bodyBaseIndex;
      if (bodyIdx < 0 || bodyIdx >= segData.bodyParagraphs.length) {
        return const SizedBox.shrink();
      }
      final entry = segData.bodyParagraphs[bodyIdx];
      final item = entry.toPagedParagraph();
      Widget buildRow(Key textKey) => _buildReaderParagraphRow(
        item: item,
        textKey: textKey,
        segmentId: seg.id,
        opening: segData.opening,
        metrics: metrics,
        palette: palette,
        colors: colors,
        annotations: _annotations,
        segmentParagraphs: rawParagraphs,
        readAlongController: _readAlongController,
        onSelectionActiveChanged: _onSelectionActiveChanged,
        hasAudio: _book.audioPath != null,
        hasAlignment: _alignment != null,
        defaultHighlightColor: widget.defaultHighlightColor,
        isContinuationStart: false,
        isContinuationEnd: false,
        isLast: bodyIdx == segData.bodyParagraphs.length - 1,
        horizontalMargin: horizontalPadding,
        leftMargin: leftPadding,
        rightMargin: rightPadding,
        onMenu: (globalPos) => _onParagraphLongPress(segIdx, item, globalPos),
        onDirectAction: (action) => _applyParagraphAction(segIdx, item, action),
        onTap: () {
          if (!_isFollowHeldByUi) {
            _toggleReaderChrome();
          }
        },
        onTapHint: _chromeTapHint,
        onSelectionAction: (type, start, end, quote, color) =>
            _onSelectionAction(segIdx, item, start, end, type, color: color),
      );
      Widget slot = _ScrollParagraphSlot(
        key: ValueKey((segData.segmentId, 'slot', entry.paragraphIndex)),
        bodyIdx: bodyIdx,
        registry: _scrollState.paragraphRegistry,
        buildRow: buildRow,
      );
      if (linearIdx == 0 && openingLayout == null) {
        // Place `topPadding` outside `_ScrollParagraphSlot` so mounted bounds
        // for paragraph 0 align with the top of its text (zero `topPadding`
        // offset error in anchor tracking and follow).
        slot = Padding(
          padding: EdgeInsets.only(top: metrics.topPadding),
          child: slot,
        );
      }
      return slot;
    }

    Widget buildMeasuredItem(BuildContext ctx, int linearIdx) {
      final item = buildLinearItem(ctx, linearIdx);
      return linearIdx == 0
          ? KeyedSubtree(key: _scrollState.firstItemKey, child: item)
          : item;
    }

    final scrollView = CustomScrollView(
      key: ValueKey(('reader-scroll', segData.segmentId, _scrollState.sessionId)),
      controller: _scrollState.controller,
      center: _scrollState.centerSliverKey,
      cacheExtent: cacheExtent,
      physics: const ClampingScrollPhysics(),
      slivers: [
        if (leadingCount > 0)
          SliverList(
            delegate: SliverChildBuilderDelegate(
              (ctx, i) => buildMeasuredItem(ctx, centerIdx - 1 - i),
              childCount: leadingCount,
              addAutomaticKeepAlives: false,
            ),
          ),
        SliverList(
          key: _scrollState.centerSliverKey,
          delegate: SliverChildBuilderDelegate(
            (ctx, i) => buildMeasuredItem(ctx, centerIdx + i),
            childCount: trailingCount,
            addAutomaticKeepAlives: false,
          ),
        ),
      ],
    );

    // Disable automatic OS scrollbar painting because a centered Viewport can
    // have negative/unbounded minScrollExtent while leading items are lazy.
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: scrollView,
    );
  }

  Widget _buildScrollChapterNavFooter(
    BuildContext context, {
    required int segIdx,
    required ReaderPalette palette,
    required double leftPadding,
    required double rightPadding,
    required double viewportHeight,
    double bottomReservedInset = 0.0,
  }) {
    final hasPrev = segIdx > 0;
    final hasNext = segIdx + 1 < _book.segments.length;
    final usableHeight = math.max(0.0, viewportHeight - bottomReservedInset);
    final bottomBreathing = bottomReservedInset +
        math.max(bottomReservedInset > 0 ? 24.0 : 72.0, usableHeight * 0.22);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        leftPadding,
        28,
        rightPadding,
        bottomBreathing,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasPrev || hasNext) ...[
            Divider(color: palette.line, height: 1),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: Wrap(
                alignment: hasPrev && hasNext
                    ? WrapAlignment.spaceBetween
                    : (hasNext ? WrapAlignment.end : WrapAlignment.start),
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (hasPrev)
                    TextButton.icon(
                      key: const ValueKey('scroll-prev-chapter'),
                      onPressed: () => _goToSegment(segIdx - 1),
                      icon: Icon(
                        Icons.chevron_left,
                        size: 18,
                        color: palette.accent,
                      ),
                      label: Text(
                        'Previous',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.accent),
                      ),
                    ),
                  if (hasNext)
                    TextButton(
                      key: const ValueKey('scroll-next-chapter'),
                      onPressed: () => _goToSegment(segIdx + 1),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              'Next chapter',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: palette.accent),
                            ),
                          ),
                          const SizedBox(width: 4),
                          Icon(
                            Icons.chevron_right,
                            size: 18,
                            color: palette.accent,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  // -------------------------------------------------------------------------
  // User scroll interaction, anchor tracking & keyboard navigation
  // -------------------------------------------------------------------------

  void _onUserScrollInteraction() {
    _scrollState.cancelFollow();
    _pendingSeekTargetSeconds = null;
    _pendingSeekDeadline = null;
    _suspendFollow();
  }

  void _onUserScrollPointerSignal() {
    _onUserScrollInteraction();
    _scrollState.userScrollPendingPersist = true;
  }

  void _schedulePostFrameAnchorSync({required bool persist}) {
    if (persist) {
      _scrollState.userScrollPendingPersist = true;
    }
    if (_scrollState.postFrameAnchorScheduled) return;
    _scrollState.postFrameAnchorScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollState.postFrameAnchorScheduled = false;
      if (!mounted || !_scrollMode) return;
      if (_scrollState.isProgrammaticScroll) return;
      _updateScrollAnchorFromViewport();
      if (_scrollState.userScrollPendingPersist &&
          !_scrollState.isUserDragging) {
        _scrollState.userScrollPendingPersist = false;
        _persistProgress();
        _scrollState.notifyProgressChanged(
          segmentIndex: _segmentIndex,
          wordIndex: _anchorWordIndex,
        );
      }
    });
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;

    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) {
        _scrollState.isUserDragging = true;
        _scrollState.userScrollPendingPersist = true;
        _onUserScrollInteraction();
      }
      return false;
    }

    if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null ||
          !_scrollState.isProgrammaticScroll) {
        _noteUserScrollDistance(notification.scrollDelta ?? 0.0);
      }
      if (notification.dragDetails != null) {
        _scrollState.isUserDragging = true;
        _scrollState.userScrollPendingPersist = true;
        _onUserScrollInteraction();
        _schedulePostFrameAnchorSync(persist: false);
      } else if (!_scrollState.isProgrammaticScroll) {
        // Ballistic fling, mouse wheel, or user keyboard scroll.
        _suspendFollow();
        _schedulePostFrameAnchorSync(persist: false);
      }
      return false;
    }

    if (notification is ScrollEndNotification) {
      final wasUserScroll =
          _scrollState.isUserDragging || _scrollState.userScrollPendingPersist;
      _scrollState.isUserDragging = false;
      if (wasUserScroll && !_scrollState.isProgrammaticScroll) {
        // Measure post-frame so RenderViewport.performLayout has updated every
        // child's localToGlobal coordinates at the settled offset.
        _schedulePostFrameAnchorSync(persist: true);
      }
      return false;
    }

    return false;
  }

  /// A quarter screen of the reader's own scrolling counts as a page turn
  /// for the controls (C1). Follow and restore scrolls do not.
  void _noteUserScrollDistance(double delta) {
    if (_chromeAutoHidden && !_controlsHintShowing) return;
    _scrollState.userScrolledDistance += delta.abs();
    final height = _scrollState.usableViewportHeight > 0
        ? _scrollState.usableViewportHeight
        : _scrollState.viewportHeight;
    if (height > 0 && _scrollState.userScrolledDistance >= height / 4) {
      _readerDidMove();
    }
  }

  RenderBox? _scrollViewportBox() {
    final obj = _scrollState.viewportKey.currentContext?.findRenderObject();
    if (obj is RenderBox && obj.attached && obj.hasSize) return obj;
    return null;
  }

  ({double top, double bottom, double width})? _mountedParagraphBounds(
    int bodyIdx,
    RenderBox viewportBox, {
    bool textOnly = false,
  }) {
    final ctx = _scrollState.paragraphRegistry.contextFor(
      bodyIdx,
      textOnly: textOnly,
    );
    if (ctx == null) return null;
    final obj = ctx.findRenderObject();
    if (obj is! RenderBox || !obj.attached || !obj.hasSize) return null;
    final top = obj.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
    return (top: top, bottom: top + obj.size.height, width: obj.size.width);
  }

  void _updateScrollAnchorFromViewport() {
    if (_book.segments.isEmpty) return;
    final metrics = _scrollState.activeMetrics;
    final viewportBox = _scrollViewportBox();
    if (metrics == null || viewportBox == null) return;

    final segIdx = _segmentIndex.clamp(0, _book.segments.length - 1);
    final segData = _scrollDataForSegment(segIdx);
    _scrollState.recordReportedProgress(
      segmentIndex: segIdx,
      wordIndex: _anchorWordIndex,
    );
    if (segData.isCover || segData.bodyParagraphs.isEmpty) {
      _anchorWordIndex = 0;
      return;
    }

    int? firstVisibleBodyIdx;
    double firstVisibleTop = 0.0;

    for (final bodyIdx in _scrollState.paragraphRegistry.bodyIndices) {
      final bounds = _mountedParagraphBounds(bodyIdx, viewportBox);
      if (bounds == null) continue;
      if (bounds.bottom <= 4.0) continue;
      if (firstVisibleBodyIdx == null || bodyIdx < firstVisibleBodyIdx) {
        firstVisibleBodyIdx = bodyIdx;
        firstVisibleTop = bounds.top;
      }
    }

    if (firstVisibleBodyIdx == null ||
        firstVisibleBodyIdx >= segData.bodyParagraphs.length) {
      return;
    }

    // If paragraph 0 starts at or below the top edge, anchor cleanly at word 0
    // so chapter openings are preserved across round-trips.
    if (firstVisibleBodyIdx == 0 && firstVisibleTop >= -4.0) {
      _anchorWordIndex = 0;
      return;
    }

    final para = segData.bodyParagraphs[firstVisibleBodyIdx];
    if (firstVisibleTop >= -4.0) {
      _anchorWordIndex = para.startWordIndex;
      return;
    }

    final clipY = -firstVisibleTop;
    final boxWidth = _scrollState.columnContentWidth > 0
        ? _scrollState.columnContentWidth
        : metrics.contentWidth;
    final localWord = _scrollState.lineMeasurer.wordIndexAtVerticalOffset(
      segmentId: segData.segmentId,
      paragraphIndex: para.paragraphIndex,
      text: para.paragraph.text,
      wordCount: para.wordCount,
      clipY: clipY,
      opening: segData.opening,
      metrics: metrics,
      boxWidth: boxWidth,
    );
    _anchorWordIndex = para.startWordIndex + localWord;
  }

  /// C9 4.1 in scroll mode: the book's first segment shows and the live
  /// distance from its first item's top to the viewport top is under one
  /// viewport height. A first item no longer laid out is past the start.
  bool _scrollShowsBookStart() {
    if (_segmentIndex != 0) return false;
    final viewport = _scrollViewportBox();
    if (viewport == null) return false;
    if (_scrollDataForSegment(0).isCover) {
      final controller = _scrollState.controller;
      return !controller.hasClients ||
          controller.offset < viewport.size.height;
    }
    final item = _scrollState.firstItemKey.currentContext?.findRenderObject();
    if (item is! RenderBox || !item.attached || !item.hasSize) return false;
    final top = item.localToGlobal(Offset.zero, ancestor: viewport).dy;
    return -top < viewport.size.height;
  }

  /// C9 4.2 in scroll mode: the backup's segment is on screen and its word
  /// lies between the first and the last visible word of the viewport.
  bool _scrollShowsBackupWord(SyncBackupPlace place) {
    if (place.segmentIndex != _segmentIndex) return false;
    final metrics = _scrollState.activeMetrics;
    final viewport = _scrollViewportBox();
    if (metrics == null || viewport == null) return false;
    final data = _scrollDataForSegment(_segmentIndex);
    if (data.isCover || data.bodyParagraphs.isEmpty) return false;
    final height = _scrollState.usableViewportHeight > 0
        ? _scrollState.usableViewportHeight
        : viewport.size.height;
    final boxWidth = _scrollState.columnContentWidth > 0
        ? _scrollState.columnContentWidth
        : metrics.contentWidth;
    int wordAtTop(_ScrollParagraphEntry entry, double clipY, double width) =>
        entry.startWordIndex +
        _scrollState.lineMeasurer.wordIndexAtVerticalOffset(
          segmentId: data.segmentId,
          paragraphIndex: entry.paragraphIndex,
          text: entry.paragraph.text,
          wordCount: entry.wordCount,
          clipY: clipY,
          opening: data.opening,
          metrics: metrics,
          boxWidth: width,
        );
    int wordAtBottom(_ScrollParagraphEntry entry, double clipY, double width) =>
        entry.startWordIndex +
        _scrollState.lineMeasurer.lastWordIndexAtVerticalOffset(
          segmentId: data.segmentId,
          paragraphIndex: entry.paragraphIndex,
          text: entry.paragraph.text,
          wordCount: entry.wordCount,
          clipY: clipY,
          opening: data.opening,
          metrics: metrics,
          boxWidth: width,
        );
    int? first;
    int? last;
    for (final bodyIdx in _scrollState.paragraphRegistry.bodyIndices) {
      if (bodyIdx >= data.bodyParagraphs.length) continue;
      final bounds = _mountedParagraphBounds(bodyIdx, viewport, textOnly: true);
      if (bounds == null || bounds.bottom <= 0 || bounds.top >= height) {
        continue;
      }
      final entry = data.bodyParagraphs[bodyIdx];
      final width = bounds.width > 0 ? bounds.width : boxWidth;
      final from = bounds.top >= 0
          ? entry.startWordIndex
          : wordAtTop(entry, -bounds.top, width);
      final to = bounds.bottom <= height
          ? entry.startWordIndex + entry.wordCount - 1
          : wordAtBottom(entry, height - bounds.top, width);
      if (first == null || from < first) first = from;
      if (last == null || to > last) last = to;
    }
    if (first == null || last == null) return false;
    return place.wordInSegment >= first && place.wordInSegment <= last;
  }

  void _goToSegmentInScroll(int i, {bool toLastPage = false}) {
    if (i < 0 || i >= _book.segments.length) return;
    _onUserTurnInteraction();
    final segData = _scrollDataForSegment(i);
    final targetWord = (toLastPage && segData.bodyParagraphs.isNotEmpty)
        ? segData.bodyParagraphs.last.startWordIndex
        : 0;
    _scrollState.prepareForAnchor(
      segmentIndex: i,
      wordIndex: targetWord,
      alignFraction: 0.0,
    );
    _setScrollState(() {
      _segmentIndex = i;
      _pageInChapter = 0;
      _anchorWordIndex = targetWord;
    });
    _persistProgress();
  }

  void _flipByInScroll(int direction) {
    if (_book.segments.isEmpty || direction == 0) return;
    _onUserTurnInteraction();
    _readerDidMove();
    final controller = _scrollState.controller;
    if (!controller.hasClients) {
      if (direction > 0 && _segmentIndex + 1 < _book.segments.length) {
        _goToSegmentInScroll(_segmentIndex + 1);
      } else if (direction < 0 && _segmentIndex > 0) {
        _goToSegmentInScroll(_segmentIndex - 1, toLastPage: true);
      }
      return;
    }
    final pos = controller.position;
    if (direction > 0 &&
        pos.maxScrollExtent.isFinite &&
        pos.pixels >= pos.maxScrollExtent - _kScrollBoundaryEpsilonPx) {
      if (_segmentIndex + 1 < _book.segments.length) {
        _goToSegmentInScroll(_segmentIndex + 1);
      }
      return;
    }
    if (direction < 0 &&
        pos.minScrollExtent.isFinite &&
        pos.pixels <= pos.minScrollExtent + _kScrollBoundaryEpsilonPx) {
      if (_segmentIndex > 0) {
        _goToSegmentInScroll(_segmentIndex - 1, toLastPage: true);
      }
      return;
    }

    final vh = _scrollState.usableViewportHeight > 0
        ? _scrollState.usableViewportHeight
        : (_scrollState.viewportHeight > 0
            ? _scrollState.viewportHeight
            : pos.viewportDimension);
    final rawTarget = pos.pixels + vh * 0.85 * direction.sign;
    final target = rawTarget.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (!target.isFinite ||
        (target - pos.pixels).abs() < _kScrollBoundaryEpsilonPx) {
      return;
    }
    _scrollState.userScrollPendingPersist = true;
    final flipGen = ++_scrollState.followGen;
    _scrollState.pendingManualFlipGen = flipGen;
    unawaited(
      controller
          .animateTo(
            target,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
            if (!mounted || _scrollState.pendingManualFlipGen != flipGen) {
              return;
            }
            _scrollState.pendingManualFlipGen = null;
            _schedulePostFrameAnchorSync(persist: true);
          }),
    );
  }

  // -------------------------------------------------------------------------
  // Smooth read-along follow (same chapter, cross-chapter, suspend & re-entry)
  // -------------------------------------------------------------------------

  void _maybeFollowHighlightInScroll(ReadAlongHighlight highlight) {
    if (!_isActiveAudioBook ||
        !_player.isPlaying ||
        _effectiveReadAlongMode == ReadAlongMode.off) {
      return;
    }
    if (_book.segments.isEmpty) return;

    final metrics = _scrollState.activeMetrics;
    if (metrics == null || _scrollState.viewportHeight <= 0) {
      _deferredFollowAfterLayout = true;
      return;
    }

    // Never yank the user during a manual drag, active text selection, or open
    // paragraph/note menu.
    if (_scrollState.isUserDragging || _isFollowHeldByUi) return;

    final targetSegIdx = _scrollSegmentIndexForId(highlight.segmentId);
    if (targetSegIdx == null) return;

    final sameChapter = targetSegIdx == _segmentIndex;
    final segData = _scrollDataForSegment(targetSegIdx);
    final bodyIdx = segData.bodyIndexForWord(highlight.wordIndex);

    final viewportBox = _scrollViewportBox();
    final viewportHeight = _scrollState.viewportHeight;
    final visibleBottom = _scrollState.usableViewportHeight > 0
        ? _scrollState.usableViewportHeight
        : viewportHeight;
    final boxWidth = _scrollState.columnContentWidth > 0
        ? _scrollState.columnContentWidth
        : metrics.contentWidth;

    double? lineTopInViewport;
    double? lineBottomInViewport;
    double? wordTopInViewport;
    double? wordBottomInViewport;
    int? lineIndex;
    if (sameChapter &&
        !segData.isCover &&
        bodyIdx >= 0 &&
        viewportBox != null) {
      final bounds = _mountedParagraphBounds(bodyIdx, viewportBox);
      if (bounds != null) {
        final entry = segData.bodyParagraphs[bodyIdx];
        final localWord = math.max(0, highlight.wordIndex - entry.startWordIndex);
        final wordLine = _scrollState.lineMeasurer.measureWordLine(
          segmentId: segData.segmentId,
          paragraphIndex: entry.paragraphIndex,
          text: entry.paragraph.text,
          localWordIndex: localWord,
          opening: segData.opening,
          metrics: metrics,
          boxWidth: boxWidth,
        );
        wordTopInViewport = bounds.top + wordLine.top;
        wordBottomInViewport = bounds.top + wordLine.bottom;
        lineTopInViewport = wordTopInViewport;
        lineBottomInViewport = wordBottomInViewport;
        lineIndex = wordLine.lineIndex;

        if (_effectiveReadAlongMode == ReadAlongMode.sentence &&
            highlight.endWordIndex > highlight.startWordIndex &&
            entry.wordCount > 0) {
          final maxLocal = entry.wordCount - 1;
          final rangeStart =
              (highlight.startWordIndex - entry.startWordIndex).clamp(
                0,
                maxLocal,
              );
          final rangeEnd = (highlight.endWordIndex - entry.startWordIndex)
              .clamp(rangeStart, maxLocal);
          if (rangeEnd > rangeStart) {
            final sentenceBounds = _scrollState.lineMeasurer.measureWordLine(
              segmentId: segData.segmentId,
              paragraphIndex: entry.paragraphIndex,
              text: entry.paragraph.text,
              localWordIndex: rangeStart,
              endLocalWordIndex: rangeEnd,
              opening: segData.opening,
              metrics: metrics,
              boxWidth: boxWidth,
            );
            final sentHeight = sentenceBounds.bottom - sentenceBounds.top;
            if (sentHeight <= math.max(0.0, visibleBottom - 32.0)) {
              lineTopInViewport = bounds.top + sentenceBounds.top;
              lineBottomInViewport = bounds.top + sentenceBounds.bottom;
            }
          }
        }
      }
    }

    final comfortTop = math.min(
      visibleBottom,
      math.max(24.0, visibleBottom * _kScrollComfortTopFraction),
    );
    final comfortBottom = math.max(
      comfortTop,
      math.min(
        visibleBottom - 16.0,
        visibleBottom * _kScrollComfortBottomFraction,
      ),
    );
    final isLineInComfortBand = lineTopInViewport != null &&
        lineBottomInViewport != null &&
        lineTopInViewport >= comfortTop &&
        lineBottomInViewport <= comfortBottom &&
        lineBottomInViewport <= visibleBottom - 16.0;

    // 4-second manual follow suspension + early re-entry when narration enters
    // the comfortable reading zone (avoiding instant snap-back after a small
    // drag that leaves the old line peeking at the viewport edge).
    final suspendedUntil = _followSuspendedUntil;
    if (suspendedUntil != null) {
      if (isLineInComfortBand) {
        _followSuspendedUntil = null;
      } else if (_now().isBefore(suspendedUntil)) {
        return;
      } else {
        _followSuspendedUntil = null;
      }
    }

    // Cross-chapter follow jump: switch segment and land directly on the
    // narrated line without eagerly laying out intervening chapters.
    if (!sameChapter) {
      _scrollState.prepareForAnchor(
        segmentIndex: targetSegIdx,
        wordIndex: highlight.wordIndex,
        alignFraction: _kScrollFollowTargetFraction,
      );
      _setScrollState(() {
        _segmentIndex = targetSegIdx;
        _pageInChapter = 0;
        _anchorWordIndex = highlight.wordIndex;
      });
      return;
    }

    if (segData.isCover || bodyIdx < 0) return;

    // Same chapter, target paragraph is NOT currently mounted (far jump in a
    // long chapter): re-center lazily on the target paragraph in one frame.
    if (lineTopInViewport == null ||
        lineBottomInViewport == null ||
        lineIndex == null) {
      _scrollState.prepareForAnchor(
        segmentIndex: targetSegIdx,
        wordIndex: highlight.wordIndex,
        alignFraction: _kScrollFollowTargetFraction,
      );
      _setScrollState(() {
        _anchorWordIndex = highlight.wordIndex;
      });
      return;
    }

    // Line is already inside the comfortable reading band: stay steady without
    // per-tick micro-animations.
    if (isLineInComfortBand) {
      return;
    }

    final controller = _scrollState.controller;
    if (!controller.hasClients) return;
    final pos = controller.position;
    final highlightHeight = lineBottomInViewport - lineTopInViewport;
    final safeBottom = math.max(16.0, visibleBottom - 16.0);
    var desiredY = visibleBottom * _kScrollFollowTargetFraction;
    if (desiredY + highlightHeight > safeBottom) {
      desiredY = math.max(16.0, safeBottom - highlightHeight);
    }
    final anchorTop = (highlightHeight <= safeBottom - 16.0)
        ? lineTopInViewport
        : (wordTopInViewport ?? lineTopInViewport);
    final rawTarget = pos.pixels + (anchorTop - desiredY);
    final targetOffset =
        rawTarget.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if (!targetOffset.isFinite) return;

    if ((targetOffset - pos.pixels).abs() < _kScrollBoundaryEpsilonPx) {
      return;
    }

    final entry = segData.bodyParagraphs[bodyIdx];
    final lineKey = (
      segmentId: segData.segmentId,
      paragraphIndex: entry.paragraphIndex,
      lineIndex: lineIndex,
    );

    // Deduplicate in-flight animations so rapid 25 Hz audio ticks on the same
    // line or nearly identical offset never restart `animateTo`.
    if (_scrollState.followInFlight) {
      final prevTarget = _scrollState.followTargetOffset;
      if (_scrollState.followTargetLine == lineKey ||
          (prevTarget != null &&
              (targetOffset - prevTarget).abs() < _kScrollRetargetThresholdPx)) {
        return;
      }
    }

    final distance = (targetOffset - pos.pixels).abs();
    final durationMs = (240 + (distance * 0.25)).round().clamp(240, 440);
    final gen = ++_scrollState.followGen;
    _scrollState.activeProgrammaticGen = gen;
    _scrollState.followInFlight = true;
    _scrollState.followTargetOffset = targetOffset;
    _scrollState.followTargetLine = lineKey;
    _anchorWordIndex = highlight.wordIndex;
    _scrollState.notifyProgressChanged(
      segmentIndex: _segmentIndex,
      wordIndex: _anchorWordIndex,
    );

    unawaited(
      controller
          .animateTo(
            targetOffset,
            duration: Duration(milliseconds: durationMs),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
            if (_scrollState.activeProgrammaticGen == gen) {
              _scrollState.activeProgrammaticGen = null;
              _scrollState.followInFlight = false;
              _scrollState.followTargetOffset = null;
              _scrollState.followTargetLine = null;
            }
          }),
    );
  }
}
