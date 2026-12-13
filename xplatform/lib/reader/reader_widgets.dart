// part-of header
part of 'reader_screen.dart';

// Shared page, row, and note layout constants.
// Both `_ReaderPageMetrics` (measurement) and `_PageView`/`_ParagraphRow`
// (rendering) read these constants so measured breaks match drawn heights.
const _kParagraphSpacing = 14.0;
const _kParagraphMenuIconSize = 18.0;
const _kNoteTopSpacing = 6.0;
const _kNotePadding = EdgeInsets.fromLTRB(10, 6, 10, 8);
const _kNoteBorderWidth = 2.0;
const _kLayoutRoundingGuard = 0.5;

/// The most a full fold-spread leaf adds under each paragraph to end at its
/// last whole line (brief 40 C17b).
const double kSpreadMaxGapStretch = 8.0;

/// Logical pixel thickness of the read-along sentence underline (`mockup.html`).
const double kReadAlongSentenceUnderlineWidth = 2.0;

ReaderPalette _defaultReaderPalette(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
        ? ReaderPalette.dark
        : ReaderPalette.paper;

const _kBodyTextStyle = TextStyle(
  fontSize: _kBodyFontSize,
  height: _kBodyLineHeight,
);
const _kNoteTextStyle = TextStyle(
  fontSize: 13,
  fontStyle: FontStyle.italic,
);

TextStyle _resolveEffectiveTextStyle(
  BuildContext context,
  TextStyle baseStyle, {
  bool stripColor = false,
}) {
  var style = DefaultTextStyle.of(context).style.merge(baseStyle);
  if (MediaQuery.boldTextOf(context)) {
    style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
  }
  if (stripColor) {
    style = style.copyWith(
      color: const Color(0xFF000000),
      decorationColor: const Color(0xFF000000),
    );
  }
  return style;
}

/// Chunk-local range highlight projected from paragraph-relative coordinates.
typedef _ResolvedRangeHighlight = ({
  int start,
  int end,
  HighlightColor color,
});

/// Resolved annotation display state for one rendered paragraph chunk.
class _ResolvedChunkAnnotations {
  final Annotation? wholeHighlight;
  final List<_ResolvedRangeHighlight> rangeHighlights;
  final bool hasBookmark;
  final Annotation? note;

  const _ResolvedChunkAnnotations({
    this.wholeHighlight,
    this.rangeHighlights = const [],
    this.hasBookmark = false,
    this.note,
  });

  static const empty = _ResolvedChunkAnnotations();
}

bool _annotationPrefixMatch(String a, String b) {
  final n = math.min(math.min(a.length, b.length), 40);
  if (n == 0) return false;
  return a.substring(0, n) == b.substring(0, n);
}

bool _matchesRangeDirect(Annotation a, String paragraphText) {
  final start = a.quoteStart;
  final end = a.quoteEnd;
  if (start == null || end == null) return false;
  return start >= 0 &&
      end <= paragraphText.length &&
      start < end &&
      paragraphText.substring(start, end) == a.quote;
}

bool _matchesWholeDirect(Annotation a, String paragraphText) {
  if (a.quote.isEmpty || paragraphText.isEmpty) return false;
  return a.quote == paragraphText ||
      _annotationPrefixMatch(a.quote, paragraphText) ||
      paragraphText.contains(a.quote);
}

/// Resolves a range annotation [a] to paragraph-relative `[start, end)` inside
/// `allParagraphs[paragraphIndex]`, or `null` if it does not belong there.
///
/// New annotations store paragraph-relative offsets and match directly. Older
/// v0.2.0 chunk-relative ranges recover when `a.quote` has an unambiguous hit.
({int start, int end})? _resolveRangeSpanInParagraph(
  Annotation a,
  int paragraphIndex,
  List<SegmentParagraph> allParagraphs,
) {
  if (!a.isRange || paragraphIndex < 0 || paragraphIndex >= allParagraphs.length) {
    return null;
  }
  final paraText = allParagraphs[paragraphIndex].text;
  if (a.paragraphIndex == paragraphIndex && _matchesRangeDirect(a, paraText)) {
    return (start: a.quoteStart!, end: a.quoteEnd!);
  }
  // If `a` already matches its recorded owner paragraph directly, do not steal
  // it onto a different paragraph.
  if (a.paragraphIndex >= 0 &&
      a.paragraphIndex < allParagraphs.length &&
      _matchesRangeDirect(a, allParagraphs[a.paragraphIndex].text)) {
    return null;
  }
  // Legacy chunk-relative range recovery: require a unique occurrence inside
  // `paraText`, and either matching `paragraphIndex` or a unique paragraph hit
  // across the segment.
  if (a.quote.isEmpty) return null;
  final first = paraText.indexOf(a.quote);
  if (first < 0) return null;
  if (paraText.indexOf(a.quote, first + 1) >= 0) return null;

  if (a.paragraphIndex == paragraphIndex) {
    return (start: first, end: first + a.quote.length);
  }
  for (var i = 0; i < allParagraphs.length; i++) {
    if (i == paragraphIndex) continue;
    if (allParagraphs[i].text.contains(a.quote)) return null;
  }
  return (start: first, end: first + a.quote.length);
}

/// Whether whole-paragraph annotation [a] belongs to
/// `allParagraphs[paragraphIndex]`.
bool _wholeAnnotationBelongsToParagraph(
  Annotation a,
  int paragraphIndex,
  List<SegmentParagraph> allParagraphs,
) {
  if (a.isRange || paragraphIndex < 0 || paragraphIndex >= allParagraphs.length) {
    return false;
  }
  final paraText = allParagraphs[paragraphIndex].text;
  if (a.paragraphIndex == paragraphIndex && _matchesWholeDirect(a, paraText)) {
    return true;
  }
  if (a.paragraphIndex >= 0 &&
      a.paragraphIndex < allParagraphs.length &&
      _matchesWholeDirect(a, allParagraphs[a.paragraphIndex].text)) {
    return false;
  }
  if (!_matchesWholeDirect(a, paraText)) return false;
  // Legacy tail-chunk / off-by-one paragraph index recovery: require a unique
  // matching paragraph in the segment.
  for (var i = 0; i < allParagraphs.length; i++) {
    if (i == paragraphIndex) continue;
    if (_matchesWholeDirect(a, allParagraphs[i].text)) return false;
  }
  return true;
}

/// Whether bookmark [a] belongs to `allParagraphs[paragraphIndex]`.
///
/// Matches the header button and spread ribbon (`bookmarkCountsOnPage`) by
/// paragraph locator so bookmarks with whitespace-collapsed quotes or range
/// offsets (as imported from the other platform) still appear in the
/// paragraph menu and margin mark, while keeping legacy out-of-range
/// paragraph-index recovery.
bool _bookmarkBelongsToParagraph(
  Annotation a,
  int paragraphIndex,
  List<SegmentParagraph> allParagraphs,
) {
  if (a.kind != AnnotationKind.bookmark ||
      paragraphIndex < 0 ||
      paragraphIndex >= allParagraphs.length) {
    return false;
  }
  if (a.paragraphIndex == paragraphIndex) return true;
  if (a.paragraphIndex >= 0 && a.paragraphIndex < allParagraphs.length) {
    return false;
  }
  return _wholeAnnotationBelongsToParagraph(a, paragraphIndex, allParagraphs);
}

/// Annotations addressable from the `...` menu on a rendered chunk of source
/// paragraph [paragraphIndex]: includes all bookmarks and whole-paragraph
/// marks for that paragraph plus any range marks whose resolved paragraph span
/// overlaps `[chunkCharOffset, chunkCharOffset + chunkLength)`.
List<Annotation> _annotationsForChunkMenu(
  AnnotationStore annotations,
  String segmentId,
  int paragraphIndex,
  int chunkCharOffset,
  int chunkLength,
  List<SegmentParagraph> allParagraphs,
) {
  final segMarks = annotations.forSegment(segmentId);
  if (segMarks.isEmpty ||
      paragraphIndex < 0 ||
      paragraphIndex >= allParagraphs.length) {
    return const [];
  }
  final chunkEnd = chunkCharOffset + chunkLength;
  final out = <Annotation>[];
  for (final a in segMarks) {
    if (a.kind == AnnotationKind.bookmark) {
      if (_bookmarkBelongsToParagraph(a, paragraphIndex, allParagraphs)) {
        out.add(a);
      }
    } else if (a.isRange) {
      final span =
          _resolveRangeSpanInParagraph(a, paragraphIndex, allParagraphs);
      if (span != null && span.start < chunkEnd && span.end > chunkCharOffset) {
        out.add(a);
      }
    } else if (_wholeAnnotationBelongsToParagraph(
        a, paragraphIndex, allParagraphs)) {
      out.add(a);
    }
  }
  return out;
}

/// Projects paragraph-level annotations onto a rendered chunk starting at
/// [chunkCharOffset] with length [chunkLength]. Shared by both `_PageView`
/// (rendering) and `_ReaderPageMetrics` (inline note height measurement).
_ResolvedChunkAnnotations _resolveAnnotationsForChunk(
  AnnotationStore annotations,
  String segmentId,
  int paragraphIndex,
  int chunkCharOffset,
  int chunkLength,
  List<SegmentParagraph> allParagraphs,
) {
  final segMarks = annotations.forSegment(segmentId);
  if (segMarks.isEmpty ||
      paragraphIndex < 0 ||
      paragraphIndex >= allParagraphs.length) {
    return _ResolvedChunkAnnotations.empty;
  }
  final isHeadChunk = chunkCharOffset == 0;
  final chunkEnd = chunkCharOffset + chunkLength;

  Annotation? wholeHighlight;
  final rangeHighlights = <_ResolvedRangeHighlight>[];
  var hasBookmark = false;
  Annotation? note;

  for (final a in segMarks) {
    if (a.kind == AnnotationKind.bookmark) {
      if (isHeadChunk &&
          _bookmarkBelongsToParagraph(a, paragraphIndex, allParagraphs)) {
        hasBookmark = true;
      }
    } else if (a.isRange) {
      final span = _resolveRangeSpanInParagraph(a, paragraphIndex, allParagraphs);
      if (span == null) continue;
      if (a.kind == AnnotationKind.highlight) {
        final localStart = math.max(span.start, chunkCharOffset) - chunkCharOffset;
        final localEnd = math.min(span.end, chunkEnd) - chunkCharOffset;
        if (localStart < localEnd) {
          rangeHighlights.add((
            start: localStart,
            end: localEnd,
            color: a.color,
          ));
        }
      } else if (a.kind == AnnotationKind.note &&
          a.note?.isNotEmpty == true &&
          note == null) {
        // Render a range note once, beneath the chunk containing its start.
        if (span.start >= chunkCharOffset && span.start < chunkEnd) {
          note = a;
        }
      }
    } else {
      if (!_wholeAnnotationBelongsToParagraph(a, paragraphIndex, allParagraphs)) {
        continue;
      }
      if (a.kind == AnnotationKind.highlight) {
        wholeHighlight ??= a;
      } else if (a.kind == AnnotationKind.note &&
          a.note?.isNotEmpty == true &&
          isHeadChunk &&
          note == null) {
        note = a;
      }
    }
  }

  return _ResolvedChunkAnnotations(
    wholeHighlight: wholeHighlight,
    rangeHighlights: rangeHighlights,
    hasBookmark: hasBookmark,
    note: note,
  );
}

/// Cheap pre-measurement layout inputs compared before constructing
/// `_ReaderPageMetrics` (avoiding TextPainter allocations and TextStyle merges
/// on rebuilds that do not change geometry or typography). Theme colors are
/// intentionally excluded so theme switches never invalidate pagination cache.
class _ReaderLayoutInputs {
  final int flooredWidth;
  final int flooredHeight;
  final int ceiledBottomReservedInset;
  final int screenWidth;
  final int screenHeight;
  final bool isMobilePlatform;
  final bool compact;
  final ReaderFont font;
  final double fontSize;
  final double lineSpacing;
  final ReaderMargins margins;
  final ReaderTwoPagesMode twoPagesMode;
  final bool isTabletop;
  final List<FoldFeature> verticalFolds;
  final bool justify;
  final bool indent;
  final bool dropCap;
  final TextStyle defaultTextStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;
  final TextHeightBehavior? textHeightBehavior;
  final bool boldText;

  const _ReaderLayoutInputs({
    required this.flooredWidth,
    required this.flooredHeight,
    required this.ceiledBottomReservedInset,
    required this.screenWidth,
    required this.screenHeight,
    required this.isMobilePlatform,
    required this.compact,
    required this.font,
    required this.fontSize,
    required this.lineSpacing,
    required this.margins,
    required this.twoPagesMode,
    required this.isTabletop,
    required this.verticalFolds,
    required this.justify,
    required this.indent,
    required this.dropCap,
    required this.defaultTextStyle,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
    required this.textHeightBehavior,
    required this.boldText,
  });

  factory _ReaderLayoutInputs.fromContext({
    required BuildContext context,
    required double viewportWidth,
    required double viewportHeight,
    double bottomReservedInset = 0.0,
    required Size screenSize,
    required bool isMobilePlatform,
    required bool compact,
    required ReaderSettings settings,
    bool isTabletop = false,
    List<FoldFeature> verticalFolds = const [],
  }) {
    final flooredHeight = viewportHeight.floor();
    final ceiledInset = bottomReservedInset.isFinite && bottomReservedInset > 0
        ? math.min(bottomReservedInset.ceil(), math.max(0, flooredHeight))
        : 0;
    return _ReaderLayoutInputs(
      flooredWidth: viewportWidth.floor(),
      flooredHeight: flooredHeight,
      ceiledBottomReservedInset: ceiledInset,
      screenWidth: screenSize.width.floor(),
      screenHeight: screenSize.height.floor(),
      isMobilePlatform: isMobilePlatform,
      compact: compact,
      font: settings.font,
      fontSize: settings.fontSize(compact: compact),
      lineSpacing: settings.lineSpacing,
      margins: settings.margins,
      twoPagesMode: settings.twoPages,
      isTabletop: isTabletop,
      verticalFolds: verticalFolds,
      justify: settings.justify,
      indent: settings.indent,
      dropCap: settings.dropCap,
      defaultTextStyle: DefaultTextStyle.of(context).style,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      textHeightBehavior: DefaultTextHeightBehavior.maybeOf(context),
      boldText: MediaQuery.boldTextOf(context),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _ReaderLayoutInputs &&
      other.flooredWidth == flooredWidth &&
      other.flooredHeight == flooredHeight &&
      other.ceiledBottomReservedInset == ceiledBottomReservedInset &&
      other.screenWidth == screenWidth &&
      other.screenHeight == screenHeight &&
      other.isMobilePlatform == isMobilePlatform &&
      other.compact == compact &&
      other.font == font &&
      other.fontSize == fontSize &&
      other.lineSpacing == lineSpacing &&
      other.margins == margins &&
      other.twoPagesMode == twoPagesMode &&
      other.isTabletop == isTabletop &&
      listEquals(other.verticalFolds, verticalFolds) &&
      other.justify == justify &&
      other.indent == indent &&
      other.dropCap == dropCap &&
      other.defaultTextStyle == defaultTextStyle &&
      other.textDirection == textDirection &&
      other.textScaler == textScaler &&
      other.locale == locale &&
      other.textHeightBehavior == textHeightBehavior &&
      other.boldText == boldText;

  @override
  int get hashCode => Object.hashAll([
    flooredWidth,
    flooredHeight,
    ceiledBottomReservedInset,
    screenWidth,
    screenHeight,
    isMobilePlatform,
    compact,
    font,
    fontSize,
    lineSpacing,
    margins,
    twoPagesMode,
    isTabletop,
    Object.hashAll(verticalFolds),
    justify,
    indent,
    dropCap,
    defaultTextStyle,
    textDirection,
    textScaler,
    locale,
    textHeightBehavior,
    boldText,
  ]);
}

/// Immutable measured geometry + typography snapshot derived synchronously from
/// the post-rail reader page area `LayoutBuilder` (after reserving
/// `_kReaderProgressHeight`) and ambient `BuildContext` BEFORE building
/// `CurlPageView`. Floors viewport dimensions to whole logical pixels so
/// sub-pixel jitter never misses cache or underestimates height.
class _ReaderPageMetrics {
  final int viewportWidth;
  final int viewportHeight;
  final double bottomReservedInset;
  final bool spread;

  /// A two-page spread on an Android hinge or fold, as the Duo's: its leaves
  /// even their insets (C17) and take the spread pagination rules (C17b).
  final bool foldSpread;
  final bool compact;
  final double leafWidth;
  final double leafHeight;
  final double horizontalPadding;
  final double leftPadding;
  final double rightPadding;
  final SpreadLeafLayout? spreadLayout;
  final List<FoldFeature> verticalFolds;
  final double topPadding;
  final double bottomPadding;
  final double contentWidth;
  final double contentHeight;
  final double rowBoxWidth;
  final double availableHeight;
  final double avgCharWidth;
  final double lineUnit;
  final double paragraphSpacing;
  final bool justify;
  final bool indent;
  final bool dropCap;
  final TextStyle bodyStyle;
  final TextStyle openingTitleStyle;
  final TextStyle openingBylineStyle;
  final TextStyle effectiveBodyStyle;
  final TextStyle effectiveKickerStyle;
  final TextStyle effectiveOpeningTitleStyle;
  final TextStyle effectiveBylineStyle;
  final TextStyle effectiveOrnamentStyle;
  final TextStyle effectiveNoteStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;
  final TextHeightBehavior? textHeightBehavior;
  final bool boldText;

  const _ReaderPageMetrics._({
    required this.viewportWidth,
    required this.viewportHeight,
    required this.bottomReservedInset,
    required this.spread,
    required this.foldSpread,
    required this.compact,
    required this.leafWidth,
    required this.leafHeight,
    required this.horizontalPadding,
    required this.leftPadding,
    required this.rightPadding,
    required this.spreadLayout,
    required this.verticalFolds,
    required this.topPadding,
    required this.bottomPadding,
    required this.contentWidth,
    required this.contentHeight,
    required this.rowBoxWidth,
    required this.availableHeight,
    required this.avgCharWidth,
    required this.lineUnit,
    required this.paragraphSpacing,
    required this.justify,
    required this.indent,
    required this.dropCap,
    required this.bodyStyle,
    required this.openingTitleStyle,
    required this.openingBylineStyle,
    required this.effectiveBodyStyle,
    required this.effectiveKickerStyle,
    required this.effectiveOpeningTitleStyle,
    required this.effectiveBylineStyle,
    required this.effectiveOrnamentStyle,
    required this.effectiveNoteStyle,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
    required this.textHeightBehavior,
    required this.boldText,
  });

  factory _ReaderPageMetrics.fromInputs({
    required BuildContext context,
    required _ReaderLayoutInputs inputs,
  }) {
    final bodyStyle = readerBodyTextStyle(
      fontFamily: inputs.font.family,
      fontSize: inputs.fontSize,
      lineSpacing: inputs.lineSpacing,
    );
    final openingTitleStyle = readerOpeningTitleTextStyle(
      fontFamily: inputs.font.family,
      bodyFontSize: inputs.fontSize,
    );
    final openingBylineStyle = readerOpeningBylineTextStyle(
      fontFamily: inputs.font.family,
      bodyFontSize: inputs.fontSize,
    );

    final effectiveBodyStyle = _resolveEffectiveTextStyle(
      context,
      bodyStyle,
      stripColor: true,
    );
    final effectiveKickerStyle = _resolveEffectiveTextStyle(
      context,
      kChapterKickerTextStyle,
      stripColor: true,
    );
    final effectiveOpeningTitleStyle = _resolveEffectiveTextStyle(
      context,
      openingTitleStyle,
      stripColor: true,
    );
    final effectiveBylineStyle = _resolveEffectiveTextStyle(
      context,
      openingBylineStyle,
      stripColor: true,
    );
    final effectiveOrnamentStyle = _resolveEffectiveTextStyle(
      context,
      kChapterOrnamentTextStyle,
      stripColor: true,
    );
    final effectiveNoteStyle = _resolveEffectiveTextStyle(
      context,
      _kNoteTextStyle,
      stripColor: true,
    );

    final vw = inputs.flooredWidth.toDouble();
    final vh = inputs.flooredHeight.toDouble();
    final bottomReservedInset = inputs.ceiledBottomReservedInset.toDouble();
    final avgCharWidth = measureAverageCharWidth(
      style: effectiveBodyStyle,
      textDirection: inputs.textDirection,
      textScaler: inputs.textScaler,
      locale: inputs.locale,
      textHeightBehavior: inputs.textHeightBehavior,
    );

    final spread = shouldUseSpread(
      viewportWidth: vw,
      viewportHeight: vh,
      screenSize: Size(
        inputs.screenWidth.toDouble(),
        inputs.screenHeight.toDouble(),
      ),
      isMobilePlatform: inputs.isMobilePlatform,
      marginFraction: inputs.margins.fraction,
      avgCharWidth: avgCharWidth,
      caretMargin: _CachedParagraphLayout._kRenderEditableCaretMargin,
      twoPagesMode: inputs.twoPagesMode,
      verticalFolds: inputs.verticalFolds,
      isTabletop: inputs.isTabletop,
    );

    final lineTp = _CachedParagraphLayout.createTextPainter(
      text: 'Ag',
      style: effectiveBodyStyle,
      textDirection: inputs.textDirection,
      textScaler: inputs.textScaler,
      locale: inputs.locale,
      textHeightBehavior: inputs.textHeightBehavior,
      boxWidth: double.infinity,
    );
    final lineUnit = lineTp.height;
    lineTp.dispose();

    // Only an Android spread with a hinge or fold, as the Duo's (C17).
    final foldSpread =
        spread && inputs.isMobilePlatform && inputs.verticalFolds.isNotEmpty;
    final column = computePageColumnGeometry(
      viewportWidth: vw,
      viewportHeight: vh,
      spread: spread,
      marginFraction: inputs.margins.fraction,
      avgCharWidth: avgCharWidth,
      caretMargin: _CachedParagraphLayout._kRenderEditableCaretMargin,
      bottomReservedInset: bottomReservedInset,
      verticalFolds: inputs.verticalFolds,
      equalSpreadInsets: foldSpread,
      capsuleTopGap: _kFloatingAudioTopGap,
      bodyLineHeight: lineUnit,
      layoutRoundingGuard: _kLayoutRoundingGuard,
    );


    // Global progress footer sits outside pageView (already subtracted by
    // ReaderShell), and `bottomReservedInset` reserves the measured floating
    // audio strip height inside both single-page and spread columns.
    final availableHeight = math.max(
      0.0,
      column.contentHeight - _kLayoutRoundingGuard,
    );
    final paragraphSpacing = readerParagraphSpacing(
      fontSize: inputs.fontSize,
      indent: inputs.indent,
    );

    return _ReaderPageMetrics._(
      viewportWidth: inputs.flooredWidth,
      viewportHeight: inputs.flooredHeight,
      bottomReservedInset: bottomReservedInset,
      spread: spread,
      foldSpread: foldSpread,
      compact: inputs.compact,
      leafWidth: column.leafWidth,
      leafHeight: column.leafHeight,
      horizontalPadding: column.horizontalPadding,
      leftPadding: column.leftPadding,
      rightPadding: column.rightPadding,
      spreadLayout: column.spreadLayout,
      verticalFolds: inputs.verticalFolds,
      topPadding: column.topPadding,
      bottomPadding: column.bottomPadding,
      contentWidth: column.contentWidth,
      contentHeight: column.contentHeight,
      rowBoxWidth: column.contentWidth,
      availableHeight: availableHeight,
      avgCharWidth: avgCharWidth,
      lineUnit: lineUnit,
      paragraphSpacing: paragraphSpacing,
      justify: inputs.justify,
      indent: inputs.indent,
      dropCap: inputs.dropCap,
      bodyStyle: bodyStyle,
      openingTitleStyle: openingTitleStyle,
      openingBylineStyle: openingBylineStyle,
      effectiveBodyStyle: effectiveBodyStyle,
      effectiveKickerStyle: effectiveKickerStyle,
      effectiveOpeningTitleStyle: effectiveOpeningTitleStyle,
      effectiveBylineStyle: effectiveBylineStyle,
      effectiveOrnamentStyle: effectiveOrnamentStyle,
      effectiveNoteStyle: effectiveNoteStyle,
      textDirection: inputs.textDirection,
      textScaler: inputs.textScaler,
      locale: inputs.locale,
      textHeightBehavior: inputs.textHeightBehavior,
      boldText: inputs.boldText,
    );
  }

  /// Measures the chapter opening header at the exact [contentWidth] using the
  /// identical styles rendered by `_ChapterOpeningHeader`.
  ChapterOpeningLayout openingLayoutFor(ChapterOpeningData opening) =>
      measureChapterOpening(
        opening: opening,
        contentWidth: contentWidth,
        availableHeight: availableHeight,
        lineUnit: lineUnit,
        effectiveKickerStyle: effectiveKickerStyle,
        effectiveTitleStyle: effectiveOpeningTitleStyle,
        effectiveBylineStyle: effectiveBylineStyle,
        effectiveOrnamentStyle: effectiveOrnamentStyle,
        textDirection: textDirection,
        textScaler: textScaler,
        locale: locale,
        textHeightBehavior: textHeightBehavior,
      );

  /// Returns the remaining vertical room for body paragraphs on page 0 below
  /// the chapter opening.
  double firstPageAvailableHeightFor(ChapterOpeningData opening) {
    final layout = openingLayoutFor(opening);
    return math.max(0.0, availableHeight - layout.totalHeight);
  }

  double paragraphSpacingFor(
    ChapterOpeningData opening, {
    int? paragraphIndex,
  }) {
    final fontSize = bodyStyle.fontSize ?? 18.0;
    if (paragraphIndex != null) {
      return readerParagraphSpacingAfter(
        opening: opening,
        paragraphIndex: paragraphIndex,
        fontSize: fontSize,
        baseSpacing: paragraphSpacing,
      );
    }
    return opening.usesStructuredFrontMatterLayout
        ? readerParagraphSpacing(fontSize: fontSize, indent: false)
        : paragraphSpacing;
  }

  double Function(int previousParagraphIndex)? spacingAfterParagraphFor(
    ChapterOpeningData opening,
  ) {
    if (opening.usesStructuredFrontMatterLayout ||
        opening.kind != ReaderSegmentKind.frontMatter ||
        opening.paragraphPresentations.isEmpty ||
        paragraphSpacing > 0.0) {
      return null;
    }
    return (prevIdx) => paragraphSpacingFor(opening, paragraphIndex: prevIdx);
  }

  MeasuredPageGeometry geometryForChapter(ChapterOpeningData opening) =>
      MeasuredPageGeometry(
        firstRowWidth: rowBoxWidth,
        bodyRowWidth: rowBoxWidth,
        availableHeight: availableHeight,
        firstPageAvailableHeight: firstPageAvailableHeightFor(opening),
        paragraphSpacing: paragraphSpacingFor(opening),
        spacingAfterParagraph: spacingAfterParagraphFor(opening),
        // C17b: on a fold spread a paragraph's first line may end a leaf,
        // its last line never starts one alone, and full leaves end level
        // at their last whole line.
        oneLineHeads: foldSpread,
        keepLastLines: foldSpread,
        maxGapStretch: foldSpread ? kSpreadMaxGapStretch : 0.0,
      );

  /// Measures one paragraph chunk at [boxWidth] using the shared
  /// `_ParagraphTypography` transform and `_CachedParagraphLayout`
  /// (`_kRenderEditableCaretMargin = 3.0`) so measured wrapping matches
  /// `_ParagraphRow` identically.
  double measureParagraphChunkHeight(
    String text,
    int paragraphIndex,
    int chunkCharOffset,
    double boxWidth,
    ChapterOpeningData opening,
  ) {
    final flags = paragraphDisplayFlags(
      paragraphIndex: paragraphIndex,
      chunkCharOffset: chunkCharOffset,
      opening: opening,
      settingsIndent: indent,
      settingsDropCap: dropCap,
    );
    final presentation = opening.presentationForParagraph(paragraphIndex);
    final effectiveJustify = opening.shouldJustifyParagraph(
      paragraphIndex,
      settingsJustify: justify,
    );
    final typography = _ParagraphTypography(
      text,
      style: effectiveBodyStyle,
      justify: effectiveJustify,
      indent: flags.indent,
      dropCap: flags.dropCap,
      dropCapColor: effectiveBodyStyle.color,
      presentation: presentation,
      chunkCharOffset: chunkCharOffset,
    );
    final tp = _CachedParagraphLayout.createTextPainter(
      span: typography.span,
      textAlign: typography.textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: boxWidth,
    );
    final height = tp.height;
    tp.dispose();
    return height;
  }

  /// Measures the extra vertical height of an inline note box rendered below
  /// a paragraph chunk using the exact same paragraph-coordinate resolution as
  /// `_PageView`, or `0.0` if no note renders on that chunk.
  double measureNoteExtraHeight(
    AnnotationStore annotations,
    String segmentId,
    int paragraphIndex,
    int chunkCharOffset,
    int chunkLength,
    List<SegmentParagraph> allParagraphs,
    double boxWidth,
  ) {
    final resolved = _resolveAnnotationsForChunk(
      annotations,
      segmentId,
      paragraphIndex,
      chunkCharOffset,
      chunkLength,
      allParagraphs,
    );
    final note = resolved.note;
    if (note == null) return 0.0;
    final noteMaxWidth = math.max(
      0.0,
      boxWidth - _kNoteBorderWidth - _kNotePadding.horizontal,
    );
    final tp = TextPainter(
      text: TextSpan(text: note.note!, style: effectiveNoteStyle),
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
    )..layout(maxWidth: noteMaxWidth);
    final h = _kNoteTopSpacing + _kNotePadding.vertical + tp.height;
    tp.dispose();
    return h;
  }

  ({double left, double right}) horizontalPaddingForSide(LeafSide side) {
    final layout = spreadLayout;
    if (spread && layout != null) {
      if (side == LeafSide.left) {
        return (
          left: layout.leftLeafLeftPadding,
          right: layout.leftLeafRightPadding,
        );
      }
      if (side == LeafSide.right) {
        return (
          left: layout.rightLeafLeftPadding,
          right: layout.rightLeafRightPadding,
        );
      }
    }
    return (left: leftPadding, right: rightPadding);
  }

  CurlSpreadGeometry? get curlSpreadGeometry {
    final layout = spreadLayout;
    if (!spread || layout == null) return null;
    return CurlSpreadGeometry(
      leftStart: layout.leftLeafStart,
      leftWidth: layout.leftLeafWidth,
      rightStart: layout.rightLeafStart,
      rightWidth: layout.rightLeafWidth,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _ReaderPageMetrics &&
      other.viewportWidth == viewportWidth &&
      other.viewportHeight == viewportHeight &&
      other.bottomReservedInset == bottomReservedInset &&
      other.spread == spread &&
      other.foldSpread == foldSpread &&
      other.horizontalPadding == horizontalPadding &&
      other.leftPadding == leftPadding &&
      other.rightPadding == rightPadding &&
      other.spreadLayout == spreadLayout &&
      listEquals(other.verticalFolds, verticalFolds) &&
      other.topPadding == topPadding &&
      other.bottomPadding == bottomPadding &&
      other.contentWidth == contentWidth &&
      other.availableHeight == availableHeight &&
      other.paragraphSpacing == paragraphSpacing &&
      other.justify == justify &&
      other.indent == indent &&
      other.dropCap == dropCap &&
      other.effectiveBodyStyle == effectiveBodyStyle &&
      other.effectiveKickerStyle == effectiveKickerStyle &&
      other.effectiveOpeningTitleStyle == effectiveOpeningTitleStyle &&
      other.effectiveBylineStyle == effectiveBylineStyle &&
      other.effectiveOrnamentStyle == effectiveOrnamentStyle &&
      other.effectiveNoteStyle == effectiveNoteStyle &&
      other.textDirection == textDirection &&
      other.textScaler == textScaler &&
      other.locale == locale &&
      other.textHeightBehavior == textHeightBehavior &&
      other.boldText == boldText;

  @override
  int get hashCode => Object.hashAll([
        viewportWidth,
        viewportHeight,
        bottomReservedInset,
        spread,
        foldSpread,
        horizontalPadding,
        leftPadding,
        rightPadding,
        spreadLayout,
        Object.hashAll(verticalFolds),
        topPadding,
        bottomPadding,
        contentWidth,
        availableHeight,
        paragraphSpacing,
        justify,
        indent,
        dropCap,
        effectiveBodyStyle,
        effectiveKickerStyle,
        effectiveOpeningTitleStyle,
        effectiveBylineStyle,
        effectiveOrnamentStyle,
        effectiveNoteStyle,
        textDirection,
        textScaler,
        locale,
        textHeightBehavior,
        boldText,
      ]);
}

typedef _ReadAlongRowKey = ({
  String segmentId,
  int startWordIndex,
  int wordCount,
});

class _RowReadAlongState {
  final int localStartWord;
  final int localEndWord;
  final ReadAlongMode mode;

  const _RowReadAlongState({
    required this.localStartWord,
    required this.localEndWord,
    required this.mode,
  });

  @override
  bool operator ==(Object other) =>
      other is _RowReadAlongState &&
      other.localStartWord == localStartWord &&
      other.localEndWord == localEndWord &&
      other.mode == mode;

  @override
  int get hashCode => Object.hash(localStartWord, localEndWord, mode);
}

class _RowNotifierEntry {
  final ValueNotifier<_RowReadAlongState?> notifier;
  int refCount = 1;
  _RowNotifierEntry(this.notifier);
}

/// Dispatches read-along highlight updates only to currently mounted paragraph
/// rows whose highlight state actually changed. Unaffected paragraphs, page
/// surfaces, and reader chrome never rebuild on audio ticks.
class _ReadAlongHighlightController {
  final Map<_ReadAlongRowKey, _RowNotifierEntry> _entries = {};
  final Set<_ReadAlongRowKey> _highlightedKeys = {};

  String? _segmentId;
  int? _startWordIndex;
  int? _endWordIndex;
  ReadAlongMode _mode = ReadAlongMode.off;
  bool _disposed = false;

  ValueListenable<_RowReadAlongState?> acquire(_ReadAlongRowKey key) {
    final existing = _entries[key];
    if (existing != null) {
      existing.refCount++;
      return existing.notifier;
    }
    final initial = _stateForRow(key);
    final entry = _RowNotifierEntry(ValueNotifier<_RowReadAlongState?>(initial));
    _entries[key] = entry;
    if (initial != null) {
      _highlightedKeys.add(key);
    }
    return entry.notifier;
  }

  void release(_ReadAlongRowKey key) {
    final existing = _entries[key];
    if (existing == null) return;
    existing.refCount--;
    if (existing.refCount <= 0) {
      _entries.remove(key);
      _highlightedKeys.remove(key);
      existing.notifier.dispose();
    }
  }

  void update(ReadAlongHighlight? highlight, ReadAlongMode mode) {
    if (_disposed) return;
    final nextSeg =
        (mode == ReadAlongMode.off || highlight == null) ? null : highlight.segmentId;
    final nextStart = nextSeg == null ? null : highlight!.startWordIndex;
    final nextEnd = nextSeg == null ? null : highlight!.endWordIndex;
    final nextMode = nextSeg == null ? ReadAlongMode.off : mode;

    if (nextSeg == _segmentId &&
        nextStart == _startWordIndex &&
        nextEnd == _endWordIndex &&
        nextMode == _mode) {
      return;
    }

    _segmentId = nextSeg;
    _startWordIndex = nextStart;
    _endWordIndex = nextEnd;
    _mode = nextMode;

    final affected = <_ReadAlongRowKey>{..._highlightedKeys};
    if (nextSeg != null && nextStart != null && nextEnd != null) {
      for (final key in _entries.keys) {
        if (key.segmentId != nextSeg || key.wordCount <= 0) continue;
        final rowEnd = key.startWordIndex + key.wordCount - 1;
        if (rowEnd >= nextStart && key.startWordIndex <= nextEnd) {
          affected.add(key);
        }
      }
    }

    for (final key in affected) {
      final entry = _entries[key];
      if (entry == null) {
        _highlightedKeys.remove(key);
        continue;
      }
      final nextState = _stateForRow(key);
      if (nextState == null) {
        _highlightedKeys.remove(key);
      } else {
        _highlightedKeys.add(key);
      }
      entry.notifier.value = nextState;
    }
  }

  _RowReadAlongState? _stateForRow(_ReadAlongRowKey key) {
    final seg = _segmentId;
    final hlStart = _startWordIndex;
    final hlEnd = _endWordIndex;
    if (seg == null ||
        hlStart == null ||
        hlEnd == null ||
        _mode == ReadAlongMode.off ||
        key.segmentId != seg ||
        key.wordCount <= 0) {
      return null;
    }
    final rowEnd = key.startWordIndex + key.wordCount - 1;
    final overlapStart = math.max(hlStart, key.startWordIndex);
    final overlapEnd = math.min(hlEnd, rowEnd);
    if (overlapStart > overlapEnd) return null;
    return _RowReadAlongState(
      localStartWord: overlapStart - key.startWordIndex,
      localEndWord: overlapEnd - key.startWordIndex,
      mode: _mode,
    );
  }

  /// Stops further updates during parent teardown; individual row notifiers
  /// dispose as each mounted row's `dispose` calls [release].
  void markDisposed() {
    _disposed = true;
    _segmentId = null;
    _startWordIndex = null;
    _endWordIndex = null;
    _mode = ReadAlongMode.off;
  }
}

/// Soft spine gutter painted on the inner edge of spread leaves so facing
/// pages read like an open book on full-bleed paper without adding borders.
class _SpreadSpineGutter extends StatelessWidget {
  final LeafSide side;
  final ReaderPalette palette;

  const _SpreadSpineGutter({
    required this.side,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    if (side == LeafSide.single) return const SizedBox.shrink();
    final isLeft = side == LeafSide.left;
    final shadowAlpha = palette.isDark ? 0.34 : 0.11;
    final shadowColor = Colors.black.withValues(alpha: shadowAlpha);
    return IgnorePointer(
      child: Align(
        alignment: isLeft ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: 22,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: isLeft ? Alignment.centerRight : Alignment.centerLeft,
              end: isLeft ? Alignment.centerLeft : Alignment.centerRight,
              colors: [
                shadowColor,
                shadowColor.withValues(alpha: shadowAlpha * 0.35),
                Colors.transparent,
              ],
              stops: const [0.0, 0.35, 1.0],
            ),
            border: Border(
              right: isLeft
                  ? BorderSide(color: palette.line, width: 0.5)
                  : BorderSide.none,
              left: !isLeft
                  ? BorderSide(color: palette.line, width: 0.5)
                  : BorderSide.none,
            ),
          ),
        ),
      ),
    );
  }
}

/// The bookmark ribbon hanging from the top of the spine of an Android
/// two-page spread (brief 40 C15, Apple's `ReaderHingeRibbon`). It shows
/// exactly when the top-bar bookmark button is filled: a bookmark on either
/// leaf. It drops in when a bookmark is added and lifts out when the last one
/// goes; a page turn or disabled animations just show or hide it. Display
/// only: no tap target, and hidden from TalkBack, whose top-bar button
/// already says "Remove bookmark".
class _SpineBookmarkRibbon extends StatefulWidget {
  const _SpineBookmarkRibbon({
    required this.geometry,
    required this.leftContentEnd,
    required this.rightContentStart,
    required this.height,
    required this.top,
    required this.bookmarked,
    required this.page,
    required this.palette,
  });

  final CurlSpreadGeometry geometry;

  /// Where the left leaf's content ends and the right leaf's begins on the
  /// spine side, margin marks included, in the spread's coordinates: the
  /// ribbon keeps clear of both.
  final double leftContentEnd;
  final double rightContentStart;

  /// The spread's height.
  final double height;

  /// Where the ribbon hangs from: below the header while it shows.
  final double top;
  final bool bookmarked;

  /// The spread's paragraphs, so a page turn is not read as an add.
  final List<ReaderBookmarkLocator> page;
  final ReaderPalette palette;

  @override
  State<_SpineBookmarkRibbon> createState() => _SpineBookmarkRibbonState();
}

class _SpineBookmarkRibbonState extends State<_SpineBookmarkRibbon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    value: widget.bookmarked ? 1 : 0,
  );

  @override
  void didUpdateWidget(covariant _SpineBookmarkRibbon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.bookmarked == widget.bookmarked) return;
    final target = widget.bookmarked ? 1.0 : 0.0;
    final samePage = listEquals(oldWidget.page, widget.page);
    if (samePage && !MediaQuery.disableAnimationsOf(context)) {
      _drop.animateTo(target, curve: Curves.easeOut);
    } else {
      _drop.value = target;
    }
  }

  @override
  void dispose() {
    _drop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final geometry = widget.geometry;
    final spine = (geometry.leftEnd + geometry.rightStart) / 2;
    final width = readerSpineRibbonWidth(
      spine: spine,
      leftContentEnd: widget.leftContentEnd,
      rightContentStart: widget.rightContentStart,
    );
    final height = math.min(176.0, widget.height * 0.40);
    return Positioned(
      left: spine - width / 2,
      top: widget.top,
      width: width,
      height: height,
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: ClipRect(
            child: AnimatedBuilder(
              animation: _drop,
              builder: (context, child) => _drop.value == 0
                  ? const SizedBox.shrink()
                  : FractionalTranslation(
                      translation: Offset(0, _drop.value - 1),
                      child: child,
                    ),
              child: ReaderBookmarkRibbon(
                key: const ValueKey<String>('reader-spine-ribbon'),
                style: widget.palette.bookmark,
                size: Size(width, height),
                shadow: true,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Reusable cover page surface for both paginated `_PageView` and scroll mode.
/// Renders the book's cover image when available, or a dignified typographic
/// cover when no image exists on disk — never the literal word `"Cover"`.
class _ReaderCoverPage extends StatelessWidget {
  final StoredBook book;
  final ReaderPalette palette;
  final _ReaderPageMetrics metrics;

  const _ReaderCoverPage({
    required this.book,
    required this.palette,
    required this.metrics,
  });

  Widget _buildTypographicFallback(double leftPad, double rightPad) {
    final cleanAuthor = book.author.trim();
    final hasAuthor = cleanAuthor.isNotEmpty &&
        cleanAuthor.toLowerCase() != 'unknown' &&
        cleanAuthor.toLowerCase() != 'unknown author';
    final fallbackColumn = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          book.title,
          textAlign: TextAlign.center,
          style: metrics.openingTitleStyle.copyWith(color: palette.ink),
        ),
        if (hasAuthor) ...[
          const SizedBox(height: kOpeningTitleBylineGap + 4),
          Text(
            cleanAuthor,
            textAlign: TextAlign.center,
            style: metrics.openingBylineStyle.copyWith(color: palette.muted),
          ),
        ],
        const SizedBox(height: kOpeningOrnamentTopGap),
        Text(
          kChapterOpeningOrnament,
          textAlign: TextAlign.center,
          style: kChapterOrnamentTextStyle.copyWith(color: palette.accent),
        ),
      ],
    );
    if (metrics.bottomReservedInset <= 0) {
      return Center(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            leftPad,
            metrics.topPadding,
            rightPad,
            metrics.topPadding,
          ),
          child: fallbackColumn,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        leftPad,
        metrics.topPadding,
        rightPad,
        metrics.topPadding + metrics.bottomReservedInset,
      ),
      child: ClipRect(
        child: Center(
          child: SingleChildScrollView(
            physics: const ClampingScrollPhysics(),
            child: fallbackColumn,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final hPad = metrics.horizontalPaddingForSide(LeafSideScope.of(context));
    final coverPath = book.coverPath;
    final coverFile = coverPath != null ? File(coverPath) : null;
    if (coverFile == null || !coverFile.existsSync()) {
      return _buildTypographicFallback(hPad.left, hPad.right);
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        hPad.left,
        metrics.topPadding,
        hPad.right,
        metrics.bottomPadding + metrics.bottomReservedInset + 8,
      ),
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Image.file(
            coverFile,
            fit: BoxFit.contain,
            semanticLabel: '${book.title} cover',
            errorBuilder: (_, _, _) =>
                _buildTypographicFallback(hPad.left, hPad.right),
          ),
        ),
      ),
    );
  }
}

/// Reusable chapter opening header shared by `_PageView` (page 0) and scroll
/// mode. Every text style and vertical gap matches `measureChapterOpening`
/// identically so measured breaks never clip or under-fill.
class _ChapterOpeningHeader extends StatelessWidget {
  final ChapterOpeningData opening;
  final ChapterOpeningLayout layout;
  final _ReaderPageMetrics metrics;
  final ReaderPalette palette;

  const _ChapterOpeningHeader({
    required this.opening,
    required this.layout,
    required this.metrics,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    if (!opening.hasHeader) return const SizedBox.shrink();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: layout.topSpace),
        if (opening.kicker != null) ...[
          Text(
            opening.kicker!,
            textAlign: TextAlign.center,
            style: kChapterKickerTextStyle.copyWith(color: palette.muted),
          ),
          if (opening.title != null)
            const SizedBox(height: kOpeningKickerTitleGap),
        ],
        if (opening.title != null) ...[
          Text(
            opening.title!,
            textAlign: TextAlign.center,
            style: metrics.openingTitleStyle.copyWith(color: palette.ink),
          ),
          if (opening.byline != null)
            const SizedBox(height: kOpeningTitleBylineGap),
        ],
        if (opening.byline != null)
          Text(
            opening.byline!,
            textAlign: TextAlign.center,
            style: metrics.openingBylineStyle.copyWith(color: palette.muted),
          ),
        if (opening.showOrnament) ...[
          const SizedBox(height: kOpeningOrnamentTopGap),
          Text(
            kChapterOpeningOrnament,
            textAlign: TextAlign.center,
            style: kChapterOrnamentTextStyle.copyWith(color: palette.accent),
          ),
          const SizedBox(height: kOpeningOrnamentBottomGap),
        ] else
          const SizedBox(height: kOpeningPlainBottomGap),
      ],
    );
  }
}

/// Reusable paragraph row builder shared by paginated `_PageView` and scroll
/// mode so typography, indent, drop cap, spacing, and read-along/annotation
/// coordinates stay identical across both reading modes.
Widget _buildReaderParagraphRow({
  required PagedParagraph item,
  Key? textKey,
  required String segmentId,
  required ChapterOpeningData opening,
  required _ReaderPageMetrics metrics,
  required ReaderPalette palette,
  required InkAndEchoColors colors,
  required AnnotationStore annotations,
  required List<SegmentParagraph> segmentParagraphs,
  required _ReadAlongHighlightController? readAlongController,
  required void Function(Object token, bool active)? onSelectionActiveChanged,
  bool hasAudio = false,
  bool hasAlignment = false,
  HighlightColor defaultHighlightColor = HighlightColor.amber,
  required bool isContinuationStart,
  required bool isContinuationEnd,
  required bool isLast,
  double gapStretch = 0.0,
  double horizontalMargin = 0.0,
  double? leftMargin,
  double? rightMargin,
  required FutureOr<void> Function(Offset globalPos) onMenu,
  ValueChanged<_ParaAction>? onDirectAction,
  VoidCallback? onTap,
  String? onTapHint,
  required void Function(
    _ParaActionType type,
    int start,
    int end,
    String quote,
    HighlightColor? color,
  )? onSelectionAction,
}) {
  final flags = paragraphDisplayFlags(
    paragraphIndex: item.paragraphIndex,
    chunkCharOffset: item.chunkCharOffset,
    opening: opening,
    settingsIndent: metrics.indent,
    settingsDropCap: metrics.dropCap,
  );
  final resolved = _resolveAnnotationsForChunk(
    annotations,
    segmentId,
    item.paragraphIndex,
    item.chunkCharOffset,
    item.text.length,
    segmentParagraphs,
  );
  final existing = _annotationsForChunkMenu(
    annotations,
    segmentId,
    item.paragraphIndex,
    item.chunkCharOffset,
    item.text.length,
    segmentParagraphs,
  );
  final presentation = opening.presentationForParagraph(item.paragraphIndex);
  final effectiveJustify = opening.shouldJustifyParagraph(
    item.paragraphIndex,
    settingsJustify: metrics.justify,
  );
  return _ParagraphRow(
    key: ValueKey((
      segmentId,
      item.paragraphIndex,
      item.chunkWordOffset,
    )),
    textKey: textKey,
    text: item.text,
    segmentId: segmentId,
    startWordIndex: item.startWordIndex,
    wordCount: item.wordCount,
    readAlongController: readAlongController,
    onSelectionActiveChanged: onSelectionActiveChanged,
    isContinuationStart: isContinuationStart,
    isContinuationEnd: isContinuationEnd,
    isLastOnPage: isLast,
    horizontalMargin: horizontalMargin,
    leftMargin: leftMargin,
    rightMargin: rightMargin,
    resolvedAnnotations: resolved,
    colors: colors,
    bodyStyle: metrics.bodyStyle,
    justify: effectiveJustify,
    indent: flags.indent,
    dropCap: flags.dropCap,
    paragraphSpacing: metrics.paragraphSpacingFor(
          opening,
          paragraphIndex: item.paragraphIndex,
        ) +
        gapStretch,
    palette: palette,
    presentation: presentation,
    chunkCharOffset: item.chunkCharOffset,
    hasAudio: hasAudio,
    hasAlignment: hasAlignment,
    defaultHighlightColor: defaultHighlightColor,
    existingAnnotations: existing,
    onMenu: onMenu,
    onDirectAction: onDirectAction,
    onTap: onTap,
    onTapHint: onTapHint,
    onSelectionAction: onSelectionAction,
  );
}

class _PageView extends StatelessWidget {
  final ReaderPage page;
  final int pageIdx;
  final StoredBook book;
  final ChapterOpeningData opening;
  final _ReaderPageMetrics metrics;
  final ReaderPalette palette;
  final AnnotationStore annotations;
  final String segmentId;
  final List<SegmentParagraph> segmentParagraphs;
  final _ReadAlongHighlightController? readAlongController;
  final void Function(Object token, bool active)? onSelectionActiveChanged;
  final bool hasAudio;
  final bool hasAlignment;
  final HighlightColor defaultHighlightColor;
  final FutureOr<void> Function(PagedParagraph item, Offset globalPos)
      onParagraphLongPress;
  final void Function(PagedParagraph item, _ParaAction action)?
      onParagraphAction;
  final VoidCallback? onBodyTap;
  final String? onBodyTapHint;
  final void Function(
    PagedParagraph item,
    int start,
    int end,
    _ParaActionType type,
    HighlightColor? color,
  )? onSelectionAction;

  const _PageView({
    required this.page,
    required this.pageIdx,
    required this.book,
    required this.opening,
    required this.metrics,
    required this.palette,
    required this.annotations,
    required this.segmentId,
    required this.segmentParagraphs,
    this.readAlongController,
    this.onSelectionActiveChanged,
    this.hasAudio = false,
    this.hasAlignment = false,
    this.defaultHighlightColor = HighlightColor.amber,
    required this.onParagraphLongPress,
    this.onParagraphAction,
    this.onBodyTap,
    this.onBodyTapHint,
    this.onSelectionAction,
  });

  @override
  Widget build(BuildContext context) {
    if (opening.isCover && pageIdx == 0) {
      return _ReaderCoverPage(
        book: book,
        palette: palette,
        metrics: metrics,
      );
    }

    final side = LeafSideScope.of(context);
    final hPad = metrics.horizontalPaddingForSide(side);
    final colors = context.colors;
    final openingLayout =
        (pageIdx == 0 && opening.hasHeader) ? metrics.openingLayoutFor(opening) : null;
    final openingNeedsScroll = metrics.bottomReservedInset > 0
        ? (openingLayout != null &&
              (openingLayout.totalHeight + metrics.lineUnit) >
                  metrics.contentHeight)
        : (openingLayout?.totalHeight ?? 0) > metrics.contentHeight;

    return ListenableBuilder(
      listenable: annotations,
      builder: (_, _) => Padding(
        padding: EdgeInsets.only(
          top: metrics.topPadding,
          bottom: metrics.bottomPadding + metrics.bottomReservedInset,
        ),
        child: SingleChildScrollView(
          physics: !isMobile || openingNeedsScroll
              ? const ClampingScrollPhysics()
              : const NeverScrollableScrollPhysics(),
          // Each paragraph row owns its horizontal margin so bookmark icons
          // and desktop hover `⋯` buttons sit outside the text measure while
          // staying inside the row's MouseRegion and hit-test bounds.
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (openingLayout != null)
                Padding(
                  padding: EdgeInsets.only(
                    left: hPad.left,
                    right: hPad.right,
                  ),
                  child: _ChapterOpeningHeader(
                    opening: opening,
                    layout: openingLayout,
                    metrics: metrics,
                    palette: palette,
                  ),
                ),
              for (var i = 0; i < page.items.length; i++)
                _buildReaderParagraphRow(
                  item: page.items[i],
                  segmentId: segmentId,
                  opening: opening,
                  metrics: metrics,
                  palette: palette,
                  colors: colors,
                  annotations: annotations,
                  segmentParagraphs: segmentParagraphs,
                  readAlongController: readAlongController,
                  onSelectionActiveChanged: onSelectionActiveChanged,
                  hasAudio: hasAudio,
                  hasAlignment: hasAlignment,
                  defaultHighlightColor: defaultHighlightColor,
                  isContinuationStart: i == 0 && page.startsContinuation,
                  isContinuationEnd:
                      i == page.items.length - 1 && page.endsContinuation,
                  isLast: i == page.items.length - 1,
                  gapStretch: page.gapStretch,
                  horizontalMargin: metrics.horizontalPadding,
                  leftMargin: hPad.left,
                  rightMargin: hPad.right,
                  onMenu: (globalPos) =>
                      onParagraphLongPress(page.items[i], globalPos),
                  onDirectAction: (action) =>
                      onParagraphAction?.call(page.items[i], action),
                  onTap: onBodyTap,
                  onTapHint: onBodyTapHint,
                  onSelectionAction: (type, start, end, quote, color) =>
                      onSelectionAction?.call(
                        page.items[i],
                        start,
                        end,
                        type,
                        color,
                      ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OpenParagraphMenuIntent extends Intent {
  const _OpenParagraphMenuIntent();
}

class _ParagraphRow extends StatefulWidget {
  final Key? textKey;
  final String text;
  final String segmentId;
  final int startWordIndex;
  final int wordCount;
  final _ReadAlongHighlightController? readAlongController;
  final void Function(Object token, bool active)? onSelectionActiveChanged;
  final bool isContinuationStart;
  final bool isContinuationEnd;
  final bool isLastOnPage;
  final double horizontalMargin;
  final double? leftMargin;
  final double? rightMargin;
  final _ResolvedChunkAnnotations resolvedAnnotations;
  final InkAndEchoColors? colors;
  final TextStyle? bodyStyle;
  final bool justify;
  final bool indent;
  final bool dropCap;
  final double paragraphSpacing;
  final ReaderPalette? palette;
  final ReaderParagraphPresentation? presentation;
  final int chunkCharOffset;

  /// The book has an audiobook: Play from Here shows (C2).
  final bool hasAudio;
  final bool hasAlignment;
  final HighlightColor defaultHighlightColor;
  final List<Annotation> existingAnnotations;
  final FutureOr<void> Function(Offset globalPos) onMenu;
  final ValueChanged<_ParaAction>? onDirectAction;
  final VoidCallback? onTap;
  final String? onTapHint;
  final void Function(
    _ParaActionType type,
    int start,
    int end,
    String quote,
    HighlightColor? color,
  )? onSelectionAction;

  const _ParagraphRow({
    super.key,
    this.textKey,
    required this.text,
    required this.segmentId,
    required this.startWordIndex,
    required this.wordCount,
    this.readAlongController,
    this.onSelectionActiveChanged,
    required this.isContinuationStart,
    required this.isContinuationEnd,
    required this.isLastOnPage,
    this.horizontalMargin = 0.0,
    this.leftMargin,
    this.rightMargin,
    required this.resolvedAnnotations,
    this.colors,
    this.bodyStyle,
    this.justify = false,
    this.indent = false,
    this.dropCap = false,
    this.paragraphSpacing = _kParagraphSpacing,
    this.palette,
    this.presentation,
    this.chunkCharOffset = 0,
    this.hasAudio = false,
    this.hasAlignment = false,
    this.defaultHighlightColor = HighlightColor.amber,
    this.existingAnnotations = const [],
    required this.onMenu,
    this.onDirectAction,
    this.onTap,
    this.onTapHint,
    this.onSelectionAction,
  });

  @override
  State<_ParagraphRow> createState() => _ParagraphRowState();
}

class _ParagraphRowState extends State<_ParagraphRow> {
  final GlobalKey _rowKey = GlobalKey();
  final FocusNode _textFocusNode = FocusNode();
  final Object _menuOverlayToken = Object();
  bool _hovered = false;
  bool _hasFocus = false;
  late FocusHighlightMode _highlightMode;
  bool _menuActive = false;
  late final ValueNotifier<bool> _hoverTriggerVisible = ValueNotifier<bool>(false);
  bool _hasActiveSelection = false;
  int _selectionMenuOverlayMountCount = 0;
  _DismissSelectionMenu? _activeOverlayDismiss;
  bool _suppressNextParagraphTap = false;
  bool _interceptNextSecondaryContextMenu = false;
  Offset? _pendingSecondaryTapPos;

  bool get _hasMountedSelectionMenu => _selectionMenuOverlayMountCount > 0;

  bool get _keyboardFocused =>
      _hasFocus && _highlightMode == FocusHighlightMode.traditional;

  void _syncHoverTriggerVisibility() {
    final visible = isDesktop && (_hovered || _menuActive || _keyboardFocused);
    if (_hoverTriggerVisible.value != visible) {
      _hoverTriggerVisible.value = visible;
    }
  }

  @override
  void initState() {
    super.initState();
    _highlightMode = FocusManager.instance.highlightMode;
    FocusManager.instance.addHighlightModeListener(_handleHighlightModeChanged);
  }

  @override
  void didUpdateWidget(covariant _ParagraphRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_hasMountedSelectionMenu &&
        oldWidget.onSelectionActiveChanged != widget.onSelectionActiveChanged) {
      oldWidget.onSelectionActiveChanged?.call(_menuOverlayToken, false);
      widget.onSelectionActiveChanged?.call(_menuOverlayToken, true);
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(
      _handleHighlightModeChanged,
    );
    _textFocusNode.dispose();
    _hoverTriggerVisible.dispose();
    if (_hasMountedSelectionMenu) {
      _selectionMenuOverlayMountCount = 0;
      _activeOverlayDismiss = null;
      widget.onSelectionActiveChanged?.call(_menuOverlayToken, false);
    }
    super.dispose();
  }

  void _handleHighlightModeChanged(FocusHighlightMode mode) {
    if (_highlightMode == mode || !mounted) return;
    _highlightMode = mode;
    _syncHoverTriggerVisibility();
  }

  void _handleFocusChange(bool hasFocus) {
    if (_hasFocus == hasFocus || !mounted) return;
    _hasFocus = hasFocus;
    _highlightMode = FocusManager.instance.highlightMode;
    _syncHoverTriggerVisibility();
  }

  void _setHovered(bool value) {
    if (_hovered == value || !mounted) return;
    _hovered = value;
    _syncHoverTriggerVisibility();
  }

  void _handleSelectionActiveChanged(Object token, bool active) {
    _hasActiveSelection = active;
    widget.onSelectionActiveChanged?.call(token, active);
  }

  void _handleSelectionOverlayMountedChanged(
    bool overlayMounted,
    _DismissSelectionMenu? dismissCallback,
  ) {
    if (overlayMounted) {
      final wasMounted = _hasMountedSelectionMenu;
      _selectionMenuOverlayMountCount++;
      _activeOverlayDismiss = dismissCallback;
      if (!wasMounted) {
        widget.onSelectionActiveChanged?.call(_menuOverlayToken, true);
      }
    } else {
      if (_selectionMenuOverlayMountCount > 0) {
        _selectionMenuOverlayMountCount--;
      }
      if (_activeOverlayDismiss == dismissCallback) {
        _activeOverlayDismiss = null;
      }
      if (!_hasMountedSelectionMenu) {
        widget.onSelectionActiveChanged?.call(_menuOverlayToken, false);
      }
    }
  }

  void _handleParagraphTap() {
    if (_suppressNextParagraphTap ||
        _hasMountedSelectionMenu ||
        _hasActiveSelection) {
      _suppressNextParagraphTap = false;
      _activeOverlayDismiss?.call();
      return;
    }
    widget.onTap?.call();
  }

  Offset _rowCenterGlobalPosition() {
    final renderBox =
        _rowKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderBox != null && renderBox.hasSize) {
      return renderBox.localToGlobal(
        Offset(renderBox.size.width / 2, renderBox.size.height / 2),
      );
    }
    final size = MediaQuery.sizeOf(context);
    return Offset(size.width / 2, size.height / 2);
  }

  Future<void> _openWholeParagraphMenu(Offset globalPos) async {
    if (_menuActive || !mounted) return;
    setState(() => _menuActive = true);
    _syncHoverTriggerVisibility();
    try {
      await widget.onMenu(globalPos);
    } finally {
      if (mounted) {
        setState(() => _menuActive = false);
        _syncHoverTriggerVisibility();
      }
    }
  }

  void _triggerDirectAction(_ParaAction action) {
    if (widget.onDirectAction != null) {
      widget.onDirectAction!(action);
      return;
    }
    if (action.type == _ParaActionType.copy) {
      Clipboard.setData(ClipboardData(text: widget.text));
      return;
    }
    unawaited(_openWholeParagraphMenu(_rowCenterGlobalPosition()));
  }

  bool _isPointInActiveSelection(Offset globalPosition) =>
      _hasActiveSelection &&
      _isPointInSelection(
        _findEditableTextState(_rowKey.currentContext),
        globalPosition,
      );

  void _handlePointerDown(PointerDownEvent event) {
    final isSecondary = (event.buttons & kSecondaryMouseButton) != 0;
    if (isSecondary) {
      // Only Windows and Linux open the paragraph menu on a right-click: a
      // mouse on Android or an iPad leaves the range menu and the intercept
      // flag as they are.
      if (!isDesktop) return;
      _pendingSecondaryTapPos = event.position;
      // Right-click outside the active selection opens the whole-paragraph
      // menu instead of reopening or keeping the range menu.
      final onSelection = _isPointInActiveSelection(event.position);
      _interceptNextSecondaryContextMenu = !onSelection;
      if (!onSelection && _hasMountedSelectionMenu) {
        _activeOverlayDismiss?.call();
      }
    } else {
      _pendingSecondaryTapPos = null;
      _interceptNextSecondaryContextMenu = false;
      // If a selection or selection menu overlay is already open when a
      // primary tap starts inside this paragraph, let that tap dismiss
      // without also toggling chrome or flipping pages.
      _suppressNextParagraphTap =
          _hasMountedSelectionMenu || _hasActiveSelection;
    }
  }

  /// A right-click that ends without its toolbar (dragged away, cancelled)
  /// must not leave the intercept for a later one. The toolbar of a real click
  /// is built in the frame after the mouse-up, before this runs.
  void _dropUnusedIntercept(PointerEvent event) {
    if (!_interceptNextSecondaryContextMenu) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _interceptNextSecondaryContextMenu = false;
        _pendingSecondaryTapPos = null;
      })
      ..ensureVisualUpdate();
  }

  void _handleSecondaryTapUp(TapUpDetails details) {
    if (!isDesktop) return;
    if (!_isPointInActiveSelection(details.globalPosition)) {
      _interceptNextSecondaryContextMenu = false;
      _pendingSecondaryTapPos = null;
      if (_hasMountedSelectionMenu) {
        _activeOverlayDismiss?.call();
      } else if (_hasActiveSelection) {
        _textFocusNode.unfocus();
      }
      unawaited(_openWholeParagraphMenu(details.globalPosition));
    }
  }

  /// The paragraph menu's items as screen-reader actions, in the menu's
  /// order with Copy Paragraph last. Custom actions are flat, so a highlighted
  /// paragraph lists its other colors and Remove Highlight where the
  /// Highlight submenu sits, as Apple's `accessibilityActions` does.
  Map<CustomSemanticsAction, VoidCallback> _paragraphSemanticsActions(
    VoidCallback openParagraphMenu,
  ) {
    final existing = widget.existingAnnotations;
    final highlights = [
      for (final a in existing)
        if (a.kind == AnnotationKind.highlight) a,
    ];
    final notes = [
      for (final a in existing)
        if (a.kind == AnnotationKind.note) a,
    ];
    final hasBookmark = existing.any((a) => a.kind == AnnotationKind.bookmark);
    final wholeColor = widget.resolvedAnnotations.wholeHighlight?.color;
    // Actions are keyed by label, so equal ones would collapse into one.
    final removeHighlightLabels = _distinctLabels([
      for (final h in highlights) _highlightRemovalLabel(h, highlights.length),
    ]);
    final noteLabels = _distinctLabels([for (final n in notes) _notePreview(n)]);
    void act(_ParaAction action) => _triggerDirectAction(action);
    return <CustomSemanticsAction, VoidCallback>{
      const CustomSemanticsAction(label: 'Paragraph actions'):
          openParagraphMenu,
      const CustomSemanticsAction(label: 'Select text'):
          _textFocusNode.requestFocus,
      // Without a sync the menu's Play from Here is disabled, so screen
      // readers get no action for it, as on Apple.
      if (widget.hasAudio && widget.hasAlignment)
        const CustomSemanticsAction(label: 'Play from Here'): () =>
            act(const _ParaAction.play()),
      if (highlights.isEmpty)
        const CustomSemanticsAction(label: 'Highlight'): () =>
            act(_ParaAction.highlight(widget.defaultHighlightColor))
      else ...{
        for (final c in HighlightColor.values)
          if (c != wholeColor)
            CustomSemanticsAction(
              label: 'Highlight ${_highlightColorName(c)}',
            ): () => act(_ParaAction.highlight(c)),
        for (final (i, h) in highlights.indexed)
          CustomSemanticsAction(label: removeHighlightLabels[i]): () =>
              act(_ParaAction.removeOne(h.id)),
      },
      const CustomSemanticsAction(label: 'Add Note…'): () =>
          act(const _ParaAction.note()),
      if (hasBookmark)
        const CustomSemanticsAction(label: 'Remove Bookmark'): () =>
            act(const _ParaAction.removeBookmarks())
      else
        const CustomSemanticsAction(label: 'Bookmark'): () =>
            act(const _ParaAction.bookmark()),
      for (final (i, n) in notes.indexed) ...{
        CustomSemanticsAction(label: 'View ${noteLabels[i]}'): () =>
            act(_ParaAction.viewNote(n.id)),
        CustomSemanticsAction(label: 'Delete ${noteLabels[i]}'): () =>
            act(_ParaAction.removeOne(n.id)),
      },
      const CustomSemanticsAction(label: 'Copy Paragraph'): () =>
          act(const _ParaAction.copy()),
    };
  }

  @override
  Widget build(BuildContext context) {
    final wholeHighlight = widget.resolvedAnnotations.wholeHighlight;
    final rangeHighlights = widget.resolvedAnnotations.rangeHighlights;
    final hasBookmark = widget.resolvedAnnotations.hasBookmark;
    final note = widget.resolvedAnnotations.note;

    final palette = widget.palette ?? _defaultReaderPalette(context);
    final baseStyle = (widget.bodyStyle ?? _kBodyTextStyle).copyWith(
      color: widget.bodyStyle?.color ?? palette.ink,
    );

    Widget paragraphText = _ReadAlongParagraphText(
      key: widget.textKey,
      text: widget.text,
      focusNode: _textFocusNode,
      segmentId: widget.segmentId,
      startWordIndex: widget.startWordIndex,
      wordCount: widget.wordCount,
      readAlongController: widget.readAlongController,
      onSelectionActiveChanged: _handleSelectionActiveChanged,
      isMenuOpen: () => _hasMountedSelectionMenu,
      onTap: widget.onTap == null ? null : _handleParagraphTap,
      rangeHighlights: rangeHighlights,
      baseStyle: baseStyle,
      palette: palette,
      justify: widget.justify,
      indent: widget.indent,
      dropCap: widget.dropCap,
      presentation: widget.presentation,
      chunkCharOffset: widget.chunkCharOffset,
      contextMenuBuilder:
          (ctx, state, typography, onSelectionDismissed, pressAndHold) =>
              _buildSelectionMenu(
        ctx,
        state,
        typography,
        palette,
        onSelectionDismissed,
        pressAndHold: pressAndHold,
      ),
    );

    if (wholeHighlight != null || _menuActive) {
      // Paint whole-paragraph tint (and active long-press lift) as an outset
      // backdrop so it neither shrinks text width nor adds vertical height
      // that would clip ordinary text.
      paragraphText = Stack(
        clipBehavior: Clip.none,
        children: [
          if (wholeHighlight != null)
            Positioned(
              left: -4,
              right: -4,
              top: 0,
              bottom: 0,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: wholeHighlight.color.fill,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          if (_menuActive)
            Positioned(
              left: -6,
              right: -6,
              top: -2,
              bottom: -2,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: palette.line,
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ),
          paragraphText,
        ],
      );
    }

    void openParagraphMenu() =>
        unawaited(_openWholeParagraphMenu(_rowCenterGlobalPosition()));

    paragraphText = ListenableBuilder(
      listenable: _textFocusNode,
      builder: (_, child) {
        // Let SelectableText supply its native range actions while selecting.
        if (_textFocusNode.hasFocus || _hasActiveSelection) {
          return Semantics(child: child);
        }
        return Semantics(
          container: true,
          label: widget.text,
          excludeSemantics: true,
          onTap: widget.onTap == null ? null : _handleParagraphTap,
          onTapHint: widget.onTapHint,
          onLongPress: openParagraphMenu,
          customSemanticsActions: _paragraphSemanticsActions(openParagraphMenu),
          child: child,
        );
      },
      child: paragraphText,
    );

    // Full-width content column — zero reserved width for a paragraph action
    // button. On desktop (Windows/Linux/macOS), a subtle floating `⋯` button
    // sits in the trailing margin outside the text measure (gutter side on the
    // left page of a spread, outer margin elsewhere) on hover or keyboard focus.
    Widget rowContent = SizedBox(
      key: _rowKey,
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          paragraphText,
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: _kNoteTopSpacing),
              child: Container(
                padding: _kNotePadding,
                decoration: BoxDecoration(
                  color: palette.line,
                  borderRadius: BorderRadius.circular(4),
                  border: Border(
                    left: BorderSide(
                      color: palette.accent,
                      width: _kNoteBorderWidth,
                    ),
                  ),
                ),
                child: Text(
                  note.note!,
                  style: _kNoteTextStyle.copyWith(color: palette.muted),
                ),
              ),
            ),
        ],
      ),
    );

    rowContent = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _handlePointerDown,
      onPointerUp: _dropUnusedIntercept,
      onPointerCancel: _dropUnusedIntercept,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        onLongPressStart: (d) =>
            unawaited(_openWholeParagraphMenu(d.globalPosition)),
        onSecondaryTapUp: isDesktop ? _handleSecondaryTapUp : null,
        child: rowContent,
      ),
    );

    final effectiveLeftMargin = widget.leftMargin ?? widget.horizontalMargin;
    final effectiveRightMargin = widget.rightMargin ?? widget.horizontalMargin;
    if (effectiveLeftMargin > 0 || effectiveRightMargin > 0) {
      rowContent = Padding(
        padding: EdgeInsets.only(
          left: effectiveLeftMargin,
          right: effectiveRightMargin,
        ),
        child: rowContent,
      );
    }

    if (hasBookmark || isDesktop) {
      final fontSize = baseStyle.fontSize ?? _kBodyFontSize;
      final lineHeight = fontSize * (baseStyle.height ?? _kBodyLineHeight);
      final triggerLayout = _computeHoverTriggerLayout(
        horizontalMargin: effectiveRightMargin,
        lineHeight: lineHeight,
      );
      final bookmarkStart = _paragraphMarkStartInset(effectiveLeftMargin);
      rowContent = Stack(
        clipBehavior: Clip.none,
        children: [
          if (hasBookmark)
            PositionedDirectional(
              start: bookmarkStart,
              top: 4,
              child: IgnorePointer(
                // The theme's ribbon in small (brief 40 C18), named as the
                // system glyph was on Apple.
                child: Semantics(
                  label: 'Bookmarked',
                  child: ReaderBookmarkRibbon(
                    key: const ValueKey<String>('paragraph-bookmark-mark'),
                    style: palette.bookmark,
                    size: _kParagraphBookmarkMarkSize,
                  ),
                ),
              ),
            ),
          rowContent,
          if (isDesktop)
            PositionedDirectional(
              top: triggerLayout.top,
              end: triggerLayout.end,
              width: triggerLayout.width,
              height: triggerLayout.height,
              child: ValueListenableBuilder<bool>(
                valueListenable: _hoverTriggerVisible,
                builder: (_, visible, _) {
                  if (!visible) return const SizedBox.shrink();
                  return _HoverParagraphMenuButton(
                    palette: palette,
                    iconSize: triggerLayout.iconSize,
                    onPressedAt: (pos) =>
                        unawaited(_openWholeParagraphMenu(pos)),
                  );
                },
              ),
            ),
        ],
      );
    }

    if (isDesktop) {
      rowContent = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: _handleFocusChange,
        child: MouseRegion(
          onEnter: (_) => _setHovered(true),
          onExit: (_) => _setHovered(false),
          child: rowContent,
        ),
      );
    }

    rowContent = Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.contextMenu):
            _OpenParagraphMenuIntent(),
        SingleActivator(LogicalKeyboardKey.f10, shift: true):
            _OpenParagraphMenuIntent(),
        SingleActivator(LogicalKeyboardKey.escape):
            _DismissParagraphMenuIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _OpenParagraphMenuIntent: CallbackAction<_OpenParagraphMenuIntent>(
            onInvoke: (_) {
              openParagraphMenu();
              return null;
            },
          ),
          _DismissParagraphMenuIntent: _ConditionalDismissParagraphMenuAction(
            canDismiss: () =>
                _hasMountedSelectionMenu || (isDesktop && _hasActiveSelection),
            // Esc on Windows and Linux closes the range menu and keeps the
            // selection, so a right-click on it opens the menu again; a
            // second Esc lets the selection go (brief 40 C4).
            onDismiss: () => _hasMountedSelectionMenu
                ? _activeOverlayDismiss?.call(keepSelection: isDesktop)
                : _textFocusNode.unfocus(),
          ),
        },
        child: rowContent,
      ),
    );

    return Padding(
      padding: EdgeInsets.only(
        bottom: widget.isLastOnPage ? 0 : widget.paragraphSpacing,
      ),
      child: rowContent,
    );
  }

  Widget _buildSelectionMenu(
    BuildContext ctx,
    EditableTextState state,
    ParagraphTypography typography,
    ReaderPalette palette,
    VoidCallback onSelectionDismissed, {
    bool pressAndHold = false,
  }) {
    if (_interceptNextSecondaryContextMenu) {
      final pos = _pendingSecondaryTapPos ??
          state.contextMenuAnchors.primaryAnchor;
      _interceptNextSecondaryContextMenu = false;
      _pendingSecondaryTapPos = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        state.hideToolbar();
        onSelectionDismissed();
        unawaited(_openWholeParagraphMenu(pos));
      });
      return const SizedBox.shrink();
    }

    final selection = state.textEditingValue.selection;
    // Pressing and holding a paragraph opens its paragraph menu, whose
    // actions are the whole paragraph's, even though the gesture selected a
    // word. A dragged selection gets the range menu.
    final hasRange =
        selection.isValid && !selection.isCollapsed && !pressAndHold;
    final mapped = hasRange
        ? typography.displayRangeToSource(selection.start, selection.end)
        : (start: 0, end: 0);
    final hasSourceRange = mapped.start < mapped.end;
    final selectedQuote = hasSourceRange
        ? typography.copySourceTextForDisplayRange(
            selection.start,
            selection.end,
          )
        : widget.text;

    void dismiss({bool keepSelection = false}) {
      if (state.mounted) {
        state.hideToolbar();
      }
      // Only a chosen range stays; press-and-hold's word was never one.
      if (!keepSelection || !hasSourceRange) onSelectionDismissed();
    }

    void handleAction(_ParaAction action) {
      dismiss();
      switch (action.type) {
        case _ParaActionType.highlight:
          if (hasSourceRange && widget.onSelectionAction != null) {
            widget.onSelectionAction!(
              _ParaActionType.highlight,
              mapped.start,
              mapped.end,
              selectedQuote,
              action.color ?? widget.defaultHighlightColor,
            );
          } else {
            _triggerDirectAction(
              _ParaAction.highlight(
                action.color ?? widget.defaultHighlightColor,
              ),
            );
          }
        case _ParaActionType.note:
          if (hasSourceRange && widget.onSelectionAction != null) {
            widget.onSelectionAction!(
              _ParaActionType.note,
              mapped.start,
              mapped.end,
              selectedQuote,
              null,
            );
          } else {
            _triggerDirectAction(const _ParaAction.note());
          }
        case _ParaActionType.copy:
          Clipboard.setData(ClipboardData(text: selectedQuote));
        case _ParaActionType.play:
        case _ParaActionType.bookmark:
        case _ParaActionType.remove:
        case _ParaActionType.removeBookmarks:
        case _ParaActionType.viewNote:
          _triggerDirectAction(action);
      }
    }

    final anchors = state.contextMenuAnchors;
    return _SelectionMenuOverlayHost(
      onMountedChanged: _handleSelectionOverlayMountedChanged,
      onDismiss: dismiss,
      builder: (side) => CustomSingleChildLayout(
        delegate: _ParagraphMenuPlacement(
          anchorAbove: anchors.primaryAnchor,
          anchorBelow: anchors.secondaryAnchor ?? anchors.primaryAnchor,
          preferAbove: true,
          flips: true,
          side: side,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 220, maxWidth: 300),
          child: TextFieldTapRegion(
            consumeOutsideTaps: true,
            onTapOutside: (_) => dismiss(),
            child: _ParagraphMenuCard(
              palette: palette,
              hasAudio: widget.hasAudio,
              hasAlignment: widget.hasAlignment,
              defaultHighlightColor: widget.defaultHighlightColor,
              existing: widget.existingAnnotations,
              selectionOnly: hasSourceRange,
              onSelect: handleAction,
              onDismiss: dismiss,
            ),
          ),
        ),
      ),
    );
  }
}

/// Closes the inline range menu; `keepSelection` leaves the selection live.
typedef _DismissSelectionMenu = void Function({bool keepSelection});

class _ConditionalDismissParagraphMenuAction
    extends Action<_DismissParagraphMenuIntent> {
  final bool Function() canDismiss;
  final VoidCallback onDismiss;

  _ConditionalDismissParagraphMenuAction({
    required this.canDismiss,
    required this.onDismiss,
  });

  @override
  bool isEnabled(_DismissParagraphMenuIntent intent) => canDismiss();

  @override
  Object? invoke(_DismissParagraphMenuIntent intent) {
    onDismiss();
    return null;
  }
}

/// Tracks the exact mount/unmount lifecycle of an inline selection menu card
/// in `EditableText`'s overlay so page-follow holds while the menu is visible
/// independently of `SelectableText` focus or collapsed-selection state.
class _SelectionMenuOverlayHost extends StatefulWidget {
  final void Function(bool mounted, _DismissSelectionMenu? dismiss)
      onMountedChanged;
  final _DismissSelectionMenu onDismiss;

  /// Builds the menu, placed on the [_MenuSide] it keeps while open.
  final Widget Function(_MenuSide side) builder;

  const _SelectionMenuOverlayHost({
    required this.onMountedChanged,
    required this.onDismiss,
    required this.builder,
  });

  @override
  State<_SelectionMenuOverlayHost> createState() =>
      _SelectionMenuOverlayHostState();
}

class _SelectionMenuOverlayHostState extends State<_SelectionMenuOverlayHost> {
  final _side = _MenuSide();

  @override
  void initState() {
    super.initState();
    widget.onMountedChanged(true, widget.onDismiss);
  }

  @override
  void didUpdateWidget(covariant _SelectionMenuOverlayHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.onMountedChanged != widget.onMountedChanged) {
      oldWidget.onMountedChanged(false, oldWidget.onDismiss);
      widget.onMountedChanged(true, widget.onDismiss);
    } else if (oldWidget.onDismiss != widget.onDismiss) {
      widget.onMountedChanged(false, oldWidget.onDismiss);
      widget.onMountedChanged(true, widget.onDismiss);
    }
  }

  @override
  void dispose() {
    widget.onMountedChanged(false, widget.onDismiss);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(_side);
}

({double top, double end, double width, double height, double iconSize})
    _computeHoverTriggerLayout({
  required double horizontalMargin,
  required double lineHeight,
}) {
  final double width;
  final double height;
  final double iconSize;
  final double end;

  if (horizontalMargin <= 0.0) {
    width = 28.0;
    height = 22.0;
    iconSize = _kParagraphMenuIconSize;
    end = 0.0;
  } else if (horizontalMargin >= 46.0) {
    width = 28.0;
    height = 22.0;
    iconSize = _kParagraphMenuIconSize;
    final gap = math.min(16.0, horizontalMargin - width - 2.0);
    end = horizontalMargin - gap - width;
  } else if (horizontalMargin >= 36.0) {
    width = 22.0;
    height = 22.0;
    iconSize = 15.0;
    final gap = math.min(16.0, horizontalMargin - width - 1.0);
    end = horizontalMargin - gap - width;
  } else if (horizontalMargin >= 26.0) {
    width = math.min(20.0, math.max(15.0, horizontalMargin - 11.0));
    height = 20.0;
    iconSize = math.min(15.0, math.max(12.0, width - 3.0));
    final gap = horizontalMargin - width - 1.0;
    end = horizontalMargin - gap - width;
  } else if (horizontalMargin >= 16.0) {
    width = math.max(13.0, math.min(20.0, horizontalMargin - 5.0));
    height = 20.0;
    iconSize = math.min(14.0, math.max(11.0, width - 2.0));
    final gap = horizontalMargin - width - 1.0;
    end = horizontalMargin - gap - width;
  } else {
    final gap = horizontalMargin >= 10.0 ? 1.0 : 0.0;
    width = math.max(12.0, horizontalMargin - gap);
    height = 20.0;
    iconSize = math.min(14.0, math.max(10.0, width - 2.0));
    end = math.max(0.0, horizontalMargin - gap - width);
  }

  final top = ((lineHeight - height) / 2.0).clamp(0.0, 10.0);
  return (
    top: top,
    end: end,
    width: width,
    height: height,
    iconSize: iconSize,
  );
}

class _HoverParagraphMenuButton extends StatelessWidget {
  final ReaderPalette palette;
  final double iconSize;
  final ValueChanged<Offset> onPressedAt;

  const _HoverParagraphMenuButton({
    required this.palette,
    this.iconSize = _kParagraphMenuIconSize,
    required this.onPressedAt,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Paragraph actions',
      child: Tooltip(
        message: 'Paragraph actions',
        child: Material(
          color: readerSurfaceChrome(palette),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: palette.line),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              final box = context.findRenderObject() as RenderBox?;
              final pos = box != null && box.hasSize
                  ? box.localToGlobal(box.size.center(Offset.zero))
                  : Offset.zero;
              onPressedAt(pos);
            },
            child: Center(
              child: Icon(
                Icons.more_horiz,
                size: iconSize,
                color: palette.muted,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Shared paragraph typography transform consumed identically by
/// `_ReaderPageMetrics` (measurement) and `_ParagraphRow` /
/// `ReadAlongLayerPainter` (rendering).
typedef _ParagraphTypography = ParagraphTypography;

/// Memoized `TextPainter` layout for one paragraph row so word/sentence ticks
/// repaint without re-running paragraph text layout.
class _CachedParagraphLayout {
  // Matches `RenderEditable._caretMargin` (`_kCaretGap` 1.0 + default
  // `SelectableText.cursorWidth` 2.0) so wrapped line boxes match the child
  // `SelectableText` identically.
  static const _kRenderEditableCaretMargin = kReaderEditableCaretMargin;

  static double editableMaxWidth(double boxWidth) =>
      boxWidth.isInfinite
          ? double.infinity
          : math.max(0.0, boxWidth - _kRenderEditableCaretMargin);

  static TextPainter createTextPainter({
    String? text,
    TextStyle? style,
    TextSpan? span,
    TextAlign textAlign = TextAlign.start,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
    required double boxWidth,
  }) {
    assert(
      span != null || (text != null && style != null),
      'Either span or text+style must be provided.',
    );
    return TextPainter(
      text: span ?? TextSpan(text: text, style: style),
      textAlign: textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
    )..layout(maxWidth: editableMaxWidth(boxWidth));
  }

  TextPainter? _painter;
  String? _text;
  TextStyle? _style;
  TextSpan? _span;
  TextAlign? _textAlign;
  TextDirection? _direction;
  TextScaler? _scaler;
  Locale? _locale;
  TextHeightBehavior? _textHeightBehavior;
  double? _maxWidth;

  TextPainter? _hyphenPainter;
  TextStyle? _hyphenStyle;
  TextDirection? _hyphenDirection;
  TextScaler? _hyphenScaler;
  Locale? _hyphenLocale;
  TextHeightBehavior? _hyphenTextHeightBehavior;
  String? _hyphenatedDisplayText;
  List<Offset>? _cachedLineEndHyphenOffsets;

  TextPainter layoutFor({
    String? text,
    TextStyle? style,
    TextSpan? span,
    TextAlign textAlign = TextAlign.start,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
    required double boxWidth,
  }) {
    final maxWidth = editableMaxWidth(boxWidth);
    final existing = _painter;
    if (existing != null &&
        _text == text &&
        _style == style &&
        _span == span &&
        _textAlign == textAlign &&
        _direction == textDirection &&
        _scaler == textScaler &&
        _locale == locale &&
        _textHeightBehavior == textHeightBehavior &&
        _maxWidth == maxWidth) {
      return existing;
    }
    existing?.dispose();
    _hyphenatedDisplayText = null;
    _cachedLineEndHyphenOffsets = null;
    final tp = createTextPainter(
      text: text,
      style: style,
      span: span,
      textAlign: textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: boxWidth,
    );
    _painter = tp;
    _text = text;
    _style = style;
    _span = span;
    _textAlign = textAlign;
    _direction = textDirection;
    _scaler = textScaler;
    _locale = locale;
    _textHeightBehavior = textHeightBehavior;
    _maxWidth = maxWidth;
    return tp;
  }

  TextPainter _ensureHyphenPainter({
    required TextStyle style,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
  }) {
    final existing = _hyphenPainter;
    if (existing != null &&
        _hyphenStyle == style &&
        _hyphenDirection == textDirection &&
        _hyphenScaler == textScaler &&
        _hyphenLocale == locale &&
        _hyphenTextHeightBehavior == textHeightBehavior) {
      return existing;
    }
    existing?.dispose();
    final hp = TextPainter(
      text: TextSpan(text: '-', style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
    )..layout();
    _hyphenPainter = hp;
    _hyphenStyle = style;
    _hyphenDirection = textDirection;
    _hyphenScaler = textScaler;
    _hyphenLocale = locale;
    _hyphenTextHeightBehavior = textHeightBehavior;
    return hp;
  }

  /// Computes (and caches per laid-out [TextPainter]) the paint offsets for
  /// visible line-end hyphens where a `U+00AD` soft hyphen in [displayText]
  /// actually straddles two rendered lines.
  ///
  /// Flutter 3.41.9 breaks lines at `U+00AD` with zero advance width without
  /// painting a hyphen glyph. Painting a hanging `'-'` at `prevBox.right`
  /// aligned to the line's alphabetic baseline restores visible hyphenation
  /// while keeping measured and rendered text widths identical.
  ({TextPainter hyphenPainter, List<Offset> offsets}) lineEndHyphensFor({
    required TextPainter tp,
    required String displayText,
    required TextStyle style,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required Locale? locale,
    required TextHeightBehavior? textHeightBehavior,
  }) {
    final hyphenTp = _ensureHyphenPainter(
      style: style,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
    );
    if (_cachedLineEndHyphenOffsets != null &&
        identical(_painter, tp) &&
        _hyphenatedDisplayText == displayText) {
      return (hyphenPainter: hyphenTp, offsets: _cachedLineEndHyphenOffsets!);
    }

    final lines = tp.computeLineMetrics();
    final hyphenBaseline =
        hyphenTp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
    final offsets = <Offset>[];
    final len = displayText.length;

    for (var i = 1; i < len - 1; i++) {
      if (displayText.codeUnitAt(i) != 0x00AD) continue;
      var prevStart = i - 1;
      final prevUnit = displayText.codeUnitAt(prevStart);
      if (prevUnit >= 0xDC00 && prevUnit <= 0xDFFF && prevStart > 0) {
        prevStart--;
      }
      var nextEnd = i + 2;
      final nextUnit = displayText.codeUnitAt(i + 1);
      if (nextUnit >= 0xD800 && nextUnit <= 0xDBFF && nextEnd < len) {
        nextEnd++;
      }

      final prevBoxes = tp.getBoxesForSelection(
        TextSelection(baseOffset: prevStart, extentOffset: i),
      );
      if (prevBoxes.isEmpty) continue;
      final nextBoxes = tp.getBoxesForSelection(
        TextSelection(baseOffset: i + 1, extentOffset: nextEnd),
      );
      if (nextBoxes.isEmpty) continue;

      final prevBox = prevBoxes.last;
      final nextBox = nextBoxes.first;
      if (nextBox.top <= prevBox.top + 1.0) continue;

      final double y;
      if (lines.isNotEmpty) {
        final lineIdx = ReadAlongLayerPainter._matchLineIndex(prevBox, lines);
        y = lines[lineIdx].baseline - hyphenBaseline;
      } else {
        y = prevBox.top;
      }
      offsets.add(Offset(prevBox.right, y));
    }

    final frozen = List<Offset>.unmodifiable(offsets);
    if (identical(_painter, tp)) {
      _hyphenatedDisplayText = displayText;
      _cachedLineEndHyphenOffsets = frozen;
    }
    return (hyphenPainter: hyphenTp, offsets: frozen);
  }

  void dispose() {
    _painter?.dispose();
    _painter = null;
    _hyphenPainter?.dispose();
    _hyphenPainter = null;
    _hyphenatedDisplayText = null;
    _cachedLineEndHyphenOffsets = null;
  }
}

enum _ReadAlongPaintPass { wordBackground, foregroundOverlay }

/// Whether [codePoint] renders a descender below the baseline that a sentence
/// underline should skip around.
bool _codePointHasDescender(int codePoint, {required bool isItalic}) {
  switch (codePoint) {
    // ASCII Latin descenders and descending punctuation.
    case 0x67: // g
    case 0x6A: // j
    case 0x70: // p
    case 0x71: // q
    case 0x79: // y
    case 0x51: // Q (serif tail)
    case 0x2C: // ,
    case 0x3B: // ;
    case 0x28: // (
    case 0x29: // )
    case 0x5B: // [
    case 0x5D: // ]
    case 0x7B: // {
    case 0x7D: // }
    case 0x7C: // |
    case 0x5F: // _
    case 0x2F: // /
      return true;
    case 0x66: // f (descends in italic serif faces)
      return isItalic;
    // Latin-1 / Extended descenders (cedilla, hook, tail, etc.).
    case 0x00E7: // ç
    case 0x00C7: // Ç
    case 0x00FD: // ý
    case 0x00FF: // ÿ
    case 0x011F: // ğ
    case 0x0121: // ġ
    case 0x0123: // ģ
    case 0x0135: // ĵ
    case 0x0137: // ķ
    case 0x013C: // ļ
    case 0x0146: // ņ
    case 0x014B: // ŋ
    case 0x0157: // ŗ
    case 0x015F: // ş
    case 0x015E: // Ş
    case 0x0163: // ţ
    case 0x0162: // Ţ
    case 0x0177: // ŷ
    case 0x0192: // ƒ
    case 0x0219: // ș
    case 0x021B: // ț
    // Greek descenders.
    case 0x03B2: // β
    case 0x03B3: // γ
    case 0x03B6: // ζ
    case 0x03B7: // η
    case 0x03BC: // μ
    case 0x03BE: // ξ
    case 0x03C1: // ρ
    case 0x03C2: // ς
    case 0x03C6: // φ
    case 0x03C7: // χ
    case 0x03C8: // ψ
    // Cyrillic descenders.
    case 0x0414: // Д
    case 0x0426: // Ц
    case 0x0429: // Щ
    case 0x0434: // д
    case 0x0440: // р
    case 0x0443: // у
    case 0x0444: // ф
    case 0x0446: // ц
    case 0x0449: // щ
      return true;
    default:
      return false;
  }
}

bool _isBelowBaselineCombiningMark(int unit) =>
    (unit >= 0x0316 && unit <= 0x0333) ||
    (unit >= 0x0339 && unit <= 0x033C) ||
    unit == 0x0345 ||
    (unit >= 0x0347 && unit <= 0x0349) ||
    unit == 0x034D ||
    unit == 0x034E ||
    (unit >= 0x0353 && unit <= 0x0356) ||
    unit == 0x0359 ||
    unit == 0x035A ||
    unit == 0x035C ||
    unit == 0x0362;

/// Paints read-along word tint (behind `SelectableText` outside manual range
/// highlights, or a single legible blend overlay in front when overlapping a
/// manual range highlight so the active word wins without double-tinting),
/// a 2 logical px theme-tinted sentence underline below the baseline routed
/// around actual descenders, and visible line-end soft-hyphen marks on Flutter
/// 3.41.9 (in front of `SelectableText`), driven directly by the row's
/// `ValueListenable` via `CustomPainter.repaint`.
/// `SelectableText.rich` never rebuilds on audio ticks, preserving active text
/// selection and toolbars.
class ReadAlongLayerPainter extends CustomPainter {
  final ParagraphTypography typography;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;
  final TextHeightBehavior? textHeightBehavior;
  final ValueListenable<_RowReadAlongState?> _listenable;
  final _CachedParagraphLayout _layoutCache;
  final _ReadAlongPaintPass _pass;
  final ReaderPalette palette;
  final List<({int start, int end})> rangeHighlightSpans;

  ReadAlongLayerPainter._({
    required this.typography,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
    required this.textHeightBehavior,
    required ValueListenable<_RowReadAlongState?> listenable,
    required _CachedParagraphLayout layoutCache,
    required _ReadAlongPaintPass pass,
    required this.palette,
    required this.rangeHighlightSpans,
  })  : _listenable = listenable,
        _layoutCache = layoutCache,
        _pass = pass,
        super(repaint: listenable);

  String get text => typography.sourceText;

  TextStyle get effectiveStyle => typography.style;

  bool get isDark => palette.isDark;

  @visibleForTesting
  Listenable get repaintListenable => _listenable;

  /// The clean source substring currently painted by this pass, or `null` when
  /// inactive.
  @visibleForTesting
  String? get activeHighlightedText {
    final span = _activeSourceCharSpan();
    return span == null
        ? null
        : typography.sourceText.substring(span.start, span.end);
  }

  /// Active color painted by this pass, or `null` when inactive.
  @visibleForTesting
  Color? get activePaintColor {
    final state = _listenable.value;
    if (state == null || _activeSourceCharSpan() == null) return null;
    if (state.mode == ReadAlongMode.sentence) {
      return _pass == _ReadAlongPaintPass.foregroundOverlay
          ? palette.underline
          : null;
    }
    if (state.mode == ReadAlongMode.word) {
      return palette.word;
    }
    return null;
  }

  @visibleForTesting
  bool get isSentencePass => _pass == _ReadAlongPaintPass.foregroundOverlay;

  /// Whether the foreground pass is actively painting a word-level overlay
  /// (either blending over a manual range highlight or recoloring glyphs with
  /// a distinct custom [ReaderPalette.wordInk]).
  @visibleForTesting
  bool get isForegroundWordOverlayActive =>
      _pass == _ReadAlongPaintPass.foregroundOverlay &&
      _listenable.value?.mode == ReadAlongMode.word &&
      _activeSourceCharSpan() != null;

  /// Distinct active word ink painted by the foreground pass when
  /// [ReaderPalette.hasDistinctWordInk] is true, or `null` when normal body
  /// ink is used.
  @visibleForTesting
  Color? get activeWordInkColor =>
      isForegroundWordOverlayActive && palette.hasDistinctWordInk
          ? palette.wordInk
          : null;

  /// Computes the routed 2 px sentence underline segments for [size], skipping
  /// descenders below the baseline. Exposed for focused unit/widget tests.
  @visibleForTesting
  List<({double left, double right, double y})>
      computeSentenceUnderlineSegments(Size size) {
    final state = _listenable.value;
    final sourceSpan = _activeSourceCharSpan();
    if (state == null ||
        state.mode != ReadAlongMode.sentence ||
        sourceSpan == null ||
        size.width <= 0) {
      return const [];
    }
    final displaySpan =
        typography.sourceRangeToDisplay(sourceSpan.start, sourceSpan.end);
    if (displaySpan.start >= displaySpan.end) return const [];
    final tp = _layoutCache.layoutFor(
      span: typography.span,
      textAlign: typography.textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: size.width,
    );
    return _computeSentenceUnderlineSegmentsForPainter(tp, displaySpan);
  }

  /// Computes the paint offsets where a `U+00AD` soft hyphen straddles two
  /// rendered lines for [size]. Exposed for focused unit/widget tests.
  @visibleForTesting
  List<Offset> computeLineEndHyphenOffsets(Size size) {
    if (!typography.hasSoftHyphens || size.width <= 0) return const [];
    final tp = _layoutCache.layoutFor(
      span: typography.span,
      textAlign: typography.textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: size.width,
    );
    return _layoutCache
        .lineEndHyphensFor(
          tp: tp,
          displayText: typography.displayText,
          style: typography.style,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
        )
        .offsets;
  }

  bool _overlapsManualRange(({int start, int end}) span) {
    for (final range in rangeHighlightSpans) {
      if (span.start < range.end && range.start < span.end) return true;
    }
    return false;
  }

  ({int start, int end})? _activeSourceCharSpan() {
    final state = _listenable.value;
    if (state == null) return null;
    if (state.mode == ReadAlongMode.sentence) {
      if (_pass != _ReadAlongPaintPass.foregroundOverlay) return null;
      return charSpanForWordRange(
        typography.sourceText,
        state.localStartWord,
        state.localEndWord,
      );
    }
    if (state.mode == ReadAlongMode.word) {
      final span = charSpanForWordRange(
        typography.sourceText,
        state.localStartWord,
        state.localEndWord,
      );
      if (span == null) return null;
      final paintInForeground =
          palette.hasDistinctWordInk || _overlapsManualRange(span);
      return switch (_pass) {
        _ReadAlongPaintPass.wordBackground => paintInForeground ? null : span,
        _ReadAlongPaintPass.foregroundOverlay =>
          paintInForeground ? span : null,
      };
    }
    return null;
  }

  static int _matchLineIndex(TextBox box, List<LineMetrics> lines) {
    final midY = (box.top + box.bottom) / 2.0;
    var bestIdx = 0;
    var bestDist = double.infinity;
    for (var i = 0; i < lines.length; i++) {
      final lm = lines[i];
      final top = lm.baseline - lm.ascent;
      final bottom = lm.baseline + lm.descent;
      if (midY >= top && midY <= bottom) {
        return i;
      }
      final center = (top + bottom) / 2.0;
      final dist = (midY - center).abs();
      if (dist < bestDist) {
        bestDist = dist;
        bestIdx = i;
      }
    }
    return bestIdx;
  }

  static List<({double left, double right})> _mergeIntervals(
    List<({double left, double right})> raw, {
    double mergeGap = 0.0,
  }) {
    if (raw.isEmpty) return const [];
    final sorted = [...raw]..sort((a, b) => a.left.compareTo(b.left));
    final merged = <({double left, double right})>[sorted.first];
    for (var i = 1; i < sorted.length; i++) {
      final prev = merged.last;
      final cur = sorted[i];
      if (cur.left <= prev.right + mergeGap) {
        merged[merged.length - 1] = (
          left: prev.left,
          right: math.max(prev.right, cur.right),
        );
      } else {
        merged.add(cur);
      }
    }
    return merged;
  }

  List<({double left, double right, double y})>
      _computeSentenceUnderlineSegmentsForPainter(
    TextPainter tp,
    ({int start, int end}) displaySpan,
  ) {
    final boxes = tp.getBoxesForSelection(
      TextSelection(
        baseOffset: displaySpan.start,
        extentOffset: displaySpan.end,
      ),
    );
    if (boxes.isEmpty) return const [];
    final lines = tp.computeLineMetrics();
    if (lines.isEmpty) {
      return [
        for (final box in boxes)
          if (box.right - box.left >= 1.0)
            (left: box.left, right: box.right, y: box.bottom - 1.0),
      ];
    }

    // Group sentence selection boxes by visual line and merge adjacent boxes
    // produced by multi-span runs (e.g. drop caps or soft hyphens).
    final lineSpans = <int, List<({double left, double right})>>{};
    for (final box in boxes) {
      if (box.right <= box.left) continue;
      final lineIdx = _matchLineIndex(box, lines);
      (lineSpans[lineIdx] ??= []).add((left: box.left, right: box.right));
    }
    if (lineSpans.isEmpty) return const [];

    // Locate actual descender glyph boxes on each covered line.
    final skipsByLine = <int, List<({double left, double right})>>{};
    final displayText = typography.displayText;
    final isItalic = typography.style.fontStyle == FontStyle.italic;
    var i = displaySpan.start;
    while (i < displaySpan.end) {
      final charStart = i;
      final unit = displayText.codeUnitAt(i);
      int cp;
      if (unit >= 0xD800 && unit <= 0xDBFF && i + 1 < displaySpan.end) {
        final low = displayText.codeUnitAt(i + 1);
        if (low >= 0xDC00 && low <= 0xDFFF) {
          cp = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
          i += 2;
        } else {
          cp = unit;
          i += 1;
        }
      } else {
        cp = unit;
        i += 1;
      }

      var hasDescender = _codePointHasDescender(cp, isItalic: isItalic);
      while (i < displaySpan.end) {
        final next = displayText.codeUnitAt(i);
        if ((next >= 0x0300 && next <= 0x036F) ||
            (next >= 0x1AB0 && next <= 0x1AFF) ||
            (next >= 0x1DC0 && next <= 0x1DFF) ||
            (next >= 0x20D0 && next <= 0x20FF) ||
            (next >= 0xFE20 && next <= 0xFE2F)) {
          if (_isBelowBaselineCombiningMark(next)) {
            hasDescender = true;
          }
          i++;
        } else {
          break;
        }
      }
      if (!hasDescender) continue;

      final charBoxes = tp.getBoxesForSelection(
        TextSelection(baseOffset: charStart, extentOffset: i),
      );
      for (final charBox in charBoxes) {
        if (charBox.right <= charBox.left) continue;
        final lineIdx = _matchLineIndex(charBox, lines);
        if (!lineSpans.containsKey(lineIdx)) continue;
        (skipsByLine[lineIdx] ??= []).add((
          left: charBox.left - 1.0,
          right: charBox.right + 1.0,
        ));
      }
    }

    final result = <({double left, double right, double y})>[];
    final sortedLineIndices = lineSpans.keys.toList()..sort();
    for (final lineIdx in sortedLineIndices) {
      final lm = lines[lineIdx];
      // Place the 2 logical px underline below the baseline (targeting ~3.5-4 px
      // offset matching `mockup.html`, clamped inside the line's descent band
      // so tight 1.2 line spacing never collides with the next line).
      final offsetBelowBaseline = lm.descent > 0
          ? math.min(lm.descent, math.max(2.5, math.min(4.0, lm.descent * 0.72)))
          : 2.5;
      final y = lm.baseline + offsetBelowBaseline;

      final mergedLineSpans =
          _mergeIntervals(lineSpans[lineIdx]!, mergeGap: 0.75);
      final mergedSkips =
          _mergeIntervals(skipsByLine[lineIdx] ?? const [], mergeGap: 0.5);

      for (final span in mergedLineSpans) {
        var cursor = span.left;
        for (final skip in mergedSkips) {
          if (skip.right <= cursor) continue;
          if (skip.left >= span.right) break;
          final segEnd = math.min(skip.left, span.right);
          if (segEnd - cursor >= 1.0) {
            result.add((left: cursor, right: segEnd, y: y));
          }
          cursor = math.max(cursor, skip.right);
          if (cursor >= span.right) break;
        }
        if (span.right - cursor >= 1.0) {
          result.add((left: cursor, right: span.right, y: y));
        }
      }
    }
    return result;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0) return;

    final state = _listenable.value;
    final sourceSpan = _activeSourceCharSpan();
    final needsSoftHyphens = _pass == _ReadAlongPaintPass.foregroundOverlay &&
        typography.hasSoftHyphens;
    final hasActiveHighlight = state != null && sourceSpan != null;
    if (!needsSoftHyphens && !hasActiveHighlight) return;

    final tp = _layoutCache.layoutFor(
      span: typography.span,
      textAlign: typography.textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: size.width,
    );

    if (needsSoftHyphens) {
      final hyphens = _layoutCache.lineEndHyphensFor(
        tp: tp,
        displayText: typography.displayText,
        style: typography.style,
        textDirection: textDirection,
        textScaler: textScaler,
        locale: locale,
        textHeightBehavior: textHeightBehavior,
      );
      for (final offset in hyphens.offsets) {
        hyphens.hyphenPainter.paint(canvas, offset);
      }
    }

    if (!hasActiveHighlight) return;

    final displaySpan =
        typography.sourceRangeToDisplay(sourceSpan.start, sourceSpan.end);
    if (displaySpan.start >= displaySpan.end) return;

    switch (_pass) {
      case _ReadAlongPaintPass.wordBackground:
        final boxes = tp.getBoxesForSelection(
          TextSelection(
            baseOffset: displaySpan.start,
            extentOffset: displaySpan.end,
          ),
        );
        if (boxes.isEmpty) return;
        final paint = Paint()
          ..color = palette.word
          ..style = PaintingStyle.fill;
        for (final box in boxes) {
          final rect = Rect.fromLTRB(
            box.left - 2.0,
            box.top,
            box.right + 2.0,
            box.bottom,
          );
          canvas.drawRRect(
            RRect.fromRectAndRadius(rect, const Radius.circular(3)),
            paint,
          );
        }
      case _ReadAlongPaintPass.foregroundOverlay:
        if (state.mode == ReadAlongMode.sentence) {
          final segments =
              _computeSentenceUnderlineSegmentsForPainter(tp, displaySpan);
          if (segments.isEmpty) return;
          final paint = Paint()
            ..color = palette.underline
            ..strokeWidth = kReadAlongSentenceUnderlineWidth
            ..strokeCap = StrokeCap.round
            ..style = PaintingStyle.stroke;
          for (final seg in segments) {
            canvas.drawLine(
              Offset(seg.left, seg.y),
              Offset(seg.right, seg.y),
              paint,
            );
          }
        } else if (state.mode == ReadAlongMode.word) {
          final boxes = tp.getBoxesForSelection(
            TextSelection(
              baseOffset: displaySpan.start,
              extentOffset: displaySpan.end,
            ),
          );
          if (boxes.isEmpty) return;
          if (palette.hasDistinctWordInk) {
            // Rare Custom palettes whose word tint requires a distinct wordInk:
            // paint an opaque pill and recolor only the active word's glyphs
            // inside a bounded saveLayer so SelectableText identity and all
            // neighboring manual highlights / soft hyphens remain untouched.
            final pillPaint = Paint()
              ..color = palette.word
              ..style = PaintingStyle.fill;
            final clipPath = Path();
            Rect? clipBounds;
            for (final box in boxes) {
              final pillRect = Rect.fromLTRB(
                box.left - 2.0,
                box.top,
                box.right + 2.0,
                box.bottom,
              );
              canvas.drawRRect(
                RRect.fromRectAndRadius(pillRect, const Radius.circular(3)),
                pillPaint,
              );
              final glyphRect = Rect.fromLTRB(
                box.left,
                box.top,
                box.right,
                box.bottom,
              );
              clipPath.addRect(glyphRect);
              clipBounds = clipBounds == null
                  ? glyphRect
                  : clipBounds.expandToInclude(glyphRect);
            }
            if (clipBounds != null && !clipBounds.isEmpty) {
              canvas.save();
              canvas.clipPath(clipPath);
              canvas.saveLayer(
                clipBounds,
                Paint()
                  ..colorFilter = ColorFilter.mode(
                    palette.wordInk,
                    BlendMode.srcIn,
                  ),
              );
              tp.paint(canvas, Offset.zero);
              canvas.restore();
              canvas.restore();
            }
          } else {
            // Multiply in light themes keeps dark ink crisp while tinting over
            // manual range highlights; screen in dark themes keeps light ink
            // bright while warming over manual highlights.
            final blendPaint = Paint()
              ..color = palette.word
              ..blendMode =
                  palette.isDark ? BlendMode.screen : BlendMode.multiply
              ..style = PaintingStyle.fill;
            for (final box in boxes) {
              final rect = Rect.fromLTRB(
                box.left - 2.0,
                box.top,
                box.right + 2.0,
                box.bottom,
              );
              canvas.drawRRect(
                RRect.fromRectAndRadius(rect, const Radius.circular(3)),
                blendPaint,
              );
            }
          }
        }
    }
  }

  static bool _spansEqual(
    List<({int start, int end})> a,
    List<({int start, int end})> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  bool shouldRepaint(covariant ReadAlongLayerPainter oldDelegate) =>
      oldDelegate.typography.displayText != typography.displayText ||
      oldDelegate.typography.style != typography.style ||
      oldDelegate.typography.textAlign != typography.textAlign ||
      oldDelegate.typography.hasIndent != typography.hasIndent ||
      oldDelegate.typography.hasDropCap != typography.hasDropCap ||
      oldDelegate.typography.span != typography.span ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.textScaler != textScaler ||
      oldDelegate.locale != locale ||
      oldDelegate.textHeightBehavior != textHeightBehavior ||
      oldDelegate._listenable != _listenable ||
      oldDelegate._pass != _pass ||
      oldDelegate.palette != palette ||
      !_spansEqual(oldDelegate.rangeHighlightSpans, rangeHighlightSpans);
}

class _ReadAlongParagraphText extends StatefulWidget {
  final String text;
  final FocusNode focusNode;
  final String segmentId;
  final int startWordIndex;
  final int wordCount;
  final _ReadAlongHighlightController? readAlongController;
  final void Function(Object token, bool active)? onSelectionActiveChanged;
  final VoidCallback? onTap;
  final List<_ResolvedRangeHighlight> rangeHighlights;
  final TextStyle baseStyle;
  final ReaderPalette palette;
  final bool justify;
  final bool indent;
  final bool dropCap;
  final ReaderParagraphPresentation? presentation;
  final int chunkCharOffset;
  /// Whether the paragraph's selection menu is open.
  final bool Function()? isMenuOpen;

  /// Builds the selection menu. `pressAndHold` is true while the selection
  /// came from pressing and holding the paragraph: that gesture opens the
  /// paragraph menu, and only a selection chosen by dragging gets the range
  /// menu.
  final Widget Function(
    BuildContext context,
    EditableTextState state,
    ParagraphTypography typography,
    VoidCallback onSelectionDismissed,
    bool pressAndHold,
  ) contextMenuBuilder;

  const _ReadAlongParagraphText({
    super.key,
    required this.text,
    required this.focusNode,
    required this.segmentId,
    required this.startWordIndex,
    required this.wordCount,
    required this.readAlongController,
    this.onSelectionActiveChanged,
    this.isMenuOpen,
    this.onTap,
    required this.rangeHighlights,
    required this.baseStyle,
    required this.palette,
    required this.justify,
    required this.indent,
    required this.dropCap,
    this.presentation,
    this.chunkCharOffset = 0,
    required this.contextMenuBuilder,
  });

  @override
  State<_ReadAlongParagraphText> createState() =>
      _ReadAlongParagraphTextState();
}

class _ReadAlongParagraphTextState extends State<_ReadAlongParagraphText>
    with WidgetsBindingObserver {
  _ReadAlongRowKey? _subscribedKey;
  ValueListenable<_RowReadAlongState?>? _notifier;
  final _layoutCache = _CachedParagraphLayout();
  final _selectionToken = Object();
  bool _hasActiveSelection = false;

  _ReadAlongRowKey? get _desiredKey =>
      widget.readAlongController != null && widget.wordCount > 0
          ? (
              segmentId: widget.segmentId,
              startWordIndex: widget.startWordIndex,
              wordCount: widget.wordCount,
            )
          : null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.focusNode.addListener(_handleFocusChanged);
    _syncSubscription(null);
  }

  @override
  void didUpdateWidget(covariant _ReadAlongParagraphText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.focusNode != oldWidget.focusNode) {
      oldWidget.focusNode.removeListener(_handleFocusChanged);
      widget.focusNode.addListener(_handleFocusChanged);
    }
    final rowIdentityChanged = oldWidget.text != widget.text ||
        oldWidget.segmentId != widget.segmentId ||
        oldWidget.startWordIndex != widget.startWordIndex ||
        oldWidget.wordCount != widget.wordCount ||
        oldWidget.justify != widget.justify ||
        oldWidget.indent != widget.indent ||
        oldWidget.dropCap != widget.dropCap ||
        oldWidget.presentation != widget.presentation ||
        oldWidget.chunkCharOffset != widget.chunkCharOffset;
    if (_hasActiveSelection &&
        (rowIdentityChanged ||
            oldWidget.onSelectionActiveChanged !=
                widget.onSelectionActiveChanged)) {
      _hasActiveSelection = false;
      oldWidget.onSelectionActiveChanged?.call(_selectionToken, false);
    }
    if (oldWidget.readAlongController != widget.readAlongController ||
        _subscribedKey != _desiredKey) {
      _syncSubscription(oldWidget.readAlongController);
    }
  }

  void _syncSubscription(_ReadAlongHighlightController? oldController) {
    final oldKey = _subscribedKey;
    if (oldKey != null && oldController != null) {
      oldController.release(oldKey);
    }
    _subscribedKey = null;
    _notifier = null;
    final nextKey = _desiredKey;
    final controller = widget.readAlongController;
    if (nextKey != null && controller != null) {
      _subscribedKey = nextKey;
      _notifier = controller.acquire(nextKey);
    }
  }

  void _setSelectionActive(bool active) {
    if (active == _hasActiveSelection) return;
    _hasActiveSelection = active;
    widget.onSelectionActiveChanged?.call(_selectionToken, active);
  }

  bool _hasNonCollapsedSelection() {
    final selection = _editableTextState()?.textEditingValue.selection;
    return selection != null && selection.isValid && !selection.isCollapsed;
  }

  void _clearPaintedSelection() {
    final controller = _editableTextState()?.widget.controller;
    if (controller != null && controller.selection.isValid) {
      controller.value = TextEditingValue(text: controller.text);
    }
  }

  void _handleFocusChanged() {
    if (widget.focusNode.hasFocus) {
      final active = _hasNonCollapsedSelection();
      if (active) {
        final editable = _editableTextState();
        if (editable != null && editable.mounted) {
          // EditableText._handleFocusChanged skips setState on focus regain for
          // read-only fields with a valid selection, leaving
          // renderEditable.hasFocus stale after an app switch.
          editable.renderEditable.hasFocus = true;
        }
      }
      _setSelectionActive(active);
      return;
    }
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    // SelectableText clears its selection on blur only while `resumed`, so it
    // survives an app switch (`FocusManager` suspends primary focus onto
    // `rootScope`). Keep both the painted selection and `_hasActiveSelection`
    // across that suspension; on any other blur (including no lifecycle or a
    // blur while inactive/hidden/paused), clear both so no zombie selection
    // stays painted (brief 40 C4).
    final suspendedForAppSwitch = lifecycle != null &&
        lifecycle != AppLifecycleState.resumed &&
        FocusManager.instance.primaryFocus == FocusManager.instance.rootScope;
    if (suspendedForAppSwitch) return;
    _setSelectionActive(false);
    if (lifecycle == AppLifecycleState.resumed) return;
    _clearPaintedSelection();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    if (!_hasActiveSelection && !_hasNonCollapsedSelection()) return;
    // FocusManager's observer runs first and schedules focus restoration via a
    // microtask. If focus moved elsewhere while inactive/hidden/paused, this
    // paragraph will not regain focus on resume; drop any suspended selection.
    scheduleMicrotask(() {
      if (!mounted || widget.focusNode.hasFocus) return;
      _setSelectionActive(false);
      _clearPaintedSelection();
    });
  }

  SelectionChangedCause? _lastSelectionCause;

  /// Where a primary mouse press began, while it is held (C4).
  Offset? _mouseDownAt;
  bool _mouseDragged = false;

  void _handleMouseDown(PointerDownEvent event) {
    final primaryMouse =
        event.kind == ui.PointerDeviceKind.mouse &&
        event.buttons == kPrimaryMouseButton;
    _mouseDownAt = isDesktop && primaryMouse ? event.position : null;
    _mouseDragged = false;
  }

  void _handleMouseMove(PointerMoveEvent event) {
    final start = _mouseDownAt;
    if (start != null && (event.position - start).distance > 2) {
      _mouseDragged = true;
    }
  }

  /// After a mouse drag selects words on Windows and Linux, the range menu
  /// opens on mouse-up (brief 40 C4).
  void _handleMouseUp(PointerUpEvent event) {
    final dragged = _mouseDownAt != null && _mouseDragged;
    _mouseDownAt = null;
    _mouseDragged = false;
    if (!dragged) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final editable = _editableTextState();
      final selection = editable?.textEditingValue.selection;
      if (editable == null ||
          selection == null ||
          !selection.isValid ||
          selection.isCollapsed) {
        return;
      }
      editable.showToolbar();
    });
    // Nothing else may schedule a frame after a mouse-up.
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  EditableTextState? _editableTextState() => _findEditableTextState(context);

  // A phone or tablet has no paragraph menu on a right-click, so there the
  // open range menu stays wherever the mouse clicks.
  bool _shouldSwallowSecondaryPointerDown(Offset globalPosition) =>
      (widget.isMenuOpen?.call() ?? false) &&
      (!isDesktop ||
          _isPointInSelection(_editableTextState(), globalPosition));

  void _handleSelectionChanged(
    TextSelection selection,
    SelectionChangedCause? cause,
  ) {
    _lastSelectionCause = cause;
    final active = selection.isValid && !selection.isCollapsed;
    _setSelectionActive(active);
  }

  void _copySelectionSource(ParagraphTypography typography) {
    final selection = _editableTextState()?.textEditingValue.selection;
    if (selection == null || !selection.isValid || selection.isCollapsed) {
      return;
    }
    Clipboard.setData(
      ClipboardData(
        text: typography.copySourceTextForDisplayRange(
          selection.start,
          selection.end,
        ),
      ),
    );
  }

  void _handleToolbarSelectionDismissed() {
    _setSelectionActive(false);
    widget.focusNode.unfocus();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _setSelectionActive(false);
    widget.focusNode.removeListener(_handleFocusChanged);
    _layoutCache.dispose();
    final key = _subscribedKey;
    if (key != null && widget.readAlongController != null) {
      widget.readAlongController!.release(key);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final effectiveStyle =
        _resolveEffectiveTextStyle(context, widget.baseStyle);
    final typography = _ParagraphTypography(
      widget.text,
      style: effectiveStyle,
      justify: widget.justify,
      indent: widget.indent,
      dropCap: widget.dropCap,
      dropCapColor: widget.palette.accent,
      presentation: widget.presentation,
      chunkCharOffset: widget.chunkCharOffset,
    );
    final mappedHighlights = widget.rangeHighlights.isEmpty
        ? const <SourceRangeHighlightSpan>[]
        : [
            for (final r in widget.rangeHighlights)
              (start: r.start, end: r.end, color: r.color.fill),
          ];

    Widget selectable = SelectableText.rich(
      TextSpan(
        style: typography.style,
        children: typography.composeSpans(mappedHighlights),
      ),
      focusNode: widget.focusNode,
      style: typography.style,
      textAlign: typography.textAlign,
      onTap: widget.onTap,
      onSelectionChanged: _handleSelectionChanged,
      contextMenuBuilder: (ctx, state) => widget.contextMenuBuilder(
        ctx,
        state,
        typography,
        _handleToolbarSelectionDismissed,
        _lastSelectionCause == SelectionChangedCause.longPress,
      ),
    );
    // A right-click over the selection while the menu is open keeps it as it
    // is: Flutter's own right-click would toggle it closed (C4). On desktop a
    // click outside the selection falls through to open the whole-paragraph
    // menu.
    selectable = RawGestureDetector(
      gestures: <Type, GestureRecognizerFactory>{
        _SelectionSecondaryKeepMenuRecognizer:
            GestureRecognizerFactoryWithHandlers<
                _SelectionSecondaryKeepMenuRecognizer>(
          () => _SelectionSecondaryKeepMenuRecognizer(
            shouldSwallow: _shouldSwallowSecondaryPointerDown,
          ),
          (instance) {
            instance.shouldSwallow = _shouldSwallowSecondaryPointerDown;
          },
        ),
      },
      child: selectable,
    );
    if (isDesktop) {
      selectable = Actions(
        actions: <Type, Action<Intent>>{
          // Ctrl+C copies the source words, as the menu's Copy does, without
          // the indent or soft hyphens of the display text.
          CopySelectionTextIntent: CallbackAction<CopySelectionTextIntent>(
            onInvoke: (intent) {
              // Cut leaves read-only text alone, as Flutter's own action.
              if (!intent.collapseSelection) _copySelectionSource(typography);
              return null;
            },
          ),
        },
        child: selectable,
      );
    }
    selectable = Listener(
      onPointerDown: _handleMouseDown,
      onPointerMove: _handleMouseMove,
      onPointerUp: _handleMouseUp,
      child: selectable,
    );
    final notifier = _notifier;
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final textHeightBehavior = DefaultTextHeightBehavior.maybeOf(context);

    if (notifier == null) {
      if (!typography.hasSoftHyphens) return selectable;
      return CustomPaint(
        foregroundPainter: SoftHyphenOverlayPainter._(
          typography: typography,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          layoutCache: _layoutCache,
        ),
        child: selectable,
      );
    }

    final rangeHighlightSpans = widget.rangeHighlights.isEmpty
        ? const <({int start, int end})>[]
        : List<({int start, int end})>.unmodifiable([
            for (final r in widget.rangeHighlights)
              if (math.max(0, math.min(r.end, widget.text.length)) >
                  math.max(0, math.min(r.start, widget.text.length)))
                (
                  start: math.max(0, math.min(r.start, widget.text.length)),
                  end: math.max(0, math.min(r.end, widget.text.length)),
                ),
          ]);

    return RepaintBoundary(
      child: CustomPaint(
        painter: ReadAlongLayerPainter._(
          typography: typography,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          listenable: notifier,
          layoutCache: _layoutCache,
          pass: _ReadAlongPaintPass.wordBackground,
          palette: widget.palette,
          rangeHighlightSpans: rangeHighlightSpans,
        ),
        foregroundPainter: ReadAlongLayerPainter._(
          typography: typography,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          listenable: notifier,
          layoutCache: _layoutCache,
          pass: _ReadAlongPaintPass.foregroundOverlay,
          palette: widget.palette,
          rangeHighlightSpans: rangeHighlightSpans,
        ),
        child: selectable,
      ),
    );
  }
}

EditableTextState? _findEditableTextState(BuildContext? context) {
  if (context == null) return null;
  EditableTextState? found;
  void visit(Element element) {
    if (found != null) return;
    if (element is StatefulElement && element.state is EditableTextState) {
      found = element.state as EditableTextState;
      return;
    }
    element.visitChildElements(visit);
  }

  context.visitChildElements(visit);
  return found;
}

bool _isPointInSelection(EditableTextState? editable, Offset globalPosition) {
  if (editable == null || !editable.mounted) return false;
  final selection = editable.textEditingValue.selection;
  if (!selection.isValid || selection.isCollapsed) return false;
  final renderEditable = editable.renderEditable;
  if (!renderEditable.attached || !renderEditable.hasSize) return false;
  final localPos = renderEditable.globalToLocal(globalPosition);
  for (final box in renderEditable.getBoxesForSelection(selection)) {
    if (box.toRect().contains(localPos)) return true;
  }
  return false;
}

class _SelectionSecondaryKeepMenuRecognizer extends EagerGestureRecognizer {
  _SelectionSecondaryKeepMenuRecognizer({required this.shouldSwallow})
      : super(
          supportedDevices: const {ui.PointerDeviceKind.mouse},
          allowedButtonsFilter: (buttons) => buttons == kSecondaryMouseButton,
        );

  bool Function(Offset globalPosition) shouldSwallow;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      super.isPointerAllowed(event) && shouldSwallow(event.position);
}

/// Lightweight foreground painter used when a justified paragraph contains
/// `U+00AD` soft hyphens and has no active read-along controller attached.
class SoftHyphenOverlayPainter extends CustomPainter {
  final ParagraphTypography typography;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;
  final TextHeightBehavior? textHeightBehavior;
  final _CachedParagraphLayout _layoutCache;

  SoftHyphenOverlayPainter._({
    required this.typography,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
    required this.textHeightBehavior,
    required _CachedParagraphLayout layoutCache,
  }) : _layoutCache = layoutCache;

  @visibleForTesting
  List<Offset> computeLineEndHyphenOffsets(Size size) {
    if (!typography.hasSoftHyphens || size.width <= 0) return const [];
    final tp = _layoutCache.layoutFor(
      span: typography.span,
      textAlign: typography.textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: size.width,
    );
    return _layoutCache
        .lineEndHyphensFor(
          tp: tp,
          displayText: typography.displayText,
          style: typography.style,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
        )
        .offsets;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (!typography.hasSoftHyphens || size.width <= 0) return;
    final tp = _layoutCache.layoutFor(
      span: typography.span,
      textAlign: typography.textAlign,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: size.width,
    );
    final hyphens = _layoutCache.lineEndHyphensFor(
      tp: tp,
      displayText: typography.displayText,
      style: typography.style,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
    );
    for (final offset in hyphens.offsets) {
      hyphens.hyphenPainter.paint(canvas, offset);
    }
  }

  @override
  bool shouldRepaint(covariant SoftHyphenOverlayPainter oldDelegate) =>
      oldDelegate.typography.displayText != typography.displayText ||
      oldDelegate.typography.style != typography.style ||
      oldDelegate.typography.textAlign != typography.textAlign ||
      oldDelegate.typography.span != typography.span ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.textScaler != textScaler ||
      oldDelegate.locale != locale ||
      oldDelegate.textHeightBehavior != textHeightBehavior;
}

/// Focused widget-test harness exposing `_ParagraphRow` and read-along painting
/// with explicit typography/palette inputs.
@visibleForTesting
class ReaderParagraphRowTestHarness extends StatefulWidget {
  final String text;
  final String segmentId;
  final int startWordIndex;
  final int wordCount;
  final ReadAlongHighlight? highlight;
  final ReadAlongMode readAlongMode;
  final bool hasAudio;
  final bool hasAlignment;
  final HighlightColor defaultHighlightColor;
  final ReaderPalette palette;
  final TextStyle bodyStyle;
  final bool justify;
  final bool indent;
  final bool dropCap;
  final double paragraphSpacing;
  final double horizontalMargin;
  final bool isLastOnPage;
  final List<Annotation> existingAnnotations;
  final Annotation? wholeHighlight;
  final List<({int start, int end, HighlightColor color})> rangeHighlights;
  final bool hasBookmark;
  final Annotation? note;
  final void Function(Object token, bool active)? onSelectionActiveChanged;
  final VoidCallback? onTap;
  final void Function(String actionType, {HighlightColor? color, String? id})?
      onAction;
  final void Function(
    String actionType,
    int start,
    int end,
    String quote,
    HighlightColor? color,
  )? onSelectionAction;

  const ReaderParagraphRowTestHarness({
    super.key,
    required this.text,
    this.segmentId = 'seg-1',
    this.startWordIndex = 0,
    required this.wordCount,
    this.highlight,
    this.readAlongMode = ReadAlongMode.off,
    this.hasAudio = true,
    this.hasAlignment = true,
    this.defaultHighlightColor = HighlightColor.amber,
    this.palette = ReaderPalette.paper,
    this.bodyStyle = const TextStyle(fontSize: 18.0, height: 1.5),
    this.justify = false,
    this.indent = false,
    this.dropCap = false,
    this.paragraphSpacing = _kParagraphSpacing,
    this.horizontalMargin = 0.0,
    this.isLastOnPage = false,
    this.existingAnnotations = const [],
    this.wholeHighlight,
    this.rangeHighlights = const [],
    this.hasBookmark = false,
    this.note,
    this.onSelectionActiveChanged,
    this.onTap,
    this.onAction,
    this.onSelectionAction,
  });

  @override
  State<ReaderParagraphRowTestHarness> createState() =>
      _ReaderParagraphRowTestHarnessState();
}

class _ReaderParagraphRowTestHarnessState
    extends State<ReaderParagraphRowTestHarness> {
  final _controller = _ReadAlongHighlightController();

  @override
  void initState() {
    super.initState();
    _controller.update(widget.highlight, widget.readAlongMode);
  }

  @override
  void didUpdateWidget(covariant ReaderParagraphRowTestHarness oldWidget) {
    super.didUpdateWidget(oldWidget);
    _controller.update(widget.highlight, widget.readAlongMode);
  }

  @override
  void dispose() {
    _controller.markDisposed();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _ParagraphRow(
      text: widget.text,
      segmentId: widget.segmentId,
      startWordIndex: widget.startWordIndex,
      wordCount: widget.wordCount,
      readAlongController: widget.readAlongMode == ReadAlongMode.off &&
              widget.highlight == null
          ? null
          : _controller,
      onSelectionActiveChanged: widget.onSelectionActiveChanged,
      onTap: widget.onTap,
      isContinuationStart: false,
      isContinuationEnd: false,
      isLastOnPage: widget.isLastOnPage,
      horizontalMargin: widget.horizontalMargin,
      resolvedAnnotations: _ResolvedChunkAnnotations(
        wholeHighlight: widget.wholeHighlight,
        rangeHighlights: widget.rangeHighlights,
        hasBookmark: widget.hasBookmark,
        note: widget.note,
      ),
      palette: widget.palette,
      bodyStyle: widget.bodyStyle,
      justify: widget.justify,
      indent: widget.indent,
      dropCap: widget.dropCap,
      paragraphSpacing: widget.paragraphSpacing,
      hasAudio: widget.hasAudio,
      hasAlignment: widget.hasAlignment,
      defaultHighlightColor: widget.defaultHighlightColor,
      existingAnnotations: widget.existingAnnotations,
      onMenu: (globalPos) async {
        final action = await _showSelectionMenu(
          context: context,
          anchor: globalPos,
          hasAudio: widget.hasAudio,
          hasAlignment: widget.hasAlignment,
          defaultHighlightColor: widget.defaultHighlightColor,
          existing: widget.existingAnnotations,
          palette: widget.palette,
        );
        if (action == null) return;
        if (action.type == _ParaActionType.copy) {
          await Clipboard.setData(ClipboardData(text: widget.text));
        }
        widget.onAction?.call(
          action.type.name,
          color: action.color,
          id: action.annotationId,
        );
      },
      onDirectAction: (action) {
        if (action.type == _ParaActionType.copy) {
          Clipboard.setData(ClipboardData(text: widget.text));
        }
        widget.onAction?.call(
          action.type.name,
          color: action.color,
          id: action.annotationId,
        );
      },
      onSelectionAction: (type, start, end, quote, color) {
        widget.onSelectionAction?.call(type.name, start, end, quote, color);
      },
    );
  }
}

/// Slim attach-audiobook strip shown at the bottom of the reader when no
/// audio is attached. Mirrors `attachAudiobookBar` in
/// `App/ReaderView.swift`: speaker icon + "No audiobook attached" + saddle
/// `+ Attach…` pill.

class _AlignBanner extends StatefulWidget {
  final AlignStage stage;
  final ReaderPalette palette;
  final bool isCancelling;
  final VoidCallback onOpenFullscreen;
  final VoidCallback onCancel;

  const _AlignBanner({
    required this.stage,
    required this.palette,
    required this.isCancelling,
    required this.onOpenFullscreen,
    required this.onCancel,
  });

  @override
  State<_AlignBanner> createState() => _AlignBannerState();
}

/// Per-second elapsed counter for alignment phases. Resets at every phase
/// boundary so the visible time always reflects the current phase, not
/// total alignment time. Only ticks on phases that take long enough to
/// warrant it (transcribe, align) — short phases like "downloading" don't
/// start the timer, since the indeterminate spinner is enough.
mixin _AlignmentTickerMixin<T extends StatefulWidget> on State<T> {
  Timer? _ticker;
  Duration _elapsed = Duration.zero;

  Duration get elapsed => _elapsed;
  bool get tickerActive => _ticker != null;

  void resetTickerForLabel(String label) {
    _ticker?.cancel();
    _ticker = null;
    _elapsed = Duration.zero;
    final s = label.toLowerCase();
    if (s.contains('transcrib') || s.contains('align')) {
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsed += const Duration(seconds: 1));
      });
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }
}

class _AlignBannerState extends State<_AlignBanner>
    with _AlignmentTickerMixin {
  @override
  void initState() {
    super.initState();
    resetTickerForLabel(widget.stage.label);
  }

  @override
  void didUpdateWidget(covariant _AlignBanner old) {
    super.didUpdateWidget(old);
    if (widget.stage.label != old.stage.label) {
      resetTickerForLabel(widget.stage.label);
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final surface = readerSurfaceChrome(palette);
    final pct = widget.stage.fraction == null
        ? null
        : (widget.stage.fraction!.clamp(0.0, 1.0) * 100).round();
    final trailingMeta = widget.isCancelling
        ? null
        : (pct != null
              ? '$pct%'
              : (tickerActive ? formatDuration(elapsed) : null));
    return Material(
      key: const ValueKey<String>('reader_alignment_banner'),
      color: surface,
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: palette.line)),
        ),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                label:
                    '${widget.stage.label}. Tap to open full alignment progress.',
                excludeSemantics: true,
                child: InkWell(
                  key: const ValueKey<String>('reader_alignment_banner_open'),
                  onTap: widget.onOpenFullscreen,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            value: widget.isCancelling
                                ? null
                                : widget.stage.fraction,
                            valueColor: AlwaysStoppedAnimation(palette.accent),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            widget.stage.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.ink,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        if (trailingMeta != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            trailingMeta,
                            style: TextStyle(
                              color: palette.muted,
                              fontSize: 12,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                        const SizedBox(width: 4),
                        Icon(
                          Icons.chevron_right,
                          size: 16,
                          color: palette.muted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            TextButton(
              key: const ValueKey<String>('reader_alignment_banner_cancel'),
              onPressed: widget.isCancelling ? null : widget.onCancel,
              style: TextButton.styleFrom(
                foregroundColor: palette.accent,
                disabledForegroundColor: palette.muted,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(44, 36),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                widget.isCancelling ? 'Cancelling…' : 'Cancel',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 4),
          ],
        ),
      ),
    );
  }
}

enum _ParaActionType {
  highlight,
  bookmark,
  note,
  copy,
  play,
  remove,

  /// Removes every bookmark on the paragraph, duplicates included (C3).
  removeBookmarks,

  /// Opens the note named by [_ParaAction.annotationId] for reading and
  /// editing.
  viewNote,
}

class _ParaAction {
  final _ParaActionType type;
  final HighlightColor? color;

  /// Set for `remove` actions — the specific annotation to drop. Null for
  /// every other action type.
  final String? annotationId;
  const _ParaAction.highlight(HighlightColor c)
      : type = _ParaActionType.highlight,
        color = c,
        annotationId = null;
  const _ParaAction.bookmark()
      : type = _ParaActionType.bookmark,
        color = null,
        annotationId = null;
  const _ParaAction.note()
      : type = _ParaActionType.note,
        color = null,
        annotationId = null;
  const _ParaAction.copy()
      : type = _ParaActionType.copy,
        color = null,
        annotationId = null;
  const _ParaAction.play()
      : type = _ParaActionType.play,
        color = null,
        annotationId = null;
  const _ParaAction.removeOne(String id)
      : type = _ParaActionType.remove,
        color = null,
        annotationId = id;
  const _ParaAction.removeBookmarks()
      : type = _ParaActionType.removeBookmarks,
        color = null,
        annotationId = null;
  const _ParaAction.viewNote(String id)
      : type = _ParaActionType.viewNote,
        color = null,
        annotationId = id;
}

/// The note's name in the paragraph menu and its screen-reader actions, as
/// Apple's `ParagraphRow.notePreview`.
String _notePreview(Annotation note) {
  final text = note.note ?? '';
  final snippet = text.length > 40 ? text.substring(0, 40) : text;
  return 'Note: $snippet${text.length > 40 ? '…' : ''}';
}

/// "Remove Highlight", or with the highlighted words when the paragraph holds
/// more than one highlight, so each removal names its own.
String _highlightRemovalLabel(Annotation highlight, int highlightCount) {
  if (highlightCount <= 1) return 'Remove Highlight';
  final quote = highlight.quote.trim();
  final short = quote.length > 28 ? '${quote.substring(0, 28)}…' : quote;
  return 'Remove Highlight: “$short”';
}

/// [labels], with a later repeat of a label numbered: "Note: Hi", "Note: Hi
/// (2)".
List<String> _distinctLabels(List<String> labels) {
  final seen = <String, int>{};
  return [
    for (final label in labels)
      switch (seen.update(label, (count) => count + 1, ifAbsent: () => 1)) {
        1 => label,
        final count => '$label ($count)',
      },
  ];
}

String _highlightColorName(HighlightColor color) =>
    '${color.name[0].toUpperCase()}${color.name.substring(1)}';

/// Anchored paragraph action menu (used by desktop hover `⋯`, desktop
/// right-click, empty-area long-press, keyboard `Shift+F10` / `ContextMenu`,
/// and screen-reader `Paragraph actions`).
Future<_ParaAction?> _showSelectionMenu({
  required BuildContext context,
  required Offset anchor,
  required bool hasAudio,
  required bool hasAlignment,
  required List<Annotation> existing,
  HighlightColor defaultHighlightColor = HighlightColor.amber,
  ReaderPalette? palette,
}) {
  final effectivePalette = palette ?? _defaultReaderPalette(context);
  final readerTheme = buildReaderThemeData(
    effectivePalette,
    platform: Theme.of(context).platform,
  );
  return showAppGeneralDialog<_ParaAction>(
    context: context,
    anchorPoint: anchor,
    preferBottomOnHorizontalFold: false,
    barrierDismissible: true,
    barrierLabel: 'Paragraph actions',
    barrierColor: Colors.black.withValues(alpha: 0.14),
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (dialogCtx, _, _) => Theme(
      data: readerTheme,
      child: LayoutBuilder(
        builder: (layoutCtx, constraints) {
          final subScreen = appModalSubScreenOf(layoutCtx);
          final size = Size(
            constraints.hasBoundedWidth
                ? constraints.maxWidth
                : subScreen.width,
            constraints.hasBoundedHeight
                ? constraints.maxHeight
                : subScreen.height,
          );
          final localAnchor = anchor - subScreen.topLeft;
          final menuWidth = (size.width - 32)
              .clamp(
                math.min(240.0, math.max(0.0, size.width - 32)),
                320.0,
              )
              .toDouble();
          final left = (localAnchor.dx - menuWidth / 2)
              .clamp(16.0, math.max(16.0, size.width - menuWidth - 16.0))
              .toDouble();
          final tipDx = (localAnchor.dx - left)
              .clamp(20.0, math.max(20.0, menuWidth - 20.0))
              .toDouble();
          final showAbove = localAnchor.dy > size.height / 2;
          // Placed from the card's real height, so opening the Highlight
          // submenu or a note's items moves it up instead of off screen.
          return CustomSingleChildLayout(
            delegate: _ParagraphMenuPlacement(
              anchorAbove: localAnchor,
              anchorBelow: localAnchor + const Offset(0, 12),
              preferAbove: showAbove,
              left: left,
              width: menuWidth,
            ),
            child: _SelectionMenu(
              hasAudio: hasAudio,
              hasAlignment: hasAlignment,
              defaultHighlightColor: defaultHighlightColor,
              existing: existing,
              tipDx: tipDx,
              tipUp: !showAbove,
              palette: effectivePalette,
            ),
          );
        },
      ),
    ),
  );
}

/// Places a paragraph or selection menu above [anchorAbove] or below
/// [anchorBelow], from the card's real height, and keeps the whole card on
/// screen as it grows (opening the Highlight submenu or a note's items moves
/// it up instead of off screen).
class _ParagraphMenuPlacement extends SingleChildLayoutDelegate {
  const _ParagraphMenuPlacement({
    required this.anchorAbove,
    required this.anchorBelow,
    required this.preferAbove,
    this.flips = false,
    this.left,
    this.width,
    this.side,
  });

  final Offset anchorAbove;
  final Offset anchorBelow;
  final bool preferAbove;

  /// Whether the card may take the other side when it does not fit.
  final bool flips;

  /// A fixed left edge and width, or centred on the anchor.
  final double? left;
  final double? width;

  /// Where a flipping menu keeps the side it took for its anchor, so
  /// opening a submenu grows it on that side (scrolling within the screen)
  /// instead of jumping across the anchor. When the anchor moves (a scroll,
  /// a selection extended by keys) the side is decided again.
  final _MenuSide? side;

  static const _margin = 16.0;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        minWidth: width ?? 0.0,
        maxWidth: width ?? constraints.maxWidth,
        maxHeight: math.max(0.0, constraints.maxHeight - 2 * _margin),
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final fitsAbove = anchorAbove.dy - childSize.height >= _margin;
    final fitsBelow = anchorBelow.dy + childSize.height <= size.height - _margin;
    final kept = side != null && side!.anchor == (anchorAbove, anchorBelow)
        ? side!.above
        : null;
    final above =
        kept ??
        (!flips
            ? preferAbove
            : (preferAbove
                  ? fitsAbove || !fitsBelow
                  : !fitsBelow && fitsAbove));
    side
      ?..above = above
      ..anchor = (anchorAbove, anchorBelow);
    final wanted = above ? anchorAbove.dy - childSize.height : anchorBelow.dy;
    final top = wanted
        .clamp(
          _margin,
          math.max(_margin, size.height - childSize.height - _margin),
        )
        .toDouble();
    final x =
        left ??
        (anchorAbove.dx - childSize.width / 2)
            .clamp(
              _margin,
              math.max(_margin, size.width - childSize.width - _margin),
            )
            .toDouble();
    return Offset(x, top);
  }

  @override
  bool shouldRelayout(_ParagraphMenuPlacement oldDelegate) =>
      anchorAbove != oldDelegate.anchorAbove ||
      anchorBelow != oldDelegate.anchorBelow ||
      preferAbove != oldDelegate.preferAbove ||
      flips != oldDelegate.flips ||
      left != oldDelegate.left ||
      width != oldDelegate.width ||
      side != oldDelegate.side;
}

/// The side an open menu took over its anchor, and that anchor, null until
/// first laid out.
class _MenuSide {
  bool? above;
  (Offset, Offset)? anchor;
}

class _SelectionMenu extends StatelessWidget {
  final bool hasAudio;
  final bool hasAlignment;
  final HighlightColor defaultHighlightColor;
  final List<Annotation> existing;
  final double tipDx;
  final bool tipUp;
  final ReaderPalette palette;

  const _SelectionMenu({
    required this.hasAudio,
    required this.hasAlignment,
    required this.defaultHighlightColor,
    required this.existing,
    required this.tipDx,
    required this.tipUp,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final menu = _ParagraphMenuCard(
      palette: palette,
      hasAudio: hasAudio,
      hasAlignment: hasAlignment,
      defaultHighlightColor: defaultHighlightColor,
      existing: existing,
      onSelect: (action) => Navigator.of(context).pop(action),
      onDismiss: () => Navigator.of(context).pop(),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tipUp)
          CustomPaint(
            size: Size(tipDx + 12, 8),
            painter: _TipPainter(palette: palette, dx: tipDx, up: true),
          ),
        Flexible(child: menu),
        if (!tipUp)
          CustomPaint(
            size: Size(tipDx + 12, 8),
            painter: _TipPainter(palette: palette, dx: tipDx, up: false),
          ),
      ],
    );
  }
}

class _DismissParagraphMenuIntent extends Intent {
  const _DismissParagraphMenuIntent();
}

/// Shared accessible paragraph/selection action menu card styled with
/// [ReaderPalette] tokens and the system UI font (`mockup.html` panel 6).
///
/// The paragraph menu's order is Apple's (`ParagraphRow.paragraphMenu`):
/// Play from Here (only with an audiobook), Highlight (one submenu holding
/// the colors and Remove Highlight), Add Note…, Bookmark or Remove Bookmark,
/// each note's View and Delete, and Copy Paragraph last. A text selection
/// ([selectionOnly]) gets the range menu: Highlight, Add Note…, Copy.
class _ParagraphMenuCard extends StatefulWidget {
  final ReaderPalette palette;
  final bool hasAudio;
  final bool hasAlignment;
  final HighlightColor defaultHighlightColor;
  final List<Annotation> existing;
  final bool selectionOnly;
  final ValueChanged<_ParaAction> onSelect;
  final VoidCallback onDismiss;

  const _ParagraphMenuCard({
    required this.palette,
    required this.hasAudio,
    required this.hasAlignment,
    required this.defaultHighlightColor,
    required this.existing,
    this.selectionOnly = false,
    required this.onSelect,
    required this.onDismiss,
  });

  @override
  State<_ParagraphMenuCard> createState() => _ParagraphMenuCardState();
}

class _ParagraphMenuCardState extends State<_ParagraphMenuCard> {
  /// The open submenu: `highlight`, a note's id, or none.
  String? _expanded;

  void _toggle(String key) =>
      setState(() => _expanded = _expanded == key ? null : key);

  Widget _divider() =>
      Divider(height: 1, thickness: 0.5, color: widget.palette.line);

  Widget _swatches() {
    final palette = widget.palette;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          for (final c in HighlightColor.values)
            Semantics(
              button: true,
              label: 'Highlight ${_highlightColorName(c)}',
              child: Tooltip(
                message: 'Highlight ${_highlightColorName(c)}',
                child: InkWell(
                  onTap: () => widget.onSelect(_ParaAction.highlight(c)),
                  customBorder: const CircleBorder(),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: c.swatch,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: c == widget.defaultHighlightColor
                              ? palette.accent
                              : palette.line,
                          width: c == widget.defaultHighlightColor ? 2.0 : 1.0,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _items() {
    final palette = widget.palette;
    final onSelect = widget.onSelect;
    final highlights = [
      for (final a in widget.existing)
        if (a.kind == AnnotationKind.highlight) a,
    ];
    final notes = [
      for (final a in widget.existing)
        if (a.kind == AnnotationKind.note) a,
    ];
    final hasBookmark =
        widget.existing.any((a) => a.kind == AnnotationKind.bookmark);
    final highlightOpen = _expanded == 'highlight';

    final groups = <List<Widget>>[
      if (widget.hasAudio && !widget.selectionOnly)
        [
          // With an audiobook but no sync, the row shows disabled, as
          // Apple's menu item does.
          _MenuRow(
            icon: Icons.play_arrow_rounded,
            label: widget.hasAlignment
                ? 'Play from Here'
                : 'Play from Here (Align Audio First)',
            accent: widget.hasAlignment,
            disabled: !widget.hasAlignment,
            onTap: widget.hasAlignment
                ? () => onSelect(const _ParaAction.play())
                : null,
            palette: palette,
          ),
        ],
      [
        _MenuRow(
          icon: Icons.edit_outlined,
          label: 'Highlight',
          expanded: highlightOpen,
          onTap: () => _toggle('highlight'),
          palette: palette,
        ),
        if (highlightOpen) ...[
          _swatches(),
          if (!widget.selectionOnly)
            for (final h in highlights)
              _MenuRow(
                icon: Icons.format_color_reset_outlined,
                label: _highlightRemovalLabel(h, highlights.length),
                destructive: true,
                indent: true,
                onTap: () => onSelect(_ParaAction.removeOne(h.id)),
                palette: palette,
              ),
        ],
      ],
      [
        _MenuRow(
          icon: Icons.add_comment_outlined,
          label: 'Add Note…',
          onTap: () => onSelect(const _ParaAction.note()),
          palette: palette,
        ),
      ],
      if (!widget.selectionOnly)
        [
          hasBookmark
              ? _MenuRow(
                  icon: Icons.bookmark_remove_outlined,
                  label: 'Remove Bookmark',
                  destructive: true,
                  onTap: () => onSelect(const _ParaAction.removeBookmarks()),
                  palette: palette,
                )
              : _MenuRow(
                  icon: Icons.bookmark_outline,
                  label: 'Bookmark',
                  onTap: () => onSelect(const _ParaAction.bookmark()),
                  palette: palette,
                ),
        ],
      if (!widget.selectionOnly)
        for (final n in notes)
          [
            _MenuRow(
              icon: Icons.sticky_note_2_outlined,
              label: _notePreview(n),
              expanded: _expanded == n.id,
              onTap: () => _toggle(n.id),
              palette: palette,
            ),
            if (_expanded == n.id) ...[
              _MenuRow(
                icon: Icons.visibility_outlined,
                label: 'View',
                indent: true,
                onTap: () => onSelect(_ParaAction.viewNote(n.id)),
                palette: palette,
              ),
              _MenuRow(
                icon: Icons.delete_outline,
                label: 'Delete',
                destructive: true,
                indent: true,
                onTap: () => onSelect(_ParaAction.removeOne(n.id)),
                palette: palette,
              ),
            ],
          ],
      [
        _MenuRow(
          icon: Icons.copy_outlined,
          label: widget.selectionOnly ? 'Copy' : 'Copy Paragraph',
          onTap: () => onSelect(const _ParaAction.copy()),
          palette: palette,
        ),
      ],
    ];
    return [
      for (var i = 0; i < groups.length; i++) ...[
        if (i > 0) _divider(),
        ...groups[i],
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return FocusTraversalGroup(
      child: Shortcuts(
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.escape):
              _DismissParagraphMenuIntent(),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            _DismissParagraphMenuIntent:
                CallbackAction<_DismissParagraphMenuIntent>(
              onInvoke: (_) {
                widget.onDismiss();
                return null;
              },
            ),
          },
          child: Semantics(
            scopesRoute: true,
            namesRoute: true,
            explicitChildNodes: true,
            label: 'Paragraph actions',
            child: Material(
              color: Colors.transparent,
              child: Container(
                decoration: BoxDecoration(
                  color: palette.background,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: palette.line),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: palette.isDark ? 0.45 : 0.22,
                      ),
                      blurRadius: 30,
                      offset: const Offset(0, 10),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _items(),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TipPainter extends CustomPainter {
  final ReaderPalette palette;
  final double dx;
  final bool up;
  _TipPainter({required this.palette, required this.dx, required this.up});

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = palette.background;
    final stroke = Paint()
      ..color = palette.line
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    final path = Path();
    if (up) {
      path.moveTo(dx - 6, size.height);
      path.lineTo(dx, 0);
      path.lineTo(dx + 6, size.height);
    } else {
      path.moveTo(dx - 6, 0);
      path.lineTo(dx, size.height);
      path.lineTo(dx + 6, 0);
    }
    path.close();
    canvas.drawPath(path, fill);
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(covariant _TipPainter old) =>
      old.dx != dx || old.up != up || old.palette != palette;
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool accent;
  final bool destructive;
  final bool disabled;

  /// Non-null for a submenu row: whether its items show below it.
  final bool? expanded;

  /// Insets an item inside an open submenu.
  final bool indent;
  final VoidCallback? onTap;
  final ReaderPalette palette;

  const _MenuRow({
    required this.icon,
    required this.label,
    this.accent = false,
    this.destructive = false,
    this.disabled = false,
    this.expanded,
    this.indent = false,
    required this.onTap,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final textColor = disabled
        ? palette.muted
        : destructive
            ? Colors.redAccent
            : accent
                ? palette.accent
                : palette.ink;
    final iconColor = disabled
        ? palette.muted
        : destructive
            ? Colors.redAccent
            : palette.accent;
    // Menus use the app's system UI TextStyle rather than the book reading font.
    final uiBase = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    final labelStyle = uiBase.copyWith(
      color: textColor,
      fontSize: 15,
      fontWeight: accent ? FontWeight.w600 : FontWeight.w400,
    );
    return Semantics(
      button: true,
      enabled: !disabled,
      expanded: expanded,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: disabled ? null : onTap,
          child: Padding(
            padding: EdgeInsets.fromLTRB(indent ? 32 : 16, 12, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: Text(label, style: labelStyle),
                  ),
                ),
                const SizedBox(width: 12),
                Icon(icon, size: 18, color: iconColor),
                if (expanded != null) ...[
                  const SizedBox(width: 4),
                  Icon(
                    expanded! ? Icons.expand_less : Icons.expand_more,
                    size: 18,
                    color: iconColor,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AnnotationsSheet extends StatefulWidget {
  final AnnotationStore annotations;
  final StoredBook book;
  final ReaderPalette palette;
  final ValueChanged<Annotation> onJumpTo;
  final Future<String?> Function() onExport;
  final Future<String?> Function() onImport;

  const _AnnotationsSheet({
    required this.annotations,
    required this.book,
    required this.palette,
    required this.onJumpTo,
    required this.onExport,
    required this.onImport,
  });

  @override
  State<_AnnotationsSheet> createState() => _AnnotationsSheetState();
}

class _AnnotationsSheetState extends State<_AnnotationsSheet> {
  String? _statusMessage;
  bool _busy = false;

  Future<void> _runAction(Future<String?> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final message = await action();
      if (!mounted) return;
      if (message != null && message.isNotEmpty) {
        setState(() => _statusMessage = message);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = readerColorsFromPalette(widget.palette);
    return DraggableScrollableSheet(
      initialChildSize: 0.60,
      minChildSize: 0.35,
      maxChildSize: 0.92,
      expand: false,
      builder: (_, scroll) => Container(
        key: const ValueKey<String>('reader_annotations_sheet_surface'),
        decoration: BoxDecoration(
          color: colors.canvas,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
          border: Border(top: BorderSide(color: colors.hairline)),
        ),
        child: SafeArea(
          top: false,
          child: ListenableBuilder(
            listenable: widget.annotations,
            builder: (_, _) {
              final items = [...widget.annotations.items]
                ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
              return Column(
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
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                    child: Row(
                      children: [
                        Text(
                          'ANNOTATIONS',
                          style: TextStyle(
                            color: colors.inkMuted,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 1.5,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${items.length}',
                          style: TextStyle(
                            color: colors.inkMuted,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                    child: Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey<String>(
                              'annotations_export_button',
                            ),
                            onPressed: _busy || items.isEmpty
                                ? null
                                : () => _runAction(widget.onExport),
                            icon: const Icon(Icons.ios_share, size: 16),
                            label: const Text(
                              'Export',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: colors.ink,
                              disabledForegroundColor: colors.inkMuted
                                  .withValues(alpha: 0.45),
                              side: BorderSide(color: colors.hairline),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey<String>(
                              'annotations_import_button',
                            ),
                            onPressed: _busy
                                ? null
                                : () => _runAction(widget.onImport),
                            icon: const Icon(
                              Icons.file_open_outlined,
                              size: 16,
                            ),
                            label: const Text(
                              'Import',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: colors.ink,
                              disabledForegroundColor: colors.inkMuted
                                  .withValues(alpha: 0.45),
                              side: BorderSide(color: colors.hairline),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (_statusMessage != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: colors.canvasCool,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: colors.hairline),
                        ),
                        child: Text(
                          _statusMessage!,
                          key: const ValueKey<String>(
                            'annotations_import_result',
                          ),
                          style: TextStyle(color: colors.ink, fontSize: 12),
                        ),
                      ),
                    ),
                  Divider(height: 1, color: colors.hairline),
                  if (items.isEmpty)
                    Expanded(
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 36),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.bookmarks_outlined,
                                size: 44,
                                color: colors.inkMuted,
                              ),
                              const SizedBox(height: 12),
                              Text(
                                'No annotations yet.',
                                style: TextStyle(
                                  color: colors.ink,
                                  fontSize: 16,
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                'Use the bookmark icon in the reader’s top bar. '
                                '$_paragraphMenuHint to bookmark, highlight, or add a note.',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: colors.inkMuted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    Expanded(
                      child: ListView.separated(
                        controller: scroll,
                        itemCount: items.length,
                        separatorBuilder: (_, _) =>
                            Divider(height: 1, color: colors.hairline),
                        itemBuilder: (_, i) {
                          final a = items[i];
                          final segTitle =
                              widget.book.segments
                                  .firstWhere(
                                    (s) => s.id == a.segmentId,
                                    orElse: () => widget.book.segments.first,
                                  )
                                  .title ??
                              'Section';
                          return ListTile(
                            leading: _IconForKind(
                              a: a,
                              colors: colors,
                              bookmark: widget.palette.bookmark,
                            ),
                            title: Text(
                              a.quote,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: colors.ink),
                            ),
                            subtitle: Text(
                              a.note?.isNotEmpty == true
                                  ? '$segTitle  ·  ${a.note}'
                                  : segTitle,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: colors.inkMuted),
                            ),
                            trailing: IconButton(
                              icon: Icon(
                                Icons.delete_outline,
                                color: colors.inkMuted,
                              ),
                              onPressed: () =>
                                  widget.annotations.remove(a.id),
                            ),
                            onTap: () => widget.onJumpTo(a),
                          );
                        },
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// The paragraph margin mark: a small version of the theme's ribbon.
const Size _kParagraphBookmarkMarkSize = Size(8, 13);

/// How far in from a paragraph row's start edge its bookmark mark begins,
/// for a row with [startMargin] before its text: the mark ends 8 dp before
/// the text, or hangs outside a row without a margin.
double _paragraphMarkStartInset(double startMargin) =>
    (startMargin > 0 ? math.max(2.0, startMargin - 18.0) : -18.0) + 2.0;

class _IconForKind extends StatelessWidget {
  final Annotation a;
  final InkAndEchoColors colors;
  final double size;

  /// The theme's bookmark, drawn for a bookmark entry.
  final ReaderBookmarkStyle bookmark;
  const _IconForKind({
    super.key,
    required this.a,
    required this.colors,
    this.size = 24,
    required this.bookmark,
  });

  @override
  Widget build(BuildContext context) {
    switch (a.kind) {
      case AnnotationKind.highlight:
        return Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: a.color.swatch,
            shape: BoxShape.circle,
          ),
        );
      case AnnotationKind.bookmark:
        return SizedBox.square(
          dimension: size,
          child: Center(
            child: ReaderBookmarkRibbon(
              style: bookmark,
              size: Size(size * 0.5, size * 0.8),
            ),
          ),
        );
      case AnnotationKind.note:
        return Icon(
          Icons.sticky_note_2_outlined,
          color: colors.inkSoft,
          size: size,
        );
    }
  }
}

class _NotePromptDialog extends StatefulWidget {
  final String? initial;
  final ReaderPalette palette;

  const _NotePromptDialog({this.initial, required this.palette});

  @override
  State<_NotePromptDialog> createState() => _NotePromptDialogState();
}

class _NotePromptDialogState extends State<_NotePromptDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initial ?? '');
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final inkSoft = readerInkSoft(palette);
    return AlertDialog(
      key: const ValueKey<String>('reader_note_dialog'),
      scrollable: true,
      backgroundColor: palette.background,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: palette.line),
      ),
      title: Text(
        'Note',
        style: TextStyle(
          color: palette.ink,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 3,
        maxLines: 6,
        cursorColor: palette.accent,
        style: TextStyle(color: palette.ink),
        decoration: InputDecoration(
          hintText: 'Type your note…',
          hintStyle: TextStyle(color: palette.muted),
          enabledBorder: UnderlineInputBorder(
            borderSide: BorderSide(color: palette.line),
          ),
          focusedBorder: UnderlineInputBorder(
            borderSide: BorderSide(color: palette.accent, width: 1.5),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('Cancel', style: TextStyle(color: inkSoft)),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: Text('Save', style: TextStyle(color: palette.accent)),
        ),
      ],
    );
  }
}

