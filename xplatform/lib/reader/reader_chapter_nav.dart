part of 'reader_screen.dart';

/// Persistent left rail used by the desktop reader. Switches between a
/// collapsed icon strip and an expanded sidebar. Mobile does not use this
/// widget — it triggers [showReaderChapterSheet] from the header instead.
class ReaderChapterRail extends StatelessWidget {
  final StoredBook book;
  final AnnotationStore annotations;
  final int currentSegmentIndex;
  final ReaderSidebarTab tab;
  final bool expanded;
  final ReaderPalette? palette;
  final ValueChanged<ReaderSidebarTab> onTabChange;
  final ValueChanged<ReaderSidebarTab> onTabAndExpand;
  final VoidCallback onCollapse;
  final VoidCallback onExpand;
  final ValueChanged<int> onPickChapter;
  final ValueChanged<Annotation> onJumpToAnnotation;
  final VoidCallback onSettings;
  final Future<String?> Function()? onExportAnnotations;
  final Future<String?> Function()? onImportAnnotations;
  final double? expandedWidth;
  final bool showCollapseButton;
  final ValueListenable<({String segmentId, int wordIndex})?>? activeAudioLocation;
  final List<SegmentParagraph> Function(TextSegment segment)? paragraphsForSegment;

  const ReaderChapterRail({
    super.key,
    required this.book,
    required this.annotations,
    required this.currentSegmentIndex,
    required this.tab,
    required this.expanded,
    this.palette,
    required this.onTabChange,
    required this.onTabAndExpand,
    required this.onCollapse,
    required this.onExpand,
    required this.onPickChapter,
    required this.onJumpToAnnotation,
    required this.onSettings,
    this.onExportAnnotations,
    this.onImportAnnotations,
    this.expandedWidth,
    this.showCollapseButton = true,
    this.activeAudioLocation,
    this.paragraphsForSegment,
  });

  @override
  Widget build(BuildContext context) {
    final effectivePalette =
        palette ?? resolveCurrentReaderPalette(context);
    final colors = readerColorsFromPalette(effectivePalette);
    if (expanded) {
      return _ExpandedSidebar(
        book: book,
        annotations: annotations,
        currentSegmentIndex: currentSegmentIndex,
        tab: tab,
        onTab: onTabChange,
        onPickChapter: onPickChapter,
        onJumpToAnnotation: onJumpToAnnotation,
        onCollapse: onCollapse,
        colors: colors,
        bookmark: effectivePalette.bookmark,
        onExportAnnotations: onExportAnnotations,
        onImportAnnotations: onImportAnnotations,
        width: expandedWidth ?? 280.0,
        showCollapseButton: showCollapseButton,
        activeAudioLocation: activeAudioLocation,
        paragraphsForSegment: paragraphsForSegment,
      );
    }
    return _CollapsedRail(
      currentTab: tab,
      onTab: onTabAndExpand,
      onToggleExpand: onExpand,
      onSettings: onSettings,
      colors: colors,
    );
  }
}

/// Mobile-only chapter picker. Shows a draggable bottom sheet listing every
/// chapter; the desktop reader exposes the same data via [ReaderChapterRail]
/// instead.
Future<void> showReaderChapterSheet({
  required BuildContext context,
  required StoredBook book,
  required AnnotationStore annotations,
  required int currentSegmentIndex,
  required ValueChanged<int> onPickChapter,
  ReaderPalette? palette,
}) {
  final effectivePalette = palette ?? resolveCurrentReaderPalette(context);
  final readerTheme = buildReaderThemeData(
    effectivePalette,
    platform: Theme.of(context).platform,
  );
  return showAppModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    useSafeArea: true,
    maxWidth: 600.0,
    builder: (sheet) => Theme(
      data: readerTheme,
      child: _ChapterDrawer(
        book: book,
        annotations: annotations,
        currentSegmentIndex: currentSegmentIndex,
        palette: effectivePalette,
        onPickChapter: (i) {
          Navigator.of(sheet).pop();
          onPickChapter(i);
        },
      ),
    ),
  );
}
enum ReaderSidebarTab {
  chapters('Chapters'),
  bookmarks('Bookmarks'),
  notes('Notes');

  const ReaderSidebarTab(this.label);

  final String label;
}

class _ChapterDrawer extends StatelessWidget {
  final StoredBook book;
  final AnnotationStore annotations;
  final int currentSegmentIndex;
  final ReaderPalette palette;
  final ValueChanged<int> onPickChapter;

  const _ChapterDrawer({
    required this.book,
    required this.annotations,
    required this.currentSegmentIndex,
    required this.palette,
    required this.onPickChapter,
  });

  @override
  Widget build(BuildContext context) {
    final colors = readerColorsFromPalette(palette);
    return DraggableScrollableSheet(
      initialChildSize: 0.65,
      minChildSize: 0.35,
      maxChildSize: 0.92,
      expand: false,
      builder: (_, scroll) => Container(
        key: const ValueKey<String>('reader_chapters_sheet_surface'),
        decoration: BoxDecoration(
          color: colors.canvas,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          border: Border(top: BorderSide(color: colors.hairline)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: colors.hairlineStrong,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
              child: Row(
                children: [
                  Text('CHAPTERS',
                      style: TextStyle(
                          color: colors.inkMuted,
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          letterSpacing: 1.5)),
                  const Spacer(),
                  Text('${book.segments.length}',
                      style: TextStyle(
                          color: colors.inkMuted,
                          fontSize: 11,
                          fontFamilyFallback: const [
                            'JetBrains Mono',
                            'Cascadia Code',
                            'Roboto Mono',
                            'monospace',
                          ])),
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                controller: scroll,
                itemCount: book.segments.length,
                separatorBuilder: (_, _) =>
                    Divider(height: 1, color: colors.hairline),
                itemBuilder: (_, i) {
                  final s = book.segments[i];
                  final selected = i == currentSegmentIndex;
                  final title =
                      s.title?.trim().isNotEmpty == true ? s.title!.trim() : 'Section ${i + 1}';
                  return Material(
                    color: selected ? colors.canvasCool : Colors.transparent,
                    child: InkWell(
                      onTap: () => onPickChapter(i),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 20, 14),
                        child: Row(
                          children: [
                            if (selected)
                              Container(
                                width: 3,
                                height: 18,
                                decoration: BoxDecoration(
                                  color: colors.accent,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              )
                            else
                              const SizedBox(width: 3),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                title,
                                style: TextStyle(
                                  color:
                                      selected ? colors.accent : colors.ink,
                                  fontSize: 14,
                                  fontWeight: selected
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                ),
                              ),
                            ),
                            Text(
                              '${i + 1}',
                              style: TextStyle(
                                color: colors.inkMuted,
                                fontSize: 11,
                                fontFamilyFallback: const [
                                  'JetBrains Mono',
                                  'Cascadia Code',
                                  'Roboto Mono',
                                  'monospace',
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

class _CollapsedRail extends StatelessWidget {
  final ReaderSidebarTab currentTab;
  final ValueChanged<ReaderSidebarTab> onTab;
  final VoidCallback onToggleExpand;
  final VoidCallback onSettings;
  final InkAndEchoColors colors;
  const _CollapsedRail({
    required this.currentTab,
    required this.onTab,
    required this.onToggleExpand,
    required this.onSettings,
    required this.colors,
  });

  IconData _iconFor(ReaderSidebarTab t) {
    switch (t) {
      case ReaderSidebarTab.chapters:
        return Icons.list;
      case ReaderSidebarTab.bookmarks:
        return Icons.bookmark_outline;
      case ReaderSidebarTab.notes:
        return Icons.text_snippet_outlined;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 64,
      color: colors.canvasCool,
      child: Column(
        children: [
          const SizedBox(height: 14),
          for (final t in ReaderSidebarTab.values)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: _RailButton(
                icon: _iconFor(t),
                label: t.label,
                colors: colors,
                isSelected: t == currentTab,
                onTap: () => onTab(t),
              ),
            ),
          const Spacer(),
          // The reader's actions, as Apple's reader ⋯ menu; app Settings is
          // one of its items (C11).
          _RailButton(
            icon: Icons.more_horiz,
            label: 'Reader options',
            colors: colors,
            onTap: onSettings,
          ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }
}

class _RailButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool? isSelected;
  final VoidCallback onTap;
  final InkAndEchoColors colors;
  const _RailButton({
    required this.icon,
    required this.label,
    this.isSelected,
    required this.onTap,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final selected = isSelected == true;
    // A collapsed rail shows icons only, so each names itself on hover (C6).
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: label,
        button: true,
        selected: isSelected,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(10),
            child: Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                color: selected
                    ? colors.accent.withValues(alpha: 0.14)
                    : Colors.transparent,
              ),
              child: Icon(
                icon,
                size: 18,
                color: selected ? colors.accent : colors.inkMuted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExpandedSidebar extends StatelessWidget {
  final StoredBook book;
  final AnnotationStore annotations;
  final int currentSegmentIndex;
  final ReaderSidebarTab tab;
  final ValueChanged<ReaderSidebarTab> onTab;
  final ValueChanged<int> onPickChapter;
  final ValueChanged<Annotation> onJumpToAnnotation;
  final VoidCallback onCollapse;
  final InkAndEchoColors colors;

  /// The theme's bookmark, for the bookmark entries.
  final ReaderBookmarkStyle bookmark;
  final Future<String?> Function()? onExportAnnotations;
  final Future<String?> Function()? onImportAnnotations;
  final double width;
  final bool showCollapseButton;
  final ValueListenable<({String segmentId, int wordIndex})?>? activeAudioLocation;
  final List<SegmentParagraph> Function(TextSegment segment)? paragraphsForSegment;

  const _ExpandedSidebar({
    required this.book,
    required this.annotations,
    required this.currentSegmentIndex,
    required this.tab,
    required this.onTab,
    required this.onPickChapter,
    required this.onJumpToAnnotation,
    required this.onCollapse,
    required this.colors,
    required this.bookmark,
    this.onExportAnnotations,
    this.onImportAnnotations,
    this.width = 280.0,
    this.showCollapseButton = true,
    this.activeAudioLocation,
    this.paragraphsForSegment,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      color: colors.canvasCool,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 16, 12, 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        book.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        book.author,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            color: colors.inkMuted,
                            fontSize: 12,
                            fontStyle: FontStyle.italic),
                      ),
                    ],
                  ),
                ),
                if (showCollapseButton)
                  IconButton(
                    tooltip: 'Collapse contents',
                    visualDensity: VisualDensity.compact,
                    onPressed: onCollapse,
                    icon: Icon(Icons.menu_open,
                        size: 18, color: colors.inkMuted),
                  ),
              ],
            ),
          ),
          Container(height: 1, color: colors.hairline),
          _SidebarTabBar(
            current: tab,
            onTab: onTab,
            colors: colors,
          ),
          Container(height: 1, color: colors.hairline),
          Expanded(
            child: ListenableBuilder(
              listenable: annotations,
              builder: (_, _) {
                switch (tab) {
                  case ReaderSidebarTab.chapters:
                    return _ChapterList(
                      book: book,
                      currentSegmentIndex: currentSegmentIndex,
                      onPickChapter: onPickChapter,
                      colors: colors,
                      activeAudioLocation: activeAudioLocation,
                    );
                  case ReaderSidebarTab.bookmarks:
                    return _SidebarAnnotationPane(
                      tab: ReaderSidebarTab.bookmarks,
                      annotations: annotations.items
                          .where(
                            (a) =>
                                a.kind == AnnotationKind.bookmark ||
                                a.kind == AnnotationKind.highlight,
                          )
                          .toList(),
                      hasAnyAnnotations: annotations.items.isNotEmpty,
                      book: book,
                      onJumpTo: onJumpToAnnotation,
                      colors: colors,
                      bookmark: bookmark,
                      emptyLabel:
                          'Use the top bar’s bookmark icon. '
                          'If the bar is hidden, ${isDesktop ? 'click' : 'tap'} '
                          'the middle of the page to show it. '
                          '$_paragraphMenuHint to bookmark or highlight it.',
                      onExport: onExportAnnotations,
                      onImport: onImportAnnotations,
                      activeAudioLocation: activeAudioLocation,
                      paragraphsForSegment: paragraphsForSegment,
                    );
                  case ReaderSidebarTab.notes:
                    return _SidebarAnnotationPane(
                      tab: ReaderSidebarTab.notes,
                      annotations: annotations.items
                          .where((a) => a.kind == AnnotationKind.note)
                          .toList(),
                      hasAnyAnnotations: annotations.items.isNotEmpty,
                      book: book,
                      onJumpTo: onJumpToAnnotation,
                      colors: colors,
                      bookmark: bookmark,
                      emptyLabel: '$_paragraphMenuHint to add a note.',
                      onExport: onExportAnnotations,
                      onImport: onImportAnnotations,
                      activeAudioLocation: activeAudioLocation,
                      paragraphsForSegment: paragraphsForSegment,
                    );
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarTabBar extends StatelessWidget {
  final ReaderSidebarTab current;
  final ValueChanged<ReaderSidebarTab> onTab;
  final InkAndEchoColors colors;
  const _SidebarTabBar({
    required this.current,
    required this.onTab,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final t in ReaderSidebarTab.values)
            GestureDetector(
              onTap: () => onTab(t),
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: t == current
                      ? colors.accent.withValues(alpha: 0.14)
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: t == current ? colors.accent : colors.hairline,
                  ),
                ),
                child: Text(
                  t.label,
                  style: TextStyle(
                    color: t == current ? colors.accent : colors.inkMuted,
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shared bounded pixel-search and reveal helper for lazy rail lists
/// (`_ChapterList` and `_AnnotationList`). Recovers from both undershoot and
/// overshoot on variable-height rows, verifies viewport visibility after
/// [Scrollable.ensureVisible] settles before marking a target followed,
/// protects active manual drags, and drops stale work when the active target
/// or list ordering changes.
class _LazyListFollowController<T extends Object> {
  static const int _maxProbes = 28;
  static const int _maxRevealAttempts = 3;

  final ScrollController scrollController;
  final double estimatedItemExtent;
  final bool Function() isMounted;
  final T? Function() resolveActiveTarget;
  final int Function() itemCount;
  final int Function(T target) indexOfTarget;
  final BuildContext? Function(int index) contextForIndex;

  int _generation = 0;
  int _revealToken = 0;
  int? _activeRevealToken;
  int? _scheduledStopRevealToken;
  T? _activeSearchTarget;
  T? _lastFollowedTarget;
  T? _suppressedTarget;
  bool _userScrolling = false;
  bool _detachedWhileUserScrolling = false;
  double? _lastViewportDimension;
  bool _revalidationScheduled = false;

  _LazyListFollowController({
    required this.scrollController,
    required this.estimatedItemExtent,
    required this.isMounted,
    required this.resolveActiveTarget,
    required this.itemCount,
    required this.indexOfTarget,
    required this.contextForIndex,
  });

  void handlePositionDetached(ScrollPosition position) {
    _detachedWhileUserScrolling = _userScrolling;
    _userScrolling = false;
    _lastViewportDimension = null;
  }

  void handlePositionAttached(ScrollPosition position) {
    final absorbedUserScroll =
        position.isScrollingNotifier.value &&
        (position.userScrollDirection.name != 'idle' ||
            (_detachedWhileUserScrolling && _activeRevealToken == null));
    _detachedWhileUserScrolling = false;
    if (absorbedUserScroll) {
      _userScrolling = true;
      _suppressedTarget ??= resolveActiveTarget();
      cancel(stopRailMotion: false);
      return;
    }
    _userScrolling = false;
    if (!position.isScrollingNotifier.value) {
      _activeRevealToken = null;
      _scheduledStopRevealToken = null;
    }
  }

  bool handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if ((notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        (notification is ScrollUpdateNotification &&
            notification.dragDetails != null) ||
        (notification is OverscrollNotification &&
            notification.dragDetails != null) ||
        (notification is UserScrollNotification &&
            notification.direction.name != 'idle')) {
      _userScrolling = true;
      _activeRevealToken = null;
      _scheduledStopRevealToken = null;
      _suppressedTarget = resolveActiveTarget();
      cancel(stopRailMotion: false);
    } else if (notification is ScrollEndNotification) {
      _userScrolling = false;
      _activeRevealToken = null;
      _scheduledStopRevealToken = null;
    }
    return false;
  }

  bool handleSizeChangedLayoutNotification(
    SizeChangedLayoutNotification notification,
  ) {
    _scheduleSettledTargetRevalidation();
    return true;
  }

  bool handleScrollMetricsNotification(
    ScrollMetricsNotification notification,
  ) {
    if (notification.depth != 0) return false;
    final viewport = notification.metrics.viewportDimension;
    if (!viewport.isFinite) return false;
    final previous = _lastViewportDimension;
    if (previous == null) {
      _lastViewportDimension = viewport;
      return false;
    }
    if ((viewport - previous).abs() <= 0.5) {
      return false;
    }
    _scheduleSettledTargetRevalidation();
    return false;
  }

  void _scheduleSettledTargetRevalidation() {
    if (_revalidationScheduled || !isMounted()) return;
    _revalidationScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _revalidationScheduled = false;
      _revalidateSettledTarget();
    });
    if (WidgetsBinding.instance.schedulerPhase.name != 'persistentCallbacks') {
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  void _revalidateSettledTarget() {
    if (!isMounted() || !scrollController.hasClients) return;
    final position = scrollController.position;
    if (!position.hasViewportDimension) return;
    final viewport = position.viewportDimension;
    if (!viewport.isFinite || viewport <= 0) return;
    _lastViewportDimension = viewport;
    if (_userScrolling || _activeSearchTarget != null) return;
    final target = resolveActiveTarget();
    if (target == null ||
        _suppressedTarget == target ||
        _lastFollowedTarget != target) {
      return;
    }
    final targetIndex = indexOfTarget(target);
    if (targetIndex < 0 || targetIndex >= itemCount()) return;
    final targetCtx = contextForIndex(targetIndex);
    if (targetCtx != null && _isRowVisibleInViewport(targetCtx)) {
      return;
    }
    _startFollow(target);
  }

  void _cancelRailMotion({bool deferMotionCancel = false}) {
    final token = _activeRevealToken;
    if (token == null) return;
    if (_userScrolling || !isMounted() || !scrollController.hasClients) {
      _activeRevealToken = null;
      _scheduledStopRevealToken = null;
      return;
    }
    final inBuild =
        deferMotionCancel ||
        WidgetsBinding.instance.schedulerPhase.name == 'persistentCallbacks';
    if (inBuild) {
      if (_scheduledStopRevealToken == token) return;
      _scheduledStopRevealToken = token;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scheduledStopRevealToken == token) {
          _scheduledStopRevealToken = null;
        }
        if (_activeRevealToken != token) return;
        _stopRailMotionNow();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
      return;
    }
    _stopRailMotionNow();
  }

  void _stopRailMotionNow() {
    _activeRevealToken = null;
    _scheduledStopRevealToken = null;
    if (!isMounted() || _userScrolling || !scrollController.hasClients) return;
    for (final position in List<ScrollPosition>.of(
      scrollController.positions,
    )) {
      if (!position.hasPixels || !position.isScrollingNotifier.value) {
        continue;
      }
      if (position.userScrollDirection.name != 'idle') continue;
      position.jumpTo(position.pixels);
    }
  }

  void cancel({bool stopRailMotion = true, bool deferMotionCancel = false}) {
    _generation++;
    _activeSearchTarget = null;
    if (stopRailMotion) {
      _cancelRailMotion(deferMotionCancel: deferMotionCancel);
    }
  }

  void clearTarget({bool deferMotionCancel = false}) {
    cancel(deferMotionCancel: deferMotionCancel);
    _lastFollowedTarget = null;
    _suppressedTarget = null;
  }

  void invalidateOrder({
    bool clearFollowed = true,
    bool deferMotionCancel = false,
  }) {
    cancel(deferMotionCancel: deferMotionCancel);
    if (clearFollowed) {
      _lastFollowedTarget = null;
    }
  }

  void syncTarget(
    T? target, {
    bool forceRestart = false,
    bool deferMotionCancel = false,
  }) {
    if (target == null) {
      clearTarget(deferMotionCancel: deferMotionCancel);
      return;
    }
    if (_suppressedTarget != null && _suppressedTarget != target) {
      _suppressedTarget = null;
    }
    if (_userScrolling) {
      _suppressedTarget = target;
      cancel(stopRailMotion: false);
      return;
    }
    if (_suppressedTarget == target) {
      return;
    }
    if (!forceRestart &&
        (_lastFollowedTarget == target || _activeSearchTarget == target)) {
      return;
    }
    _startFollow(target, deferMotionCancel: deferMotionCancel);
  }

  static RenderBox? _viewportBoxFor(BuildContext rowContext) {
    final obj = Scrollable.maybeOf(rowContext)?.context.findRenderObject();
    if (obj is RenderBox && obj.attached && obj.hasSize) return obj;
    return null;
  }

  static Rect? _rowRectInViewport(
    BuildContext rowContext, [
    RenderBox? viewportBox,
  ]) {
    final rowObj = rowContext.findRenderObject();
    if (rowObj is! RenderBox || !rowObj.attached || !rowObj.hasSize) {
      return null;
    }
    final vp = viewportBox ?? _viewportBoxFor(rowContext);
    if (vp == null) return null;
    final topLeft = rowObj.localToGlobal(Offset.zero, ancestor: vp);
    return topLeft & rowObj.size;
  }

  static bool _isRowVisibleInViewport(BuildContext rowContext) {
    final vp = _viewportBoxFor(rowContext);
    if (vp == null) return false;
    final rowRect = _rowRectInViewport(rowContext, vp);
    if (rowRect == null || rowRect.isEmpty) return false;
    final viewportRect = Offset.zero & vp.size;
    if (viewportRect.isEmpty) return false;

    final horizontallyVisible =
        rowRect.right > viewportRect.left + 0.5 &&
        rowRect.left < viewportRect.right - 0.5;
    if (!horizontallyVisible) return false;

    if (rowRect.height <= viewportRect.height + 0.5) {
      return rowRect.top >= viewportRect.top - 0.5 &&
          rowRect.bottom <= viewportRect.bottom + 0.5;
    }
    final centerY = viewportRect.center.dy;
    return rowRect.top <= centerY && rowRect.bottom >= centerY;
  }

  void _startFollow(T target, {bool deferMotionCancel = false}) {
    final generation = ++_generation;
    _activeSearchTarget = target;
    _lastFollowedTarget = null;
    _cancelRailMotion(deferMotionCancel: deferMotionCancel);

    double? lowerOffset;
    double? upperOffset;
    var probes = 0;
    var revealAttempts = 0;
    var triedEstimate = false;

    void scheduleNext(void Function(Duration) callback) {
      WidgetsBinding.instance.addPostFrameCallback(callback);
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    void finishInactive() {
      if (_activeSearchTarget == target) _activeSearchTarget = null;
    }

    late void Function(Duration) probe;
    probe = (Duration _) {
      if (generation != _generation || !isMounted() || _userScrolling) {
        return;
      }
      if (resolveActiveTarget() != target) {
        finishInactive();
        return;
      }
      final count = itemCount();
      final targetIndex = indexOfTarget(target);
      if (targetIndex < 0 || targetIndex >= count) {
        finishInactive();
        return;
      }
      if (!scrollController.hasClients ||
          !scrollController.position.hasContentDimensions ||
          !scrollController.position.hasViewportDimension) {
        if (++probes <= _maxProbes) {
          scheduleNext(probe);
        } else {
          finishInactive();
        }
        return;
      }
      if (++probes > _maxProbes) {
        finishInactive();
        return;
      }

      // Target row is attached: reveal it and verify visibility after
      // ensureVisible finishes before recording success.
      final targetCtx = contextForIndex(targetIndex);
      if (targetCtx != null) {
        if (revealAttempts > 0 && _isRowVisibleInViewport(targetCtx)) {
          _lastFollowedTarget = target;
          finishInactive();
          return;
        }
        if (revealAttempts >= _maxRevealAttempts) {
          if (_isRowVisibleInViewport(targetCtx)) {
            _lastFollowedTarget = target;
          }
          finishInactive();
          return;
        }
        revealAttempts++;
        final revealToken = ++_revealToken;
        final revealFuture = Scrollable.ensureVisible(
          targetCtx,
          alignment: 0.3,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
        if (!_userScrolling &&
            scrollController.hasClients &&
            scrollController.position.isScrollingNotifier.value) {
          _activeRevealToken = revealToken;
        }
        revealFuture.then((_) {
          if (_activeRevealToken == revealToken) {
            _activeRevealToken = null;
          }
          if (generation != _generation || !isMounted() || _userScrolling) {
            return;
          }
          scheduleNext((_) {
            if (generation != _generation || !isMounted() || _userScrolling) {
              return;
            }
            if (resolveActiveTarget() != target) {
              finishInactive();
              return;
            }
            final settledIndex = indexOfTarget(target);
            if (settledIndex < 0 || settledIndex >= itemCount()) {
              finishInactive();
              return;
            }
            final settledCtx = contextForIndex(settledIndex);
            if (settledCtx != null && _isRowVisibleInViewport(settledCtx)) {
              _lastFollowedTarget = target;
              finishInactive();
              return;
            }
            if (settledCtx == null) {
              lowerOffset = null;
              upperOffset = null;
              triedEstimate = false;
            }
            probe(Duration.zero);
          });
        });
        return;
      }

      final position = scrollController.position;
      final pixels = position.pixels;
      final minExtent = position.minScrollExtent;
      final maxExtent = position.maxScrollExtent;
      final viewportExtent = position.viewportDimension;

      void jumpAndProbe(double rawOffset) {
        final next = rawOffset.clamp(minExtent, maxExtent);
        if ((next - pixels).abs() <= 0.5) {
          finishInactive();
          return;
        }
        scrollController.jumpTo(next);
        scheduleNext(probe);
      }

      // Inspect attached rows to locate our position relative to targetIndex
      // and estimate local row stride for variable-height content.
      RenderBox? viewportBox;
      var first = count;
      var last = -1;
      double? firstTop;
      double? lastBottom;
      for (var i = 0; i < count; i++) {
        final ctx = contextForIndex(i);
        if (ctx == null) continue;
        viewportBox ??= _viewportBoxFor(ctx);
        final rect = _rowRectInViewport(ctx, viewportBox);
        if (i < first) {
          first = i;
          firstTop = rect?.top;
        }
        if (i > last) {
          last = i;
          lastBottom = rect?.bottom;
        }
      }

      if (last < 0) {
        if (!triedEstimate) {
          triedEstimate = true;
          jumpAndProbe(targetIndex * estimatedItemExtent);
          return;
        }
        if (pixels > maxExtent + 0.5) {
          jumpAndProbe(maxExtent);
          return;
        }
        if (pixels > minExtent + 0.5) {
          jumpAndProbe(minExtent);
          return;
        }
        finishInactive();
        return;
      }

      if (targetIndex >= first && targetIndex <= last) {
        // Target sits within the attached index span; allow a frame to mount.
        scheduleNext(probe);
        return;
      }

      var localStride = estimatedItemExtent;
      if (firstTop != null && lastBottom != null && last >= first) {
        final span = lastBottom - firstTop;
        if (span > 0) {
          localStride = (span / (last - first + 1)).clamp(20.0, 400.0);
        }
      }

      if (targetIndex < first) {
        upperOffset = pixels;
        if (lowerOffset != null && lowerOffset! >= upperOffset! - 1.0) {
          lowerOffset = null;
        }
      } else {
        lowerOffset = pixels;
        if (upperOffset != null && upperOffset! <= lowerOffset! + 1.0) {
          upperOffset = null;
        }
      }

      // Use attached row locations for the first directed jump, then fall back
      // to bounded binary search in pixel space to recover from any under- or
      // overshoot caused by variable row heights.
      if (!triedEstimate) {
        triedEstimate = true;
        if (targetIndex == 0) {
          jumpAndProbe(minExtent);
          return;
        }
        if (targetIndex == count - 1) {
          jumpAndProbe(maxExtent);
          return;
        }
        double estimate;
        if (targetIndex > last && lastBottom != null) {
          estimate =
              pixels +
              lastBottom +
              (targetIndex - last - 1) * localStride -
              viewportExtent * 0.3;
          final minForward =
              pixels + math.max(viewportExtent * 0.5, localStride);
          if (estimate < minForward) estimate = minForward;
        } else if (targetIndex < first && firstTop != null) {
          estimate =
              pixels +
              firstTop -
              (first - targetIndex) * localStride -
              viewportExtent * 0.3;
          final maxBackward =
              pixels - math.max(viewportExtent * 0.5, localStride);
          if (estimate > maxBackward) estimate = maxBackward;
        } else {
          estimate = targetIndex * estimatedItemExtent;
        }
        final lo = lowerOffset ?? minExtent;
        final hi = upperOffset ?? maxExtent;
        final clamped = estimate.clamp(lo, hi);
        if ((clamped - pixels).abs() > 0.5) {
          jumpAndProbe(clamped);
          return;
        }
      }

      final upper = upperOffset;
      final lower = lowerOffset ?? minExtent;
      if (upper == null) {
        jumpAndProbe(maxExtent);
      } else {
        jumpAndProbe((lower + upper) / 2.0);
      }
    };

    scheduleNext(probe);
  }
}

class _ChapterList extends StatefulWidget {
  final StoredBook book;
  final int currentSegmentIndex;
  final ValueChanged<int> onPickChapter;
  final InkAndEchoColors colors;
  final ValueListenable<({String segmentId, int wordIndex})?>? activeAudioLocation;
  const _ChapterList({
    required this.book,
    required this.currentSegmentIndex,
    required this.onPickChapter,
    required this.colors,
    this.activeAudioLocation,
  });

  @override
  State<_ChapterList> createState() => _ChapterListState();
}

class _ChapterListState extends State<_ChapterList> {
  late final ScrollController _scrollController;
  final Map<int, GlobalKey> _itemKeys = {};
  late final _LazyListFollowController<int> _follow;
  int? _renderedActiveIndex;

  void _handleScrollPositionAttached(ScrollPosition position) =>
      _follow.handlePositionAttached(position);

  void _handleScrollPositionDetached(ScrollPosition position) =>
      _follow.handlePositionDetached(position);

  static bool _sameSegmentOrder(List<TextSegment> a, List<TextSegment> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  int _resolveActiveIndex() {
    final loc = widget.activeAudioLocation?.value;
    if (loc != null) {
      final audioIdx =
          widget.book.segments.indexWhere((s) => s.id == loc.segmentId);
      if (audioIdx >= 0) return audioIdx;
    }
    return widget.currentSegmentIndex;
  }

  void _onAudioLocationChanged() {
    if (!mounted) return;
    final nextIdx = _resolveActiveIndex();
    if (nextIdx != _renderedActiveIndex) {
      _renderedActiveIndex = nextIdx;
      setState(() {});
    }
    _scheduleScrollTo(nextIdx);
  }

  void _scheduleScrollTo(
    int index, {
    bool forceRestart = false,
    bool deferMotionCancel = false,
  }) {
    if (index < 0 || index >= widget.book.segments.length) {
      _follow.clearTarget(deferMotionCancel: deferMotionCancel);
      return;
    }
    _follow.syncTarget(
      index,
      forceRestart: forceRestart,
      deferMotionCancel: deferMotionCancel,
    );
  }

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController(
      onAttach: _handleScrollPositionAttached,
      onDetach: _handleScrollPositionDetached,
    );
    _follow = _LazyListFollowController<int>(
      scrollController: _scrollController,
      estimatedItemExtent: 44.0,
      isMounted: () => mounted,
      resolveActiveTarget: () {
        final idx = _resolveActiveIndex();
        return (idx >= 0 && idx < widget.book.segments.length) ? idx : null;
      },
      itemCount: () => widget.book.segments.length,
      indexOfTarget: (index) =>
          (index >= 0 && index < widget.book.segments.length) ? index : -1,
      contextForIndex: (index) => _itemKeys[index]?.currentContext,
    );
    widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
    final activeIndex = _resolveActiveIndex();
    _renderedActiveIndex = activeIndex;
    _scheduleScrollTo(activeIndex);
  }

  @override
  void didUpdateWidget(covariant _ChapterList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeAudioLocation != widget.activeAudioLocation) {
      oldWidget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
      widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
    }
    final orderChanged = !_sameSegmentOrder(
      oldWidget.book.segments,
      widget.book.segments,
    );
    if (orderChanged) {
      _itemKeys.removeWhere(
        (index, _) => index >= widget.book.segments.length,
      );
      _follow.invalidateOrder(deferMotionCancel: true);
    }
    final activeIdx = _resolveActiveIndex();
    _renderedActiveIndex = activeIdx;
    _scheduleScrollTo(
      activeIdx,
      forceRestart: orderChanged,
      deferMotionCancel: true,
    );
  }

  @override
  void dispose() {
    _follow.cancel(stopRailMotion: false);
    widget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeIdx = _resolveActiveIndex();
    _renderedActiveIndex = activeIdx;
    final colors = widget.colors;
    final list = NotificationListener<ScrollNotification>(
      onNotification: _follow.handleScrollNotification,
      child: ListView.separated(
        controller: _scrollController,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: widget.book.segments.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: colors.hairline),
        itemBuilder: (_, i) {
          final s = widget.book.segments[i];
          final selected = i == activeIdx;
          final title = s.title?.trim().isNotEmpty == true
              ? s.title!.trim()
              : 'Section ${i + 1}';
          final key = _itemKeys.putIfAbsent(i, GlobalKey.new);
          return Material(
            key: key,
            color: selected ? colors.canvas : Colors.transparent,
            child: InkWell(
              onTap: () => widget.onPickChapter(i),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 12, 12),
                child: Row(
                  children: [
                    Container(
                      width: 3,
                      height: 16,
                      color: selected ? colors.accent : Colors.transparent,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          color: selected ? colors.accent : colors.ink,
                          fontSize: 13,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w400,
                        ),
                      ),
                    ),
                    Text(
                      '${i + 1}',
                      style: TextStyle(
                        color: colors.inkMuted,
                        fontSize: 10,
                        fontFamilyFallback: const [
                          'JetBrains Mono',
                          'Cascadia Code',
                          'Roboto Mono',
                          'monospace',
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: _follow.handleSizeChangedLayoutNotification,
      child: SizeChangedLayoutNotifier(
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: _follow.handleScrollMetricsNotification,
          child: list,
        ),
      ),
    );
  }
}

class _SidebarAnnotationPane extends StatefulWidget {
  final ReaderSidebarTab tab;
  final List<Annotation> annotations;
  final bool hasAnyAnnotations;
  final StoredBook book;
  final ValueChanged<Annotation> onJumpTo;
  final String emptyLabel;
  final InkAndEchoColors colors;
  final ReaderBookmarkStyle bookmark;
  final Future<String?> Function()? onExport;
  final Future<String?> Function()? onImport;
  final ValueListenable<({String segmentId, int wordIndex})?>? activeAudioLocation;
  final List<SegmentParagraph> Function(TextSegment segment)? paragraphsForSegment;

  const _SidebarAnnotationPane({
    required this.tab,
    required this.annotations,
    required this.hasAnyAnnotations,
    required this.book,
    required this.onJumpTo,
    required this.emptyLabel,
    required this.colors,
    required this.bookmark,
    this.onExport,
    this.onImport,
    this.activeAudioLocation,
    this.paragraphsForSegment,
  });

  @override
  State<_SidebarAnnotationPane> createState() => _SidebarAnnotationPaneState();
}

class _SidebarAnnotationPaneState extends State<_SidebarAnnotationPane> {
  String? _statusMessage;
  bool _busy = false;

  Future<void> _run(Future<String?> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final msg = await action();
      if (!mounted) return;
      if (msg != null && msg.isNotEmpty) {
        setState(() => _statusMessage = msg);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    return Column(
      children: [
        if (widget.onExport != null || widget.onImport != null) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            child: Row(
              children: [
                if (widget.onExport != null)
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey<String>(
                        'sidebar_annotations_export_button',
                      ),
                      onPressed: _busy || !widget.hasAnyAnnotations
                          ? null
                          : () => _run(widget.onExport!),
                      icon: const Icon(Icons.ios_share, size: 14),
                      label: const Text(
                        'Export',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.ink,
                        disabledForegroundColor: colors.inkMuted.withValues(
                          alpha: 0.45,
                        ),
                        side: BorderSide(color: colors.hairline),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        textStyle: const TextStyle(fontSize: 12),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                if (widget.onExport != null && widget.onImport != null)
                  const SizedBox(width: 6),
                if (widget.onImport != null)
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const ValueKey<String>(
                        'sidebar_annotations_import_button',
                      ),
                      onPressed: _busy ? null : () => _run(widget.onImport!),
                      icon: const Icon(Icons.file_open_outlined, size: 14),
                      label: const Text(
                        'Import',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: colors.ink,
                        disabledForegroundColor: colors.inkMuted.withValues(
                          alpha: 0.45,
                        ),
                        side: BorderSide(color: colors.hairline),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        textStyle: const TextStyle(fontSize: 12),
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_statusMessage != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: colors.canvas,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: colors.hairline),
                ),
                child: Text(
                  _statusMessage!,
                  key: const ValueKey<String>(
                    'sidebar_annotations_import_result',
                  ),
                  style: TextStyle(color: colors.ink, fontSize: 11),
                ),
              ),
            ),
          Container(height: 1, color: colors.hairline),
        ],
        Expanded(
          child: _AnnotationList(
            key: ValueKey<ReaderSidebarTab>(widget.tab),
            annotations: widget.annotations,
            book: widget.book,
            onJumpTo: widget.onJumpTo,
            emptyLabel: widget.emptyLabel,
            colors: colors,
            bookmark: widget.bookmark,
            activeAudioLocation: widget.activeAudioLocation,
            paragraphsForSegment: widget.paragraphsForSegment,
          ),
        ),
      ],
    );
  }
}

class _AnnotationList extends StatefulWidget {
  final List<Annotation> annotations;
  final StoredBook book;
  final ValueChanged<Annotation> onJumpTo;
  final String emptyLabel;
  final InkAndEchoColors colors;
  final ReaderBookmarkStyle bookmark;
  final ValueListenable<({String segmentId, int wordIndex})?>? activeAudioLocation;
  final List<SegmentParagraph> Function(TextSegment segment)? paragraphsForSegment;

  const _AnnotationList({
    super.key,
    required this.annotations,
    required this.book,
    required this.onJumpTo,
    required this.emptyLabel,
    required this.colors,
    required this.bookmark,
    this.activeAudioLocation,
    this.paragraphsForSegment,
  });

  @override
  State<_AnnotationList> createState() => _AnnotationListState();
}

class _AnnotationListState extends State<_AnnotationList> {
  late final ScrollController _scrollController;
  final Map<String, GlobalKey> _itemKeys = {};
  late final _LazyListFollowController<String> _follow;
  List<Annotation> _sorted = const [];
  String? _renderedActiveId;

  void _handleScrollPositionAttached(ScrollPosition position) =>
      _follow.handlePositionAttached(position);

  void _handleScrollPositionDetached(ScrollPosition position) =>
      _follow.handlePositionDetached(position);

  static List<Annotation> _computeSorted(List<Annotation> items) =>
      [...items]..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  static bool _sameAnnotationOrder(List<Annotation> a, List<Annotation> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id) return false;
    }
    return true;
  }

  int _startWordFor(Annotation a) {
    final seg = widget.book.segments
        .where((s) => s.id == a.segmentId)
        .firstOrNull;
    if (seg == null) return 0;
    final paragraphs = widget.paragraphsForSegment?.call(seg) ??
        splitSegmentParagraphsWithOffsets(seg.text);
    if (a.paragraphIndex < 0 || a.paragraphIndex >= paragraphs.length) {
      return 0;
    }
    var word = paragraphs[a.paragraphIndex].startWordIndex;
    if (a.quoteStart != null && a.quoteStart! > 0) {
      final pText = paragraphs[a.paragraphIndex].text;
      word += _scrollWordIndexAtCharOffset(
        pText,
        a.quoteStart!.clamp(0, pText.length),
      );
    }
    return word;
  }

  String? _resolveActiveAnnotationId(List<Annotation> sorted) {
    final loc = widget.activeAudioLocation?.value;
    if (loc == null || sorted.isEmpty) return null;
    String? bestId;
    var bestWord = -1;
    for (final a in sorted) {
      if (a.segmentId != loc.segmentId) continue;
      final w = _startWordFor(a);
      if (w <= loc.wordIndex && w >= bestWord) {
        bestWord = w;
        bestId = a.id;
      }
    }
    return bestId;
  }

  void _onAudioLocationChanged() {
    if (!mounted) return;
    final activeId = _resolveActiveAnnotationId(_sorted);
    if (activeId != _renderedActiveId) {
      _renderedActiveId = activeId;
      setState(() {});
    }
    _scheduleScrollTo(activeId);
  }

  void _scheduleScrollTo(
    String? id, {
    bool forceRestart = false,
    bool deferMotionCancel = false,
  }) {
    _follow.syncTarget(
      id,
      forceRestart: forceRestart,
      deferMotionCancel: deferMotionCancel,
    );
  }

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController(
      onAttach: _handleScrollPositionAttached,
      onDetach: _handleScrollPositionDetached,
    );
    _sorted = _computeSorted(widget.annotations);
    _follow = _LazyListFollowController<String>(
      scrollController: _scrollController,
      estimatedItemExtent: 72.0,
      isMounted: () => mounted,
      resolveActiveTarget: () => _resolveActiveAnnotationId(_sorted),
      itemCount: () => _sorted.length,
      indexOfTarget: (id) => _sorted.indexWhere((a) => a.id == id),
      contextForIndex: (index) {
        if (index < 0 || index >= _sorted.length) return null;
        return _itemKeys[_sorted[index].id]?.currentContext;
      },
    );
    widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
    final activeId = _resolveActiveAnnotationId(_sorted);
    _renderedActiveId = activeId;
    _scheduleScrollTo(activeId);
  }

  @override
  void didUpdateWidget(covariant _AnnotationList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeAudioLocation != widget.activeAudioLocation) {
      oldWidget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
      widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
    }
    final nextSorted = _computeSorted(widget.annotations);
    final orderChanged =
        oldWidget.book.id != widget.book.id ||
        !_sameAnnotationOrder(_sorted, nextSorted);
    _sorted = nextSorted;
    if (orderChanged) {
      final validIds = _sorted.map((a) => a.id).toSet();
      _itemKeys.removeWhere((id, _) => !validIds.contains(id));
      _follow.invalidateOrder(deferMotionCancel: true);
    }
    final activeId = _resolveActiveAnnotationId(_sorted);
    _renderedActiveId = activeId;
    _scheduleScrollTo(
      activeId,
      forceRestart: orderChanged,
      deferMotionCancel: true,
    );
  }

  @override
  void dispose() {
    _follow.cancel(stopRailMotion: false);
    widget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    if (_sorted.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24),
          child: Text(
            widget.emptyLabel,
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.inkMuted, fontSize: 12),
          ),
        ),
      );
    }
    final sorted = _sorted;
    final activeId = _resolveActiveAnnotationId(sorted);
    _renderedActiveId = activeId;

    final list = NotificationListener<ScrollNotification>(
      onNotification: _follow.handleScrollNotification,
      child: ListView.separated(
        controller: _scrollController,
        padding: const EdgeInsets.symmetric(vertical: 4),
        itemCount: sorted.length,
        separatorBuilder: (_, _) => Divider(height: 1, color: colors.hairline),
        itemBuilder: (_, i) {
          final a = sorted[i];
          final isActive = a.id == activeId;
          final segTitle = widget.book.segments
                  .firstWhere((s) => s.id == a.segmentId,
                      orElse: () => widget.book.segments.first)
                  .title ??
              'Section';
          final key = _itemKeys.putIfAbsent(a.id, GlobalKey.new);
          return Material(
            key: key,
            color: isActive ? colors.canvas : Colors.transparent,
            child: InkWell(
              key: ValueKey<String>(
                isActive
                    ? 'sidebar-annotation-active-${a.id}'
                    : 'sidebar-annotation-${a.id}',
              ),
              onTap: () => widget.onJumpTo(a),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 3,
                      height: 32,
                      margin: const EdgeInsets.only(top: 2),
                      color: isActive ? colors.accent : Colors.transparent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // The entry's kind leads its chapter line:
                          // bookmark, highlight (its color) or note (C6).
                          Row(
                            children: [
                              Semantics(
                                label: switch (a.kind) {
                                  AnnotationKind.bookmark => 'Bookmark',
                                  AnnotationKind.highlight => 'Highlight',
                                  AnnotationKind.note => 'Note',
                                },
                                child: ExcludeSemantics(
                                  child: _IconForKind(
                                    key: ValueKey<String>(
                                      'annotation-kind-${a.id}',
                                    ),
                                    a: a,
                                    colors: colors,
                                    bookmark: widget.bookmark,
                                    size: 10,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  segTitle.toUpperCase(),
                                  style: TextStyle(
                                    color: isActive
                                        ? colors.accent
                                        : colors.inkMuted,
                                    fontSize: 9,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: 1.2,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            a.quote,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: colors.ink, fontSize: 12),
                          ),
                          if (a.note?.isNotEmpty == true) ...[
                            const SizedBox(height: 4),
                            Text(
                              a.note!,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.inkSoft,
                                fontSize: 11,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    return NotificationListener<SizeChangedLayoutNotification>(
      onNotification: _follow.handleSizeChangedLayoutNotification,
      child: SizeChangedLayoutNotifier(
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: _follow.handleScrollMetricsNotification,
          child: list,
        ),
      ),
    );
  }
}


