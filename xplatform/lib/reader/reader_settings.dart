import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'en_us_hyphenation_patterns.dart';
import 'reader_bookmark_style.dart';

export 'reader_bookmark_style.dart';

/// Legacy app-wide appearance preference key (`system | light | dark`).
///
/// Used once during migration when [kReaderThemePref] has never been saved:
/// explicit `light` -> [ReaderTheme.paper], `dark` -> [ReaderTheme.dark],
/// `system` -> [ReaderTheme.system]. When absent (fresh install), the reader
/// defaults to [ReaderTheme.paper].
const kLegacyAppThemePref = 'inkandecho.theme';

const kReaderThemePref = 'inkandecho.reader.theme';
const kReaderSettingsTabPref = 'inkandecho.reader.settingsTab';
const kReaderCustomColorsPref = 'inkandecho.reader.customColors';
const kReaderFontPref = 'inkandecho.reader.font';
const kReaderSizePref = 'inkandecho.reader.size';
const kReaderLineSpacingPref = 'inkandecho.reader.lineSpacing';
const kReaderMarginsPref = 'inkandecho.reader.margins';
const kReaderTwoPagesPref = 'inkandecho.reader.twoPages';
const kReaderJustifyPref = 'inkandecho.reader.justify';
const kReaderIndentPref = 'inkandecho.reader.indent';
const kReaderScrollPref = 'inkandecho.reader.scroll';
const kReaderDropCapPref = 'inkandecho.reader.dropCap';

/// Cross-platform reader colour themes.
///
/// Enum names match the shared spec
/// (`paper|white|sepia|sage|mist|blush|slate|midnight|amberNight|dark|black|system|custom`)
/// in picker order.
enum ReaderTheme {
  paper,
  white,
  sepia,
  sage,
  mist,
  blush,
  slate,
  midnight,
  amberNight,
  dark,
  black,
  system,
  custom;

  String get label {
    switch (this) {
      case ReaderTheme.paper:
        return 'Parchment';
      case ReaderTheme.white:
        return 'Fresh Snow';
      case ReaderTheme.sepia:
        return 'Deep Sepia';
      case ReaderTheme.sage:
        return 'Pale Sage';
      case ReaderTheme.mist:
        return 'Silver Mist';
      case ReaderTheme.blush:
        return 'Dusty Rose';
      case ReaderTheme.slate:
        return 'Blue Slate';
      case ReaderTheme.midnight:
        return 'Midnight Blue';
      case ReaderTheme.amberNight:
        return 'Amber Night';
      case ReaderTheme.dark:
        return 'Warm Charcoal';
      case ReaderTheme.black:
        return 'Pitch Black';
      case ReaderTheme.system:
        return 'Match Device';
      case ReaderTheme.custom:
        return 'Custom';
    }
  }

  static ReaderTheme? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in ReaderTheme.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// Bundled reading typefaces (SIL OFL 1.1).
///
/// Enum names match the shared spec (`literata|sourceSerif|atkinson`).
enum ReaderFont {
  literata,
  sourceSerif,
  atkinson;

  /// Flutter `fontFamily` registered in `pubspec.yaml`.
  String get family {
    switch (this) {
      case ReaderFont.literata:
        return 'Literata';
      case ReaderFont.sourceSerif:
        return 'Source Serif 4';
      case ReaderFont.atkinson:
        return 'Atkinson Hyperlegible Next';
    }
  }

  /// Short label shown in the `Aa` sheet.
  String get label {
    switch (this) {
      case ReaderFont.literata:
        return 'Literata';
      case ReaderFont.sourceSerif:
        return 'Source Serif';
      case ReaderFont.atkinson:
        return 'Atkinson';
    }
  }

  /// Descriptor shown under [label] in the `Aa` sheet.
  String get subtitle {
    switch (this) {
      case ReaderFont.literata:
        return 'Default';
      case ReaderFont.sourceSerif:
        return 'Classic';
      case ReaderFont.atkinson:
        return 'Easier to read';
    }
  }

  /// Fallback family chain if a glyph is absent from the bundled face.
  List<String> get fallbackFamilies {
    switch (this) {
      case ReaderFont.literata:
      case ReaderFont.sourceSerif:
        return const ['Georgia', 'serif'];
      case ReaderFont.atkinson:
        return const ['sans-serif'];
    }
  }

  /// Bundled SIL OFL 1.1 licence asset path registered in `pubspec.yaml`.
  String get licenseAssetPath {
    switch (this) {
      case ReaderFont.literata:
        return 'assets/fonts/literata/OFL.txt';
      case ReaderFont.sourceSerif:
        return 'assets/fonts/source_serif_4/OFL.txt';
      case ReaderFont.atkinson:
        return 'assets/fonts/atkinson_hyperlegible_next/OFL.txt';
    }
  }

  /// Bundled static TTF asset paths for this typeface.
  List<String> get fontAssetPaths {
    switch (this) {
      case ReaderFont.literata:
        return const [
          'assets/fonts/literata/Literata-Regular.ttf',
          'assets/fonts/literata/Literata-Italic.ttf',
          'assets/fonts/literata/Literata-Medium.ttf',
          'assets/fonts/literata/Literata-SemiBold.ttf',
          'assets/fonts/literata/Literata-Bold.ttf',
          'assets/fonts/literata/Literata-BoldItalic.ttf',
        ];
      case ReaderFont.sourceSerif:
        return const [
          'assets/fonts/source_serif_4/SourceSerif4-Regular.ttf',
          'assets/fonts/source_serif_4/SourceSerif4-It.ttf',
          'assets/fonts/source_serif_4/SourceSerif4-Semibold.ttf',
          'assets/fonts/source_serif_4/SourceSerif4-Bold.ttf',
          'assets/fonts/source_serif_4/SourceSerif4-BoldIt.ttf',
        ];
      case ReaderFont.atkinson:
        return const [
          'assets/fonts/atkinson_hyperlegible_next/AtkinsonHyperlegibleNext-Regular.ttf',
          'assets/fonts/atkinson_hyperlegible_next/AtkinsonHyperlegibleNext-Italic.ttf',
          'assets/fonts/atkinson_hyperlegible_next/AtkinsonHyperlegibleNext-Medium.ttf',
          'assets/fonts/atkinson_hyperlegible_next/AtkinsonHyperlegibleNext-SemiBold.ttf',
          'assets/fonts/atkinson_hyperlegible_next/AtkinsonHyperlegibleNext-Bold.ttf',
          'assets/fonts/atkinson_hyperlegible_next/AtkinsonHyperlegibleNext-BoldItalic.ttf',
        ];
    }
  }

  static ReaderFont? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in ReaderFont.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// Horizontal page margin presets (`narrow|normal|wide`).
enum ReaderMargins {
  narrow,
  normal,
  wide;

  /// Horizontal margin on each side as a fraction of the page width
  /// (6% / 8% / 12%).
  double get fraction {
    switch (this) {
      case ReaderMargins.narrow:
        return 0.06;
      case ReaderMargins.normal:
        return 0.08;
      case ReaderMargins.wide:
        return 0.12;
    }
  }

  String get label {
    switch (this) {
      case ReaderMargins.narrow:
        return 'Narrow';
      case ReaderMargins.normal:
        return 'Normal';
      case ReaderMargins.wide:
        return 'Wide';
    }
  }

  static ReaderMargins? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in ReaderMargins.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// User preference for two-page spread mode (matches Apple Brief 36 "Two pages").
///
/// - [auto]: spreads on vertical folds (unfolded Fold, book posture) and wide
///   desktop/tablet viewports (preserving existing desktop/tablet behavior).
/// - [always]: enables a two-page spread whenever viewport width and height can
///   sustain two readable leaves.
/// - [never]: stays single-column (on foldables, pairs with a companion pane).
enum ReaderTwoPagesMode {
  auto,
  always,
  never;

  String get label {
    switch (this) {
      case ReaderTwoPagesMode.auto:
        return 'Auto';
      case ReaderTwoPagesMode.always:
        return 'Always';
      case ReaderTwoPagesMode.never:
        return 'Never';
    }
  }

  static ReaderTwoPagesMode? tryParse(String? raw) {
    if (raw == null) return null;
    for (final value in ReaderTwoPagesMode.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// Per-theme colour tokens from the Echoleaf reader design spec (`mockup.html`).
@immutable
class ReaderPalette {
  final Color background;
  final Color ink;
  final Color muted;
  final Color accent;
  final Color word;
  final Color underline;
  final Color chrome;
  final Color line;
  final bool isDark;
  final Color? _wordInk;
  final ReaderBookmarkStyle? _bookmark;

  const ReaderPalette({
    required this.background,
    required this.ink,
    required this.muted,
    required this.accent,
    required this.word,
    required this.underline,
    required this.chrome,
    required this.line,
    required this.isDark,
    Color? wordInk,
    ReaderBookmarkStyle? bookmark,
  }) : _wordInk = wordInk,
       _bookmark = bookmark;

  /// The theme's bookmark (brief 40 C18): the spine ribbon, margin marks,
  /// bookmark rows and the filled top-bar button. A palette without its own
  /// draws a Forked, Silk ribbon in its accent.
  ReaderBookmarkStyle get bookmark =>
      _bookmark ??
      ReaderBookmarkStyle(
        tip: ReaderBookmarkTip.forked,
        chosenColor: accent,
        colorName: 'Accent',
        finish: ReaderBookmarkFinish.silk,
        paper: background,
      );

  /// Ink colour over an active word-tint pill. Equals [ink] on all built-in
  /// themes and standard custom palettes; rare custom palettes (such as
  /// medium-gray text on white/black) derive a distinct readable [wordInk].
  Color get wordInk => _wordInk ?? ink;

  /// Whether [wordInk] differs from body [ink] and requires foreground glyph
  /// recoloring during word-level read-along.
  bool get hasDistinctWordInk => wordInk != ink;

  /// Foreground colour for icons/text placed on an [accent] button surface.
  Color get onAccent => background;

  /// Warm parchment default (`--bg:#F4EFE6`).
  static const paper = ReaderPalette(
    background: Color(0xFFF4EFE6),
    ink: Color(0xFF1F1A14),
    muted: Color(0xFF6B6253),
    accent: Color(0xFF8B5A2B),
    word: Color(0xFFEBD39C),
    underline: Color(0xFFA67626),
    chrome: Color.fromARGB(240, 244, 239, 230),
    line: Color.fromARGB(31, 31, 26, 20),
    isDark: false,
    bookmark: ReaderBookmarkStyle.parchment,
  );

  /// Crisp white (`--bg:#FFFFFF`).
  static const white = ReaderPalette(
    background: Color(0xFFFFFFFF),
    ink: Color(0xFF1A1A1A),
    muted: Color(0xFF5F5F5F),
    accent: Color(0xFF8B5A2B),
    word: Color(0xFFF1E2BF),
    underline: Color(0xFF9E6E20),
    chrome: Color.fromARGB(240, 255, 255, 255),
    line: Color.fromARGB(26, 0, 0, 0),
    isDark: false,
    bookmark: ReaderBookmarkStyle.freshSnow,
  );

  /// Deeper warm sepia (`--bg:#EADCC8`).
  static const sepia = ReaderPalette(
    background: Color(0xFFEADCC8),
    ink: Color(0xFF2B2118),
    muted: Color(0xFF5E4F40),
    accent: Color(0xFF7A4B22),
    word: Color(0xFFDCC08F),
    underline: Color(0xFF8C5E18),
    chrome: Color.fromARGB(242, 234, 220, 200),
    line: Color.fromARGB(36, 43, 33, 24),
    isDark: false,
    bookmark: ReaderBookmarkStyle.deepSepia,
  );

  /// Soft pale sage (`#E0EADB`).
  static const sage = ReaderPalette(
    background: Color(0xFFE0EADB),
    ink: Color(0xFF202A22),
    muted: Color(0xFF465849),
    accent: Color(0xFF42603C),
    word: Color(0xFFC8B4D5),
    underline: Color(0xFF6B527D),
    chrome: Color.fromARGB(242, 218, 230, 212),
    line: Color(0xFFBCCDB7),
    isDark: false,
    bookmark: ReaderBookmarkStyle.paleSage,
  );

  /// Cool silver mist (`#E2E7EC`).
  static const mist = ReaderPalette(
    background: Color(0xFFE2E7EC),
    ink: Color(0xFF212936),
    muted: Color(0xFF4C5867),
    accent: Color(0xFF3B566E),
    word: Color(0xFFA9BDCF),
    underline: Color(0xFF4B677D),
    chrome: Color.fromARGB(242, 220, 226, 232),
    line: Color(0xFFBFC8D1),
    isDark: false,
    bookmark: ReaderBookmarkStyle.silverMist,
  );

  /// Soft dusty rose (`#F1E2E6`).
  static const blush = ReaderPalette(
    background: Color(0xFFF1E2E6),
    ink: Color(0xFF34242B),
    muted: Color(0xFF69515B),
    accent: Color(0xFF804C5D),
    word: Color(0xFFD7AAB8),
    underline: Color(0xFF8C4C64),
    chrome: Color.fromARGB(242, 236, 221, 225),
    line: Color(0xFFD8BBC4),
    isDark: false,
    bookmark: ReaderBookmarkStyle.dustyRose,
  );

  /// Mid-dark blue slate (`#363E49`).
  static const slate = ReaderPalette(
    background: Color(0xFF363E49),
    ink: Color(0xFFEBE6DB),
    muted: Color(0xFFC3C4C6),
    accent: Color(0xFFF0C174),
    word: Color(0xFF715932),
    underline: Color(0xFFF4C779),
    chrome: Color.fromARGB(242, 63, 72, 84),
    line: Color(0xFF58616D),
    isDark: true,
    bookmark: ReaderBookmarkStyle.blueSlate,
  );

  /// Deep midnight blue (`#14243E`).
  static const midnight = ReaderPalette(
    background: Color(0xFF14243E),
    ink: Color(0xFFDEEBFA),
    muted: Color(0xFFACBED7),
    accent: Color(0xFFEBC177),
    word: Color(0xFF6C532E),
    underline: Color(0xFFEFC478),
    chrome: Color.fromARGB(242, 29, 46, 73),
    line: Color(0xFF3A4D6D),
    isDark: true,
    bookmark: ReaderBookmarkStyle.midnightBlue,
  );

  /// Low-blue amber night (`#2A170B`).
  static const amberNight = ReaderPalette(
    background: Color(0xFF2A170B),
    ink: Color(0xFFF4C986),
    muted: Color(0xFFCFAB7A),
    accent: Color(0xFFF9CB7D),
    word: Color(0xFF694A21),
    underline: Color(0xFFFFD382),
    chrome: Color.fromARGB(242, 52, 32, 17),
    line: Color(0xFF563C26),
    isDark: true,
    bookmark: ReaderBookmarkStyle.amberNight,
  );

  /// Warm near-black (`--bg:#141210`).
  static const dark = ReaderPalette(
    background: Color(0xFF141210),
    ink: Color(0xFFE6DFD5),
    muted: Color(0xFFA09689),
    accent: Color(0xFFD4A15A),
    word: Color(0xFF5A4622),
    underline: Color(0xFFE0B05B),
    chrome: Color.fromARGB(242, 28, 25, 22),
    line: Color.fromARGB(36, 230, 223, 213),
    isDark: true,
    bookmark: ReaderBookmarkStyle.warmCharcoal,
  );

  /// Pure OLED black (`--bg:#000000`).
  static const black = ReaderPalette(
    background: Color(0xFF000000),
    ink: Color(0xFFDCD5CA),
    muted: Color(0xFF8E867B),
    accent: Color(0xFFD4A15A),
    word: Color(0xFF4A3A1C),
    underline: Color(0xFFE0B05B),
    chrome: Color.fromARGB(245, 18, 16, 14),
    line: Color.fromARGB(36, 220, 213, 202),
    isDark: true,
    bookmark: ReaderBookmarkStyle.pitchBlack,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderPalette &&
          background == other.background &&
          ink == other.ink &&
          muted == other.muted &&
          accent == other.accent &&
          word == other.word &&
          wordInk == other.wordInk &&
          underline == other.underline &&
          chrome == other.chrome &&
          line == other.line &&
          isDark == other.isDark &&
          bookmark == other.bookmark;

  @override
  int get hashCode => Object.hash(
        background,
        ink,
        muted,
        accent,
        word,
        wordInk,
        underline,
        chrome,
        line,
        isDark,
        bookmark,
      );
}

/// Readability contrast tiers for a custom reader theme draft.
enum CustomThemeContrastStatus {
  good,
  low,
  hardToRead;

  String get label {
    switch (this) {
      case CustomThemeContrastStatus.good:
        return 'Good';
      case CustomThemeContrastStatus.low:
        return 'Low';
      case CustomThemeContrastStatus.hardToRead:
        return 'Hard to read';
    }
  }
}

int _redByte(Color c) => (c.toARGB32() >> 16) & 0xFF;
int _greenByte(Color c) => (c.toARGB32() >> 8) & 0xFF;
int _blueByte(Color c) => c.toARGB32() & 0xFF;

Color _opaqueRgb(Color c) => Color(0xFF000000 | (c.toARGB32() & 0x00FFFFFF));

/// WCAG 2.1 sRGB relative luminance for [color] using the shared `0.04045`
/// linearization threshold.
double readerRelativeLuminance(Color color) {
  double linearize(int channelByte) {
    final c = channelByte / 255.0;
    return c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
  }

  return 0.2126 * linearize(_redByte(color)) +
      0.7152 * linearize(_greenByte(color)) +
      0.0722 * linearize(_blueByte(color));
}

/// Unrounded WCAG contrast ratio between opaque sRGB colours [a] and [b].
double readerContrastRatio(Color a, Color b) {
  final la = readerRelativeLuminance(a);
  final lb = readerRelativeLuminance(b);
  final higher = math.max(la, lb);
  final lower = math.min(la, lb);
  return (higher + 0.05) / (lower + 0.05);
}

/// Returns black when black's contrast against [other] is greater than or
/// equal to white's, otherwise white.
Color readerBestContrastColor(Color other) {
  const black = Color(0xFF000000);
  const white = Color(0xFFFFFFFF);
  return readerContrastRatio(black, other) >= readerContrastRatio(white, other)
      ? black
      : white;
}

/// Integer sRGB channel interpolation from [a] toward [b] by integer percent
/// [percent] (`0..100`).
Color readerMixColors(Color a, Color b, int percent) {
  final p = percent.clamp(0, 100);
  final inv = 100 - p;
  final r = (_redByte(a) * inv + _redByte(b) * p + 50) ~/ 100;
  final g = (_greenByte(a) * inv + _greenByte(b) * p + 50) ~/ 100;
  final bl = (_blueByte(a) * inv + _blueByte(b) * p + 50) ~/ 100;
  return Color.fromARGB(255, r, g, bl);
}

/// Moves [candidate] toward [readerBestContrastColor(other)] in 1% integer
/// steps (`0..100`) and returns the first colour meeting [minimum] contrast.
Color readerReadableColor(Color candidate, Color other, double minimum) {
  final target = readerBestContrastColor(other);
  final base = _opaqueRgb(candidate);
  for (var p = 0; p <= 100; p++) {
    final mixed = readerMixColors(base, target, p);
    if (readerContrastRatio(mixed, other) >= minimum) {
      return mixed;
    }
  }
  return target;
}

/// User-chosen custom reader theme RGB colours (`page`, `text`, optional
/// `accent` override).
///
/// Persisted under [kReaderCustomColorsPref] as `RRGGBB:RRGGBB` or
/// `RRGGBB:RRGGBB:RRGGBB` (uppercase ASCII hex, no alpha), then
/// `/tip/color/finish` when the bookmark is not the default (brief 40 C18,
/// the same format as Apple's `ReaderCustomTheme.hex`).
@immutable
class CustomReaderThemeColors {
  final Color page;
  final Color text;
  final Color? accent;

  /// The bookmark ribbon's end (default Forked).
  final ReaderBookmarkTip bookmarkTip;

  /// The bookmark's colour; null matches the accent (the default).
  final Color? bookmarkColor;

  /// The bookmark's finish (default Silk).
  final ReaderBookmarkFinish bookmarkFinish;

  /// Default custom theme colours (`F4EFE6:1F1A14`, automatic accent).
  static const defaultColors = CustomReaderThemeColors(
    page: Color(0xFFF4EFE6),
    text: Color(0xFF1F1A14),
  );

  const CustomReaderThemeColors({
    required this.page,
    required this.text,
    this.accent,
    this.bookmarkTip = ReaderBookmarkTip.forked,
    this.bookmarkColor,
    this.bookmarkFinish = ReaderBookmarkFinish.silk,
  });

  /// Creates normalized opaque RGB custom colours (alpha forced to `0xFF`).
  factory CustomReaderThemeColors.normalized({
    required Color page,
    required Color text,
    Color? accent,
    ReaderBookmarkTip bookmarkTip = ReaderBookmarkTip.forked,
    Color? bookmarkColor,
    ReaderBookmarkFinish bookmarkFinish = ReaderBookmarkFinish.silk,
  }) {
    return CustomReaderThemeColors(
      page: _opaqueRgb(page),
      text: _opaqueRgb(text),
      accent: accent == null ? null : _opaqueRgb(accent),
      bookmarkTip: bookmarkTip,
      bookmarkColor: bookmarkColor == null ? null : _opaqueRgb(bookmarkColor),
      bookmarkFinish: bookmarkFinish,
    );
  }

  /// Whether the bookmark is the default: Forked, the accent, Silk.
  bool get hasDefaultBookmark =>
      bookmarkTip == ReaderBookmarkTip.forked &&
      bookmarkColor == null &&
      bookmarkFinish == ReaderBookmarkFinish.silk;

  /// The bookmark as drawn on this theme's page, given the accent the
  /// palette shows (Match accent uses it).
  ReaderBookmarkStyle bookmarkStyle(Color shownAccent) {
    final chosen = bookmarkColor == null ? null : _opaqueRgb(bookmarkColor!);
    final String name;
    if (chosen == null) {
      name = 'Accent';
    } else {
      name =
          ReaderBookmarkSwatch.customChoices
              .where((s) => _opaqueRgb(s.color) == chosen)
              .firstOrNull
              ?.name ??
          'Custom color';
    }
    return ReaderBookmarkStyle(
      tip: bookmarkTip,
      chosenColor: chosen ?? shownAccent,
      colorName: name,
      finish: bookmarkFinish,
      paper: _opaqueRgb(page),
    );
  }

  /// Copies a concrete built-in theme's page, text, and accent (as an explicit
  /// override) for the editor's "Start from" picker.
  factory CustomReaderThemeColors.fromBuiltIn(ReaderPalette palette) {
    return CustomReaderThemeColors.normalized(
      page: palette.background,
      text: palette.ink,
      accent: palette.accent,
    );
  }

  static final RegExp _hex6Pattern = RegExp(r'^[0-9A-Fa-f]{6}$');

  /// Extracts a 24-bit `0xRRGGBB` integer from [color].
  static int toRgb24(Color color) => color.toARGB32() & 0x00FFFFFF;

  /// Builds an opaque [Color] from a 24-bit `0xRRGGBB` integer.
  static Color fromRgb24(int rgb) => Color(0xFF000000 | (rgb & 0x00FFFFFF));

  /// Formats [color] as uppercase 6-digit ASCII hex `RRGGBB`.
  static String formatRgbHex(Color color) =>
      toRgb24(color).toRadixString(16).padLeft(6, '0').toUpperCase();

  /// Parses an optional `#RRGGBB` or `RRGGBB` 6-digit hex string.
  static Color? tryParseRgbHex(String raw) {
    final trimmed = raw.trim();
    final hex = trimmed.startsWith('#') ? trimmed.substring(1) : trimmed;
    if (!_hex6Pattern.hasMatch(hex)) return null;
    return fromRgb24(int.parse(hex, radix: 16));
  }

  static Color? _parseStrictHex6(String component) {
    if (!_hex6Pattern.hasMatch(component)) return null;
    return fromRgb24(int.parse(component, radix: 16));
  }

  /// Parses `RRGGBB:RRGGBB` or `RRGGBB:RRGGBB:RRGGBB` (either ASCII hex case,
  /// exact widths and count) without rejecting low-contrast drafts.
  ///
  /// A `/tip/color/finish` suffix carries the bookmark. Themes saved before
  /// the bookmark existed have none and get the default bookmark; an
  /// unreadable bookmark part falls back to its default alone.
  static CustomReaderThemeColors? tryParseRaw(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    final sections = raw.split('/');
    final parts = sections[0].split(':');
    if (parts.length != 2 && parts.length != 3) return null;
    final page = _parseStrictHex6(parts[0]);
    final text = _parseStrictHex6(parts[1]);
    if (page == null || text == null) return null;
    Color? accent;
    if (parts.length == 3) {
      accent = _parseStrictHex6(parts[2]);
      if (accent == null) return null;
    }
    // Four or more sections: read 1 to 3 and ignore the rest, so a later
    // field written by a newer build or another platform survives here
    // (FORMAT.md section 6).
    if (sections.length < 4) {
      return CustomReaderThemeColors(page: page, text: text, accent: accent);
    }
    return CustomReaderThemeColors(
      page: page,
      text: text,
      accent: accent,
      bookmarkTip:
          ReaderBookmarkTip.tryParse(sections[1]) ?? ReaderBookmarkTip.forked,
      bookmarkColor: _parseStrictHex6(sections[2]),
      bookmarkFinish:
          ReaderBookmarkFinish.tryParse(sections[3]) ??
          ReaderBookmarkFinish.silk,
    );
  }

  /// Parses a stored custom colour set, rejecting malformed strings and sets
  /// whose raw page/text contrast is below `3.0:1`.
  static CustomReaderThemeColors? tryParse(String? raw) {
    final parsed = tryParseRaw(raw);
    if (parsed == null || !parsed.canSave) return null;
    return parsed;
  }

  /// Serializes to uppercase `RRGGBB:RRGGBB` or `RRGGBB:RRGGBB:RRGGBB`.
  String toStorageString() {
    final p = formatRgbHex(page);
    final t = formatRgbHex(text);
    final colors = accent == null ? '$p:$t' : '$p:$t:${formatRgbHex(accent!)}';
    if (hasDefaultBookmark) return colors;
    final color = bookmarkColor == null
        ? 'accent'
        : formatRgbHex(bookmarkColor!);
    return '$colors/${bookmarkTip.name}/$color/${bookmarkFinish.name}';
  }

  /// Unrounded contrast ratio of the raw [text] against [page].
  double get rawContrast => readerContrastRatio(_opaqueRgb(text), _opaqueRgb(page));

  /// Readability tier for the raw [page]/[text] draft.
  CustomThemeContrastStatus get contrastStatus {
    final ratio = rawContrast;
    if (ratio >= 4.5) return CustomThemeContrastStatus.good;
    if (ratio >= 3.0) return CustomThemeContrastStatus.low;
    return CustomThemeContrastStatus.hardToRead;
  }

  /// Whether this draft meets the `3.0:1` minimum required to apply/persist.
  bool get canSave => rawContrast >= 3.0;

  /// Repaired text colour guaranteed to meet `4.5:1` against [page].
  Color get fixedText => readerReadableColor(_opaqueRgb(text), _opaqueRgb(page), 4.5);

  /// Returns a copy whose [text] is replaced with [fixedText].
  CustomReaderThemeColors withFixedContrast() => copyWith(text: fixedText);

  /// Derives the complete cross-platform [ReaderPalette] using the shared
  /// deterministic algorithm.
  ///
  /// When raw page/text contrast is below `3.0:1`, [fixedText] is substituted
  /// so live previews never render unreadable prose.
  ReaderPalette derivePalette() {
    final bg = _opaqueRgb(page);
    final rawInk = _opaqueRgb(text);
    final rawRatio = readerContrastRatio(rawInk, bg);
    final ink = rawRatio < 3.0 ? readerReadableColor(rawInk, bg, 4.5) : rawInk;
    final isDark = readerRelativeLuminance(bg) < 0.18;

    final inkPageRatio = readerContrastRatio(ink, bg);
    final mutedCandidate = readerMixColors(ink, bg, 25);
    final muted =
        readerContrastRatio(mutedCandidate, bg) >= math.min(4.5, inkPageRatio)
            ? mutedCandidate
            : ink;

    final line = readerMixColors(bg, ink, 24);

    final accentBase = isDark
        ? const Color(0xFFEBC177)
        : const Color(0xFF8B5A2B);
    final accentCandidate = accent != null
        ? _opaqueRgb(accent!)
        : readerMixColors(accentBase, ink, 10);
    final effectiveAccent = readerReadableColor(accentCandidate, bg, 4.5);

    final pageTarget = readerBestContrastColor(bg);
    final sentenceUnderline = readerReadableColor(
      readerMixColors(effectiveAccent, pageTarget, 12),
      bg,
      4.5,
    );

    final mutedPageRatio = readerContrastRatio(muted, bg);
    final chromeStartPercent = isDark ? 7 : 4;
    Color chromeBase = bg;
    for (var p = chromeStartPercent; p >= 0; p--) {
      final candidate = readerMixColors(bg, pageTarget, p);
      if (readerContrastRatio(effectiveAccent, candidate) >= 4.5 &&
          readerContrastRatio(ink, candidate) >= math.min(4.5, inkPageRatio) &&
          readerContrastRatio(muted, candidate) >=
              math.min(4.5, mutedPageRatio)) {
        chromeBase = candidate;
        break;
      }
    }
    final chrome = chromeBase.withAlpha(0xF2);

    Color? wordTint;
    Color? wordInkOverride;
    for (final p in const [38, 29, 21, 13, 6]) {
      final candidate = readerMixColors(bg, effectiveAccent, p);
      if (readerContrastRatio(candidate, bg) >= 1.25 &&
          readerContrastRatio(candidate, ink) >= 4.5) {
        wordTint = candidate;
        break;
      }
    }
    if (wordTint == null) {
      for (var p = 38; p <= 100; p++) {
        final candidate = readerMixColors(bg, effectiveAccent, p);
        if (readerContrastRatio(candidate, bg) >= 1.25) {
          wordTint = candidate;
          break;
        }
      }
      wordTint ??= effectiveAccent;
      final repairedWordInk = readerReadableColor(ink, wordTint, 4.5);
      if (repairedWordInk != ink) {
        wordInkOverride = repairedWordInk;
      }
    }

    return ReaderPalette(
      background: bg,
      ink: ink,
      muted: muted,
      accent: effectiveAccent,
      word: wordTint,
      wordInk: wordInkOverride,
      underline: sentenceUnderline,
      chrome: chrome,
      line: line,
      isDark: isDark,
      bookmark: bookmarkStyle(effectiveAccent),
    );
  }

  CustomReaderThemeColors copyWith({
    Color? page,
    Color? text,
    Color? accent,
    bool clearAccent = false,
    ReaderBookmarkTip? bookmarkTip,
    Color? bookmarkColor,
    bool matchAccentBookmark = false,
    ReaderBookmarkFinish? bookmarkFinish,
  }) {
    return CustomReaderThemeColors.normalized(
      page: page ?? this.page,
      text: text ?? this.text,
      accent: clearAccent ? null : (accent ?? this.accent),
      bookmarkTip: bookmarkTip ?? this.bookmarkTip,
      bookmarkColor: matchAccentBookmark
          ? null
          : (bookmarkColor ?? this.bookmarkColor),
      bookmarkFinish: bookmarkFinish ?? this.bookmarkFinish,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CustomReaderThemeColors &&
          _opaqueRgb(page) == _opaqueRgb(other.page) &&
          _opaqueRgb(text) == _opaqueRgb(other.text) &&
          (accent == null ? other.accent == null : other.accent != null && _opaqueRgb(accent!) == _opaqueRgb(other.accent!)) &&
          bookmarkTip == other.bookmarkTip &&
          (bookmarkColor == null
              ? other.bookmarkColor == null
              : other.bookmarkColor != null &&
                    _opaqueRgb(bookmarkColor!) ==
                        _opaqueRgb(other.bookmarkColor!)) &&
          bookmarkFinish == other.bookmarkFinish;

  @override
  int get hashCode => Object.hash(
        _opaqueRgb(page),
        _opaqueRgb(text),
        accent == null ? null : _opaqueRgb(accent!),
        bookmarkTip,
        bookmarkColor == null ? null : _opaqueRgb(bookmarkColor!),
        bookmarkFinish,
      );

  @override
  String toString() => 'CustomReaderThemeColors(${toStorageString()})';
}

/// Resolves the concrete [ReaderPalette] for [theme] under [brightness].
///
/// [ReaderTheme.system] maps to [ReaderPalette.dark] in dark mode and
/// [ReaderPalette.paper] in light mode. [ReaderTheme.custom] derives a
/// palette from [customColors] (or [CustomReaderThemeColors.defaultColors]).
ReaderPalette resolveReaderPalette(
  ReaderTheme theme,
  Brightness brightness, {
  CustomReaderThemeColors? customColors,
}) {
  switch (theme) {
    case ReaderTheme.paper:
      return ReaderPalette.paper;
    case ReaderTheme.white:
      return ReaderPalette.white;
    case ReaderTheme.sepia:
      return ReaderPalette.sepia;
    case ReaderTheme.sage:
      return ReaderPalette.sage;
    case ReaderTheme.mist:
      return ReaderPalette.mist;
    case ReaderTheme.blush:
      return ReaderPalette.blush;
    case ReaderTheme.slate:
      return ReaderPalette.slate;
    case ReaderTheme.midnight:
      return ReaderPalette.midnight;
    case ReaderTheme.amberNight:
      return ReaderPalette.amberNight;
    case ReaderTheme.dark:
      return ReaderPalette.dark;
    case ReaderTheme.black:
      return ReaderPalette.black;
    case ReaderTheme.system:
      return brightness == Brightness.dark
          ? ReaderPalette.dark
          : ReaderPalette.paper;
    case ReaderTheme.custom:
      return (customColors ?? CustomReaderThemeColors.defaultColors)
          .derivePalette();
  }
}

/// Whether a viewport with [platform] and [size] is compact (a phone running
/// Android or iOS with `shortestSide < 600`).
///
/// Desktop windows (macOS, Windows, Linux) are never treated as compact even
/// when resized shorter than 600 logical pixels.
bool isCompactReaderViewport({
  required TargetPlatform platform,
  required Size size,
}) {
  final isMobilePlatform =
      platform == TargetPlatform.android || platform == TargetPlatform.iOS;
  return isMobilePlatform && size.shortestSide < 600;
}

/// Whether [context] represents a compact mobile reading viewport
/// (`Theme.of(context).platform` is Android or iOS and `shortestSide < 600`).
bool isCompactReaderContext(BuildContext context) => isCompactReaderViewport(
  platform: Theme.of(context).platform,
  size: MediaQuery.sizeOf(context),
);

/// User-configured reading typography, theme, and layout preferences.
///
/// Fresh installs default to Paper, Literata, adaptive size (18 pt phone /
/// 19 pt tablet & desktop), 1.5 line spacing, normal margins, ragged-right
/// alignment, book-style paragraph indents, paginated mode, and drop caps off.
@immutable
class ReaderSettings {
  static const double minFontSize = 14.0;
  static const double maxFontSize = 32.0;
  static const double defaultCompactFontSize = 18.0;
  static const double defaultRegularFontSize = 19.0;
  static const double defaultLineSpacing = 1.5;
  static const List<double> lineSpacingOptions = [1.2, 1.5, 1.7, 2.0];

  final ReaderTheme theme;
  final CustomReaderThemeColors? _savedCustomColors;
  final ReaderFont font;

  /// Explicit body font size in logical points (`14..32`), or `null` to use
  /// the adaptive default (18 pt on compact/phone, 19 pt on tablet/desktop).
  final double? size;

  final double lineSpacing;
  final ReaderMargins margins;
  final ReaderTwoPagesMode twoPages;
  final bool justify;
  final bool indent;
  final bool scroll;
  final bool dropCap;

  const ReaderSettings({
    this.theme = ReaderTheme.paper,
    CustomReaderThemeColors? customColors,
    this.font = ReaderFont.literata,
    this.size,
    this.lineSpacing = defaultLineSpacing,
    this.margins = ReaderMargins.normal,
    this.twoPages = ReaderTwoPagesMode.auto,
    this.justify = false,
    this.indent = true,
    this.scroll = false,
    this.dropCap = false,
  }) : _savedCustomColors = customColors;

  /// Whether a valid custom theme palette has been saved (including an
  /// explicit Apply of the default Parchment colours).
  bool get hasSavedCustomColors => _savedCustomColors != null;

  /// Effective custom theme colours used when editing or rendering
  /// [ReaderTheme.custom] (falls back to
  /// [CustomReaderThemeColors.defaultColors] before the first save).
  CustomReaderThemeColors get customColors =>
      _savedCustomColors ?? CustomReaderThemeColors.defaultColors;

  /// Resolves the active [ReaderPalette] for these settings under [brightness].
  ReaderPalette resolvePalette(Brightness brightness) => resolveReaderPalette(
        theme,
        brightness,
        customColors: customColors,
      );

  /// Effective body font size in points before system `TextScaler`.
  double fontSize({required bool compact}) {
    final resolved =
        size ?? (compact ? defaultCompactFontSize : defaultRegularFontSize);
    return resolved.clamp(minFontSize, maxFontSize).toDouble();
  }

  /// Snaps an arbitrary line-spacing value to the closest supported preset.
  static double normalizeLineSpacing(double? value) {
    if (value == null || !value.isFinite) return defaultLineSpacing;
    var best = lineSpacingOptions.first;
    var bestDist = (value - best).abs();
    for (final option in lineSpacingOptions.skip(1)) {
      final dist = (value - option).abs();
      if (dist < bestDist) {
        best = option;
        bestDist = dist;
      }
    }
    return best;
  }

  /// Clamps an explicit font size into `[minFontSize, maxFontSize]`.
  static double? normalizeFontSize(double? value) {
    if (value == null || !value.isFinite) return null;
    return value.clamp(minFontSize, maxFontSize).toDouble();
  }

  ReaderSettings copyWith({
    ReaderTheme? theme,
    CustomReaderThemeColors? customColors,
    ReaderFont? font,
    double? size,
    bool clearSize = false,
    double? lineSpacing,
    ReaderMargins? margins,
    ReaderTwoPagesMode? twoPages,
    bool? justify,
    bool? indent,
    bool? scroll,
    bool? dropCap,
  }) {
    return ReaderSettings(
      theme: theme ?? this.theme,
      customColors: customColors ?? _savedCustomColors,
      font: font ?? this.font,
      size: clearSize ? null : (size != null ? normalizeFontSize(size) : this.size),
      lineSpacing: lineSpacing != null
          ? normalizeLineSpacing(lineSpacing)
          : this.lineSpacing,
      margins: margins ?? this.margins,
      twoPages: twoPages ?? this.twoPages,
      justify: justify ?? this.justify,
      indent: indent ?? this.indent,
      scroll: scroll ?? this.scroll,
      dropCap: dropCap ?? this.dropCap,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderSettings &&
          theme == other.theme &&
          _savedCustomColors == other._savedCustomColors &&
          font == other.font &&
          size == other.size &&
          lineSpacing == other.lineSpacing &&
          margins == other.margins &&
          twoPages == other.twoPages &&
          justify == other.justify &&
          indent == other.indent &&
          scroll == other.scroll &&
          dropCap == other.dropCap;

  @override
  int get hashCode => Object.hash(
        theme,
        _savedCustomColors,
        font,
        size,
        lineSpacing,
        margins,
        twoPages,
        justify,
        indent,
        scroll,
        dropCap,
      );

  @override
  String toString() =>
      'ReaderSettings(theme: ${theme.name}, customColors: ${_savedCustomColors?.toStorageString() ?? 'unset'}, '
      'font: ${font.name}, size: $size, lineSpacing: $lineSpacing, '
      'margins: ${margins.name}, twoPages: ${twoPages.name}, justify: $justify, indent: $indent, '
      'scroll: $scroll, dropCap: $dropCap)';
}

/// Top-level tabs inside the `Aa` Reading settings sheet/popover.
///
/// Persisted under [kReaderSettingsTabPref] as `themes`, `text`, or `layout`.
enum ReaderSettingsTab {
  themes,
  text,
  layout;

  String get label {
    switch (this) {
      case ReaderSettingsTab.themes:
        return 'Themes';
      case ReaderSettingsTab.text:
        return 'Text';
      case ReaderSettingsTab.layout:
        return 'Layout';
    }
  }

  static ReaderSettingsTab parse(String? raw) {
    if (raw == null) return ReaderSettingsTab.themes;
    for (final value in ReaderSettingsTab.values) {
      if (value.name == raw) return value;
    }
    return ReaderSettingsTab.themes;
  }
}

/// Process-wide notifier mirroring the active [ReaderSettings] so the reader,
/// `Aa` sheet, and bootstrap stay in sync.
final ValueNotifier<ReaderSettings> activeReaderSettings =
    ValueNotifier<ReaderSettings>(const ReaderSettings());

/// Process-wide notifier mirroring the last selected `Aa` top-level tab across
/// close, books, and app launches.
final ValueNotifier<ReaderSettingsTab> activeReaderSettingsTab =
    ValueNotifier<ReaderSettingsTab>(ReaderSettingsTab.themes);

/// Loads the remembered `Aa` tab from [prefs], defaulting to
/// [ReaderSettingsTab.themes] when absent or unrecognized.
ReaderSettingsTab loadReaderSettingsTab(SharedPreferences? prefs) =>
    ReaderSettingsTab.parse(
      prefs == null ? null : _readString(prefs, kReaderSettingsTabPref),
    );

/// Persists [tab] under [kReaderSettingsTabPref].
Future<void> saveReaderSettingsTab(
  SharedPreferences prefs,
  ReaderSettingsTab tab,
) => prefs.setString(kReaderSettingsTabPref, tab.name);

ReaderSettingsTab? _pendingSaveTab;
SharedPreferences? _pendingSaveTabPrefs;
Future<void>? _activeTabSaveDrain;

/// Serializes [saveReaderSettingsTab] writes and coalesces superseded tab
/// selections so rapid tab switches never interleave stale values onto disk.
Future<void> enqueueReaderSettingsTabSave(
  ReaderSettingsTab tab, {
  SharedPreferences? prefs,
}) {
  _pendingSaveTab = tab;
  _pendingSaveTabPrefs = prefs;
  return _activeTabSaveDrain ??= _drainReaderSettingsTabSaves();
}

Future<void> _drainReaderSettingsTabSaves() async {
  try {
    while (_pendingSaveTab != null) {
      final tab = _pendingSaveTab!;
      final prefs = _pendingSaveTabPrefs;
      _pendingSaveTab = null;
      _pendingSaveTabPrefs = null;
      try {
        final target = prefs ?? await SharedPreferences.getInstance();
        if (_pendingSaveTab != null) continue;
        await saveReaderSettingsTab(target, tab);
      } catch (_) {}
    }
  } finally {
    _activeTabSaveDrain = null;
  }
}

/// Completes once any queued [ReaderSettingsTab] persistence write has finished.
Future<void> flushReaderSettingsTabSaves() =>
    _activeTabSaveDrain ?? Future<void>.value();

/// Updates [activeReaderSettingsTab] immediately and queues a serialized
/// persistence write of [tab] to [SharedPreferences].
Future<void> updateReaderSettingsTab(
  ReaderSettingsTab tab, {
  SharedPreferences? prefs,
}) {
  activeReaderSettingsTab.value = tab;
  return enqueueReaderSettingsTabSave(tab, prefs: prefs);
}

double? _readNumAsDouble(SharedPreferences prefs, String key) {
  final raw = prefs.get(key);
  if (raw is num) return raw.toDouble();
  if (raw is String) return double.tryParse(raw);
  return null;
}

String? _readString(SharedPreferences prefs, String key) {
  final raw = prefs.get(key);
  return raw is String ? raw : null;
}

bool? _readBool(SharedPreferences prefs, String key) {
  final raw = prefs.get(key);
  return raw is bool ? raw : null;
}

/// The reader theme the app uses from the stored values: an explicit
/// [readerTheme] always wins (unknown names read as paper); when it was never
/// saved, a legacy app theme migrates (`light` to paper, `dark` to dark,
/// `system` to system); a fresh install is paper.
ReaderTheme readerThemeFromStored({
  required String? readerTheme,
  required String? legacyAppTheme,
}) {
  if (readerTheme != null) {
    return ReaderTheme.tryParse(readerTheme) ?? ReaderTheme.paper;
  }
  switch (legacyAppTheme) {
    case 'dark':
      return ReaderTheme.dark;
    case 'system':
      return ReaderTheme.system;
    default:
      return ReaderTheme.paper;
  }
}

/// Loads [ReaderSettings] from [prefs], migrating legacy [kLegacyAppThemePref]
/// only when [kReaderThemePref] has never been explicitly saved:
/// - Explicit [kReaderThemePref] always wins.
/// - When absent, an explicit legacy `inkandecho.theme` migrates:
///   `light` -> [ReaderTheme.paper], `dark` -> [ReaderTheme.dark],
///   `system` -> [ReaderTheme.system].
/// - Fresh installs (both absent) default to [ReaderSettings] ([ReaderTheme.paper]).
ReaderSettings loadReaderSettings(SharedPreferences? prefs) {
  if (prefs == null) return const ReaderSettings();

  final theme = readerThemeFromStored(
    readerTheme: _readString(prefs, kReaderThemePref),
    legacyAppTheme: _readString(prefs, kLegacyAppThemePref),
  );

  final savedCustomColors = CustomReaderThemeColors.tryParse(
    _readString(prefs, kReaderCustomColorsPref),
  );
  final font =
      ReaderFont.tryParse(_readString(prefs, kReaderFontPref)) ??
      ReaderFont.literata;
  final size = ReaderSettings.normalizeFontSize(
    _readNumAsDouble(prefs, kReaderSizePref),
  );
  final lineSpacing = ReaderSettings.normalizeLineSpacing(
    _readNumAsDouble(prefs, kReaderLineSpacingPref),
  );
  final margins =
      ReaderMargins.tryParse(_readString(prefs, kReaderMarginsPref)) ??
      ReaderMargins.normal;
  final twoPages =
      ReaderTwoPagesMode.tryParse(_readString(prefs, kReaderTwoPagesPref)) ??
      ReaderTwoPagesMode.auto;
  final justify = _readBool(prefs, kReaderJustifyPref) ?? false;
  final indent = _readBool(prefs, kReaderIndentPref) ?? true;
  final scroll = _readBool(prefs, kReaderScrollPref) ?? false;
  final dropCap = _readBool(prefs, kReaderDropCapPref) ?? false;

  return ReaderSettings(
    theme: theme,
    customColors: savedCustomColors,
    font: font,
    size: size,
    lineSpacing: lineSpacing,
    margins: margins,
    twoPages: twoPages,
    justify: justify,
    indent: indent,
    scroll: scroll,
    dropCap: dropCap,
  );
}

/// Persists all fields of [settings] into [prefs].
///
/// Commits [kReaderCustomColorsPref] before [kReaderThemePref] whenever custom
/// colours have been saved so switching to [ReaderTheme.custom] never
/// exposes an uncommitted colour set, and preserves [kReaderCustomColorsPref]
/// when switching back to a built-in theme. Leaves legacy [kLegacyAppThemePref]
/// and all book/reading-position data untouched.
Future<void> saveReaderSettings(
  SharedPreferences prefs,
  ReaderSettings settings,
) async {
  // Write the custom colours only when they were edited: saving any other
  // reader setting must not rewrite the stored string, which may carry
  // fields this build does not know (a backup from a newer build).
  if (settings.hasSavedCustomColors && settings.customColors.canSave) {
    final stored = CustomReaderThemeColors.tryParse(
      _readString(prefs, kReaderCustomColorsPref),
    );
    if (stored != settings.customColors) {
      await prefs.setString(
        kReaderCustomColorsPref,
        settings.customColors.toStorageString(),
      );
    }
  }
  await prefs.setString(kReaderThemePref, settings.theme.name);
  await prefs.setString(kReaderFontPref, settings.font.name);
  final explicitSize = ReaderSettings.normalizeFontSize(settings.size);
  if (explicitSize == null) {
    await prefs.remove(kReaderSizePref);
  } else {
    await prefs.setDouble(kReaderSizePref, explicitSize);
  }
  await prefs.setDouble(
    kReaderLineSpacingPref,
    ReaderSettings.normalizeLineSpacing(settings.lineSpacing),
  );
  await prefs.setString(kReaderMarginsPref, settings.margins.name);
  await prefs.setString(kReaderTwoPagesPref, settings.twoPages.name);
  await prefs.setBool(kReaderJustifyPref, settings.justify);
  await prefs.setBool(kReaderIndentPref, settings.indent);
  await prefs.setBool(kReaderScrollPref, settings.scroll);
  await prefs.setBool(kReaderDropCapPref, settings.dropCap);
}

ReaderSettings? _pendingSaveSettings;
SharedPreferences? _pendingSavePrefs;
Future<void>? _activeSaveDrain;

/// Serializes [saveReaderSettings] writes and coalesces superseded snapshots
/// so rapid slider or theme changes never interleave stale fields onto disk.
Future<void> enqueueReaderSettingsSave(
  ReaderSettings settings, {
  SharedPreferences? prefs,
}) {
  _pendingSaveSettings = settings;
  _pendingSavePrefs = prefs;
  return _activeSaveDrain ??= _drainReaderSettingsSaves();
}

Future<void> _drainReaderSettingsSaves() async {
  try {
    while (_pendingSaveSettings != null) {
      final settings = _pendingSaveSettings!;
      final prefs = _pendingSavePrefs;
      _pendingSaveSettings = null;
      _pendingSavePrefs = null;
      try {
        final target = prefs ?? await SharedPreferences.getInstance();
        if (_pendingSaveSettings != null) continue;
        await saveReaderSettings(target, settings);
      } catch (_) {}
    }
  } finally {
    _activeSaveDrain = null;
  }
}

/// Completes once any queued [ReaderSettings] persistence write has finished.
Future<void> flushReaderSettingsSaves() =>
    _activeSaveDrain ?? Future<void>.value();

/// Updates [activeReaderSettings] immediately and queues a serialized
/// persistence write of [settings] to [SharedPreferences].
Future<void> updateReaderSettings(
  ReaderSettings settings, {
  SharedPreferences? prefs,
}) {
  activeReaderSettings.value = settings;
  return enqueueReaderSettingsSave(settings, prefs: prefs);
}

bool _bundledFontLicensesRegistered = false;

/// Registers the SIL OFL 1.1 licences for every bundled [ReaderFont] with
/// Flutter's [LicenseRegistry] so they appear under Settings > About > Licences.
///
/// Idempotent: subsequent calls in the same process are no-ops.
void registerBundledFontLicenses({AssetBundle? bundle}) {
  registerHyphenationPatternLicense(bundle: bundle);
  if (_bundledFontLicensesRegistered) return;
  _bundledFontLicensesRegistered = true;
  final assetBundle = bundle ?? rootBundle;
  LicenseRegistry.addLicense(() async* {
    for (final font in ReaderFont.values) {
      final text = await assetBundle.loadString(font.licenseAssetPath);
      yield LicenseEntryWithLineBreaks(<String>[font.family], text);
    }
  });
}

@visibleForTesting
bool get areBundledFontLicensesRegistered => _bundledFontLicensesRegistered;
