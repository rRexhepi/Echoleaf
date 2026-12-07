import 'package:flutter/material.dart';

/// Color tokens ported from App/Theme.swift on the Apple build. Hex values
/// are the brand. Saddle accent (#8B5A2B light / #C99A6A dark), parchment
/// canvas (#F4EFE6 light / #1B1815 dark). Adaptive light + dark pairs for
/// every token.
class InkAndEchoColors extends ThemeExtension<InkAndEchoColors> {
  final Color canvas;
  final Color canvasCool;
  final Color canvasDeep;
  final Color ink;
  final Color inkSoft;
  final Color inkMuted;
  final Color hairline;
  final Color hairlineStrong;
  final Color accent;
  final Color accentDeep;
  final Color onAccent;

  const InkAndEchoColors({
    required this.canvas,
    required this.canvasCool,
    required this.canvasDeep,
    required this.ink,
    required this.inkSoft,
    required this.inkMuted,
    required this.hairline,
    required this.hairlineStrong,
    required this.accent,
    required this.accentDeep,
    required this.onAccent,
  });

  @override
  InkAndEchoColors copyWith({
    Color? canvas,
    Color? canvasCool,
    Color? canvasDeep,
    Color? ink,
    Color? inkSoft,
    Color? inkMuted,
    Color? hairline,
    Color? hairlineStrong,
    Color? accent,
    Color? accentDeep,
    Color? onAccent,
  }) => InkAndEchoColors(
    canvas: canvas ?? this.canvas,
    canvasCool: canvasCool ?? this.canvasCool,
    canvasDeep: canvasDeep ?? this.canvasDeep,
    ink: ink ?? this.ink,
    inkSoft: inkSoft ?? this.inkSoft,
    inkMuted: inkMuted ?? this.inkMuted,
    hairline: hairline ?? this.hairline,
    hairlineStrong: hairlineStrong ?? this.hairlineStrong,
    accent: accent ?? this.accent,
    accentDeep: accentDeep ?? this.accentDeep,
    onAccent: onAccent ?? this.onAccent,
  );

  @override
  InkAndEchoColors lerp(ThemeExtension<InkAndEchoColors>? other, double t) {
    if (other is! InkAndEchoColors) return this;
    return InkAndEchoColors(
      canvas: Color.lerp(canvas, other.canvas, t) ?? canvas,
      canvasCool: Color.lerp(canvasCool, other.canvasCool, t) ?? canvasCool,
      canvasDeep: Color.lerp(canvasDeep, other.canvasDeep, t) ?? canvasDeep,
      ink: Color.lerp(ink, other.ink, t) ?? ink,
      inkSoft: Color.lerp(inkSoft, other.inkSoft, t) ?? inkSoft,
      inkMuted: Color.lerp(inkMuted, other.inkMuted, t) ?? inkMuted,
      hairline: Color.lerp(hairline, other.hairline, t) ?? hairline,
      hairlineStrong:
          Color.lerp(hairlineStrong, other.hairlineStrong, t) ?? hairlineStrong,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      accentDeep: Color.lerp(accentDeep, other.accentDeep, t) ?? accentDeep,
      onAccent: Color.lerp(onAccent, other.onAccent, t) ?? onAccent,
    );
  }

  static const light = InkAndEchoColors(
    canvas: Color.fromARGB(255, 244, 239, 230),
    canvasCool: Color.fromARGB(255, 237, 232, 221),
    canvasDeep: Color.fromARGB(255, 226, 219, 203),
    ink: Color.fromARGB(255, 31, 26, 20),
    inkSoft: Color.fromARGB(255, 61, 53, 42),
    inkMuted: Color.fromARGB(255, 107, 98, 83),
    hairline: Color.fromARGB(255, 217, 208, 189),
    hairlineStrong: Color.fromARGB(255, 191, 179, 154),
    accent: Color.fromARGB(255, 139, 90, 43),
    accentDeep: Color.fromARGB(255, 110, 69, 32),
    onAccent: Color.fromARGB(255, 251, 247, 238),
  );

  static const dark = InkAndEchoColors(
    canvas: Color.fromARGB(255, 27, 24, 21),
    canvasCool: Color.fromARGB(255, 21, 18, 15),
    canvasDeep: Color.fromARGB(255, 14, 12, 10),
    ink: Color.fromARGB(255, 233, 226, 212),
    inkSoft: Color.fromARGB(255, 198, 190, 174),
    inkMuted: Color.fromARGB(255, 140, 133, 121),
    hairline: Color.fromARGB(255, 58, 51, 43),
    hairlineStrong: Color.fromARGB(255, 75, 68, 58),
    accent: Color.fromARGB(255, 201, 154, 106),
    accentDeep: Color.fromARGB(255, 164, 124, 80),
    onAccent: Color.fromARGB(255, 27, 24, 21),
  );
}

extension InkAndEchoThemeExt on BuildContext {
  InkAndEchoColors get colors {
    final theme = Theme.of(this);
    final ext = theme.extension<InkAndEchoColors>();
    if (ext != null) return ext;
    return theme.brightness == Brightness.dark
        ? InkAndEchoColors.dark
        : InkAndEchoColors.light;
  }
}

ThemeData buildTheme(Brightness brightness) {
  final c = brightness == Brightness.dark
      ? InkAndEchoColors.dark
      : InkAndEchoColors.light;
  final base = brightness == Brightness.dark
      ? ThemeData.dark(useMaterial3: true)
      : ThemeData.light(useMaterial3: true);

  return base.copyWith(
    extensions: <ThemeExtension<dynamic>>[c],
    scaffoldBackgroundColor: c.canvas,
    canvasColor: c.canvas,
    colorScheme: base.colorScheme.copyWith(
      primary: c.accent,
      onPrimary: c.onAccent,
      surface: c.canvas,
      onSurface: c.ink,
      surfaceTint: c.canvas,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.canvas,
      foregroundColor: c.ink,
      elevation: 0,
      surfaceTintColor: c.canvas,
      centerTitle: true,
      titleTextStyle: TextStyle(
        color: c.ink,
        fontSize: 17,
        fontWeight: FontWeight.w500,
      ),
    ),
    textTheme: base.textTheme.apply(
      bodyColor: c.ink,
      displayColor: c.ink,
    ),
    dividerColor: c.hairline,
    iconTheme: IconThemeData(color: c.inkSoft),
  );
}
