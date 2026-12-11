part of 'reader_screen.dart';

String get _paragraphMenuHint => isDesktop
    ? 'Right-click a paragraph or hover over it and click ⋯'
    : 'Press and hold a paragraph';

extension _ReaderPageBookmarks on _ReaderScreenState {
  void _schedulePageBookmarkRefresh() {
    if (!_chromeShown || _pageBookmarkRefreshScheduled) return;
    _pageBookmarkRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pageBookmarkRefreshScheduled = false;
      if (!mounted || !_chromeShown) return;
      _refreshPageBookmarkLocators();
    });
  }

  void _refreshPageBookmarkLocators() {
    final locators = _visibleBookmarkLocators();
    if (!listEquals(locators, _pageBookmarkLocators.value)) {
      _pageBookmarkLocators.value = locators;
    }
  }

  List<ReaderBookmarkLocator> _visibleBookmarkLocators() {
    if (_book.segments.isEmpty) return const [];

    if (_scrollMode) {
      final viewport = _scrollViewportBox();
      if (viewport == null) return const [];
      final data = _scrollDataForSegment(_segmentIndex);
      if (data.isCover) return const [];
      return scrollBookmarkLocators(
        segmentId: data.segmentId,
        paragraphs: _scrollBookmarkBounds(viewport, data),
        viewportHeight: _scrollState.usableViewportHeight,
      );
    }

    final first = _alignSpreadPage(_pageController.page);
    final last = _spreadMode ? first + 1 : first;
    final leaves = <({String segmentId, ReaderPage page})>[];
    for (
      var index = math.max(0, first);
      index <= last && index < _totalPages;
      index++
    ) {
      final location = _locationForGlobalPage(index);
      final pages = _activeSegmentPages[location.seg];
      if (pages == null || location.page >= pages.length) continue;
      if (location.page == 0 &&
          _chapterOpeningForSegment(location.seg).isCover) {
        continue;
      }
      leaves.add((
        segmentId: _book.segments[location.seg].id,
        page: pages[location.page],
      ));
    }
    return pageBookmarkLocators(leaves);
  }

  Iterable<({int paragraphIndex, double top, double bottom})>
  _scrollBookmarkBounds(RenderBox viewport, _ScrollSegmentData data) sync* {
    for (final bodyIndex in _scrollState.paragraphRegistry.bodyIndices) {
      if (bodyIndex >= data.bodyParagraphs.length) continue;
      final bounds = _mountedParagraphBounds(
        bodyIndex,
        viewport,
        textOnly: true,
      );
      if (bounds == null) continue;
      yield (
        paragraphIndex: data.bodyParagraphs[bodyIndex].paragraphIndex,
        top: bounds.top,
        bottom: bounds.bottom,
      );
    }
  }

  Future<Annotation> _addParagraphBookmark(
    String segmentId,
    int paragraphIndex,
    String quote,
  ) {
    final now = DateTime.now().toUtc();
    return _annotations.add(
      Annotation(
        id: now.microsecondsSinceEpoch.toRadixString(36),
        segmentId: segmentId,
        paragraphIndex: paragraphIndex,
        kind: AnnotationKind.bookmark,
        quote: quote,
        createdAt: now,
      ),
    );
  }

  Future<void> _togglePageBookmark() async {
    final locators = _visibleBookmarkLocators();
    if (locators.isEmpty || !_annotations.isLoaded) return;
    bool counts(Annotation annotation) =>
        bookmarkCountsOnPage(annotation, locators);
    try {
      if (_annotations.items.any(counts)) {
        await _annotations.removeWhere(counts);
        return;
      }
      final target = locators.first;
      final segmentIndex = _segmentIndexById[target.segmentId];
      if (segmentIndex == null) return;
      final paragraphs = _paragraphsForSegment(_book.segments[segmentIndex]);
      if (target.paragraphIndex >= paragraphs.length) return;
      await _addParagraphBookmark(
        target.segmentId,
        target.paragraphIndex,
        paragraphs[target.paragraphIndex].text,
      );
    } catch (error, stackTrace) {
      developer.log(
        'Could not save bookmark changes',
        error: error,
        stackTrace: stackTrace,
      );
      if (!mounted) return;
      final palette = resolveCurrentReaderPalette(context);
      ScaffoldMessenger.of(context).showSnackBar(
        buildReaderSnackBar(
          palette: palette,
          message: 'Could not save bookmark changes.',
        ),
      );
    }
  }
}
