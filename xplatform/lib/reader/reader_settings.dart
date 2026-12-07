import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'en_us_hyphenation_patterns.dart';

/// Legacy app-wide appearance preference key (`system | light | dark`).
///
/// Used once during migration when [kReaderThemePref] has never been saved:
/// explicit `light` -> [ReaderTheme.paper], `dark` -> [ReaderTheme.dark],
/// `system` -> [ReaderTheme.system]. When absent (fresh install), the reader
/// defaults to [ReaderTheme.paper].
const kLegacyAppThemePref = 'inkandecho.theme';

const kReaderThemePref = 'inkandecho.reader.theme';
const kReaderFontPref = 'inkandecho.reader.font';
const kReaderSizePref = 'inkandecho.reader.size';
const kReaderLineSpacingPref = 'inkandecho.reader.lineSpacing';
const kReaderMarginsPref = 'inkandecho.reader.margins';
const kReaderJustifyPref = 'inkandecho.reader.justify';
const kReaderIndentPref = 'inkandecho.reader.indent';
const kReaderScrollPref = 'inkandecho.reader.scroll';
const kReaderDropCapPref = 'inkandecho.reader.dropCap';

/// Cross-platform reader colour themes.
///
/// Enum names match the shared spec
/// (`paper|white|sepia|sage|mist|blush|slate|midnight|amberNight|dark|black|system`)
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
  system;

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
  });

  /// Ink colour over an active word-tint pill. Matches the actual
  /// `ReadAlongLayerPainter`, which paints the word tint behind body ink.
  Color get wordInk => ink;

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
          underline == other.underline &&
          chrome == other.chrome &&
          line == other.line &&
          isDark == other.isDark;

  @override
  int get hashCode => Object.hash(
        background,
        ink,
        muted,
        accent,
        word,
        underline,
        chrome,
        line,
        isDark,
      );
}

/// Resolves the concrete [ReaderPalette] for [theme] under [brightness].
///
/// [ReaderTheme.system] maps to [ReaderPalette.dark] in dark mode and
/// [ReaderPalette.paper] in light mode.
ReaderPalette resolveReaderPalette(ReaderTheme theme, Brightness brightness) {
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
  final ReaderFont font;

  /// Explicit body font size in logical points (`14..32`), or `null` to use
  /// the adaptive default (18 pt on compact/phone, 19 pt on tablet/desktop).
  final double? size;

  final double lineSpacing;
  final ReaderMargins margins;
  final bool justify;
  final bool indent;
  final bool scroll;
  final bool dropCap;

  const ReaderSettings({
    this.theme = ReaderTheme.paper,
    this.font = ReaderFont.literata,
    this.size,
    this.lineSpacing = defaultLineSpacing,
    this.margins = ReaderMargins.normal,
    this.justify = false,
    this.indent = true,
    this.scroll = false,
    this.dropCap = false,
  });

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
    ReaderFont? font,
    double? size,
    bool clearSize = false,
    double? lineSpacing,
    ReaderMargins? margins,
    bool? justify,
    bool? indent,
    bool? scroll,
    bool? dropCap,
  }) {
    return ReaderSettings(
      theme: theme ?? this.theme,
      font: font ?? this.font,
      size: clearSize ? null : (size != null ? normalizeFontSize(size) : this.size),
      lineSpacing: lineSpacing != null
          ? normalizeLineSpacing(lineSpacing)
          : this.lineSpacing,
      margins: margins ?? this.margins,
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
          font == other.font &&
          size == other.size &&
          lineSpacing == other.lineSpacing &&
          margins == other.margins &&
          justify == other.justify &&
          indent == other.indent &&
          scroll == other.scroll &&
          dropCap == other.dropCap;

  @override
  int get hashCode => Object.hash(
        theme,
        font,
        size,
        lineSpacing,
        margins,
        justify,
        indent,
        scroll,
        dropCap,
      );

  @override
  String toString() =>
      'ReaderSettings(theme: ${theme.name}, font: ${font.name}, '
      'size: $size, lineSpacing: $lineSpacing, margins: ${margins.name}, '
      'justify: $justify, indent: $indent, scroll: $scroll, dropCap: $dropCap)';
}

/// Process-wide notifier mirroring the active [ReaderSettings] so the reader,
/// `Aa` sheet, and bootstrap stay in sync.
final ValueNotifier<ReaderSettings> activeReaderSettings =
    ValueNotifier<ReaderSettings>(const ReaderSettings());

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

/// Loads [ReaderSettings] from [prefs], migrating legacy [kLegacyAppThemePref]
/// only when [kReaderThemePref] has never been explicitly saved:
/// - Explicit [kReaderThemePref] always wins.
/// - When absent, an explicit legacy `inkandecho.theme` migrates:
///   `light` -> [ReaderTheme.paper], `dark` -> [ReaderTheme.dark],
///   `system` -> [ReaderTheme.system].
/// - Fresh installs (both absent) default to [ReaderSettings] ([ReaderTheme.paper]).
ReaderSettings loadReaderSettings(SharedPreferences? prefs) {
  if (prefs == null) return const ReaderSettings();

  final rawTheme = _readString(prefs, kReaderThemePref);
  final ReaderTheme theme;
  if (rawTheme != null) {
    theme = ReaderTheme.tryParse(rawTheme) ?? ReaderTheme.paper;
  } else {
    switch (_readString(prefs, kLegacyAppThemePref)) {
      case 'light':
        theme = ReaderTheme.paper;
      case 'dark':
        theme = ReaderTheme.dark;
      case 'system':
        theme = ReaderTheme.system;
      default:
        theme = ReaderTheme.paper;
    }
  }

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
  final justify = _readBool(prefs, kReaderJustifyPref) ?? false;
  final indent = _readBool(prefs, kReaderIndentPref) ?? true;
  final scroll = _readBool(prefs, kReaderScrollPref) ?? false;
  final dropCap = _readBool(prefs, kReaderDropCapPref) ?? false;

  return ReaderSettings(
    theme: theme,
    font: font,
    size: size,
    lineSpacing: lineSpacing,
    margins: margins,
    justify: justify,
    indent: indent,
    scroll: scroll,
    dropCap: dropCap,
  );
}

/// Persists all fields of [settings] into [prefs].
///
/// Leaves legacy [kLegacyAppThemePref] and all book/reading-position data
/// untouched.
Future<void> saveReaderSettings(
  SharedPreferences prefs,
  ReaderSettings settings,
) async {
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
