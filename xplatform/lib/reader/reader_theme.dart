import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import 'reader_settings.dart';

/// Resolves the active [ReaderPalette] from [activeReaderSettings] using the
/// true device platform brightness (never a local `Theme` override).
ReaderPalette resolveCurrentReaderPalette(
  BuildContext context, {
  ReaderSettings? settings,
}) {
  final effective = settings ?? activeReaderSettings.value;
  return effective.resolvePalette(MediaQuery.platformBrightnessOf(context));
}

/// Elevated chrome surface derived from [palette] composited over its page
/// background so banners, notices, rails, and modals stay opaque and cohesive.
Color readerSurfaceChrome(ReaderPalette palette) =>
    Color.alphaBlend(palette.chrome, palette.background);

/// Recessed surface for thumbnails and placeholders derived from [palette].
Color readerSurfaceRecessed(ReaderPalette palette) => Color.alphaBlend(
  palette.line.withValues(alpha: palette.isDark ? 0.28 : 0.16),
  palette.background,
);

/// Secondary ink derived from [palette.ink] and [palette.muted].
Color readerInkSoft(ReaderPalette palette) =>
    Color.lerp(palette.ink, palette.muted, 0.35) ?? palette.ink;

/// Stronger rule/handle colour derived from [palette.line] and [palette.muted].
Color readerRuleStrong(ReaderPalette palette) =>
    Color.lerp(palette.line, palette.muted, 0.45) ?? palette.muted;

/// Projects [ReaderPalette] onto [InkAndEchoColors] so any descendant widget
/// reading `context.colors` inside a book-scoped subtree draws strictly in the
/// active reading theme rather than the app-level light/dark palette.
InkAndEchoColors readerColorsFromPalette(ReaderPalette palette) =>
    InkAndEchoColors(
      canvas: palette.background,
      canvasCool: readerSurfaceChrome(palette),
      canvasDeep: readerSurfaceRecessed(palette),
      ink: palette.ink,
      inkSoft: readerInkSoft(palette),
      inkMuted: palette.muted,
      hairline: palette.line,
      hairlineStrong: readerRuleStrong(palette),
      accent: palette.accent,
      accentDeep: palette.accent,
      onAccent: palette.onAccent,
    );

/// System status/navigation bar styling matching [palette]'s page luminance.
SystemUiOverlayStyle readerSystemUiOverlayStyle(ReaderPalette palette) =>
    appSystemUiOverlayStyle(palette.background);

/// Builds a complete Material [ThemeData] scoped to [palette], including the
/// [InkAndEchoColors] extension, color scheme, selection handles, input fields,
/// popups, sheets, dialogs, switches, cards, tooltips, and snackbars.
ThemeData buildReaderThemeData(
  ReaderPalette palette, {
  TargetPlatform? platform,
}) {
  final isDark = isDarkPageColor(palette.background);
  final brightness = isDark ? Brightness.dark : Brightness.light;
  final base = buildTheme(brightness);
  final colors = readerColorsFromPalette(palette);
  final surfaceChrome = colors.canvasCool;
  final overlayStyle = readerSystemUiOverlayStyle(palette);

  return base.copyWith(
    platform: platform ?? base.platform,
    primaryColor: palette.accent,
    extensions: <ThemeExtension<dynamic>>[colors],
    scaffoldBackgroundColor: palette.background,
    canvasColor: palette.background,
    cardColor: surfaceChrome,
    dividerColor: palette.line,
    hoverColor: palette.ink.withValues(alpha: isDark ? 0.08 : 0.05),
    focusColor: palette.accent.withValues(alpha: 0.14),
    highlightColor: palette.accent.withValues(alpha: 0.10),
    splashColor: palette.accent.withValues(alpha: 0.14),
    colorScheme: base.colorScheme.copyWith(
      brightness: brightness,
      primary: palette.accent,
      onPrimary: palette.onAccent,
      primaryContainer: surfaceChrome,
      onPrimaryContainer: palette.ink,
      secondary: palette.accent,
      onSecondary: palette.onAccent,
      secondaryContainer: surfaceChrome,
      onSecondaryContainer: palette.ink,
      tertiary: palette.accent,
      onTertiary: palette.onAccent,
      tertiaryContainer: surfaceChrome,
      onTertiaryContainer: palette.ink,
      surface: palette.background,
      onSurface: palette.ink,
      onSurfaceVariant: palette.muted,
      surfaceContainerLowest: palette.background,
      surfaceContainerLow: palette.background,
      surfaceContainer: surfaceChrome,
      surfaceContainerHigh: surfaceChrome,
      surfaceContainerHighest: colors.canvasDeep,
      outline: palette.line,
      outlineVariant: palette.line,
      surfaceTint: Colors.transparent,
    ),
    textTheme: base.textTheme.apply(
      bodyColor: palette.ink,
      displayColor: palette.ink,
    ),
    iconTheme: IconThemeData(color: palette.ink),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: palette.accent,
      selectionColor: palette.accent.withValues(alpha: 0.25),
      selectionHandleColor: palette.accent,
    ),
    inputDecorationTheme: InputDecorationTheme(
      hintStyle: TextStyle(color: palette.muted),
      labelStyle: TextStyle(color: palette.muted),
      enabledBorder: UnderlineInputBorder(
        borderSide: BorderSide(color: palette.line),
      ),
      focusedBorder: UnderlineInputBorder(
        borderSide: BorderSide(color: palette.accent, width: 1.5),
      ),
    ),
    cardTheme: CardThemeData(
      color: surfaceChrome,
      surfaceTintColor: Colors.transparent,
    ),
    listTileTheme: ListTileThemeData(
      textColor: palette.ink,
      iconColor: colors.inkSoft,
      selectedColor: palette.accent,
      selectedTileColor: surfaceChrome,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return palette.accent;
        return palette.muted;
      }),
      trackColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) {
          return palette.accent.withValues(alpha: 0.35);
        }
        return colors.canvasDeep;
      }),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return palette.accent;
        return palette.line;
      }),
    ),
    floatingActionButtonTheme: FloatingActionButtonThemeData(
      backgroundColor: palette.accent,
      foregroundColor: palette.onAccent,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: surfaceChrome,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: palette.line),
      ),
      textStyle: TextStyle(color: palette.ink, fontSize: 12),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: palette.background,
      surfaceTintColor: Colors.transparent,
      textStyle: TextStyle(color: palette.ink),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.line),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: palette.background,
      surfaceTintColor: Colors.transparent,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: palette.background,
      surfaceTintColor: Colors.transparent,
      titleTextStyle: TextStyle(
        color: palette.ink,
        fontSize: 18,
        fontWeight: FontWeight.w600,
      ),
      contentTextStyle: TextStyle(color: palette.ink, fontSize: 14),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: surfaceChrome,
      contentTextStyle: TextStyle(color: palette.ink, fontSize: 14),
      actionTextColor: palette.accent,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: palette.line),
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: palette.accent,
      linearTrackColor: palette.line,
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(foregroundColor: palette.accent),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: palette.ink,
        side: BorderSide(color: palette.line),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: palette.accent,
        foregroundColor: palette.onAccent,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: palette.accent,
        foregroundColor: palette.onAccent,
      ),
    ),
    appBarTheme: base.appBarTheme.copyWith(
      backgroundColor: palette.background,
      foregroundColor: palette.ink,
      surfaceTintColor: Colors.transparent,
      systemOverlayStyle: overlayStyle,
      iconTheme: IconThemeData(color: colors.inkSoft),
      actionsIconTheme: IconThemeData(color: colors.inkSoft),
      titleTextStyle: TextStyle(
        color: palette.ink,
        fontSize: 17,
        fontWeight: FontWeight.w500,
      ),
    ),
  );
}

/// Builds a [SnackBar] explicitly styled with [palette] so book-scoped and
/// alignment notices draw in the active reading theme even when displayed on
/// top of an app-themed route (Library or Settings).
SnackBar buildReaderSnackBar({
  Key? key,
  required ReaderPalette palette,
  required String message,
  String? actionLabel,
  VoidCallback? onAction,
  Duration duration = const Duration(seconds: 4),
}) {
  final surface = readerSurfaceChrome(palette);
  return SnackBar(
    key: key,
    duration: duration,
    behavior: SnackBarBehavior.floating,
    backgroundColor: surface,
    elevation: 6,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: palette.line),
    ),
    content: Text(
      message,
      style: TextStyle(color: palette.ink, fontSize: 14, height: 1.35),
    ),
    action: (actionLabel != null && onAction != null)
        ? SnackBarAction(
            label: actionLabel,
            textColor: palette.accent,
            onPressed: onAction,
          )
        : null,
  );
}
