import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../alignment/alignment_types.dart';
import '../import/epub_reader_presentation.dart';
import '../platform/form_factor.dart';
import 'paginator.dart';
import 'reader_settings.dart';

/// Minimum average characters per column required to activate a two-page
/// spread (after left rail, outer/inner margins, and editable caret margin).
const double kMinSpreadCharsPerColumn = 45.0;

/// Minimum average characters per column required for a fold-driven or
/// user-forced ("Always") spread leaf so narrow off-center panes or huge text
/// sizes never crush lines into unreadable slivers.
const double kMinFoldSpreadCharsPerColumn = 12.0;

/// Minimum leaf width (logical dp) required for a fold-driven spread.
const double kMinFoldSpreadLeafWidth = 180.0;

/// Minimum leaf width (logical dp) required for a non-fold "Always" spread
/// (prevents squashing two leaves into a portrait phone or a half-pane beside
/// an open sidebar).
const double kMinAlwaysSpreadLeafWidth = 220.0;

/// Maximum target line length in average characters so wide desktop/tablet
/// columns stay comfortable to read.
const double kMaxCharsPerLine = 65.0;

/// Minimum logical-pixel margin on each horizontal side of a page leaf.
const double kMinHorizontalMargin = 16.0;

/// Material compact shortest-side breakpoint: phones (portrait and landscape)
/// have `shortestSide < 600` and stay single-page.
const double kCompactShortestSideBreakpoint = 600.0;

/// Minimum vertical reading viewport height required for a two-page spread.
/// Phone landscape is excluded independently by [isCompactReaderScreen]; this
/// floor only guards severely squashed desktop windows while still allowing
/// short desktop windows to spread when both columns hold 45+ chars.
const double kMinSpreadViewportHeight = 200.0;

/// Matches `RenderEditable._caretMargin` (`_kCaretGap` 1.0 + cursor 2.0) so
/// measured line wrapping matches `SelectableText` identically.
const double kReaderEditableCaretMargin = 3.0;

/// Representative English prose sample (~66 characters, realistic letter and
/// space frequencies) used to measure average glyph advance width with
/// [TextPainter] at the active reading style and [TextScaler].
const String kMeasureSampleText =
    'the quick brown fox jumps over the lazy dog and reads a quiet book';

/// Serif fallback chain for reading fonts (Literata / Source Serif 4).
const List<String> kBodySerifFallback = [
  'Literata',
  'Source Serif 4',
  'Charter',
  'Iowan Old Style',
  'Georgia',
  'serif',
];

/// Sans fallback chain for Atkinson Hyperlegible Next.
const List<String> kBodySansFallback = [
  'Atkinson Hyperlegible Next',
  'Roboto',
  'Segoe UI',
  'Helvetica Neue',
  'Arial',
  'sans-serif',
];

/// Chapter opening vertical spacing constants shared by measurement and
/// rendering so page 0 fits with zero vertical overflow.
const double kOpeningTopFraction = 0.14;
const double kOpeningTopMin = 24.0;
const double kOpeningTopMax = 96.0;
const double kOpeningCompactTop = 8.0;
const double kOpeningKickerTitleGap = 12.0;
const double kOpeningTitleBylineGap = 8.0;
const double kOpeningOrnamentTopGap = 18.0;
const double kOpeningOrnamentBottomGap = 22.0;
const double kOpeningPlainBottomGap = 16.0;
const String kChapterOpeningOrnament = '· · ·';

/// UI-font tracked uppercase kicker style (`mockup.html` `.kick`).
const TextStyle kChapterKickerTextStyle = TextStyle(
  fontSize: 12,
  fontWeight: FontWeight.w600,
  letterSpacing: 2.64,
  height: 1.25,
);

/// Accent ornament style (`mockup.html` `.orn`).
const TextStyle kChapterOrnamentTextStyle = TextStyle(
  fontSize: 18,
  letterSpacing: 9.0,
  height: 1.2,
);

/// Builds the reading body [TextStyle] for the chosen font, size, and line
/// spacing. Always sets an explicit `fontFamily` fallback chain so Windows and
/// Linux never fall back to an unintended system sans font when serif is active.
TextStyle readerBodyTextStyle({
  required String? fontFamily,
  required double fontSize,
  required double lineSpacing,
  bool isSans = false,
}) {
  final sans = isSans ||
      (fontFamily != null && fontFamily.toLowerCase().contains('atkinson'));
  return TextStyle(
    fontFamily: fontFamily,
    fontFamilyFallback: sans ? kBodySansFallback : kBodySerifFallback,
    fontSize: fontSize,
    height: lineSpacing,
  );
}

/// Builds the chapter opening display title [TextStyle] (`mockup.html` `.ttl`).
TextStyle readerOpeningTitleTextStyle({
  required String? fontFamily,
  required double bodyFontSize,
  bool isSans = false,
}) {
  final sans = isSans ||
      (fontFamily != null && fontFamily.toLowerCase().contains('atkinson'));
  return TextStyle(
    fontFamily: fontFamily,
    fontFamilyFallback: sans ? kBodySansFallback : kBodySerifFallback,
    fontSize: (bodyFontSize * 1.75).clamp(24.0, 38.0),
    fontWeight: FontWeight.w500,
    height: 1.15,
  );
}

/// Builds the chapter opening italic author byline [TextStyle]
/// (`mockup.html` `.by`).
TextStyle readerOpeningBylineTextStyle({
  required String? fontFamily,
  required double bodyFontSize,
  bool isSans = false,
}) {
  final sans = isSans ||
      (fontFamily != null && fontFamily.toLowerCase().contains('atkinson'));
  return TextStyle(
    fontFamily: fontFamily,
    fontFamilyFallback: sans ? kBodySansFallback : kBodySerifFallback,
    fontSize: (bodyFontSize * 0.94).clamp(14.0, 22.0),
    fontStyle: FontStyle.italic,
    height: 1.3,
  );
}

/// Vertical gap between stacked paragraphs (`mockup.html`: `0` when book-style
/// indents are on, `0.75em` when spaced paragraphs are on).
double readerParagraphSpacing({
  required double fontSize,
  required bool indent,
}) =>
    indent ? 0.0 : (fontSize * 0.75);

/// Vertical gap placed below source [paragraphIndex] when another row follows
/// it on the same page.
///
/// Structured front/back-matter blocks always use unindented spacing
/// (`0.75em`). Narrative front/back-matter sections (`Prologue`, `Epilogue`,
/// `Interlude`, `Preface`, etc.) retain [baseSpacing] after ordinary prose
/// paragraphs, and add a small consistent gap (`0.5em`) after explicitly
/// publisher-styled paragraphs (headings, centered blocks, italic epigraphs,
/// `<br>` blocks) when book-style indents set [baseSpacing] to `0`.
double readerParagraphSpacingAfter({
  required ChapterOpeningData opening,
  required int paragraphIndex,
  required double fontSize,
  required double baseSpacing,
}) {
  if (opening.usesStructuredFrontMatterLayout) {
    return readerParagraphSpacing(fontSize: fontSize, indent: false);
  }
  if (opening.kind == ReaderSegmentKind.frontMatter && baseSpacing <= 0.0) {
    final presentation = opening.presentationForParagraph(paragraphIndex);
    if (presentation != null && !presentation.isEmpty) {
      return fontSize * 0.5;
    }
  }
  return baseSpacing;
}

/// Measures the average single-character horizontal advance width for [style]
/// under the active [textScaler], [locale], and [textDirection].
double measureAverageCharWidth({
  required TextStyle style,
  required TextDirection textDirection,
  required TextScaler textScaler,
  Locale? locale,
  TextHeightBehavior? textHeightBehavior,
}) {
  final tp = TextPainter(
    text: TextSpan(text: kMeasureSampleText, style: style),
    textDirection: textDirection,
    textScaler: textScaler,
    locale: locale,
    textHeightBehavior: textHeightBehavior,
  )..layout(maxWidth: double.infinity);
  final width = tp.width;
  tp.dispose();
  if (width <= 0) {
    final fallbackSize = style.fontSize ?? 18.0;
    return textScaler.scale(fallbackSize) * 0.5;
  }
  return width / kMeasureSampleText.length;
}

/// Whether [platform] is a mobile OS (Android or iOS). Uses
/// `Theme.of(context).platform` rather than `dart:io` `Platform` so widget
/// tests can simulate phone, tablet, and desktop form factors faithfully.
bool isMobileTargetPlatform(TargetPlatform platform) =>
    platform == TargetPlatform.android || platform == TargetPlatform.iOS;

/// Whether the host screen is a compact phone viewport (portrait or landscape).
/// Keeps phone default font size at 18 pt across rotation and keeps phone
/// landscape single-page.
bool isCompactReaderScreen(
  Size screenSize, {
  required bool isMobilePlatform,
}) =>
    isMobilePlatform &&
    screenSize.shortestSide < kCompactShortestSideBreakpoint;

/// Aligns [globalPage] to the left-hand anchor index of its spread pair under
/// [spreadParity] (`0` for standard `(0,1),(2,3)...` spreads; `1` for
/// `(1,2),(3,4)...` spreads when unfolding puts an even cover page on the right).
int alignSpreadAnchor(int globalPage, int spreadParity) {
  if (globalPage <= 0) return 0;
  if (spreadParity == 0) return globalPage & ~1;
  return globalPage.isOdd ? globalPage : globalPage - 1;
}

/// Raw horizontal spans of the left and right spread leaves in page-viewport
/// coordinates (strictly outside any vertical fold/hinge gap).
@immutable
class SpreadLeafSpans {
  final double leftStart;
  final double leftWidth;
  final double rightStart;
  final double rightWidth;

  const SpreadLeafSpans({
    required this.leftStart,
    required this.leftWidth,
    required this.rightStart,
    required this.rightWidth,
  });

  double get leftEnd => leftStart + leftWidth;
  double get rightEnd => rightStart + rightWidth;
  double get gapStart => leftEnd;
  double get gapEnd => rightStart;
  double get gapWidth => math.max(0.0, rightStart - leftEnd);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SpreadLeafSpans &&
          other.leftStart == leftStart &&
          other.leftWidth == leftWidth &&
          other.rightStart == rightStart &&
          other.rightWidth == rightWidth;

  @override
  int get hashCode =>
      Object.hash(leftStart, leftWidth, rightStart, rightWidth);
}

/// Computes the left and right leaf spans for [viewportWidth] and
/// [verticalFolds] (in viewport-local coordinates).
///
/// With no folds, splits at `floor(viewportWidth / 2)` (legacy behavior).
/// With one or more vertical folds, selects the adjacent fold-free pair with
/// the largest minimum leaf width so neither leaf crosses any fold gap.
SpreadLeafSpans? resolveSpreadLeafSpans(
  double viewportWidth,
  List<FoldFeature> verticalFolds,
) {
  final vw = viewportWidth.floorToDouble();
  if (vw <= 0) return null;
  if (verticalFolds.isEmpty) {
    final half = (vw / 2.0).floorToDouble();
    if (half <= 0) return null;
    return SpreadLeafSpans(
      leftStart: 0.0,
      leftWidth: half,
      rightStart: half,
      rightWidth: vw - half,
    );
  }
  final spans = computeFoldFreeSpans(vw, verticalFolds);
  if (spans.length < 2) return null;

  SpreadLeafSpans? best;
  var bestMin = -1.0;
  var bestCenterDist = double.infinity;
  final mid = vw / 2.0;
  for (var i = 0; i < spans.length - 1; i++) {
    final ls = spans[i].start.ceilToDouble();
    final le = spans[i].end.floorToDouble();
    final rs = spans[i + 1].start.ceilToDouble();
    final re = spans[i + 1].end.floorToDouble();
    final lw = math.max(0.0, le - ls);
    final rw = math.max(0.0, re - rs);
    final minW = math.min(lw, rw);
    if (minW <= 0) continue;
    final pairCenter = ((le + rs) / 2.0 - mid).abs();
    if (minW > bestMin || (minW == bestMin && pairCenter < bestCenterDist)) {
      bestMin = minW;
      bestCenterDist = pairCenter;
      best = SpreadLeafSpans(
        leftStart: ls,
        leftWidth: lw,
        rightStart: rs,
        rightWidth: rw,
      );
    }
  }
  return best;
}

/// Decides whether the post-rail reading viewport should render a two-page
/// spread.
///
/// Rules:
/// - [ReaderTwoPagesMode.never]: always single-page.
/// - [ReaderTwoPagesMode.always]: spreads whenever two readable leaves fit.
/// - [ReaderTwoPagesMode.auto]:
///   - Tabletop posture stays single-page above the fold.
///   - A vertical fold splitting the page viewport spreads across the fold
///     (unless window height is compact, e.g. open Flip landscape).
///   - Without a vertical fold, preserves legacy desktop & tablet behavior:
///     compact mobile screens stay single-page and wider viewports spread when
///     each leaf holds at least [kMinSpreadCharsPerColumn] (45) avg chars.
bool shouldUseSpread({
  required double viewportWidth,
  required double viewportHeight,
  required Size screenSize,
  required bool isMobilePlatform,
  required double marginFraction,
  required double avgCharWidth,
  double caretMargin = kReaderEditableCaretMargin,
  ReaderTwoPagesMode twoPagesMode = ReaderTwoPagesMode.auto,
  List<FoldFeature> verticalFolds = const [],
  bool isTabletop = false,
}) {
  if (twoPagesMode == ReaderTwoPagesMode.never) return false;
  if (viewportWidth <= 0 || viewportHeight < kMinSpreadViewportHeight) {
    return false;
  }
  if (avgCharWidth <= 0) return false;

  final spans = resolveSpreadLeafSpans(viewportWidth, verticalFolds);
  if (spans == null) return false;
  final minLeafWidth = math.min(spans.leftWidth, spans.rightWidth);
  if (minLeafWidth <= 0) return false;

  final sideMargin = math.max(
    kMinHorizontalMargin,
    (minLeafWidth * marginFraction).roundToDouble(),
  );
  final textWidth = minLeafWidth - 2.0 * sideMargin - caretMargin;
  if (textWidth <= 0) return false;

  final charsPerColumn = textWidth / avgCharWidth;

  if (twoPagesMode == ReaderTwoPagesMode.always) {
    if (verticalFolds.isNotEmpty) {
      return minLeafWidth >= kMinFoldSpreadLeafWidth &&
          charsPerColumn + 1e-9 >= kMinFoldSpreadCharsPerColumn;
    }
    if (isCompactReaderScreen(screenSize, isMobilePlatform: isMobilePlatform) &&
        viewportWidth < 480.0) {
      return false;
    }
    return minLeafWidth >= kMinAlwaysSpreadLeafWidth &&
        charsPerColumn + 1e-9 >= kMinFoldSpreadCharsPerColumn;
  }

  if (isTabletop) return false;

  if (verticalFolds.isNotEmpty) {
    if (windowHeightClassFor(screenSize.height) == WindowHeightClass.compact) {
      return false;
    }
    return minLeafWidth >= kMinFoldSpreadLeafWidth &&
        charsPerColumn + 1e-9 >= kMinFoldSpreadCharsPerColumn;
  }

  if (isCompactReaderScreen(screenSize, isMobilePlatform: isMobilePlatform)) {
    return false;
  }
  return charsPerColumn + 1e-9 >= kMinSpreadCharsPerColumn;
}

/// Exact per-leaf placement and horizontal margins for a two-page spread
/// (supporting unequal leaf widths and physical fold/hinge gaps while keeping
/// identical text `contentWidth` on both leaves for pagination parity).
@immutable
class SpreadLeafLayout {
  final double leftLeafStart;
  final double leftLeafWidth;
  final double leftLeafLeftPadding;
  final double leftLeafRightPadding;
  final double rightLeafStart;
  final double rightLeafWidth;
  final double rightLeafLeftPadding;
  final double rightLeafRightPadding;

  const SpreadLeafLayout({
    required this.leftLeafStart,
    required this.leftLeafWidth,
    required this.leftLeafLeftPadding,
    required this.leftLeafRightPadding,
    required this.rightLeafStart,
    required this.rightLeafWidth,
    required this.rightLeafLeftPadding,
    required this.rightLeafRightPadding,
  });

  double get leftLeafEnd => leftLeafStart + leftLeafWidth;
  double get rightLeafEnd => rightLeafStart + rightLeafWidth;
  double get gapStart => leftLeafEnd;
  double get gapEnd => rightLeafStart;
  double get gapWidth => math.max(0.0, rightLeafStart - leftLeafEnd);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SpreadLeafLayout &&
          other.leftLeafStart == leftLeafStart &&
          other.leftLeafWidth == leftLeafWidth &&
          other.leftLeafLeftPadding == leftLeafLeftPadding &&
          other.leftLeafRightPadding == leftLeafRightPadding &&
          other.rightLeafStart == rightLeafStart &&
          other.rightLeafWidth == rightLeafWidth &&
          other.rightLeafLeftPadding == rightLeafLeftPadding &&
          other.rightLeafRightPadding == rightLeafRightPadding;

  @override
  int get hashCode => Object.hash(
        leftLeafStart,
        leftLeafWidth,
        leftLeafLeftPadding,
        leftLeafRightPadding,
        rightLeafStart,
        rightLeafWidth,
        rightLeafLeftPadding,
        rightLeafRightPadding,
      );
}

/// Computed per-leaf padding and measured column bounds shared identically by
/// `_ReaderPageMetrics`, `_PageView`, and scroll-mode layout.
class PageColumnGeometry {
  final bool spread;
  final double leafWidth;
  final double leafHeight;
  final double horizontalPadding;
  final double leftPadding;
  final double rightPadding;
  final double topPadding;
  final double bottomPadding;
  final double contentWidth;
  final double contentHeight;
  final double avgCharWidth;
  final double estimatedCharsPerLine;
  final SpreadLeafLayout? spreadLayout;

  const PageColumnGeometry({
    required this.spread,
    required this.leafWidth,
    required this.leafHeight,
    required this.horizontalPadding,
    double? leftPadding,
    double? rightPadding,
    required this.topPadding,
    required this.bottomPadding,
    required this.contentWidth,
    required this.contentHeight,
    required this.avgCharWidth,
    required this.estimatedCharsPerLine,
    this.spreadLayout,
  })  : leftPadding = leftPadding ?? horizontalPadding,
        rightPadding = rightPadding ?? horizontalPadding;
}

/// Computes per-leaf padding and line-length-capped column bounds (~65 chars
/// max) for a single page or two-page spread, keeping every line outside
/// [verticalFolds] (including off-center folds and multiple folds).
PageColumnGeometry computePageColumnGeometry({
  required double viewportWidth,
  required double viewportHeight,
  required bool spread,
  required double marginFraction,
  required double avgCharWidth,
  double caretMargin = kReaderEditableCaretMargin,
  double bottomReservedInset = 0.0,
  List<FoldFeature> verticalFolds = const [],
  bool equalSpreadInsets = false,
  double capsuleTopGap = 0.0,
  double bodyLineHeight = 0.0,
  double layoutRoundingGuard = 0.0,
}) {
  final vw = math.max(0.0, viewportWidth.floorToDouble());
  final vh = math.max(0.0, viewportHeight.floorToDouble());
  final leafHeight = vh;

  final topPadding = vh >= 650.0 ? 24.0 : 14.0;
  final reserved = bottomReservedInset.isFinite && bottomReservedInset > 0
      ? bottomReservedInset
      : 0.0;
  final evenInsets = spread && equalSpreadInsets;
  // [equalSpreadInsets]: on an Android spread the gap from the text box to
  // the top of the floating player capsule, which sits [capsuleTopGap] below
  // its reserved strip's top, or to the progress footer without a capsule,
  // equals the top inset (brief 40 C17, the owner's Duo request).
  final bottomPadding = evenInsets
      ? math.max(0.0, topPadding - (reserved > 0 ? capsuleTopGap : 0.0))
      : (vh >= 650.0 ? 12.0 : 8.0);
  final boxHeight = math.max(
    0.0,
    leafHeight - topPadding - bottomPadding - reserved,
  );
  // The box's room past its whole lines of body text is split evenly above
  // and below, so the first line sits that much lower on every page and leaf
  // and a page of plain text has equal gaps; only a page's own shortfall
  // (paragraph spacing, a heading or picture that did not fit) stays below.
  var lineRemainderAbove = 0.0;
  if (evenInsets && bodyLineHeight > 0) {
    final room = math.max(0.0, boxHeight - layoutRoundingGuard);
    final remainder = room - (room / bodyLineHeight).floor() * bodyLineHeight;
    lineRemainderAbove = (remainder / 2.0).floorToDouble();
  }
  final shiftedTopPadding = topPadding + lineRemainderAbove;
  final contentHeight = boxHeight - lineRemainderAbove;

  ({double padding, double contentWidth}) computeColumnForWidth(double width) {
    final minSideMargin = math.max(
      kMinHorizontalMargin,
      (width * marginFraction).roundToDouble(),
    );
    final unboundedWidth = math.max(0.0, width - 2.0 * minSideMargin);
    final maxLineWidth = avgCharWidth > 0
        ? (kMaxCharsPerLine * avgCharWidth + caretMargin)
        : unboundedWidth;
    final targetContentWidth = math.min(unboundedWidth, maxLineWidth);
    final horizontalPadding = math.max(
      minSideMargin,
      ((width - targetContentWidth) / 2.0).floorToDouble(),
    );
    final contentWidth = math.max(0.0, width - 2.0 * horizontalPadding);
    return (padding: horizontalPadding, contentWidth: contentWidth);
  }

  if (spread) {
    final spans = resolveSpreadLeafSpans(vw, verticalFolds) ??
        SpreadLeafSpans(
          leftStart: 0.0,
          leftWidth: (vw / 2.0).floorToDouble(),
          rightStart: (vw / 2.0).floorToDouble(),
          rightWidth: (vw / 2.0).floorToDouble(),
        );
    final minLeafWidth = math.min(spans.leftWidth, spans.rightWidth);
    final col = computeColumnForWidth(minLeafWidth);

    // Preserve exact `col.contentWidth` on BOTH leaves (even when leaf widths
    // differ or have odd pixel parity) so measured pagination matches rendering.
    final leftSlack = math.max(0.0, spans.leftWidth - col.contentWidth);
    final leftL = (leftSlack / 2.0).floorToDouble();
    final leftR = leftSlack - leftL;
    final rightSlack = math.max(0.0, spans.rightWidth - col.contentWidth);
    final rightL = (rightSlack / 2.0).floorToDouble();
    final rightR = rightSlack - rightL;

    final editableWidth = math.max(0.0, col.contentWidth - caretMargin);
    final estimatedChars =
        avgCharWidth > 0 ? editableWidth / avgCharWidth : 0.0;

    return PageColumnGeometry(
      spread: true,
      leafWidth: minLeafWidth,
      leafHeight: leafHeight,
      horizontalPadding: col.padding,
      leftPadding: col.padding,
      rightPadding: col.padding,
      topPadding: shiftedTopPadding,
      bottomPadding: bottomPadding,
      contentWidth: col.contentWidth,
      contentHeight: contentHeight,
      avgCharWidth: avgCharWidth,
      estimatedCharsPerLine: estimatedChars,
      spreadLayout: SpreadLeafLayout(
        leftLeafStart: spans.leftStart,
        leftLeafWidth: spans.leftWidth,
        leftLeafLeftPadding: leftL,
        leftLeafRightPadding: leftR,
        rightLeafStart: spans.rightStart,
        rightLeafWidth: spans.rightWidth,
        rightLeafLeftPadding: rightL,
        rightLeafRightPadding: rightR,
      ),
    );
  }

  // Single-page / scroll column: if any vertical fold still splits this
  // viewport, place the column strictly inside the largest fold-free pane
  // (preferring the right-hand pane on ties) so no line ever crosses a fold.
  if (verticalFolds.isNotEmpty) {
    final panes = computeFoldFreeSpans(vw, verticalFolds);
    FoldFreeSpan? chosen;
    for (final pane in panes) {
      if (chosen == null || pane.length >= chosen.length) {
        chosen = pane;
      }
    }
    if (chosen != null && chosen.length > 0) {
      final paneStart = chosen.start.ceilToDouble();
      final paneEnd = chosen.end.floorToDouble();
      final paneWidth = math.max(0.0, paneEnd - paneStart);
      final col = computeColumnForWidth(paneWidth);
      final leftPad = paneStart + col.padding;
      final rightPad = math.max(0.0, vw - paneEnd) + col.padding;
      final editableWidth = math.max(0.0, col.contentWidth - caretMargin);
      final estimatedChars =
          avgCharWidth > 0 ? editableWidth / avgCharWidth : 0.0;
      return PageColumnGeometry(
        spread: false,
        leafWidth: paneWidth,
        leafHeight: leafHeight,
        horizontalPadding: col.padding,
        leftPadding: leftPad,
        rightPadding: rightPad,
        topPadding: shiftedTopPadding,
        bottomPadding: bottomPadding,
        contentWidth: col.contentWidth,
        contentHeight: contentHeight,
        avgCharWidth: avgCharWidth,
        estimatedCharsPerLine: estimatedChars,
      );
    }
  }

  final col = computeColumnForWidth(vw);
  final editableWidth = math.max(0.0, col.contentWidth - caretMargin);
  final estimatedChars =
      avgCharWidth > 0 ? editableWidth / avgCharWidth : 0.0;

  return PageColumnGeometry(
    spread: false,
    leafWidth: vw,
    leafHeight: leafHeight,
    horizontalPadding: col.padding,
    leftPadding: col.padding,
    rightPadding: col.padding,
    topPadding: shiftedTopPadding,
    bottomPadding: bottomPadding,
    contentWidth: col.contentWidth,
    contentHeight: contentHeight,
    avgCharWidth: avgCharWidth,
    estimatedCharsPerLine: estimatedChars,
  );
}

// ---------------------------------------------------------------------------
// Chapter openings, covers, front matter, and filename sanitization
// ---------------------------------------------------------------------------

enum ReaderSegmentKind { cover, frontMatter, part, chapter }

final RegExp _kCoverTitleRe = RegExp(
  r'^\s*(book\s+)?cover(\s+(page|image))?\s*$',
  caseSensitive: false,
);

final RegExp _kCoverIdRe = RegExp(r'(^|[_\-/])cover($|[_\-.\d])', caseSensitive: false);

const String _kUnitNumberWordsPattern =
    r'(?:one|two|three|four|five|six|seven|eight|nine|'
    r'first|second|third|fourth|fifth|sixth|seventh|eighth|ninth)';

const String _kNumberWordsPattern =
    r'(?:one|two|three|four|five|six|seven|eight|nine|ten|'
    r'eleven|twelve|thirteen|fourteen|fifteen|sixteen|seventeen|eighteen|'
    r'nineteen|'
    r'(?:twenty|thirty)(?:[\s\-]'
    '$_kUnitNumberWordsPattern'
    r')?|'
    r'first|second|third|fourth|fifth|sixth|seventh|eighth|ninth|tenth|'
    r'eleventh|twelfth|twentieth|thirtieth)';

/// Part-specific subtitle separator after a whole number token. Accepts
/// classic compound book separators (`Part I.—Title`, `Part I. Title`,
/// `Vol. 1.2.—Finale`, `Part Twenty-One: The Reckoning`) while requiring
/// whitespace next to a bare ASCII `-` and whitespace or punctuation after `.`
/// so compound number words (`Part Twenty-One`), decimals (`Vol. 1.2`),
/// malformed decimals (`Vol. 1.2.3`, `Vol. 1.2a`), and invalid hyphenated
/// tokens (`Part Twenty-Foo`, `Part IV-A`) never split mid-token.
const String _kPartSubtitleSepPattern =
    r'(?:(?:\s*(?:[:–—·]+|\.(?:\s+|[:\-–—·]+))[\s:.\-–—·]*)|(?:\s+-\s*)|(?:\s*-\s+))';

/// Word-numbered chapter subtitle separator: preserves legacy `.` and `.—`
/// separators (`Chapter One.Title`, `Chapter One.—Dawn`) while requiring
/// whitespace around bare ASCII `-` so `Chapter Twenty-One` and
/// `Chapter Twenty-Foo` never split mid-token.
const String _kChapterWordSubtitleSepPattern =
    r'(?:(?:\s*(?:[:–—·]+|\.(?![0-9]))[\s:.\-–—·]*)|(?:\s+-\s*)|(?:\s*-\s+))';

final RegExp _kPartKeywordPrefixRe = RegExp(
  r'^(part|book|volume|vol\.|section)\s+(?:(the)\s+)?(.+)$',
  caseSensitive: false,
);

final RegExp _kArabicPartTokenRe = RegExp(
  r'^([0-9]{1,3}(?:\.[0-9]{1,3})?)(?:\.|(?:'
  '$_kPartSubtitleSepPattern'
  r'(.+)))?$',
);

final RegExp _kNumberWordPartTokenRe = RegExp(
  r'^('
  '$_kNumberWordsPattern'
  r')(?:\.|(?:'
  '$_kPartSubtitleSepPattern'
  r'(.+)))?$',
  caseSensitive: false,
);

/// Structurally valid uppercase Roman numerals `I`..`CCCXCIX` (1..399).
/// Rejects real English words composed of Roman letters such as `Mid`, `Mix`,
/// `Civil`, `Dim`, `Lid`, `Did`, and invalid strings like `IIII`.
final RegExp _kRomanPartTokenRe = RegExp(
  r'^((?=.)C{0,3}(?:XC|XL|L?X{0,3})(?:IX|IV|V?I{0,3}))(?:\.|(?:'
  '$_kPartSubtitleSepPattern'
  r'(.+)))?$',
);

/// Parses a structural part/book/volume/section heading requiring a valid
/// whole Arabic/decimal number, number/ordinal word (including compound
/// `Twenty-One`), or structurally valid uppercase Roman numeral (e.g.
/// `Part I`, `Book 2: The Return`, `Vol. 1.2`, `Part Twenty-One`,
/// `Book the First`). Rejects prose/narrative titles such as `Book of Shadows`,
/// `Section Mid`, `Part Mix`, `Book Civil`, `Volume Dim`, `Vol. 1.2.3`, and
/// `Part Twenty-Foo`.
({String prefix, String? subtitle})? _parsePartHeading(String raw) {
  final head = _kPartKeywordPrefixRe.firstMatch(raw.trim());
  if (head == null) return null;
  final keyword = head.group(1)!;
  final theWord = head.group(2);
  final rest = head.group(3)!.trim();
  if (rest.isEmpty) return null;

  final RegExpMatch? tokenMatch;
  if (theWord != null) {
    tokenMatch = _kNumberWordPartTokenRe.firstMatch(rest);
  } else {
    tokenMatch = _kArabicPartTokenRe.firstMatch(rest) ??
        _kNumberWordPartTokenRe.firstMatch(rest) ??
        _kRomanPartTokenRe.firstMatch(rest);
  }
  if (tokenMatch == null) return null;

  final token = tokenMatch.group(1)!;
  final prefix =
      theWord != null ? '$keyword $theWord $token' : '$keyword $token';
  final subtitle = tokenMatch.group(2)?.trim();
  return (
    prefix: prefix,
    subtitle: (subtitle != null && subtitle.isNotEmpty) ? subtitle : null,
  );
}

/// Shared narrative front/back-matter title fragments reused by both
/// `_kNarrativeFrontMatterTitleRe` and `_kFrontMatterTitleRe` so the two rules
/// stay in sync.
const String _kNarrativeFrontMatterTitlePattern =
    r"(?:(?:author|translator|editor|publisher)['’]s\s+|general\s+|brief\s+|historical\s+)?preface(?:\s+to\s+the\s+[\w\s\-'’]+edition|\s*[:.\-–—·]+\s*\S.*)?|"
    r"(?:(?:author|translator|editor|publisher)['’]s\s+)?foreword(?:\s+by\s+[\w\s.\-'’]+|\s*[:.\-–—·]+\s*\S.*)?|"
    r"(?:(?:author|translator|editor|publisher)['’]s\s+|general\s+|brief\s+|historical\s+)?introduction(?:\s+by\s+[\w\s.\-'’]+|\s*[:.\-–—·]+\s*\S.*)?|"
    r"(?:prologue|epilogue|interlude|postscript)(?:\s*[:.\-–—·]+\s*\S.*)?|"
    r"afterword(?:\s+by\s+[\w\s.\-'’]+|\s*[:.\-–—·]+\s*\S.*)?";

/// Anchored narrative front/back-matter prose headings (`Prologue`, `Epilogue`,
/// `Interlude`, `Preface`, `Foreword`, `Introduction`, `Afterword`,
/// `Postscript`). Ordinary paragraphs in these sections retain the user's Aa
/// justify, indent, and paragraph spacing settings while drop caps stay tied
/// to narrative chapter openings.
final RegExp _kNarrativeFrontMatterTitleRe = RegExp(
  r'^\s*(?:'
  '$_kNarrativeFrontMatterTitlePattern'
  r')\s*$',
  caseSensitive: false,
);

/// Anchored publisher front/back-matter headings. Supports explicit separator
/// subtitles on `prologue`/`epilogue`/`preface`/`introduction`/`afterword`/
/// `interlude`/`postscript` (e.g. `Prologue: The Storm`) while never matching
/// arbitrary substrings inside prose chapter titles (`The Discovery`,
/// `Recovery`, `Notes from Underground`, `Index of Fear`, `Discontents`).
final RegExp _kFrontMatterTitleRe = RegExp(
  r'^\s*(?:'
  '$_kNarrativeFrontMatterTitlePattern|'
  r'(?:front|back)\s*matter|'
  r'dedication|acknowledgm?ents?|'
  r'(?:table\s+of\s+)?contents|'
  r'(?:(?:book|front|back)\s+)?cover(?:\s+(?:page|image))?|'
  r'(?:half[\s\-]*)?title\s+page|half[\s\-]*title|'
  r'copyright(?:\s+(?:page|notice|information))?|'
  r"(?:(?:end|foot|editorial|explanatory|textual|chapter|(?:author|translator|editor|publisher)['’]s)\s+)?notes?|"
  r'endnotes|footnotes|'
  r'references|(?:selected\s+)?bibliography|further\s+reading|works\s+cited|'
  r'glossary|'
  r'(?:(?:general|subject|name|author)\s+)?index|'
  r'appendices|appendix(?:\s+[a-z0-9ivxlcdm]+)?(?:\s*[:.\-–—·].*)?|'
  r'about\s+the\s+(?:author|book|translator|editor|publisher)|'
  r'frontispiece|colophon|errata|imprint|'
  r'also\s+by\s+\S.*|praise\s+for\s+\S.*|'
  r'epigraph|'
  r"publisher['’]s\s+(?:note|blurb|foreword|preface|imprint)|"
  r'cast\s+of\s+characters|dramatis\s+personae|'
  r'list\s+of\s+(?:characters|illustrations|maps|figures|tables|plates)'
  r')\s*$',
  caseSensitive: false,
);

final RegExp _kCopyrightBodyRe = RegExp(
  r'(copyright\s*(\(c\)|©|\d{4})|©\s*\d{4}|all\s+rights\s+reserved|'
  r'library\s+of\s+congress|isbn[\s:\-0-9x]+|published\s+by\s+arrangement)',
  caseSensitive: false,
);

final RegExp _kChapterHeadingSplitRe = RegExp(
  r'^(chapter\s+[0-9ivxlcdm]+(?:\s*\.\s*\d+)?)(?:\.|(?:\s*(?:[:\-–—·]+|\.(?![0-9]))[\s:.\-–—·]*(.+)))?$',
  caseSensitive: false,
);

final RegExp _kChapterWordPrefixRe = RegExp(
  r'^(chapter\s+'
  '$_kNumberWordsPattern'
  r')(?:\.|(?:'
  '$_kChapterWordSubtitleSepPattern'
  r'(.+)))?$',
  caseSensitive: false,
);

final RegExp _kBareNumberRe = RegExp(
  r'^(?:[0-9]{1,3}|[ivxlcdm]{1,7})$',
  caseSensitive: false,
);

final RegExp _kFileExtensionRe = RegExp(
  r'\.(x?html?|xml|txt|epub|opf|ncx|pdf|mobi|azw3?)$',
  caseSensitive: false,
);

final RegExp _kGenericSpineIdRe = RegExp(
  r'^(?:ch|chap|chapter|sec|section|item|doc|file|text|body|page|xhtml|html|'
  r'split|calibre|index|part|book|id|p|s|c)[_\-]?\d+(?:[_\-][a-z0-9]+)*$',
  caseSensitive: false,
);

final RegExp _kCamelCaseTransitionRe = RegExp(r'[a-z][A-Z]');
final RegExp _kAlphaNumOnlyRe = RegExp(r'[^a-z0-9]');
final RegExp _kWhitespaceRe = RegExp(r'\s+');
final RegExp _kSentenceEndRe = RegExp(r'[.!?]["”’)\]]*$');

String _normAlphaNum(String s) =>
    s.toLowerCase().replaceAll(_kAlphaNumOnlyRe, '');

/// Returns `true` when [raw] looks like an internal EPUB filename or spine ID
/// (e.g. `"ToKillAMockingbird"`, `"TOKILLAMOCKINGBIRD"`, `"ch01_split_000"`,
/// `"OEBPS/Text/Section0001.xhtml"`) rather than a human chapter title.
bool isFilenameLikeTitle(String raw, {String? bookTitle}) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return true;
  if (trimmed.contains('/') || trimmed.contains('\\')) return true;
  if (_kFileExtensionRe.hasMatch(trimmed)) return true;

  final hasSpaces = _kWhitespaceRe.hasMatch(trimmed);
  if (!hasSpaces) {
    if (trimmed.contains('_')) return true;
    if (_kGenericSpineIdRe.hasMatch(trimmed)) return true;
    if (_kCamelCaseTransitionRe.allMatches(trimmed).length >= 2) {
      return true;
    }
    if (bookTitle != null) {
      final cleanBook = bookTitle.trim();
      if (_kWhitespaceRe.hasMatch(cleanBook)) {
        final normRaw = _normAlphaNum(trimmed);
        final normBook = _normAlphaNum(cleanBook);
        if (normRaw.isNotEmpty && normRaw == normBook) {
          return true;
        }
      }
    }
  }
  return false;
}

bool _isCoverSegment({
  required TextSegment segment,
  required int segmentIndex,
  required List<SegmentParagraph> paragraphs,
}) {
  if (segmentIndex > 2) return false;
  final rawTitle = segment.title?.trim() ?? '';
  final totalWords =
      paragraphs.fold<int>(0, (acc, p) => acc + _approxWordCount(p.text));
  if (totalWords > 25) return false;

  if (_kCoverTitleRe.hasMatch(rawTitle)) return true;
  if (_kCoverIdRe.hasMatch(segment.id)) {
    // Only treat id-matched cover segments as cover when they hold no prose
    // (empty, literal "Cover", or short title/cover text).
    if (paragraphs.isEmpty) return true;
    if (paragraphs.length == 1 && _kCoverTitleRe.hasMatch(paragraphs.first.text)) {
      return true;
    }
    if (totalWords <= 12) return true;
  }
  if (paragraphs.length == 1 &&
      _kCoverTitleRe.hasMatch(paragraphs.first.text) &&
      (rawTitle.isEmpty || isFilenameLikeTitle(rawTitle))) {
    return true;
  }
  return false;
}

bool _looksLikeCopyrightFrontMatter(
  List<SegmentParagraph> paragraphs,
  int segmentIndex,
) {
  if (segmentIndex > 4 || paragraphs.isEmpty) return false;
  final totalWords =
      paragraphs.fold<int>(0, (acc, p) => acc + _approxWordCount(p.text));
  if (totalWords > 300) return false;
  final sample = paragraphs.take(8).map((p) => p.text).join('\n');
  return _kCopyrightBodyRe.hasMatch(sample);
}

int _approxWordCount(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return 0;
  return trimmed.split(_kWhitespaceRe).length;
}

ReaderSegmentKind _classifyBasicSegment(
  TextSegment segment, {
  required int segmentIndex,
  required String bookTitle,
  List<SegmentParagraph>? paragraphs,
  ReaderSectionPresentation? sectionPresentation,
}) {
  final rawTitle = segment.title?.trim() ?? '';
  if (sectionPresentation != null && sectionPresentation.hasDeclaredKind) {
    if (sectionPresentation.kind == ReaderSectionKind.cover) {
      final totalWords = paragraphs != null
          ? paragraphs.fold<int>(0, (acc, p) => acc + _approxWordCount(p.text))
          : _approxWordCount(segment.text);
      if (totalWords <= 25) return ReaderSegmentKind.cover;
    } else if (sectionPresentation.kind == ReaderSectionKind.frontMatter) {
      return ReaderSegmentKind.frontMatter;
    } else if (sectionPresentation.kind == ReaderSectionKind.body) {
      // Explicit EPUB body/backmatter declarations must not override part
      // headings or strong structural front/back-matter titles (Colophon,
      // Endnotes, Appendix, Glossary, Index, Prologue, Epilogue, Afterword,
      // etc.) into numbered narrative chapters with kickers and drop caps.
      // Only bypass bare cover heuristics so real body text isn't swallowed
      // as a cover page.
      if (_parsePartHeading(rawTitle) != null) return ReaderSegmentKind.part;
      if (_kFrontMatterTitleRe.hasMatch(rawTitle) &&
          !_kCoverTitleRe.hasMatch(rawTitle)) {
        return ReaderSegmentKind.frontMatter;
      }
      if (paragraphs != null &&
          _looksLikeCopyrightFrontMatter(paragraphs, segmentIndex)) {
        return ReaderSegmentKind.frontMatter;
      }
      if (paragraphs == null &&
          segmentIndex <= 4 &&
          segment.text.length <= 1800 &&
          _kCopyrightBodyRe.hasMatch(segment.text)) {
        return ReaderSegmentKind.frontMatter;
      }
      return ReaderSegmentKind.chapter;
    }
  }
  if (paragraphs != null &&
      _isCoverSegment(
        segment: segment,
        segmentIndex: segmentIndex,
        paragraphs: paragraphs,
      )) {
    return ReaderSegmentKind.cover;
  }
  if (paragraphs == null && segmentIndex <= 2) {
    if (_kCoverTitleRe.hasMatch(rawTitle) ||
        (_kCoverIdRe.hasMatch(segment.id) &&
            segment.text.trim().length <= 120)) {
      return ReaderSegmentKind.cover;
    }
  }
  if (_parsePartHeading(rawTitle) != null) return ReaderSegmentKind.part;
  if (_kFrontMatterTitleRe.hasMatch(rawTitle)) {
    return ReaderSegmentKind.frontMatter;
  }
  if (paragraphs != null &&
      _looksLikeCopyrightFrontMatter(paragraphs, segmentIndex)) {
    return ReaderSegmentKind.frontMatter;
  }
  if (paragraphs == null &&
      segmentIndex <= 4 &&
      segment.text.length <= 1800 &&
      _kCopyrightBodyRe.hasMatch(segment.text)) {
    return ReaderSegmentKind.frontMatter;
  }
  return ReaderSegmentKind.chapter;
}

/// Returns `true` only when [text] is an unmistakable explicit chapter heading
/// line (e.g. `Chapter 1`, `CHAPTER IV`, `Chapter One: Loomings`) rather than
/// an arbitrary short opening prose line, epigraph, dateline, or ornament.
bool _isUnmistakableChapterHeadingParagraph(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty || trimmed.length > 80) return false;
  if (_approxWordCount(trimmed) > 12) return false;
  final match = _kChapterHeadingSplitRe.firstMatch(trimmed) ??
      _kChapterWordPrefixRe.firstMatch(trimmed);
  if (match == null) return false;
  final subtitle = match.group(2)?.trim();
  if (subtitle != null && subtitle.isNotEmpty && _kSentenceEndRe.hasMatch(subtitle)) {
    return false;
  }
  return true;
}

bool _matchesAuthorByline(
  String text,
  String bookAuthor, {
  required bool allowBareAuthor,
}) {
  final cleanAuthor = bookAuthor.trim();
  if (cleanAuthor.isEmpty ||
      cleanAuthor.toLowerCase() == 'unknown' ||
      cleanAuthor.toLowerCase() == 'unknown author') {
    return false;
  }
  final normPara = _normAlphaNum(text);
  final normAuthor = _normAlphaNum(cleanAuthor);
  if (normAuthor.isEmpty) return false;
  if (normPara == 'by$normAuthor') return true;
  return allowBareAuthor && normPara == normAuthor;
}

bool _isHeadingDuplicateOfOpening(
  String paragraphText, {
  required String? kicker,
  required String? title,
  required String? rawTitle,
  required String bookTitle,
}) {
  final trimmed = paragraphText.trim();
  if (trimmed.isEmpty || trimmed.length > 120) return false;
  final normPara = _normAlphaNum(trimmed);
  if (normPara.isEmpty) return false;

  final candidates = <String>[
    if (title != null) _normAlphaNum(title),
    if (kicker != null) _normAlphaNum(kicker),
    if (rawTitle != null && !isFilenameLikeTitle(rawTitle, bookTitle: bookTitle))
      _normAlphaNum(rawTitle),
    if (kicker != null && title != null) _normAlphaNum('$kicker $title'),
  ];
  for (final c in candidates) {
    if (c.isNotEmpty && normPara == c) return true;
  }
  return false;
}

/// Resolved chapter/cover/front-matter opening metadata consumed identically by
/// pagination measurement, `_PageView`, `ReaderHeader`, and scroll mode.
class ChapterOpeningData {
  final ReaderSegmentKind kind;

  /// 1-based narrative chapter index (excluding covers, parts, and front
  /// matter), or `null` when this segment is not a numbered chapter.
  final int? chapterNumber;

  /// Tracked uppercase kicker above the chapter title (e.g. `CHAPTER 1`), or
  /// `null` when omitted. Never contains a raw filename.
  final String? kicker;

  /// Display title rendered in the reading typeface, or `null` when omitted.
  final String? title;

  /// Optional italic author byline shown on chapter 1 or when matched from a
  /// suppressed leading `"by <Author>"` paragraph.
  final String? byline;

  /// Whether to render the centered `· · ·` accent ornament below the opening.
  final bool showOrnament;

  /// Number of leading duplicate heading/byline paragraphs suppressed from body
  /// rendering because the chapter opening already displays them. Underlying
  /// `SegmentParagraph` indices and word offsets are NEVER shifted.
  final int skippedLeadingParagraphs;

  /// Sanitized single-line label for top chrome / accessibility (never a
  /// filename and never literal `"Cover"`).
  final String headerLabel;

  /// Best-effort publisher paragraph styling hints for front matter, keyed by
  /// original 0-based paragraph index in `splitSegmentParagraphsWithOffsets`.
  final Map<int, ReaderParagraphPresentation> paragraphPresentations;

  /// True for structural front/back-matter blocks (title page, copyright,
  /// dedication, epigraph, colophon, table of contents, notes, appendix,
  /// glossary, index, etc.) that disable book indent/justification and use
  /// unindented spacing. False for narrative front/back-matter prose sections
  /// (`Prologue`, `Epilogue`, `Interlude`, `Preface`, `Foreword`,
  /// `Introduction`, `Afterword`, `Postscript`), whose ordinary paragraphs
  /// retain Aa justify, indent, and paragraph spacing while individual
  /// publisher-formatted paragraphs keep their presentation.
  final bool usesStructuredFrontMatterLayout;

  const ChapterOpeningData({
    required this.kind,
    this.chapterNumber,
    this.kicker,
    this.title,
    this.byline,
    this.showOrnament = false,
    this.skippedLeadingParagraphs = 0,
    required this.headerLabel,
    this.paragraphPresentations = const {},
    this.usesStructuredFrontMatterLayout = false,
  });

  bool get isCover => kind == ReaderSegmentKind.cover;

  bool get hasHeader =>
      !isCover &&
      (kicker != null || title != null || byline != null || showOrnament);

  /// Drop caps apply only to real narrative chapters (never covers, parts, or
  /// front matter).
  bool get allowsDropCap => kind == ReaderSegmentKind.chapter;

  /// Index in `splitSegmentParagraphsWithOffsets(segment.text)` of the first
  /// prose paragraph rendered below the opening.
  int get firstBodyParagraphIndex => skippedLeadingParagraphs;

  /// Returns publisher styling hints for source [paragraphIndex], or `null`
  /// when unavailable or not front matter.
  ReaderParagraphPresentation? presentationForParagraph(int paragraphIndex) =>
      paragraphPresentations[paragraphIndex];

  /// Whether source [paragraphIndex] should apply full justification when Aa
  /// Justify is enabled. Disabled for structured front-matter blocks and for
  /// paragraphs carrying explicit publisher styling hints (heading, centered,
  /// italic block, or `<br>` line breaks).
  bool shouldJustifyParagraph(
    int paragraphIndex, {
    required bool settingsJustify,
  }) {
    if (!settingsJustify) return false;
    if (usesStructuredFrontMatterLayout) return false;
    final presentation = presentationForParagraph(paragraphIndex);
    if (presentation != null && !presentation.isEmpty) return false;
    return true;
  }

  static bool _mapsEqual(
    Map<int, ReaderParagraphPresentation> a,
    Map<int, ReaderParagraphPresentation> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      other is ChapterOpeningData &&
      other.kind == kind &&
      other.chapterNumber == chapterNumber &&
      other.kicker == kicker &&
      other.title == title &&
      other.byline == byline &&
      other.showOrnament == showOrnament &&
      other.skippedLeadingParagraphs == skippedLeadingParagraphs &&
      other.headerLabel == headerLabel &&
      other.usesStructuredFrontMatterLayout ==
          usesStructuredFrontMatterLayout &&
      _mapsEqual(other.paragraphPresentations, paragraphPresentations);

  @override
  int get hashCode => Object.hash(
        kind,
        chapterNumber,
        kicker,
        title,
        byline,
        showOrnament,
        skippedLeadingParagraphs,
        headerLabel,
        usesStructuredFrontMatterLayout,
        Object.hashAllUnordered(
          paragraphPresentations.entries
              .map((e) => Object.hash(e.key, e.value)),
        ),
      );
}

/// Returns `true` if replacing [current] with [candidate] changes any
/// segment's resolved `ReaderSegmentKind` or changes front-matter
/// `paragraphPresentations`. Used to skip post-open repagination when an EPUB
/// scan only yields generic `bodymatter`/`chapter` declarations identical to
/// the existing classification with no effective hints.
bool readerPresentationHasEffectiveChanges({
  required List<TextSegment> segments,
  required String bookTitle,
  required Map<String, ReaderSectionPresentation> current,
  required Map<String, ReaderSectionPresentation> candidate,
  List<SegmentParagraph>? Function(int segmentIndex)? parsedParagraphsAt,
}) {
  final cleanBookTitle = bookTitle.trim();
  for (var i = 0; i < segments.length; i++) {
    final seg = segments[i];
    final curPres = current[seg.id];
    final candPres = candidate[seg.id];
    if (curPres == candPres) continue;

    final paragraphs = parsedParagraphsAt?.call(i);
    final oldKind = _classifyBasicSegment(
      seg,
      segmentIndex: i,
      bookTitle: cleanBookTitle,
      paragraphs: paragraphs,
      sectionPresentation: curPres,
    );
    final newKind = _classifyBasicSegment(
      seg,
      segmentIndex: i,
      bookTitle: cleanBookTitle,
      paragraphs: paragraphs,
      sectionPresentation: candPres,
    );
    if (oldKind != newKind) return true;
    if (newKind == ReaderSegmentKind.frontMatter) {
      final oldParas = curPres?.paragraphs ?? const {};
      final newParas = candPres?.paragraphs ?? const {};
      if (!ChapterOpeningData._mapsEqual(oldParas, newParas)) return true;
    }
  }
  return false;
}

/// Resolves chapter opening presentation, cover/front-matter classification,
/// filename sanitization, and duplicate heading suppression for
/// `segments[segmentIndex]`.
ChapterOpeningData resolveChapterOpening({
  required List<TextSegment> segments,
  required int segmentIndex,
  required List<SegmentParagraph> paragraphs,
  required String bookTitle,
  required String bookAuthor,
  Map<String, ReaderSectionPresentation> readerPresentation = const {},
}) {
  final seg = segments[segmentIndex];
  final rawTitle = seg.title?.trim();
  final cleanBookTitle = bookTitle.trim();
  final cleanAuthor = bookAuthor.trim();
  final validAuthor = cleanAuthor.isNotEmpty &&
          cleanAuthor.toLowerCase() != 'unknown' &&
          cleanAuthor.toLowerCase() != 'unknown author'
      ? cleanAuthor
      : null;

  final sectionPresentation = readerPresentation[seg.id];
  final kind = _classifyBasicSegment(
    seg,
    segmentIndex: segmentIndex,
    bookTitle: cleanBookTitle,
    paragraphs: paragraphs,
    sectionPresentation: sectionPresentation,
  );

  if (kind == ReaderSegmentKind.cover) {
    return ChapterOpeningData(
      kind: ReaderSegmentKind.cover,
      title: cleanBookTitle.isNotEmpty ? cleanBookTitle : null,
      byline: validAuthor,
      headerLabel: cleanBookTitle.isNotEmpty ? cleanBookTitle : 'Book',
    );
  }

  final sanitizedTitle = (rawTitle != null &&
          rawTitle.isNotEmpty &&
          !isFilenameLikeTitle(rawTitle, bookTitle: cleanBookTitle))
      ? rawTitle
      : null;

  if (kind == ReaderSegmentKind.frontMatter) {
    // Keep front/back matter without a synthetic chapter opening, drop cap,
    // or paragraph suppression; apply any best-effort local EPUB paragraph
    // styling hints (heading, italic, centered, <br>). Narrative prose
    // sections (Prologue, Epilogue, Interlude, Preface, Foreword,
    // Introduction, Afterword, Postscript) retain Aa justify/indent/spacing
    // on ordinary paragraphs, while structural title/copyright/dedication/
    // colophon/notes blocks use unindented structured layout.
    final isNarrativeProse =
        rawTitle != null && _kNarrativeFrontMatterTitleRe.hasMatch(rawTitle);
    return ChapterOpeningData(
      kind: ReaderSegmentKind.frontMatter,
      headerLabel: sanitizedTitle ??
          (cleanBookTitle.isNotEmpty
              ? cleanBookTitle
              : 'Section ${segmentIndex + 1}'),
      paragraphPresentations: sectionPresentation?.paragraphs ?? const {},
      usesStructuredFrontMatterLayout: !isNarrativeProse,
    );
  }

  if (kind == ReaderSegmentKind.part) {
    String? kicker;
    String? title = sanitizedTitle;
    if (sanitizedTitle != null) {
      final parsedPart = _parsePartHeading(sanitizedTitle);
      if (parsedPart != null && parsedPart.subtitle != null) {
        kicker = parsedPart.prefix.toUpperCase();
        title = parsedPart.subtitle;
      }
    }
    var skip = 0;
    if (paragraphs.length >= 2 &&
        _isHeadingDuplicateOfOpening(
          paragraphs[0].text,
          kicker: kicker,
          title: title,
          rawTitle: rawTitle,
          bookTitle: cleanBookTitle,
        )) {
      skip = 1;
    }
    final label = sanitizedTitle ?? 'Part';
    return ChapterOpeningData(
      kind: ReaderSegmentKind.part,
      kicker: kicker,
      title: title,
      showOrnament: title != null || kicker != null,
      skippedLeadingParagraphs: skip,
      headerLabel: label,
    );
  }

  // Narrative chapter: count chapter-kind segments up to and including this one.
  var chapterNumber = 0;
  for (var i = 0; i <= segmentIndex; i++) {
    final k = i == segmentIndex
        ? kind
        : _classifyBasicSegment(
            segments[i],
            segmentIndex: i,
            bookTitle: cleanBookTitle,
            sectionPresentation: readerPresentation[segments[i].id],
          );
    if (k == ReaderSegmentKind.chapter) chapterNumber++;
  }

  // When segment metadata is missing or a filename, only adopt paragraph 0 if
  // it is an unmistakable explicit chapter heading (e.g. `Chapter 1`,
  // `Chapter I: Title`). Never promote arbitrary short prose, epigraphs,
  // datelines, or ornaments into headings that would be hidden from body text
  // and read-along highlighting.
  String? effectiveTitle = sanitizedTitle;
  final inferredHeadingFromBody = effectiveTitle == null &&
      paragraphs.length >= 2 &&
      _isUnmistakableChapterHeadingParagraph(paragraphs[0].text);
  if (inferredHeadingFromBody) {
    effectiveTitle = paragraphs[0].text.trim();
  }

  String? kicker;
  String? title;
  if (effectiveTitle == null) {
    title = 'Chapter $chapterNumber';
  } else {
    final numMatch = _kChapterHeadingSplitRe.firstMatch(effectiveTitle) ??
        _kChapterWordPrefixRe.firstMatch(effectiveTitle);
    if (numMatch != null) {
      final chapPrefix = numMatch.group(1)!.trim();
      final subtitle = numMatch.group(2)?.trim();
      if (subtitle != null && subtitle.isNotEmpty) {
        kicker = chapPrefix.toUpperCase();
        title = subtitle;
      } else {
        title = chapPrefix;
      }
    } else if (_kBareNumberRe.hasMatch(effectiveTitle)) {
      title = 'Chapter $effectiveTitle';
    } else {
      kicker = 'CHAPTER $chapterNumber';
      title = effectiveTitle;
    }
  }

  // Avoid duplicating explicit leading publisher title / heading / byline
  // paragraphs when prose follows them. Only suppress paragraphs matching
  // reliable metadata or an unmistakable leading chapter heading — never strip
  // arbitrary first paragraphs, epigraphs, ornaments, or all body text.
  var skip = 0;
  var matchedByline = false;
  final canSuppressLeadingHeading =
      sanitizedTitle != null || inferredHeadingFromBody;
  if (canSuppressLeadingHeading) {
    while (skip < 3 && paragraphs.length > skip + 1) {
      final pText = paragraphs[skip].text;
      if (_isHeadingDuplicateOfOpening(
        pText,
        kicker: kicker,
        title: title,
        rawTitle: rawTitle,
        bookTitle: cleanBookTitle,
      )) {
        skip++;
        continue;
      }
      if (validAuthor != null &&
          _matchesAuthorByline(
            pText,
            validAuthor,
            allowBareAuthor: chapterNumber == 1 && skip > 0,
          )) {
        matchedByline = true;
        skip++;
        continue;
      }
      break;
    }
  }

  final byline = (chapterNumber == 1 || matchedByline) ? validAuthor : null;

  final String headerLabel;
  if (kicker != null) {
    final prettyKicker =
        '${kicker[0]}${kicker.substring(1).toLowerCase()}';
    headerLabel = '$prettyKicker · $title';
  } else {
    headerLabel = title;
  }

  return ChapterOpeningData(
    kind: ReaderSegmentKind.chapter,
    chapterNumber: chapterNumber,
    kicker: kicker,
    title: title,
    byline: byline,
    showOrnament: true,
    skippedLeadingParagraphs: skip,
    headerLabel: headerLabel,
  );
}

/// Shared rule deciding whether a paragraph chunk gets first-line book indent
/// and/or a chapter-opening drop cap. Used identically by measurement and
/// rendering (paginated and scroll).
({bool indent, bool dropCap}) paragraphDisplayFlags({
  required int paragraphIndex,
  required int chunkCharOffset,
  required ChapterOpeningData opening,
  required bool settingsIndent,
  required bool settingsDropCap,
}) {
  if (opening.usesStructuredFrontMatterLayout) {
    return (indent: false, dropCap: false);
  }
  final isFreshParagraph = chunkCharOffset == 0;
  if (!isFreshParagraph) {
    return (indent: false, dropCap: false);
  }
  final presentation = opening.presentationForParagraph(paragraphIndex);
  if (presentation != null && !presentation.isEmpty) {
    return (indent: false, dropCap: false);
  }
  final isFirstBody = paragraphIndex == opening.firstBodyParagraphIndex;
  if (isFirstBody) {
    return (
      indent: false,
      dropCap: settingsDropCap && opening.allowsDropCap,
    );
  }
  if (opening.kind == ReaderSegmentKind.frontMatter &&
      paragraphIndex > 0 &&
      (opening.presentationForParagraph(paragraphIndex - 1)?.isHeading ??
          false)) {
    return (indent: false, dropCap: false);
  }
  return (indent: settingsIndent, dropCap: false);
}

/// Measured vertical geometry of a chapter opening header on page 0.
/// Passed directly to `_ChapterOpeningHeader` so rendered height matches
/// pagination measurement identically.
class ChapterOpeningLayout {
  final double topSpace;
  final double kickerHeight;
  final double titleHeight;
  final double bylineHeight;
  final double ornamentHeight;
  final double totalHeight;

  const ChapterOpeningLayout({
    required this.topSpace,
    required this.kickerHeight,
    required this.titleHeight,
    required this.bylineHeight,
    required this.ornamentHeight,
    required this.totalHeight,
  });

  static const zero = ChapterOpeningLayout(
    topSpace: 0,
    kickerHeight: 0,
    titleHeight: 0,
    bylineHeight: 0,
    ornamentHeight: 0,
    totalHeight: 0,
  );
}

/// Measures [opening] at [contentWidth] using the exact styles and
/// `TextPainter` settings used to paint `_ChapterOpeningHeader`.
ChapterOpeningLayout measureChapterOpening({
  required ChapterOpeningData opening,
  required double contentWidth,
  required double availableHeight,
  required double lineUnit,
  required TextStyle effectiveKickerStyle,
  required TextStyle effectiveTitleStyle,
  required TextStyle effectiveBylineStyle,
  required TextStyle effectiveOrnamentStyle,
  required TextDirection textDirection,
  required TextScaler textScaler,
  Locale? locale,
  TextHeightBehavior? textHeightBehavior,
}) {
  if (!opening.hasHeader || contentWidth <= 0) {
    return ChapterOpeningLayout.zero;
  }

  double measureLine(String text, TextStyle style) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: TextAlign.center,
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      textHeightBehavior: textHeightBehavior,
    )..layout(maxWidth: contentWidth);
    final h = tp.height;
    tp.dispose();
    return h;
  }

  final kickerH = opening.kicker != null
      ? measureLine(opening.kicker!, effectiveKickerStyle)
      : 0.0;
  final titleH = opening.title != null
      ? measureLine(opening.title!, effectiveTitleStyle)
      : 0.0;
  final bylineH = opening.byline != null
      ? measureLine(opening.byline!, effectiveBylineStyle)
      : 0.0;
  final ornamentH = opening.showOrnament
      ? measureLine(kChapterOpeningOrnament, effectiveOrnamentStyle)
      : 0.0;

  var bodyHeight = 0.0;
  if (opening.kicker != null) {
    bodyHeight += kickerH;
    if (opening.title != null) bodyHeight += kOpeningKickerTitleGap;
  }
  if (opening.title != null) {
    bodyHeight += titleH;
    if (opening.byline != null) bodyHeight += kOpeningTitleBylineGap;
  }
  if (opening.byline != null) {
    bodyHeight += bylineH;
  }
  if (opening.showOrnament) {
    bodyHeight +=
        kOpeningOrnamentTopGap + ornamentH + kOpeningOrnamentBottomGap;
  } else {
    bodyHeight += kOpeningPlainBottomGap;
  }

  var topSpace = (availableHeight * kOpeningTopFraction)
      .clamp(kOpeningTopMin, kOpeningTopMax);
  // On very short viewports or giant accessibility scales, compress top
  // whitespace so at least ~2 lines of prose still fit below the opening.
  final minProseRoom = 2.0 * lineUnit;
  if (availableHeight - (topSpace + bodyHeight) < minProseRoom) {
    topSpace = kOpeningCompactTop;
  }

  return ChapterOpeningLayout(
    topSpace: topSpace,
    kickerHeight: kickerH,
    titleHeight: titleH,
    bylineHeight: bylineH,
    ornamentHeight: ornamentH,
    totalHeight: topSpace + bodyHeight,
  );
}
