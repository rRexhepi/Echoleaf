// part-of header
part of 'reader_screen.dart';

// Read-along highlight palette matching Apple `App/Theme.swift`:
// - Word tint: `Theme.highlightWordSoft` — light (250, 221, 138), dark (120, 100, 62)
// - Sentence underline: `Theme.highlightSentence` (#C7973F) in light and dark
const _kReadAlongWordTintLight = Color.fromARGB(255, 250, 221, 138);
const _kReadAlongWordTintDark = Color.fromARGB(255, 120, 100, 62);
const _kReadAlongSentenceUnderline = Color.fromARGB(255, 199, 151, 63);

// Shared page, row, and note layout constants.
// Both `_ReaderPageMetrics` (measurement) and `_PageView`/`_ParagraphRow`
// (rendering) read these constants so measured breaks match drawn heights.
const _kParagraphSpacing = 14.0;
const _kParagraphMenuWidth = 28.0;
const _kParagraphMenuTopPadding = 2.0;
const _kParagraphMenuIconSize = 18.0;
const _kNoteTopSpacing = 6.0;
const _kNotePadding = EdgeInsets.fromLTRB(10, 6, 10, 8);
const _kNoteBorderWidth = 2.0;
const _kLayoutRoundingGuard = 0.5;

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

/// Annotations addressable from the `...` menu on a rendered chunk of source
/// paragraph [paragraphIndex]: includes all whole-paragraph marks for that
/// paragraph plus any range marks whose resolved paragraph span overlaps
/// `[chunkCharOffset, chunkCharOffset + chunkLength)`.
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
    if (a.isRange) {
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
    if (a.isRange) {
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
      } else if (a.kind == AnnotationKind.bookmark && isHeadChunk) {
        hasBookmark = true;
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
  final int screenWidth;
  final int screenHeight;
  final bool isMobilePlatform;
  final bool compact;
  final ReaderFont font;
  final double fontSize;
  final double lineSpacing;
  final ReaderMargins margins;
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
    required this.screenWidth,
    required this.screenHeight,
    required this.isMobilePlatform,
    required this.compact,
    required this.font,
    required this.fontSize,
    required this.lineSpacing,
    required this.margins,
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
    required Size screenSize,
    required bool isMobilePlatform,
    required bool compact,
    required ReaderSettings settings,
  }) =>
      _ReaderLayoutInputs(
        flooredWidth: viewportWidth.floor(),
        flooredHeight: viewportHeight.floor(),
        screenWidth: screenSize.width.floor(),
        screenHeight: screenSize.height.floor(),
        isMobilePlatform: isMobilePlatform,
        compact: compact,
        font: settings.font,
        fontSize: settings.fontSize(compact: compact),
        lineSpacing: settings.lineSpacing,
        margins: settings.margins,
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

  @override
  bool operator ==(Object other) =>
      other is _ReaderLayoutInputs &&
      other.flooredWidth == flooredWidth &&
      other.flooredHeight == flooredHeight &&
      other.screenWidth == screenWidth &&
      other.screenHeight == screenHeight &&
      other.isMobilePlatform == isMobilePlatform &&
      other.compact == compact &&
      other.font == font &&
      other.fontSize == fontSize &&
      other.lineSpacing == lineSpacing &&
      other.margins == margins &&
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
  int get hashCode => Object.hash(
        flooredWidth,
        flooredHeight,
        screenWidth,
        screenHeight,
        isMobilePlatform,
        compact,
        font,
        fontSize,
        lineSpacing,
        margins,
        justify,
        indent,
        dropCap,
        defaultTextStyle,
        textDirection,
        textScaler,
        locale,
        textHeightBehavior,
        boldText,
      );
}

/// Immutable measured geometry + typography snapshot derived synchronously from
/// the post-rail reader page area `LayoutBuilder` (after reserving
/// `_kReaderProgressHeight`) and ambient `BuildContext` BEFORE building
/// `CurlPageView`. Floors viewport dimensions to whole logical pixels so
/// sub-pixel jitter never misses cache or underestimates height.
class _ReaderPageMetrics {
  final int viewportWidth;
  final int viewportHeight;
  final bool spread;
  final bool compact;
  final double leafWidth;
  final double leafHeight;
  final double horizontalPadding;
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
    required this.spread,
    required this.compact,
    required this.leafWidth,
    required this.leafHeight,
    required this.horizontalPadding,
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
    );

    final column = computePageColumnGeometry(
      viewportWidth: vw,
      viewportHeight: vh,
      spread: spread,
      marginFraction: inputs.margins.fraction,
      avgCharWidth: avgCharWidth,
      caretMargin: _CachedParagraphLayout._kRenderEditableCaretMargin,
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

    // Global progress footer sits outside CurlPageView (already subtracted from
    // `vh`), and per-paragraph `...` buttons are removed so paragraphs use the
    // full column width.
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
      spread: spread,
      compact: inputs.compact,
      leafWidth: column.leafWidth,
      leafHeight: column.leafHeight,
      horizontalPadding: column.horizontalPadding,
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

  MeasuredPageGeometry geometryForChapter(ChapterOpeningData opening) =>
      MeasuredPageGeometry(
        firstRowWidth: rowBoxWidth,
        bodyRowWidth: rowBoxWidth,
        availableHeight: availableHeight,
        firstPageAvailableHeight: firstPageAvailableHeightFor(opening),
        paragraphSpacing: paragraphSpacing,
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
    final typography = _ParagraphTypography(
      text,
      style: effectiveBodyStyle,
      justify: justify,
      indent: flags.indent,
      dropCap: flags.dropCap,
      dropCapColor: effectiveBodyStyle.color,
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

  @override
  bool operator ==(Object other) =>
      other is _ReaderPageMetrics &&
      other.viewportWidth == viewportWidth &&
      other.viewportHeight == viewportHeight &&
      other.spread == spread &&
      other.horizontalPadding == horizontalPadding &&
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
        spread,
        horizontalPadding,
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

  Widget _buildTypographicFallback() {
    final cleanAuthor = book.author.trim();
    final hasAuthor = cleanAuthor.isNotEmpty &&
        cleanAuthor.toLowerCase() != 'unknown' &&
        cleanAuthor.toLowerCase() != 'unknown author';
    return Center(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: metrics.horizontalPadding,
          vertical: metrics.topPadding,
        ),
        child: Column(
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
                style: metrics.openingBylineStyle.copyWith(
                  color: palette.muted,
                ),
              ),
            ],
            const SizedBox(height: kOpeningOrnamentTopGap),
            Text(
              kChapterOpeningOrnament,
              textAlign: TextAlign.center,
              style: kChapterOrnamentTextStyle.copyWith(color: palette.accent),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final coverPath = book.coverPath;
    final coverFile = coverPath != null ? File(coverPath) : null;
    if (coverFile == null || !coverFile.existsSync()) {
      return _buildTypographicFallback();
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(
        metrics.horizontalPadding,
        metrics.topPadding,
        metrics.horizontalPadding,
        metrics.bottomPadding + 8,
      ),
      child: Center(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: Image.file(
            coverFile,
            fit: BoxFit.contain,
            semanticLabel: '${book.title} cover',
            errorBuilder: (_, _, _) => _buildTypographicFallback(),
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
  required String segmentId,
  required ChapterOpeningData opening,
  required _ReaderPageMetrics metrics,
  required ReaderPalette palette,
  required InkAndEchoColors colors,
  required AnnotationStore annotations,
  required List<SegmentParagraph> segmentParagraphs,
  required _ReadAlongHighlightController? readAlongController,
  required void Function(Object token, bool active)? onSelectionActiveChanged,
  required bool isContinuationStart,
  required bool isContinuationEnd,
  required bool isLast,
  required ValueChanged<Offset> onMenu,
  VoidCallback? onTap,
  required void Function(_ParaActionType type, int start, int end, String quote)?
      onSelectionAction,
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
  return _ParagraphRow(
    key: ValueKey((
      segmentId,
      item.paragraphIndex,
      item.chunkWordOffset,
    )),
    text: item.text,
    segmentId: segmentId,
    startWordIndex: item.startWordIndex,
    wordCount: item.wordCount,
    readAlongController: readAlongController,
    onSelectionActiveChanged: onSelectionActiveChanged,
    isContinuationStart: isContinuationStart,
    isContinuationEnd: isContinuationEnd,
    isLastOnPage: isLast,
    resolvedAnnotations: resolved,
    colors: colors,
    bodyStyle: metrics.bodyStyle,
    justify: metrics.justify,
    indent: flags.indent,
    dropCap: flags.dropCap,
    paragraphSpacing: metrics.paragraphSpacing,
    palette: palette,
    onMenu: onMenu,
    onTap: onTap,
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
  final void Function(int pIndexInPage, String text, Offset globalPos)
      onParagraphLongPress;
  final VoidCallback? onBodyTap;
  final void Function(int pIndexInPage, String text, int start, int end,
      _ParaActionType type)? onSelectionAction;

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
    required this.onParagraphLongPress,
    this.onBodyTap,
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

    final colors = context.colors;
    final openingLayout =
        (pageIdx == 0 && opening.hasHeader) ? metrics.openingLayoutFor(opening) : null;

    return ListenableBuilder(
      listenable: annotations,
      builder: (_, _) => Padding(
        padding: EdgeInsets.only(
          top: metrics.topPadding,
          bottom: metrics.bottomPadding,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (openingLayout != null)
              Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: metrics.horizontalPadding,
                ),
                child: _ChapterOpeningHeader(
                  opening: opening,
                  layout: openingLayout,
                  metrics: metrics,
                  palette: palette,
                ),
              ),
            Expanded(
              // Horizontal page padding lives inside the scroll view so
              // margin bookmark icons and outset whole-paragraph highlights
              // paint inside the viewport without shrinking ordinary text.
              child: SingleChildScrollView(
                physics: isMobile
                    ? const NeverScrollableScrollPhysics()
                    : const ClampingScrollPhysics(),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: metrics.horizontalPadding,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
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
                          isContinuationStart:
                              i == 0 && page.startsContinuation,
                          isContinuationEnd:
                              i == page.items.length - 1 &&
                                  page.endsContinuation,
                          isLast: i == page.items.length - 1,
                          onMenu: (globalPos) => onParagraphLongPress(
                            i,
                            page.items[i].text,
                            globalPos,
                          ),
                          onTap: onBodyTap,
                          onSelectionAction: (type, start, end, quote) =>
                              onSelectionAction?.call(
                            i,
                            page.items[i].text,
                            start,
                            end,
                            type,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ParagraphRow extends StatelessWidget {
  final String text;
  final String segmentId;
  final int startWordIndex;
  final int wordCount;
  final _ReadAlongHighlightController? readAlongController;
  final void Function(Object token, bool active)? onSelectionActiveChanged;
  final bool isContinuationStart;
  final bool isContinuationEnd;
  final bool isLastOnPage;
  final _ResolvedChunkAnnotations resolvedAnnotations;
  final InkAndEchoColors colors;
  final TextStyle? bodyStyle;
  final bool justify;
  final bool indent;
  final bool dropCap;
  final double paragraphSpacing;
  final ReaderPalette? palette;
  final ValueChanged<Offset> onMenu;
  final VoidCallback? onTap;
  final void Function(_ParaActionType type, int start, int end, String quote)?
      onSelectionAction;

  const _ParagraphRow({
    super.key,
    required this.text,
    required this.segmentId,
    required this.startWordIndex,
    required this.wordCount,
    this.readAlongController,
    this.onSelectionActiveChanged,
    required this.isContinuationStart,
    required this.isContinuationEnd,
    required this.isLastOnPage,
    required this.resolvedAnnotations,
    required this.colors,
    this.bodyStyle,
    this.justify = false,
    this.indent = false,
    this.dropCap = false,
    this.paragraphSpacing = _kParagraphSpacing,
    this.palette,
    required this.onMenu,
    this.onTap,
    this.onSelectionAction,
  });

  @override
  Widget build(BuildContext context) {
    final wholeHighlight = resolvedAnnotations.wholeHighlight;
    final rangeHighlights = resolvedAnnotations.rangeHighlights;
    final hasBookmark = resolvedAnnotations.hasBookmark;
    final note = resolvedAnnotations.note;

    final isDark =
        palette?.isDark ?? (Theme.of(context).brightness == Brightness.dark);
    final baseStyle = (bodyStyle ?? _kBodyTextStyle).copyWith(
      color: palette?.ink ?? colors.ink,
    );

    Widget paragraphText = _ReadAlongParagraphText(
      text: text,
      segmentId: segmentId,
      startWordIndex: startWordIndex,
      wordCount: wordCount,
      readAlongController: readAlongController,
      onSelectionActiveChanged: onSelectionActiveChanged,
      rangeHighlights: rangeHighlights,
      baseStyle: baseStyle,
      isDark: isDark,
      contextMenuBuilder: (ctx, state, onSelectionDismissed) =>
          _buildSelectionMenu(ctx, state, text, onSelectionDismissed),
    );

    if (wholeHighlight != null) {
      // Paint whole-paragraph tint as an outset backdrop so it neither shrinks
      // text width nor adds vertical height that would clip ordinary text.
      paragraphText = Stack(
        clipBehavior: Clip.none,
        children: [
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
          paragraphText,
        ],
      );
    }

    Widget rowContent = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              paragraphText,
              if (note != null)
                Padding(
                  padding: const EdgeInsets.only(top: _kNoteTopSpacing),
                  child: Container(
                    padding: _kNotePadding,
                    decoration: BoxDecoration(
                      color: colors.canvasCool,
                      borderRadius: BorderRadius.circular(4),
                      border: Border(
                          left: BorderSide(
                              color: colors.accent, width: _kNoteBorderWidth)),
                    ),
                    child: Text(
                      note.note!,
                      style: _kNoteTextStyle.copyWith(color: colors.inkSoft),
                    ),
                  ),
                ),
            ],
          ),
        ),
        // ... button -- the only path to whole-paragraph actions
        // (bookmark, "play from here") now that SelectableText owns
        // long-press inside the body of the paragraph.
        SizedBox(
          width: _kParagraphMenuWidth,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => onMenu(d.globalPosition),
            child: Padding(
              padding: const EdgeInsets.only(top: _kParagraphMenuTopPadding),
              child: Icon(
                Icons.more_horiz,
                size: _kParagraphMenuIconSize,
                color: colors.inkMuted,
              ),
            ),
          ),
        ),
      ],
    );

    if (hasBookmark) {
      // Place bookmark indicator in the left page padding gutter so bookmarking
      // never narrows the text column or pushes lines past the page bottom.
      rowContent = Stack(
        clipBehavior: Clip.none,
        children: [
          PositionedDirectional(
            start: -18,
            top: 5,
            child: IgnorePointer(
              child: Icon(Icons.bookmark, size: 12, color: colors.accent),
            ),
          ),
          rowContent,
        ],
      );
    }

    return Padding(
      padding: EdgeInsets.only(bottom: isLastOnPage ? 0 : paragraphSpacing),
      child: rowContent,
    );
  }

  Widget _buildSelectionMenu(
    BuildContext ctx,
    EditableTextState state,
    String text,
    VoidCallback onSelectionDismissed,
  ) {
    final selection = state.textEditingValue.selection;
    if (!selection.isValid || selection.isCollapsed) {
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: state.contextMenuAnchors,
        buttonItems: state.contextMenuButtonItems,
      );
    }
    final start = math.max(0, math.min(selection.start, text.length));
    final end = math.max(0, math.min(selection.end, text.length));
    final quote = text.substring(start, end);
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        ContextMenuButtonItem(
          label: 'Highlight',
          onPressed: () {
            state.hideToolbar();
            onSelectionDismissed();
            onSelectionAction?.call(
                _ParaActionType.highlight, start, end, quote);
          },
        ),
        ContextMenuButtonItem(
          label: 'Note',
          onPressed: () {
            state.hideToolbar();
            onSelectionDismissed();
            onSelectionAction?.call(
                _ParaActionType.note, start, end, quote);
          },
        ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.copy,
          onPressed: () {
            Clipboard.setData(ClipboardData(text: quote));
            state.hideToolbar();
            onSelectionDismissed();
          },
        ),
      ],
    );
  }
}

/// Shared paragraph typography seam consumed by `_ReaderPageMetrics`
/// (measurement) and `_ParagraphRow` (rendering). Full soft-hyphenation,
/// indent, drop-cap, and UTF-16 source/display mapping are owned by the
/// paragraph worker; this seam ensures identical API across branches.
class _ParagraphTypography {
  final String sourceText;
  final TextStyle style;
  final bool justify;
  final bool indent;
  final bool dropCap;
  final Color? dropCapColor;

  const _ParagraphTypography(
    this.sourceText, {
    required this.style,
    required this.justify,
    required this.indent,
    required this.dropCap,
    this.dropCapColor,
  });

  String get displayText => sourceText;

  TextAlign get textAlign => justify ? TextAlign.justify : TextAlign.start;

  TextSpan get span => TextSpan(text: sourceText, style: style);
}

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

  void dispose() {
    _painter?.dispose();
    _painter = null;
  }
}

enum _ReadAlongPaintPass { wordBackground, foregroundOverlay }

/// Paints read-along word tint (behind `SelectableText` outside manual range
/// highlights, or a single legible blend overlay in front when overlapping a
/// manual range highlight so the active word wins without double-tinting) or
/// amber sentence underline (in front of `SelectableText`), driven directly by
/// the row's `ValueListenable` via `CustomPainter.repaint`.
/// `SelectableText.rich` never rebuilds on audio ticks, preserving active text
/// selection and toolbars.
class ReadAlongLayerPainter extends CustomPainter {
  final String text;
  final TextStyle effectiveStyle;
  final TextDirection textDirection;
  final TextScaler textScaler;
  final Locale? locale;
  final TextHeightBehavior? textHeightBehavior;
  final ValueListenable<_RowReadAlongState?> _listenable;
  final _CachedParagraphLayout _layoutCache;
  final _ReadAlongPaintPass _pass;
  final bool isDark;
  final List<({int start, int end})> rangeHighlightSpans;

  ReadAlongLayerPainter._({
    required this.text,
    required this.effectiveStyle,
    required this.textDirection,
    required this.textScaler,
    required this.locale,
    required this.textHeightBehavior,
    required ValueListenable<_RowReadAlongState?> listenable,
    required _CachedParagraphLayout layoutCache,
    required _ReadAlongPaintPass pass,
    required this.isDark,
    required this.rangeHighlightSpans,
  })  : _listenable = listenable,
        _layoutCache = layoutCache,
        _pass = pass,
        super(repaint: listenable);

  @visibleForTesting
  Listenable get repaintListenable => _listenable;

  /// The substring currently painted by this pass, or `null` when inactive.
  @visibleForTesting
  String? get activeHighlightedText {
    final span = _activeCharSpan();
    return span == null ? null : text.substring(span.start, span.end);
  }

  /// Active color painted by this pass, or `null` when inactive.
  @visibleForTesting
  Color? get activePaintColor {
    final state = _listenable.value;
    if (state == null || _activeCharSpan() == null) return null;
    if (state.mode == ReadAlongMode.sentence) {
      return _pass == _ReadAlongPaintPass.foregroundOverlay
          ? _kReadAlongSentenceUnderline
          : null;
    }
    if (state.mode == ReadAlongMode.word) {
      return isDark ? _kReadAlongWordTintDark : _kReadAlongWordTintLight;
    }
    return null;
  }

  @visibleForTesting
  bool get isSentencePass => _pass == _ReadAlongPaintPass.foregroundOverlay;

  /// Whether the foreground pass is actively blending word tint over an
  /// overlapping manual range highlight so read-along remains visible with
  /// legible text.
  @visibleForTesting
  bool get isForegroundWordOverlayActive =>
      _pass == _ReadAlongPaintPass.foregroundOverlay &&
      _listenable.value?.mode == ReadAlongMode.word &&
      _activeCharSpan() != null;

  bool _overlapsManualRange(({int start, int end}) span) {
    for (final range in rangeHighlightSpans) {
      if (span.start < range.end && range.start < span.end) return true;
    }
    return false;
  }

  ({int start, int end})? _activeCharSpan() {
    final state = _listenable.value;
    if (state == null) return null;
    if (state.mode == ReadAlongMode.sentence) {
      if (_pass != _ReadAlongPaintPass.foregroundOverlay) return null;
      return charSpanForWordRange(
        text,
        state.localStartWord,
        state.localEndWord,
      );
    }
    if (state.mode == ReadAlongMode.word) {
      final span = charSpanForWordRange(
        text,
        state.localStartWord,
        state.localEndWord,
      );
      if (span == null) return null;
      final overlapsManual = _overlapsManualRange(span);
      return switch (_pass) {
        _ReadAlongPaintPass.wordBackground => overlapsManual ? null : span,
        _ReadAlongPaintPass.foregroundOverlay => overlapsManual ? span : null,
      };
    }
    return null;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final state = _listenable.value;
    final charSpan = _activeCharSpan();
    if (state == null || charSpan == null || size.width <= 0) return;

    final tp = _layoutCache.layoutFor(
      text: text,
      style: effectiveStyle,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
      boxWidth: size.width,
    );
    final boxes = tp.getBoxesForSelection(
      TextSelection(baseOffset: charSpan.start, extentOffset: charSpan.end),
    );
    if (boxes.isEmpty) return;

    switch (_pass) {
      case _ReadAlongPaintPass.wordBackground:
        final paint = Paint()
          ..color =
              isDark ? _kReadAlongWordTintDark : _kReadAlongWordTintLight
          ..style = PaintingStyle.fill;
        for (final box in boxes) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(box.toRect(), const Radius.circular(2)),
            paint,
          );
        }
      case _ReadAlongPaintPass.foregroundOverlay:
        if (state.mode == ReadAlongMode.sentence) {
          final paint = Paint()
            ..color = _kReadAlongSentenceUnderline
            ..strokeWidth = 1.5
            ..style = PaintingStyle.stroke;
          for (final box in boxes) {
            final y = box.bottom - 1.5;
            canvas.drawLine(Offset(box.left, y), Offset(box.right, y), paint);
          }
        } else if (state.mode == ReadAlongMode.word) {
          // Multiply in light mode keeps dark ink crisp while tinting over
          // manual range highlights; screen in dark mode keeps light ink
          // bright while warming over manual highlights.
          final blendPaint = Paint()
            ..color =
                isDark ? _kReadAlongWordTintDark : _kReadAlongWordTintLight
            ..blendMode = isDark ? BlendMode.screen : BlendMode.multiply
            ..style = PaintingStyle.fill;
          for (final box in boxes) {
            canvas.drawRRect(
              RRect.fromRectAndRadius(box.toRect(), const Radius.circular(2)),
              blendPaint,
            );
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
      oldDelegate.text != text ||
      oldDelegate.effectiveStyle != effectiveStyle ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.textScaler != textScaler ||
      oldDelegate.locale != locale ||
      oldDelegate.textHeightBehavior != textHeightBehavior ||
      oldDelegate._listenable != _listenable ||
      oldDelegate._pass != _pass ||
      oldDelegate.isDark != isDark ||
      !_spansEqual(oldDelegate.rangeHighlightSpans, rangeHighlightSpans);
}

class _ReadAlongParagraphText extends StatefulWidget {
  final String text;
  final String segmentId;
  final int startWordIndex;
  final int wordCount;
  final _ReadAlongHighlightController? readAlongController;
  final void Function(Object token, bool active)? onSelectionActiveChanged;
  final List<_ResolvedRangeHighlight> rangeHighlights;
  final TextStyle baseStyle;
  final bool isDark;
  final Widget Function(
    BuildContext context,
    EditableTextState state,
    VoidCallback onSelectionDismissed,
  ) contextMenuBuilder;

  const _ReadAlongParagraphText({
    required this.text,
    required this.segmentId,
    required this.startWordIndex,
    required this.wordCount,
    required this.readAlongController,
    this.onSelectionActiveChanged,
    required this.rangeHighlights,
    required this.baseStyle,
    required this.isDark,
    required this.contextMenuBuilder,
  });

  @override
  State<_ReadAlongParagraphText> createState() =>
      _ReadAlongParagraphTextState();
}

class _ReadAlongParagraphTextState extends State<_ReadAlongParagraphText> {
  _ReadAlongRowKey? _subscribedKey;
  ValueListenable<_RowReadAlongState?>? _notifier;
  final _layoutCache = _CachedParagraphLayout();
  late final FocusNode _focusNode;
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
    _focusNode = FocusNode()..addListener(_handleFocusChanged);
    _syncSubscription(null);
  }

  @override
  void didUpdateWidget(covariant _ReadAlongParagraphText oldWidget) {
    super.didUpdateWidget(oldWidget);
    final rowIdentityChanged = oldWidget.text != widget.text ||
        oldWidget.segmentId != widget.segmentId ||
        oldWidget.startWordIndex != widget.startWordIndex ||
        oldWidget.wordCount != widget.wordCount;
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

  void _handleFocusChanged() {
    if (!_focusNode.hasFocus) {
      _setSelectionActive(false);
    }
  }

  void _handleSelectionChanged(
    TextSelection selection,
    SelectionChangedCause? cause,
  ) {
    final active = selection.isValid && !selection.isCollapsed;
    _setSelectionActive(active);
  }

  void _handleToolbarSelectionDismissed() {
    _setSelectionActive(false);
    _focusNode.unfocus();
  }

  @override
  void dispose() {
    _setSelectionActive(false);
    _focusNode.removeListener(_handleFocusChanged);
    _focusNode.dispose();
    _layoutCache.dispose();
    final key = _subscribedKey;
    if (key != null && widget.readAlongController != null) {
      widget.readAlongController!.release(key);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selectable = SelectableText.rich(
      TextSpan(
        children: _composeSpans(
          widget.text,
          widget.rangeHighlights,
          widget.baseStyle,
        ),
      ),
      focusNode: _focusNode,
      style: widget.baseStyle,
      onSelectionChanged: _handleSelectionChanged,
      contextMenuBuilder: (ctx, state) => widget.contextMenuBuilder(
        ctx,
        state,
        _handleToolbarSelectionDismissed,
      ),
    );
    final notifier = _notifier;
    if (notifier == null) return selectable;

    final effectiveStyle =
        _resolveEffectiveTextStyle(context, widget.baseStyle);
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final textHeightBehavior = DefaultTextHeightBehavior.maybeOf(context);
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
          text: widget.text,
          effectiveStyle: effectiveStyle,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          listenable: notifier,
          layoutCache: _layoutCache,
          pass: _ReadAlongPaintPass.wordBackground,
          isDark: widget.isDark,
          rangeHighlightSpans: rangeHighlightSpans,
        ),
        foregroundPainter: ReadAlongLayerPainter._(
          text: widget.text,
          effectiveStyle: effectiveStyle,
          textDirection: textDirection,
          textScaler: textScaler,
          locale: locale,
          textHeightBehavior: textHeightBehavior,
          listenable: notifier,
          layoutCache: _layoutCache,
          pass: _ReadAlongPaintPass.foregroundOverlay,
          isDark: widget.isDark,
          rangeHighlightSpans: rangeHighlightSpans,
        ),
        child: selectable,
      ),
    );
  }
}

// Splits text into TextSpans, painting a background colour wherever a
// range highlight applies. Overlaps go to whoever sorted first; out-of-
// bounds offsets are clamped.
List<TextSpan> _composeSpans(
  String text,
  List<_ResolvedRangeHighlight> rangeHighlights,
  TextStyle baseStyle,
) {
  if (rangeHighlights.isEmpty) {
    return [TextSpan(text: text, style: baseStyle)];
  }
  final ranges = rangeHighlights
      .map((a) {
        final s = math.max(0, math.min(a.start, text.length));
        final e = math.max(0, math.min(a.end, text.length));
        return (start: s, end: e, color: a.color.fill);
      })
      .where((r) => r.start < r.end)
      .toList()
    ..sort((a, b) => a.start.compareTo(b.start));

  final spans = <TextSpan>[];
  var cursor = 0;
  for (final r in ranges) {
    if (r.end <= cursor) continue;
    final start = math.max(r.start, cursor);
    if (start > cursor) {
      spans.add(TextSpan(text: text.substring(cursor, start), style: baseStyle));
    }
    spans.add(TextSpan(
      text: text.substring(start, r.end),
      style: baseStyle.copyWith(backgroundColor: r.color),
    ));
    cursor = r.end;
  }
  if (cursor < text.length) {
    spans.add(TextSpan(text: text.substring(cursor), style: baseStyle));
  }
  return spans;
}

/// Slim attach-audiobook strip shown at the bottom of the reader when no
/// audio is attached. Mirrors `attachAudiobookBar` in
/// `App/ReaderView.swift`: speaker icon + "No audiobook attached" + saddle
/// `+ Attach…` pill.

class _AlignBanner extends StatefulWidget {
  final AlignStage stage;
  final InkAndEchoColors colors;
  const _AlignBanner({required this.stage, required this.colors});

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
    final c = widget.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: c.canvasCool,
        border: Border(bottom: BorderSide(color: c.hairline)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: widget.stage.fraction,
              valueColor: AlwaysStoppedAnimation(c.accent),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(widget.stage.label,
                style: TextStyle(color: c.inkSoft, fontSize: 13)),
          ),
          if (tickerActive)
            Text(formatDuration(elapsed),
                style: TextStyle(
                  color: c.inkMuted,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                )),
        ],
      ),
    );
  }
}

enum _ParaActionType { highlight, bookmark, note, play, playNeedsAlign, remove }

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
  const _ParaAction.play()
      : type = _ParaActionType.play,
        color = null,
        annotationId = null;
  const _ParaAction.playNeedsAlign()
      : type = _ParaActionType.playNeedsAlign,
        color = null,
        annotationId = null;
  const _ParaAction.removeOne(String id)
      : type = _ParaActionType.remove,
        color = null,
        annotationId = id;
}

/// iOS-style selection menu with the saddle "Highlight" primary plus secondary
/// actions in a single rounded pill. Anchored near the touch point.
Future<_ParaAction?> _showSelectionMenu({
  required BuildContext context,
  required Offset anchor,
  required bool hasAlignment,
  required List<Annotation> existing,
}) {
  final colors = context.colors;
  final overlay =
      Overlay.of(context).context.findRenderObject() as RenderBox;
  final size = overlay.size;
  final menuWidth = (size.width - 32).clamp(220.0, 360.0);
  final left = (anchor.dx - menuWidth / 2)
      .clamp(16.0, size.width - menuWidth - 16.0);
  final tipDx = (anchor.dx - left).clamp(20.0, menuWidth - 20.0);
  final showAbove = anchor.dy > size.height / 2;
  // Approximate height grows with the number of removable rows we render.
  // Without this the menu clips off-screen when a paragraph has several
  // annotations stacked.
  final approxHeight = 178.0 + existing.length * 44.0;
  final menuTop = showAbove ? anchor.dy - approxHeight : anchor.dy + 12;

  return showGeneralDialog<_ParaAction>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Selection menu',
    barrierColor: Colors.black.withValues(alpha: 0.18),
    transitionDuration: const Duration(milliseconds: 140),
    pageBuilder: (_, _, _) => Stack(
      children: [
        Positioned(
          left: left,
          top: menuTop,
          width: menuWidth,
          child: _SelectionMenu(
            hasAlignment: hasAlignment,
            existing: existing,
            tipDx: tipDx,
            tipUp: !showAbove,
            colors: colors,
          ),
        ),
      ],
    ),
  );
}

class _SelectionMenu extends StatelessWidget {
  final bool hasAlignment;
  final List<Annotation> existing;
  final double tipDx;
  final bool tipUp;
  final InkAndEchoColors colors;

  const _SelectionMenu({
    required this.hasAlignment,
    required this.existing,
    required this.tipDx,
    required this.tipUp,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final menu = Material(
      color: Colors.transparent,
      child: Container(
        decoration: BoxDecoration(
          color: colors.canvas,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.hairline),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final c in HighlightColor.values)
                  GestureDetector(
                    onTap: () => Navigator.of(context)
                        .pop(_ParaAction.highlight(c)),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: c.swatch,
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.hairline),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Divider(height: 1, color: colors.hairline),
            _MenuRow(
              icon: Icons.bookmark_outline,
              label: 'Bookmark',
              onTap: () =>
                  Navigator.of(context).pop(const _ParaAction.bookmark()),
              colors: colors,
            ),
            _MenuRow(
              icon: Icons.sticky_note_2_outlined,
              label: 'Add note',
              onTap: () =>
                  Navigator.of(context).pop(const _ParaAction.note()),
              colors: colors,
            ),
            // Always-visible discovery hook. When alignment hasn't run
            // yet, the row stays in the menu but tapping it pops a
            // `playNeedsAlign` action so the reader can surface an
            // "align audio first" snackbar instead of silently doing
            // nothing. Same rationale as iOS `ParagraphRow` keeping the
            // disabled Button visible.
            _MenuRow(
              icon: Icons.play_arrow_outlined,
              label: hasAlignment
                  ? 'Play audiobook from here'
                  : 'Play from here · align audio first',
              accent: hasAlignment,
              disabled: !hasAlignment,
              onTap: () => Navigator.of(context).pop(
                hasAlignment
                    ? const _ParaAction.play()
                    : const _ParaAction.playNeedsAlign(),
              ),
              colors: colors,
            ),
            for (final a in existing)
              _MenuRow(
                icon: _removalIcon(a.kind),
                label: _removalLabel(a),
                destructive: true,
                onTap: () => Navigator.of(context)
                    .pop(_ParaAction.removeOne(a.id)),
                colors: colors,
              ),
          ],
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tipUp)
          CustomPaint(
            size: Size(tipDx + 12, 8),
            painter: _TipPainter(colors: colors, dx: tipDx, up: true),
          ),
        menu,
        if (!tipUp)
          CustomPaint(
            size: Size(tipDx + 12, 8),
            painter: _TipPainter(colors: colors, dx: tipDx, up: false),
          ),
      ],
    );
  }
}

IconData _removalIcon(AnnotationKind kind) {
  switch (kind) {
    case AnnotationKind.highlight:
      return Icons.format_color_reset_outlined;
    case AnnotationKind.bookmark:
      return Icons.bookmark_remove_outlined;
    case AnnotationKind.note:
      return Icons.speaker_notes_off_outlined;
  }
}

String _removalLabel(Annotation a) {
  switch (a.kind) {
    case AnnotationKind.highlight:
      return 'Remove highlight';
    case AnnotationKind.bookmark:
      return 'Remove bookmark';
    case AnnotationKind.note:
      final preview = (a.note ?? '').trim();
      if (preview.isEmpty) return 'Remove note';
      final short = preview.length > 28
          ? '${preview.substring(0, 28)}…'
          : preview;
      return 'Remove note: $short';
  }
}

class _TipPainter extends CustomPainter {
  final InkAndEchoColors colors;
  final double dx;
  final bool up;
  _TipPainter({required this.colors, required this.dx, required this.up});

  @override
  void paint(Canvas canvas, Size size) {
    final fill = Paint()..color = colors.canvas;
    final stroke = Paint()
      ..color = colors.hairline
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
      old.dx != dx || old.up != up;
}

class _MenuRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool accent;
  final bool destructive;
  final bool disabled;
  final VoidCallback onTap;
  final InkAndEchoColors colors;
  const _MenuRow({
    required this.icon,
    required this.label,
    this.accent = false,
    this.destructive = false,
    this.disabled = false,
    required this.onTap,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    final color = disabled
        ? colors.inkMuted
        : destructive
            ? Colors.redAccent
            : accent
                ? colors.accent
                : colors.ink;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(label,
                      style: TextStyle(
                          color: color,
                          fontSize: 14,
                          fontWeight: accent
                              ? FontWeight.w600
                              : FontWeight.w400))),
            ],
          ),
        ),
      ),
    );
  }
}

class _AnnotationsSheet extends StatelessWidget {
  final AnnotationStore annotations;
  final StoredBook book;
  final ValueChanged<Annotation> onJumpTo;
  const _AnnotationsSheet({
    required this.annotations,
    required this.book,
    required this.onJumpTo,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return DraggableScrollableSheet(
      initialChildSize: 0.55,
      minChildSize: 0.30,
      maxChildSize: 0.90,
      expand: false,
      builder: (_, scroll) => Container(
        decoration: BoxDecoration(
          color: colors.canvas,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        ),
        child: ListenableBuilder(
          listenable: annotations,
          builder: (_, _) {
            final items = [...annotations.items]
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
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 6),
                  child: Row(
                    children: [
                      Text('ANNOTATIONS',
                          style: TextStyle(
                              color: colors.inkMuted,
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 1.5)),
                      const Spacer(),
                      Text('${items.length}',
                          style: TextStyle(
                              color: colors.inkMuted, fontSize: 11)),
                    ],
                  ),
                ),
                if (items.isEmpty)
                  Expanded(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 36),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.bookmarks_outlined,
                                size: 44, color: colors.inkMuted),
                            const SizedBox(height: 12),
                            Text('No annotations yet.',
                                style: TextStyle(
                                    color: colors.ink, fontSize: 16)),
                            const SizedBox(height: 6),
                            Text(
                              'Long-press a paragraph to highlight, bookmark, or note it.',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                  color: colors.inkMuted, fontSize: 12),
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
                      separatorBuilder: (_, _) => Divider(
                          height: 1, color: colors.hairline),
                      itemBuilder: (_, i) {
                        final a = items[i];
                        final segTitle = book.segments
                                .firstWhere((s) => s.id == a.segmentId,
                                    orElse: () => book.segments.first)
                                .title ??
                            'Section';
                        return ListTile(
                          leading: _IconForKind(a: a, colors: colors),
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
                            icon: Icon(Icons.delete_outline,
                                color: colors.inkMuted),
                            onPressed: () => annotations.remove(a.id),
                          ),
                          onTap: () => onJumpTo(a),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _IconForKind extends StatelessWidget {
  final Annotation a;
  final InkAndEchoColors colors;
  const _IconForKind({required this.a, required this.colors});

  @override
  Widget build(BuildContext context) {
    switch (a.kind) {
      case AnnotationKind.highlight:
        return Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            color: a.color.swatch,
            shape: BoxShape.circle,
          ),
        );
      case AnnotationKind.bookmark:
        return Icon(Icons.bookmark, color: colors.accent);
      case AnnotationKind.note:
        return Icon(Icons.sticky_note_2_outlined, color: colors.inkSoft);
    }
  }
}

// ---------------------------------------------------------------------------
// Tablet layout — collapsible rail + expanded sidebar + full audio footer.
// Mirrors `iosCollapsedRail` / `iosExpandedSidebar` / `iosAudioFooter` from
// the iPad path in `App/ReaderView+iOS.swift`.
// ---------------------------------------------------------------------------

class _AlignmentFullscreen extends StatefulWidget {
  final StoredBook book;
  final AlignStage stage;
  final InkAndEchoColors colors;
  final VoidCallback onContinueInBackground;
  const _AlignmentFullscreen({
    required this.book,
    required this.stage,
    required this.colors,
    required this.onContinueInBackground,
  });

  @override
  State<_AlignmentFullscreen> createState() => _AlignmentFullscreenState();
}

class _AlignmentFullscreenState extends State<_AlignmentFullscreen>
    with _AlignmentTickerMixin {
  static const _phases = ['Downloading', 'Transcribing', 'Aligning'];

  @override
  void initState() {
    super.initState();
    resetTickerForLabel(widget.stage.label);
  }

  @override
  void didUpdateWidget(covariant _AlignmentFullscreen old) {
    super.didUpdateWidget(old);
    if (widget.stage.label != old.stage.label) {
      resetTickerForLabel(widget.stage.label);
    }
  }

  int get _phaseIdx {
    final s = widget.stage.label.toLowerCase();
    if (s.startsWith('downloading') || s.startsWith('preparing')) return 0;
    if (s.contains('transcrib')) return 1;
    if (s.contains('align') || s.contains('done')) return 2;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    final stage = widget.stage;
    final book = widget.book;
    final colors = widget.colors;
    final onContinueInBackground = widget.onContinueInBackground;
    final pct = stage.fraction == null
        ? null
        : (stage.fraction!.clamp(0.0, 1.0) * 100).round();
    return Container(
      color: colors.canvas,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const Spacer(),
              _CoverThumb(book: book, colors: colors),
              const SizedBox(height: 32),
              Text(
                'ALIGNING · DO NOT QUIT',
                style: TextStyle(
                  color: colors.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                stage.label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.ink,
                  fontSize: 24,
                  fontWeight: FontWeight.w600,
                  height: 1.2,
                ),
              ),
              const SizedBox(height: 16),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Text(
                  'Whisper is transcribing the audiobook on this device and anchoring each paragraph to where it lands in the audio. You can leave this screen open or read while it runs.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.inkSoft,
                    fontSize: 14,
                    height: 1.45,
                  ),
                ),
              ),
              const SizedBox(height: 28),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  children: [
                    LinearProgressIndicator(
                      value: stage.fraction,
                      backgroundColor: colors.hairlineStrong,
                      valueColor:
                          AlwaysStoppedAnimation<Color>(colors.accent),
                      minHeight: 4,
                    ),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            pct != null
                                ? '$pct%'
                                : (tickerActive
                                    ? formatDuration(elapsed)
                                    : ''),
                            style: TextStyle(
                                color: colors.inkMuted,
                                fontSize: 11,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ]),
                          ),
                          Text(_phases[_phaseIdx],
                              style: TextStyle(
                                  color: colors.inkMuted, fontSize: 11)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 28),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < _phases.length; i++) ...[
                    if (i > 0)
                      Container(
                        width: 32,
                        height: 1,
                        color: colors.hairline,
                      ),
                    _PhaseTick(
                      label: _phases[i],
                      isActive: i == _phaseIdx,
                      isDone: i < _phaseIdx,
                      colors: colors,
                    ),
                  ],
                ],
              ),
              const Spacer(),
              TextButton(
                onPressed: onContinueInBackground,
                child: Text(
                  'Continue in background',
                  style: TextStyle(
                    color: colors.inkSoft,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}

