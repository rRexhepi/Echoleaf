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
enum ReaderSidebarTab { chapters, bookmarks, notes }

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
                colors: colors,
                isSelected: t == currentTab,
                onTap: () => onTab(t),
              ),
            ),
          const Spacer(),
          _RailButton(
            icon: Icons.settings_outlined,
            colors: colors,
            isSelected: false,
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
  final bool isSelected;
  final VoidCallback onTap;
  final InkAndEchoColors colors;
  const _RailButton({
    required this.icon,
    required this.isSelected,
    required this.onTap,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: isSelected
                ? colors.accent.withValues(alpha: 0.14)
                : Colors.transparent,
          ),
          child: Icon(
            icon,
            size: 18,
            color: isSelected ? colors.accent : colors.inkMuted,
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
                      emptyLabel:
                          'Long-press a paragraph to bookmark or highlight it.',
                      onExport: onExportAnnotations,
                      onImport: onImportAnnotations,
                      activeAudioLocation: activeAudioLocation,
                      paragraphsForSegment: paragraphsForSegment,
                    );
                  case ReaderSidebarTab.notes:
                    return _SidebarAnnotationPane(
                      annotations: annotations.items
                          .where((a) => a.kind == AnnotationKind.note)
                          .toList(),
                      hasAnyAnnotations: annotations.items.isNotEmpty,
                      book: book,
                      onJumpTo: onJumpToAnnotation,
                      colors: colors,
                      emptyLabel: 'Long-press a paragraph to add a note.',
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

  String _labelFor(ReaderSidebarTab t) {
    switch (t) {
      case ReaderSidebarTab.chapters:
        return 'Chapters';
      case ReaderSidebarTab.bookmarks:
        return 'Bookmarks';
      case ReaderSidebarTab.notes:
        return 'Notes';
    }
  }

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
                  _labelFor(t),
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
  final ScrollController _scrollController = ScrollController();
  final Map<int, GlobalKey> _itemKeys = {};
  int? _lastFollowedIndex;
  bool _userScrolling = false;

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
    if (nextIdx != _lastFollowedIndex) {
      setState(() {});
      _scheduleScrollTo(nextIdx);
    }
  }

  void _scheduleInitialFollow(int index) {
    if (index < 0 || index >= widget.book.segments.length) return;
    double? lowerOffset;
    double? upperOffset;
    var probes = 0;

    void probe(Duration _) {
      if (!mounted ||
          _userScrolling ||
          _resolveActiveIndex() != index ||
          !_scrollController.hasClients ||
          !_scrollController.position.hasContentDimensions ||
          ++probes > 24) {
        return;
      }

      final row = _itemKeys[index]?.currentContext;
      if (row != null) {
        Scrollable.ensureVisible(
          row,
          alignment: 0.3,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
        return;
      }

      final position = _scrollController.position;
      final pixels = position.pixels;
      void jumpAndProbe(double offset) {
        final next = offset.clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((next - pixels).abs() <= 0.5) return;
        _scrollController.jumpTo(next);
        WidgetsBinding.instance.addPostFrameCallback(probe);
      }

      // Use the approximate row height only for the first jump.
      if (probes == 1) {
        final estimate = (index * 44.0).clamp(
          position.minScrollExtent,
          position.maxScrollExtent,
        );
        if ((estimate - pixels).abs() > 0.5) {
          jumpAndProbe(estimate);
          return;
        }
      }

      // Lazy rows become available after each jump. Narrow the search in
      // pixels using their indices, since row heights can vary.
      var first = widget.book.segments.length;
      var last = -1;
      for (final entry in _itemKeys.entries) {
        if (entry.value.currentContext == null) continue;
        first = math.min(first, entry.key);
        last = math.max(last, entry.key);
      }
      if (last < 0) return;
      if (index < first) {
        upperOffset = pixels;
      } else if (index > last) {
        lowerOffset = pixels;
      } else {
        return;
      }

      final upper = upperOffset;
      final lower = lowerOffset ?? position.minScrollExtent;
      jumpAndProbe(
        upper == null ? position.maxScrollExtent : (lower + upper) / 2,
      );
    }

    WidgetsBinding.instance.addPostFrameCallback(probe);
  }

  void _scheduleScrollTo(int index) {
    if (_userScrolling || index < 0 || index >= widget.book.segments.length) {
      return;
    }
    _lastFollowedIndex = index;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrolling || !_scrollController.hasClients) return;
      final itemCtx = _itemKeys[index]?.currentContext;
      if (itemCtx != null) {
        Scrollable.ensureVisible(
          itemCtx,
          alignment: 0.3,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
        return;
      }
      final estimatedOffset = (index * 44.0).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(estimatedOffset);
    });
  }

  @override
  void initState() {
    super.initState();
    widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
    final activeIndex = _resolveActiveIndex();
    _lastFollowedIndex = activeIndex;
    _scheduleInitialFollow(activeIndex);
  }

  @override
  void didUpdateWidget(covariant _ChapterList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeAudioLocation != widget.activeAudioLocation) {
      oldWidget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
      widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
    }
    final activeIdx = _resolveActiveIndex();
    if (activeIdx != _lastFollowedIndex) {
      _scheduleScrollTo(activeIdx);
    }
  }

  @override
  void dispose() {
    widget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeIdx = _resolveActiveIndex();
    final colors = widget.colors;
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is ScrollStartNotification && n.dragDetails != null) {
          _userScrolling = true;
        } else if (n is ScrollEndNotification) {
          _userScrolling = false;
        }
        return false;
      },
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
  }
}

class _SidebarAnnotationPane extends StatefulWidget {
  final List<Annotation> annotations;
  final bool hasAnyAnnotations;
  final StoredBook book;
  final ValueChanged<Annotation> onJumpTo;
  final String emptyLabel;
  final InkAndEchoColors colors;
  final Future<String?> Function()? onExport;
  final Future<String?> Function()? onImport;
  final ValueListenable<({String segmentId, int wordIndex})?>? activeAudioLocation;
  final List<SegmentParagraph> Function(TextSegment segment)? paragraphsForSegment;

  const _SidebarAnnotationPane({
    required this.annotations,
    required this.hasAnyAnnotations,
    required this.book,
    required this.onJumpTo,
    required this.emptyLabel,
    required this.colors,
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
            annotations: widget.annotations,
            book: widget.book,
            onJumpTo: widget.onJumpTo,
            emptyLabel: widget.emptyLabel,
            colors: colors,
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
  final ValueListenable<({String segmentId, int wordIndex})?>? activeAudioLocation;
  final List<SegmentParagraph> Function(TextSegment segment)? paragraphsForSegment;

  const _AnnotationList({
    required this.annotations,
    required this.book,
    required this.onJumpTo,
    required this.emptyLabel,
    required this.colors,
    this.activeAudioLocation,
    this.paragraphsForSegment,
  });

  @override
  State<_AnnotationList> createState() => _AnnotationListState();
}

class _AnnotationListState extends State<_AnnotationList> {
  final ScrollController _scrollController = ScrollController();
  final Map<String, GlobalKey> _itemKeys = {};
  String? _lastFollowedId;
  bool _userScrolling = false;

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
    final sorted = [...widget.annotations]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final activeId = _resolveActiveAnnotationId(sorted);
    if (activeId != _lastFollowedId) {
      setState(() {});
      if (activeId != null) {
        final idx = sorted.indexWhere((a) => a.id == activeId);
        if (idx >= 0) _scheduleScrollTo(activeId, idx);
      } else {
        _lastFollowedId = null;
      }
    }
  }

  void _scheduleScrollTo(String id, int index) {
    if (_userScrolling) return;
    _lastFollowedId = id;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _userScrolling || !_scrollController.hasClients) return;
      final itemCtx = _itemKeys[id]?.currentContext;
      if (itemCtx != null) {
        Scrollable.ensureVisible(
          itemCtx,
          alignment: 0.3,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
        return;
      }
      final estimatedOffset = (index * 72.0).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      _scrollController.jumpTo(estimatedOffset);
    });
  }

  @override
  void initState() {
    super.initState();
    widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
  }

  @override
  void didUpdateWidget(covariant _AnnotationList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeAudioLocation != widget.activeAudioLocation) {
      oldWidget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
      widget.activeAudioLocation?.addListener(_onAudioLocationChanged);
    }
  }

  @override
  void dispose() {
    widget.activeAudioLocation?.removeListener(_onAudioLocationChanged);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = widget.colors;
    if (widget.annotations.isEmpty) {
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
    final sorted = [...widget.annotations]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final activeId = _resolveActiveAnnotationId(sorted);

    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n is ScrollStartNotification && n.dragDetails != null) {
          _userScrolling = true;
        } else if (n is ScrollEndNotification) {
          _userScrolling = false;
        }
        return false;
      },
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
                          Text(
                            segTitle.toUpperCase(),
                            style: TextStyle(
                              color: isActive ? colors.accent : colors.inkMuted,
                              fontSize: 9,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.2,
                            ),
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
  }
}


