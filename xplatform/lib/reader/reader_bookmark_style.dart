import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'reader_settings.dart';

/// The end of a bookmark ribbon (brief 40 C18).
enum ReaderBookmarkTip {
  forked,
  pointed,
  straight,
  leaf;

  String get title => switch (this) {
    ReaderBookmarkTip.forked => 'Forked',
    ReaderBookmarkTip.pointed => 'Pointed',
    ReaderBookmarkTip.straight => 'Straight',
    ReaderBookmarkTip.leaf => 'Leaf',
  };

  static ReaderBookmarkTip? tryParse(String raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// How a bookmark ribbon catches the light.
enum ReaderBookmarkFinish {
  silk,
  flat,
  gilt;

  String get title => switch (this) {
    ReaderBookmarkFinish.silk => 'Silk',
    ReaderBookmarkFinish.flat => 'Flat',
    ReaderBookmarkFinish.gilt => 'Gilt',
  };

  static ReaderBookmarkFinish? tryParse(String raw) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// A named bookmark colour from the theme table.
@immutable
class ReaderBookmarkSwatch {
  const ReaderBookmarkSwatch(this.name, this.color);

  final String name;
  final Color color;

  static const oxblood = ReaderBookmarkSwatch('Oxblood', Color(0xFF8E2F2A));
  static const navy = ReaderBookmarkSwatch('Navy', Color(0xFF2E4A7A));
  static const leather = ReaderBookmarkSwatch(
    'Saddle Leather',
    Color(0xFF7A4B22),
  );
  static const forest = ReaderBookmarkSwatch('Forest', Color(0xFF42603C));
  static const slateBlue = ReaderBookmarkSwatch(
    'Slate Blue',
    Color(0xFF3B566E),
  );
  static const berry = ReaderBookmarkSwatch('Berry', Color(0xFF804C5D));
  static const paleGold = ReaderBookmarkSwatch('Gold', Color(0xFFF0C174));
  static const gold = ReaderBookmarkSwatch('Gold', Color(0xFFEBC177));
  static const copper = ReaderBookmarkSwatch('Copper', Color(0xFFD08A3E));
  static const antiqueGold = ReaderBookmarkSwatch(
    'Antique Gold',
    Color(0xFFD4A15A),
  );
  static const dimAmber = ReaderBookmarkSwatch('Dim Amber', Color(0xFFB8873F));

  /// The colours the Custom theme offers beside its own accent.
  static const customChoices = <ReaderBookmarkSwatch>[
    oxblood,
    navy,
    leather,
    forest,
    slateBlue,
    berry,
    gold,
    copper,
  ];
}

/// One gradient stop across the ribbon's width, leading to trailing.
@immutable
class ReaderBookmarkStop {
  const ReaderBookmarkStop(this.color, this.location);

  final Color color;
  final double location;

  @override
  bool operator ==(Object other) =>
      other is ReaderBookmarkStop &&
      other.color == color &&
      other.location == location;

  @override
  int get hashCode => Object.hash(color, location);
}

/// How a reading theme's bookmarks look: the ribbon's end, its colour and its
/// finish, drawn so every colour keeps 3:1 against the theme's [paper].
@immutable
class ReaderBookmarkStyle {
  const ReaderBookmarkStyle({
    required this.tip,
    required this.chosenColor,
    required this.colorName,
    required this.finish,
    required this.paper,
  });

  final ReaderBookmarkTip tip;
  final ReaderBookmarkFinish finish;

  /// The colour as chosen, before the contrast repair in [color].
  final Color chosenColor;

  /// What TalkBack calls the colour.
  final String colorName;
  final Color paper;

  static const double minimumContrast = 3.0;

  static const parchment = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.forked,
    chosenColor: Color(0xFF8E2F2A),
    colorName: 'Oxblood',
    finish: ReaderBookmarkFinish.silk,
    paper: Color(0xFFF4EFE6),
  );
  static const freshSnow = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.forked,
    chosenColor: Color(0xFF2E4A7A),
    colorName: 'Navy',
    finish: ReaderBookmarkFinish.silk,
    paper: Color(0xFFFFFFFF),
  );
  static const deepSepia = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.straight,
    chosenColor: Color(0xFF7A4B22),
    colorName: 'Saddle Leather',
    finish: ReaderBookmarkFinish.flat,
    paper: Color(0xFFEADCC8),
  );
  static const paleSage = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.leaf,
    chosenColor: Color(0xFF42603C),
    colorName: 'Forest',
    finish: ReaderBookmarkFinish.silk,
    paper: Color(0xFFE0EADB),
  );
  static const silverMist = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.pointed,
    chosenColor: Color(0xFF3B566E),
    colorName: 'Slate Blue',
    finish: ReaderBookmarkFinish.silk,
    paper: Color(0xFFE2E7EC),
  );
  static const dustyRose = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.pointed,
    chosenColor: Color(0xFF804C5D),
    colorName: 'Berry',
    finish: ReaderBookmarkFinish.silk,
    paper: Color(0xFFF1E2E6),
  );
  static const blueSlate = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.straight,
    chosenColor: Color(0xFFF0C174),
    colorName: 'Gold',
    finish: ReaderBookmarkFinish.gilt,
    paper: Color(0xFF363E49),
  );
  static const midnightBlue = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.forked,
    chosenColor: Color(0xFFEBC177),
    colorName: 'Gold',
    finish: ReaderBookmarkFinish.gilt,
    paper: Color(0xFF14243E),
  );
  static const amberNight = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.straight,
    chosenColor: Color(0xFFD08A3E),
    colorName: 'Copper',
    finish: ReaderBookmarkFinish.flat,
    paper: Color(0xFF2A170B),
  );
  static const warmCharcoal = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.forked,
    chosenColor: Color(0xFFD4A15A),
    colorName: 'Antique Gold',
    finish: ReaderBookmarkFinish.flat,
    paper: Color(0xFF141210),
  );
  static const pitchBlack = ReaderBookmarkStyle(
    tip: ReaderBookmarkTip.pointed,
    chosenColor: Color(0xFFB8873F),
    colorName: 'Dim Amber',
    finish: ReaderBookmarkFinish.flat,
    paper: Color(0xFF000000),
  );

  /// The colour as drawn: [chosenColor] moved just far enough toward black
  /// or white to keep [minimumContrast] on the page.
  Color get color => readerReadableColor(chosenColor, paper, minimumContrast);

  /// Spoken as "Forked, Oxblood, Silk".
  String get accessibilityDescription =>
      '${tip.title}, $colorName, ${finish.title}';

  /// Gradient stops across the ribbon's width. [plain] (Increase Contrast)
  /// draws every finish flat. Each stop keeps 3:1 against the page.
  List<ReaderBookmarkStop> stops({bool plain = false}) {
    final base = color;
    final List<(int, double)> shape;
    switch (plain ? ReaderBookmarkFinish.flat : finish) {
      case ReaderBookmarkFinish.flat:
        return [ReaderBookmarkStop(base, 0)];
      case ReaderBookmarkFinish.silk:
        // A soft sheen a little left of centre.
        shape = const [(-14, 0), (0, 0.24), (22, 0.40), (0, 0.62), (-22, 1)];
      case ReaderBookmarkFinish.gilt:
        // Metal: two bright bands and dark folds.
        shape = const [
          (-34, 0),
          (42, 0.18),
          (0, 0.34),
          (-20, 0.52),
          (30, 0.70),
          (-34, 1),
        ];
    }
    final light = finish == ReaderBookmarkFinish.gilt
        ? const Color(0xFFFFF3D0)
        : const Color(0xFFFFFFFF);
    return [
      for (final (shade, location) in shape)
        ReaderBookmarkStop(
          readerReadableColor(
            readerMixColors(
              base,
              shade < 0 ? const Color(0xFF000000) : light,
              shade.abs(),
            ),
            paper,
            minimumContrast,
          ),
          location,
        ),
    ];
  }

  /// The stitch on a straight end and the vein on a leaf: the colour pulled
  /// toward the page.
  Color get detail => readerMixColors(color, paper, 60);

  ReaderBookmarkStyle onPaper(Color paper) => ReaderBookmarkStyle(
    tip: tip,
    chosenColor: chosenColor,
    colorName: colorName,
    finish: finish,
    paper: paper,
  );

  @override
  bool operator ==(Object other) =>
      other is ReaderBookmarkStyle &&
      other.tip == tip &&
      other.finish == finish &&
      other.chosenColor == chosenColor &&
      other.colorName == colorName &&
      other.paper == paper;

  @override
  int get hashCode => Object.hash(tip, finish, chosenColor, colorName, paper);

  @override
  String toString() =>
      'ReaderBookmarkStyle($accessibilityDescription, '
      '${CustomReaderThemeColors.formatRgbHex(color)})';
}

/// The bookmark as [theme] shows it under [brightness]: the built-in table,
/// Match Device following Parchment or Warm Charcoal as its colours do, and
/// Custom from its customizer.
ReaderBookmarkStyle resolveReaderBookmarkStyle(
  ReaderTheme theme,
  Brightness brightness, {
  CustomReaderThemeColors? customColors,
}) => resolveReaderPalette(
  theme,
  brightness,
  customColors: customColors,
).bookmark;

/// The spine ribbon's width bounds and its clearance from the text
/// (brief 40 C18, owner-approved): Apple's 18 dp, never below 8 dp, and at
/// least 8 dp clear of the text on each side when the margins allow.
const double kReaderSpineRibbonMaxWidth = 18;
const double kReaderSpineRibbonMinWidth = 8;
const double kReaderSpineRibbonClearance = 8;

/// The width of the ribbon centred on [spine] between a spread's leaves:
/// 18 dp where the inner margins leave 8 dp clear of the content on each
/// side, otherwise the widest that does, never below 8 dp. Coordinates are
/// horizontal positions in one space: [leftContentEnd] is where the left
/// leaf's content ends on the spine side and [rightContentStart] where the
/// right leaf's begins, each counting the paragraph margin marks.
double readerSpineRibbonWidth({
  required double spine,
  required double leftContentEnd,
  required double rightContentStart,
}) {
  final halfRoom =
      math.min(spine - leftContentEnd, rightContentStart - spine) -
      kReaderSpineRibbonClearance;
  return (2 * halfRoom).clamp(
    kReaderSpineRibbonMinWidth,
    kReaderSpineRibbonMaxWidth,
  );
}

/// A bookmark ribbon in a theme's style, at any size: the spine ribbon on a
/// spread, a paragraph's margin mark, a row's icon. Display only: hidden from
/// TalkBack, whose labels belong to the button or row around it.
class ReaderBookmarkRibbon extends StatelessWidget {
  const ReaderBookmarkRibbon({
    super.key,
    required this.style,
    required this.size,
    this.forcePlain = false,
    this.shadow = false,
  });

  final ReaderBookmarkStyle style;
  final Size size;

  /// Draws the finish flat whatever the settings say (previews of the fallback).
  final bool forcePlain;

  /// The soft drop shadow the spine ribbon casts on the paper.
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    // Increase Contrast draws every finish flat. Flutter has no Reduce
    // Transparency setting, and its Android engine never sets highContrast,
    // so on Android Silk and Gilt always keep their sheen: an accepted
    // platform limit (brief 40 C18), with no other fallback.
    final plain = forcePlain || MediaQuery.highContrastOf(context);
    return ExcludeSemantics(
      child: CustomPaint(
        size: size,
        painter: ReaderBookmarkPainter(style, plain: plain, shadow: shadow),
      ),
    );
  }
}

/// Paints a [ReaderBookmarkStyle] ribbon filling its size.
class ReaderBookmarkPainter extends CustomPainter {
  const ReaderBookmarkPainter(
    this.style, {
    this.plain = false,
    this.shadow = false,
  });

  final ReaderBookmarkStyle style;
  final bool plain;
  final bool shadow;

  @override
  void paint(Canvas canvas, Size size) {
    final path = readerBookmarkPath(style.tip, Offset.zero & size);
    if (shadow) canvas.drawShadow(path, Colors.black, 3, false);
    final stops = style.stops(plain: plain);
    final paint = Paint()..isAntiAlias = true;
    if (stops.length == 1) {
      paint.color = stops.single.color;
    } else {
      paint.shader = LinearGradient(
        colors: [for (final stop in stops) stop.color],
        stops: [for (final stop in stops) stop.location],
      ).createShader(Offset.zero & size);
    }
    canvas.drawPath(path, paint);
    _paintDetail(canvas, size);
  }

  void _paintDetail(Canvas canvas, Size size) {
    final w = size.width;
    // Too small to read on the margin mark.
    if (w < 12) return;
    final line = w * 0.08;
    final paint = Paint()
      ..color = style.detail
      ..style = PaintingStyle.stroke
      ..strokeWidth = line
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;
    switch (style.tip) {
      case ReaderBookmarkTip.straight:
        final y = size.height - w * 0.40;
        final dash = line * 2.2;
        final gap = line * 1.6;
        final end = w - w * 0.12;
        for (var x = w * 0.12; x < end; x += dash + gap) {
          canvas.drawLine(
            Offset(x, y),
            Offset(x + dash > end ? end : x + dash, y),
            paint,
          );
        }
      case ReaderBookmarkTip.leaf:
        final mid = w / 2;
        canvas.drawPath(
          Path()
            ..moveTo(mid, size.height - w * 1.40)
            ..quadraticBezierTo(
              mid - w * 0.04,
              size.height - w * 0.70,
              mid + w * 0.05,
              size.height - w * 0.14,
            ),
          paint,
        );
      case ReaderBookmarkTip.forked:
      case ReaderBookmarkTip.pointed:
        break;
    }
  }

  @override
  bool shouldRepaint(covariant ReaderBookmarkPainter oldDelegate) =>
      oldDelegate.style != style ||
      oldDelegate.plain != plain ||
      oldDelegate.shadow != shadow;
}

/// The ribbon's outline in [rect], cut at the bottom by its [tip].
Path readerBookmarkPath(ReaderBookmarkTip tip, Rect rect) {
  final w = rect.width;
  final midX = rect.center.dx;
  final path = Path()
    ..moveTo(rect.left, rect.top)
    ..lineTo(rect.right, rect.top);
  switch (tip) {
    case ReaderBookmarkTip.forked:
      path
        ..lineTo(rect.right, rect.bottom)
        ..lineTo(midX, rect.bottom - w * 0.60)
        ..lineTo(rect.left, rect.bottom);
    case ReaderBookmarkTip.pointed:
      path
        ..lineTo(rect.right, rect.bottom - w * 0.70)
        ..lineTo(midX, rect.bottom)
        ..lineTo(rect.left, rect.bottom - w * 0.70);
    case ReaderBookmarkTip.straight:
      path
        ..lineTo(rect.right, rect.bottom)
        ..lineTo(rect.left, rect.bottom);
    case ReaderBookmarkTip.leaf:
      // An Echoleaf tip: the sides run full width, then curve to a point,
      // every control point inside the box (Apple's `ReaderBookmarkShape`).
      final base = rect.bottom - w * 1.25;
      path
        ..lineTo(rect.right, base)
        ..cubicTo(
          rect.right,
          base + w * 0.60,
          midX + w * 0.30,
          rect.bottom - w * 0.18,
          midX + w * 0.06,
          rect.bottom,
        )
        ..cubicTo(
          midX - w * 0.32,
          rect.bottom - w * 0.26,
          rect.left,
          base + w * 0.55,
          rect.left,
          base,
        );
  }
  return path..close();
}
