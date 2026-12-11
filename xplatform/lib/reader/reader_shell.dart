part of 'reader_screen.dart';

/// Generic slot-composing shell used by the reader. Presence of a slot
/// determines whether it is rendered, so platform and immersive-chrome
/// decisions live in the caller (the state's build) rather than here.
///
/// Layout invariants:
/// - Always mounts a single outer [Row] with a keyed [Expanded] body slot and
///   a single keyed [Expanded] page slot inside the body [Column] (with a
///   persistent [CustomMultiChildLayout] for the header, [pageView], progress,
///   and floating audio).
///   Mounting or unmounting [rail], [trailingPane], [header], [alignBanner],
///   [audioBar], [tabletopBottomPane], [progressFooter], [floatingAudio], or
///   [floatingAudioReservation] therefore never remounts [pageView] or resets
///   its state.
/// - Measures [progressFooter] and [floatingAudioReservation] before laying out
///   [pageView], delivering [ReaderPageSlotConstraints] with the real scaled
///   bottom strip inset synchronously in the same layout pass.
/// - Lays out the fixed-height header after the page so it reads the bookmark
///   state from the text the same frame will show.
/// - Lays out [pageView] as if [header] and [audioBar] were absent and draws
///   both over it, as the Apple reader overlays its title bar and controls,
///   so showing or hiding the controls never moves or re-paginates the text
///   (brief 40 C1). Where a horizontal hinge or a tabletop fold splits the
///   window, the audio controls keep their own pane below it.
/// - Keeps all content and chrome outside vertical fold gaps, horizontal
///   tabletop folds, and occluding horizontal hinges.
class _ReaderShellMetrics extends InheritedWidget {
  final double viewportHeight;

  const _ReaderShellMetrics({
    required this.viewportHeight,
    required super.child,
  });

  static double? heightOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_ReaderShellMetrics>()
          ?.viewportHeight;

  @override
  bool updateShouldNotify(_ReaderShellMetrics oldWidget) =>
      viewportHeight != oldWidget.viewportHeight;
}

/// Constraints delivered by [ReaderShell]'s page slot to its [pageView] child.
///
/// Carries the real measured [bottomReservedInset] of the floating audio strip
/// (floating playback control and/or switch-to-audio bar plus vertical gaps)
/// synchronously in the same layout pass, so `LayoutBuilder` inside [pageView]
/// re-paginates immediately whenever the scaled strip height changes.
class ReaderPageSlotConstraints extends BoxConstraints {
  final double bottomReservedInset;
  final int? _scrollRevision;

  const ReaderPageSlotConstraints({
    super.minWidth,
    super.maxWidth,
    super.minHeight,
    super.maxHeight,
    this.bottomReservedInset = 0.0,
    int? scrollRevision,
  }) : _scrollRevision = scrollRevision;

  const ReaderPageSlotConstraints.tightFor({
    super.width,
    super.height,
    this.bottomReservedInset = 0.0,
    int? scrollRevision,
  }) : _scrollRevision = scrollRevision,
       super.tightFor();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ReaderPageSlotConstraints &&
          other.minWidth == minWidth &&
          other.maxWidth == maxWidth &&
          other.minHeight == minHeight &&
          other.maxHeight == maxHeight &&
          other.bottomReservedInset == bottomReservedInset &&
          other._scrollRevision == _scrollRevision);

  @override
  int get hashCode => Object.hash(
    minWidth,
    maxWidth,
    minHeight,
    maxHeight,
    bottomReservedInset,
    _scrollRevision,
  );
}

class _ReaderPageLayout
    extends ConstrainedLayoutBuilder<ReaderPageSlotConstraints> {
  const _ReaderPageLayout({required super.builder});

  @override
  _RenderReaderPageLayout createRenderObject(BuildContext context) =>
      _RenderReaderPageLayout();
}

class _RenderReaderPageLayout extends RenderProxyBox
    with
        RenderObjectWithLayoutCallbackMixin,
        RenderAbstractLayoutBuilderMixin<ReaderPageSlotConstraints, RenderBox> {
  // A scroll offset change must lay out the viewport before the header, but
  // the page widget only needs to rebuild when its actual geometry changes.
  @override
  ReaderPageSlotConstraints get layoutInfo {
    final input = constraints as ReaderPageSlotConstraints;
    if (input._scrollRevision == null) return input;
    return ReaderPageSlotConstraints.tightFor(
      width: input.maxWidth,
      height: input.maxHeight,
      bottomReservedInset: input.bottomReservedInset,
    );
  }

  @override
  void performLayout() {
    runLayoutCallback();
    super.performLayout();
  }
}

/// How much of the page the overlaid header and audio controls cover, as
/// the last layout measured them (brief 40 C1). The scroll page rule leaves
/// covered text out, and scroll content keeps room at its end so nothing
/// stays under the controls.
class ReaderOverlayInsets {
  /// The header over the page top.
  double top = 0.0;

  /// The audio controls over the page bottom, 0.0 while they hide.
  double bottom = 0.0;

  /// The room a scroll page keeps at its end for the audio controls: the
  /// tallest they have been at this page width, published after the frame
  /// that measured it. It never shrinks as they hide, so hiding them leaves
  /// the scroll extent, and the text, where they were (as Apple's fixed
  /// audio clearance).
  final ValueNotifier<double> endRoom = ValueNotifier<double>(0.0);
  double _endRoom = 0.0;
  double? _endRoomWidth;
  Object? _endRoomBarKind;

  /// [barKind] says what audio controls the page offers, null for none: a
  /// change of width or kind (an audiobook attached or gone, another book's
  /// switch bar) measures the room anew, a kind changed while they hide at
  /// their next show; their hiding does not.
  void report({
    required double top,
    required double bottom,
    required double width,
    required Object? barKind,
  }) {
    this.top = top;
    this.bottom = bottom;
    // While the controls hide (a bar is offered but not shown), a new kind
    // keeps the room, so the text stays put, and is measured at the next
    // show, where the room may shrink to the changed bar.
    final hidden = bottom == 0.0 && barKind != null;
    final sameKind = barKind == _endRoomBarKind;
    final same = width == _endRoomWidth && (sameKind || hidden);
    final room = same ? math.max(_endRoom, bottom) : bottom;
    _endRoomWidth = width;
    if (!hidden) _endRoomBarKind = barKind;
    if (room == _endRoom) return;
    _endRoom = room;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      endRoom.value = _endRoom;
    });
  }

  void dispose() => endRoom.dispose();
}

enum _ReaderPageSlotId {
  header,
  alignBanner,
  pageView,
  progressFooter,
  floatingAudio,
  floatingAudioReservation,
  audioBar,
  controlsHint,
}

class _ReaderHeaderConstraints extends BoxConstraints {
  const _ReaderHeaderConstraints.tightFor({
    required super.width,
    required super.height,
    required this.pageSize,
    required this.scrollRevision,
  }) : super.tightFor();

  final Size pageSize;
  final int? scrollRevision;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is _ReaderHeaderConstraints &&
          other.biggest == biggest &&
          other.pageSize == pageSize &&
          other.scrollRevision == scrollRevision);

  @override
  int get hashCode => Object.hash(biggest, pageSize, scrollRevision);
}

class _ReaderPageSlotDelegate extends MultiChildLayoutDelegate {
  final List<FoldFeature> verticalFolds;
  final double headerHeight;
  final Widget? header;
  final ValueListenable<int>? headerScrollRevision;

  /// The tallest the overlaid audio controls may be.
  final double maxAudioBarHeight;

  /// Receives what the header and audio controls cover.
  final ReaderOverlayInsets? overlayInsets;

  /// What audio controls the page offers, as [ReaderShell.audioBarKind].
  final Object? audioBarKind;

  /// The left leaf of a spread, where the hint goes.
  final Rect? controlsHintLeaf;

  _ReaderPageSlotDelegate({
    required this.verticalFolds,
    required this.headerHeight,
    required this.header,
    required this.headerScrollRevision,
    required this.maxAudioBarHeight,
    this.overlayInsets,
    this.audioBarKind,
    this.controlsHintLeaf,
  }) : super(relayout: headerScrollRevision);

  FoldFreeSpan? _preferredFloatingPane(double maxWidth) {
    if (verticalFolds.isEmpty) return null;
    final spans = computeFoldFreeSpans(maxWidth, verticalFolds);
    if (spans.isEmpty) return null;
    FoldFreeSpan? rightmostUsable;
    FoldFreeSpan? widest;
    for (final span in spans) {
      if (widest == null || span.length > widest.length) {
        widest = span;
      }
      if (span.length >= 180.0) {
        rightmostUsable = span;
      }
    }
    return rightmostUsable ?? widest;
  }

  @override
  void performLayout(Size size) {
    final maxWidth = size.width;
    final maxHeight = size.height;
    // The header is drawn over the page, so it never decides where the page
    // starts (C1).
    var pageTop = 0.0;
    if (hasChild(_ReaderPageSlotId.alignBanner)) {
      final bannerSize = layoutChild(
        _ReaderPageSlotId.alignBanner,
        BoxConstraints.tightFor(width: maxWidth),
      );
      // The page keeps the banner's height at its top either way; while the
      // header shows, the banner sits just below it.
      positionChild(
        _ReaderPageSlotId.alignBanner,
        Offset(0, hasChild(_ReaderPageSlotId.header) ? headerHeight : 0.0),
      );
      pageTop += bannerSize.height;
    }

    var footerHeight = 0.0;
    if (hasChild(_ReaderPageSlotId.progressFooter)) {
      final footerSize = layoutChild(
        _ReaderPageSlotId.progressFooter,
        BoxConstraints(
          minWidth: maxWidth,
          maxWidth: maxWidth,
          minHeight: 0.0,
          maxHeight: math.max(0.0, maxHeight - pageTop),
        ),
      );
      footerHeight = footerSize.height.clamp(0.0, maxHeight);
    }

    final pageAreaHeight = math.max(0.0, maxHeight - pageTop - footerHeight);
    final maxStripHeight = pageAreaHeight >= _kFloatingAudioMinViewportHeight
        ? math.min(
            pageAreaHeight,
            math.max(_kFloatingAudioMinViewportHeight, pageAreaHeight - 48.0),
          )
        : 0.0;
    final floatingPane = _preferredFloatingPane(maxWidth);
    final floatingPaneStart = floatingPane?.start ?? 0.0;
    final floatingPaneWidth = floatingPane?.length ?? maxWidth;
    final stripConstraints = BoxConstraints(
      minWidth: 0.0,
      maxWidth: floatingPaneWidth,
      minHeight: 0.0,
      maxHeight: maxStripHeight,
    );

    var stripHeight = 0.0;
    final hasReservation = hasChild(_ReaderPageSlotId.floatingAudioReservation);
    if (hasReservation) {
      final reservedSize = layoutChild(
        _ReaderPageSlotId.floatingAudioReservation,
        stripConstraints,
      );
      stripHeight = reservedSize.height.clamp(0.0, maxStripHeight);
      positionChild(
        _ReaderPageSlotId.floatingAudioReservation,
        Offset(0, pageTop),
      );
    }

    if (hasChild(_ReaderPageSlotId.floatingAudio)) {
      final floatingConstraints = hasReservation
          ? BoxConstraints(
              minWidth: 0.0,
              maxWidth: floatingPaneWidth,
              minHeight: 0.0,
              maxHeight: stripHeight,
            )
          : stripConstraints;
      final floatingSize = layoutChild(
        _ReaderPageSlotId.floatingAudio,
        floatingConstraints,
      );
      if (!hasReservation) {
        stripHeight = floatingSize.height.clamp(0.0, maxStripHeight);
      }
      final dx =
          floatingPaneStart +
          ((floatingPaneWidth - floatingSize.width) / 2.0).clamp(
            0.0,
            floatingPaneWidth,
          );
      final dy = math.max(0.0, pageAreaHeight - floatingSize.height);
      positionChild(_ReaderPageSlotId.floatingAudio, Offset(dx, pageTop + dy));
    }

    if (hasChild(_ReaderPageSlotId.progressFooter)) {
      positionChild(
        _ReaderPageSlotId.progressFooter,
        Offset(0.0, pageTop + pageAreaHeight),
      );
    }

    if (hasChild(_ReaderPageSlotId.pageView)) {
      layoutChild(
        _ReaderPageSlotId.pageView,
        ReaderPageSlotConstraints.tightFor(
          width: maxWidth,
          height: pageAreaHeight,
          bottomReservedInset: stripHeight,
          scrollRevision: headerScrollRevision?.value,
        ),
      );
      positionChild(_ReaderPageSlotId.pageView, Offset(0, pageTop));
    }

    var overlayBottom = 0.0;
    if (hasChild(_ReaderPageSlotId.audioBar)) {
      // Over the bottom of the page, just above the progress footer, as the
      // Apple reader's controls deck. Laid out before the header, whose
      // bookmark state reads its height.
      final barSize = layoutChild(
        _ReaderPageSlotId.audioBar,
        BoxConstraints(
          minWidth: maxWidth,
          maxWidth: maxWidth,
          maxHeight: math.max(0.0, math.min(maxAudioBarHeight, pageAreaHeight)),
        ),
      );
      positionChild(
        _ReaderPageSlotId.audioBar,
        Offset(0.0, pageTop + pageAreaHeight - barSize.height),
      );
      overlayBottom = barSize.height;
    }
    overlayInsets?.report(
      top: hasChild(_ReaderPageSlotId.header)
          ? math.max(0.0, headerHeight - pageTop)
          : 0.0,
      bottom: overlayBottom,
      width: maxWidth,
      barKind: audioBarKind,
    );

    if (hasChild(_ReaderPageSlotId.header)) {
      // The header has a fixed height, so the page can lay out first and
      // supply the bookmark state for the same frame as the page text.
      layoutChild(
        _ReaderPageSlotId.header,
        _ReaderHeaderConstraints.tightFor(
          width: maxWidth,
          height: headerHeight,
          pageSize: Size(maxWidth, pageAreaHeight - stripHeight),
          scrollRevision: headerScrollRevision?.value,
        ),
      );
      positionChild(_ReaderPageSlotId.header, Offset.zero);
    }

    if (hasChild(_ReaderPageSlotId.controlsHint)) {
      // Near the top of the (left) page, below the header when it shows.
      final spans = verticalFolds.isEmpty
          ? const <FoldFreeSpan>[]
          : computeFoldFreeSpans(maxWidth, verticalFolds);
      final leaf = controlsHintLeaf;
      final spanStart = leaf?.left ?? (spans.isEmpty ? 0.0 : spans.first.start);
      final spanWidth =
          leaf?.width ?? (spans.isEmpty ? maxWidth : spans.first.length);
      final hintSize = layoutChild(
        _ReaderPageSlotId.controlsHint,
        BoxConstraints(maxWidth: math.max(0.0, spanWidth - 32.0)),
      );
      positionChild(
        _ReaderPageSlotId.controlsHint,
        Offset(
          spanStart + math.max(0.0, (spanWidth - hintSize.width) / 2.0),
          pageTop + (hasChild(_ReaderPageSlotId.header) ? headerHeight : 0.0) +
              8.0,
        ),
      );
    }

  }

  @override
  bool shouldRelayout(covariant _ReaderPageSlotDelegate oldDelegate) =>
      oldDelegate.headerHeight != headerHeight ||
      oldDelegate.maxAudioBarHeight != maxAudioBarHeight ||
      oldDelegate.controlsHintLeaf != controlsHintLeaf ||
      oldDelegate.audioBarKind != audioBarKind ||
      oldDelegate.header != header ||
      oldDelegate.headerScrollRevision != headerScrollRevision ||
      !listEquals(oldDelegate.verticalFolds, verticalFolds);
}

/// The header's height in a reader viewport [viewportHeight] tall.
double _readerHeaderHeight(double viewportHeight) =>
    viewportHeight < 460 ? _kHeaderHeight : 50.0;

bool _tabletopFits(FoldFeature fold, double height) =>
    height.isFinite &&
    fold.bounds.top >= 112.0 &&
    fold.bounds.bottom <= height - 80.0;

class ReaderShell extends StatelessWidget {
  static const _kBodySlotKey = ValueKey<String>('reader-shell-body');
  static const _kPageSlotKey = ValueKey<String>('reader-shell-page');
  static const _kPageViewSlotKey = ValueKey<String>('reader-shell-page-view');
  static const _kProgressFooterSlotKey = ValueKey<String>(
    'reader-shell-progress-footer',
  );
  static const _kFloatingAudioSlotKey = ValueKey<String>(
    'reader-shell-floating-audio',
  );
  static const _kFloatingReservationSlotKey = ValueKey<String>(
    'reader-shell-floating-reservation',
  );
  static const _kAudioBarSlotKey = ValueKey<String>('reader-shell-audio-bar');
  static const _kTabletopFoldGapKey = ValueKey<String>(
    'reader-shell-tabletop-fold-gap',
  );
  static const _kTabletopBottomPaneKey = ValueKey<String>(
    'reader-shell-tabletop-bottom-pane',
  );
  static const _kOccludingHingeGapKey = ValueKey<String>(
    'reader-shell-occluding-hinge-gap',
  );

  final Widget? rail;
  final Widget? trailingPane;
  final double? leadingPaneWidth;
  final double leadingFoldGapWidth;
  final double? trailingPaneWidth;
  final double trailingFoldGapWidth;
  final List<FoldFeature> bodyVerticalFolds;
  final FoldFeature? tabletopFold;
  final Widget? tabletopBottomPane;
  final FoldFeature? occludingHorizontalHinge;
  final Widget? bottomBarLeftCompanion;
  final Widget? header;
  final ValueListenable<int>? headerScrollRevision;
  final Widget? alignBanner;
  final Widget pageView;
  final Widget? progressFooter;
  final Widget? audioBar;
  final Widget? floatingAudio;
  final Widget? floatingAudioReservation;

  /// The one-time "Tap the middle of the page…" hint (C1).
  final Widget? controlsHint;

  /// The left leaf of a spread, in page coordinates: the hint sits on it,
  /// as Apple's does.
  final Rect? controlsHintLeaf;

  /// Receives what the overlaid header and audio controls cover.
  final ReaderOverlayInsets? overlayInsets;

  /// What [audioBar] is when it shows, equal across its showing and hiding
  /// and null where the page offers none, so the scroll end room is measured
  /// anew only when it changes.
  final Object? audioBarKind;
  final Color? dividerColor;

  const ReaderShell({
    super.key,
    required this.pageView,
    this.rail,
    this.trailingPane,
    this.leadingPaneWidth,
    this.leadingFoldGapWidth = 0.0,
    this.trailingPaneWidth,
    this.trailingFoldGapWidth = 0.0,
    this.bodyVerticalFolds = const [],
    this.tabletopFold,
    this.tabletopBottomPane,
    this.occludingHorizontalHinge,
    this.bottomBarLeftCompanion,
    this.header,
    this.headerScrollRevision,
    this.alignBanner,
    this.progressFooter,
    this.audioBar,
    this.floatingAudio,
    this.floatingAudioReservation,
    this.controlsHint,
    this.controlsHintLeaf,
    this.overlayInsets,
    this.audioBarKind,
    this.dividerColor,
  });

  Widget _buildPaneSeparator(double gapWidth, Color lineColor) {
    if (gapWidth <= 0) {
      return Container(width: 1, color: lineColor);
    }
    return Container(
      width: gapWidth,
      decoration: BoxDecoration(
        border: Border.symmetric(
          vertical: BorderSide(color: lineColor, width: 0.5),
        ),
      ),
    );
  }

  Widget _buildFoldSafeAlignBanner(Widget banner, double maxWidth) {
    if (bodyVerticalFolds.isEmpty) return banner;
    final spans = computeFoldFreeSpans(maxWidth, bodyVerticalFolds);
    if (spans.isEmpty) return banner;
    var best = spans.first;
    for (final span in spans.skip(1)) {
      if (span.length >= best.length) best = span;
    }
    return Row(
      children: [
        if (best.start > 0) SizedBox(width: best.start),
        SizedBox(width: best.length, child: banner),
        if (maxWidth - best.end > 0) SizedBox(width: maxWidth - best.end),
      ],
    );
  }

  Widget _buildFoldSafeBottomAudioBar(
    Widget bar,
    double maxWidth,
    Color lineColor,
  ) {
    if (bodyVerticalFolds.isEmpty) return bar;
    final spans = computeFoldFreeSpans(maxWidth, bodyVerticalFolds);
    if (spans.isEmpty) return bar;
    if (spans.length == 1) {
      final only = spans.first;
      return Row(
        children: [
          if (only.start > 0) SizedBox(width: only.start),
          SizedBox(width: only.length, child: bar),
          if (maxWidth - only.end > 0) SizedBox(width: maxWidth - only.end),
        ],
      );
    }
    final left = spans.first;
    final right = spans.last;
    final gapWidth = math.max(0.0, right.start - left.end);
    final putBarOnRight = right.length >= 240.0 || right.length >= left.length;
    final companion = bottomBarLeftCompanion ?? const SizedBox.shrink();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (left.start > 0) SizedBox(width: left.start),
        SizedBox(
          width: left.length,
          child: putBarOnRight ? companion : bar,
        ),
        SizedBox(width: gapWidth),
        SizedBox(
          width: right.length,
          child: putBarOnRight ? bar : companion,
        ),
        if (maxWidth - right.end > 0) SizedBox(width: maxWidth - right.end),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final lineColor = dividerColor ?? context.colors.hairline;
    return Row(
      children: [
        if (rail != null) ...[
          if (leadingPaneWidth != null && leadingFoldGapWidth <= 0)
            Container(
              width: leadingPaneWidth,
              decoration: BoxDecoration(
                border: Border(right: BorderSide(color: lineColor, width: 1)),
              ),
              child: rail!,
            )
          else ...[
            if (leadingPaneWidth != null)
              SizedBox(width: leadingPaneWidth, child: rail!)
            else
              rail!,
            _buildPaneSeparator(leadingFoldGapWidth, lineColor),
          ],
        ] else if (leadingFoldGapWidth > 0)
          SizedBox(width: leadingFoldGapWidth),
        Expanded(
          key: _kBodySlotKey,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final maxWidth = constraints.maxWidth;
              final maxHeight = constraints.maxHeight;
              final effectiveHeight = maxHeight.isFinite
                  ? maxHeight
                  : MediaQuery.sizeOf(context).height;

              final candidate = tabletopFold;
              final activeTabletop =
                  (candidate != null && _tabletopFits(candidate, maxHeight))
                  ? candidate
                  : null;
              final tabletopBottomHeight = activeTabletop != null
                  ? math.max(0.0, maxHeight - activeTabletop.bounds.bottom)
                  : 0.0;
              final activeOccludingHinge =
                  (activeTabletop == null &&
                      occludingHorizontalHinge != null &&
                      occludingHorizontalHinge!.thickness > 0 &&
                      maxHeight.isFinite &&
                      occludingHorizontalHinge!.bounds.top >= 112.0 &&
                      occludingHorizontalHinge!.bounds.bottom <=
                          maxHeight - 16.0)
                  ? occludingHorizontalHinge
                  : null;

              final headerBudget = header != null
                  ? _readerHeaderHeight(effectiveHeight)
                  : 0.0;
              final bannerBudget = alignBanner != null ? 48.0 : 0.0;
              final minPageBudget = effectiveHeight >= 220 ? 112.0 : 48.0;
              final maxAudioHeight = maxHeight.isFinite
                  ? math.max(
                      0.0,
                      maxHeight - headerBudget - bannerBudget - minPageBudget,
                    )
                  : double.infinity;
              // Below a horizontal hinge the controls keep their own pane;
              // everywhere else they are drawn over the page (C1).
              final overlaysAudio =
                  activeTabletop == null && activeOccludingHinge == null;

              final Widget? constrainedAudio;
              if (activeTabletop != null) {
                constrainedAudio = null;
              } else if (audioBar != null && maxAudioHeight > 0) {
                final rawAudio = ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: maxAudioHeight),
                  child: audioBar!,
                );
                constrainedAudio =
                    (maxWidth.isFinite && bodyVerticalFolds.isNotEmpty)
                    ? _buildFoldSafeBottomAudioBar(
                        rawAudio,
                        maxWidth,
                        lineColor,
                      )
                    : rawAudio;
              } else {
                constrainedAudio = null;
              }

              final Widget? positionedAlignBanner =
                  (alignBanner != null &&
                      maxWidth.isFinite &&
                      bodyVerticalFolds.isNotEmpty)
                  ? _buildFoldSafeAlignBanner(alignBanner!, maxWidth)
                  : alignBanner;

              return _ReaderShellMetrics(
                viewportHeight: effectiveHeight,
                child: Column(
                  children: [
                    Expanded(
                      key: _kPageSlotKey,
                      child: CustomMultiChildLayout(
                        delegate: _ReaderPageSlotDelegate(
                          verticalFolds: bodyVerticalFolds,
                          headerHeight: headerBudget,
                          header: header,
                          headerScrollRevision: headerScrollRevision,
                          maxAudioBarHeight: maxAudioHeight,
                          overlayInsets: overlayInsets,
                          audioBarKind: audioBarKind,
                          controlsHintLeaf: controlsHintLeaf,
                        ),
                        // Paint order: the page first, the controls over it.
                        children: [
                          LayoutId(
                            key: _kPageViewSlotKey,
                            id: _ReaderPageSlotId.pageView,
                            child: pageView,
                          ),
                          if (progressFooter != null)
                            LayoutId(
                              key: _kProgressFooterSlotKey,
                              id: _ReaderPageSlotId.progressFooter,
                              child: progressFooter!,
                            ),
                          if (floatingAudioReservation != null)
                            LayoutId(
                              key: _kFloatingReservationSlotKey,
                              id: _ReaderPageSlotId.floatingAudioReservation,
                              child: ExcludeSemantics(
                                child: IgnorePointer(
                                  child: floatingAudioReservation!,
                                ),
                              ),
                            ),
                          if (floatingAudio != null)
                            LayoutId(
                              key: _kFloatingAudioSlotKey,
                              id: _ReaderPageSlotId.floatingAudio,
                              child: floatingAudio!,
                            ),
                          if (overlaysAudio && constrainedAudio != null)
                            LayoutId(
                              key: _kAudioBarSlotKey,
                              id: _ReaderPageSlotId.audioBar,
                              child: constrainedAudio,
                            ),
                          if (positionedAlignBanner != null)
                            LayoutId(
                              id: _ReaderPageSlotId.alignBanner,
                              child: positionedAlignBanner,
                            ),
                          if (controlsHint != null)
                            LayoutId(
                              id: _ReaderPageSlotId.controlsHint,
                              child: IgnorePointer(child: controlsHint!),
                            ),
                          if (header != null)
                            LayoutId(
                              id: _ReaderPageSlotId.header,
                              child: header!,
                            ),
                        ],
                      ),
                    ),
                    if (activeTabletop != null) ...[
                      if (activeTabletop.thickness > 0)
                        SizedBox(
                          key: _kTabletopFoldGapKey,
                          height: activeTabletop.thickness,
                        ),
                      SizedBox(
                        key: _kTabletopBottomPaneKey,
                        height: tabletopBottomHeight,
                        width: double.infinity,
                        child: _ReaderShellMetrics(
                          viewportHeight: tabletopBottomHeight,
                          child:
                              tabletopBottomPane ??
                              audioBar ??
                              const SizedBox.shrink(),
                        ),
                      ),
                    ] else if (activeOccludingHinge != null) ...[
                      SizedBox(
                        key: _kOccludingHingeGapKey,
                        height: activeOccludingHinge.thickness,
                      ),
                      SizedBox(
                        height: math.max(
                          0.0,
                          maxHeight - activeOccludingHinge.bounds.bottom,
                        ),
                        width: double.infinity,
                        child: constrainedAudio != null
                            ? Align(
                                alignment: Alignment.bottomCenter,
                                child: constrainedAudio,
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              );
            },
          ),
        ),
        if (trailingPane != null) ...[
          if (trailingPaneWidth != null && trailingFoldGapWidth <= 0)
            Container(
              width: trailingPaneWidth,
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: lineColor, width: 1)),
              ),
              child: trailingPane!,
            )
          else ...[
            _buildPaneSeparator(trailingFoldGapWidth, lineColor),
            if (trailingPaneWidth != null)
              SizedBox(width: trailingPaneWidth, child: trailingPane!)
            else
              trailingPane!,
          ],
        ] else if (trailingFoldGapWidth > 0)
          SizedBox(width: trailingFoldGapWidth),
      ],
    );
  }
}

/// "Tap the middle of the page to show or hide the controls." shown on the
/// device's first book open, as plain text screen readers reach (C1).
class _ReaderControlsHint extends StatelessWidget {
  const _ReaderControlsHint({required this.palette});

  final ReaderPalette palette;

  @override
  Widget build(BuildContext context) {
    final verb = isMobileTargetPlatform(Theme.of(context).platform)
        ? 'Tap'
        : 'Click';
    return Container(
      key: const ValueKey<String>('reader-controls-hint'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: readerSurfaceChrome(palette),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.line),
      ),
      child: Text(
        '$verb the middle of the page to show or hide the controls.',
        textAlign: TextAlign.center,
        style: TextStyle(color: palette.ink, fontSize: 13),
      ),
    );
  }
}
