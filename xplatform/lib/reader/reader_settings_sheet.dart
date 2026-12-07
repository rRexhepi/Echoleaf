import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'custom_theme_editor.dart';
import 'reader_settings.dart';
import 'reader_theme.dart';

/// Opens the `Aa` reading-settings bottom sheet backed by
/// [activeReaderSettings] and persisted via [SharedPreferences].
Future<void> showReaderSettingsSheet(
  BuildContext context, {
  ValueNotifier<ReaderSettings>? settingsNotifier,
  SharedPreferences? prefs,
  ReaderColorPickerCallback? colorPicker,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: const Color.fromRGBO(0, 0, 0, 0.22),
    builder: (sheetContext) => ReaderSettingsSheet(
      settingsNotifier: settingsNotifier,
      prefs: prefs,
      colorPicker: colorPicker,
    ),
  );
}

/// Modal `Aa` sheet for reader theme, bundled typeface, point size, line
/// spacing, margins, and layout toggles.
///
/// Chrome labels and controls retain the system UI font; only reading-face
/// previews (`Aa` swatches, font cards, size `A` icons) use the bundled reading
/// fonts.
class ReaderSettingsSheet extends StatelessWidget {
  final ValueNotifier<ReaderSettings>? settingsNotifier;
  final SharedPreferences? prefs;
  final ReaderColorPickerCallback? colorPicker;

  const ReaderSettingsSheet({
    super.key,
    this.settingsNotifier,
    this.prefs,
    this.colorPicker,
  });

  ValueNotifier<ReaderSettings> get _notifier =>
      settingsNotifier ?? activeReaderSettings;

  void _preview(ReaderSettings next) {
    final notifier = _notifier;
    if (notifier.value == next) return;
    notifier.value = next;
  }

  void _commit(ReaderSettings next, {bool forcePersist = false}) {
    final notifier = _notifier;
    if (!forcePersist && notifier.value == next) return;
    if (identical(notifier, activeReaderSettings)) {
      unawaited(updateReaderSettings(next, prefs: prefs));
    } else {
      notifier.value = next;
      unawaited(enqueueReaderSettingsSave(next, prefs: prefs));
    }
  }

  Future<void> _openCustomThemeEditor(
    BuildContext context,
    ReaderSettings settings, {
    required bool compact,
  }) async {
    final result = await showCustomThemeEditor(
      context,
      initialColors: settings.customColors,
      font: settings.font,
      fontSize: settings.fontSize(compact: compact),
      colorPicker: colorPicker,
    );
    if (result == null) return;
    final latest = _notifier.value;
    _commit(
      latest.copyWith(theme: ReaderTheme.custom, customColors: result),
      forcePersist: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final platformBrightness = MediaQuery.platformBrightnessOf(context);
    final compact = isCompactReaderContext(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return ValueListenableBuilder<ReaderSettings>(
      valueListenable: _notifier,
      builder: (context, settings, _) {
        final palette = settings.resolvePalette(platformBrightness);
        final effectiveSize = settings.fontSize(compact: compact);

        return Theme(
          data: buildReaderThemeData(
            palette,
            platform: Theme.of(context).platform,
          ),
          child: Align(
            alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Material(
              key: const ValueKey<String>('reader_settings_sheet_surface'),
              color: palette.background,
              elevation: 16,
              shadowColor: const Color.fromRGBO(0, 0, 0, 0.18),
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(22),
              ),
              clipBehavior: Clip.antiAlias,
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 14,
                ),
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    22,
                    10,
                    22,
                    24 + bottomInset,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Center(
                        child: Container(
                          width: 38,
                          height: 5,
                          margin: const EdgeInsets.only(bottom: 12),
                          decoration: BoxDecoration(
                            color: palette.line,
                            borderRadius: BorderRadius.circular(3),
                          ),
                        ),
                      ),
                      _SectionHeading(
                        'Theme',
                        palette: palette,
                        topMargin: 4,
                      ),
                      _ThemeSwatchRow(
                        selected: settings.theme,
                        customColors: settings.customColors,
                        hasSavedCustomColors: settings.hasSavedCustomColors,
                        fontFamily: settings.font.family,
                        fontFamilyFallback: settings.font.fallbackFamilies,
                        palette: palette,
                        platformBrightness: platformBrightness,
                        onSelected: (theme) {
                          if (theme == ReaderTheme.custom) {
                            unawaited(
                              _openCustomThemeEditor(
                                context,
                                settings,
                                compact: compact,
                              ),
                            );
                          } else {
                            _commit(settings.copyWith(theme: theme));
                          }
                        },
                      ),
                      _SectionHeading('Font', palette: palette),
                      _FontGrid(
                        selected: settings.font,
                        palette: palette,
                        onSelected: (font) =>
                            _commit(settings.copyWith(font: font)),
                      ),
                      _SectionHeading(
                        'Size',
                        palette: palette,
                        trailing: '${effectiveSize.round()} pt',
                      ),
                      _SizeControl(
                        size: effectiveSize,
                        fontFamily: settings.font.family,
                        fontFamilyFallback: settings.font.fallbackFamilies,
                        palette: palette,
                        onPreviewChanged: (nextSize) =>
                            _preview(settings.copyWith(size: nextSize)),
                        onCommitted: (nextSize) => _commit(
                          settings.copyWith(size: nextSize),
                          forcePersist: true,
                        ),
                      ),
                      LayoutBuilder(
                        builder: (context, constraints) {
                          final textScale =
                              MediaQuery.textScalerOf(context).scale(13) / 13.0;
                          final lineSpacingSection = Column(
                            key: const ValueKey<String>(
                              'reader_line_spacing_section',
                            ),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _SectionHeading(
                                'Line spacing',
                                palette: palette,
                              ),
                              _SegmentedRow<double>(
                                values: ReaderSettings.lineSpacingOptions,
                                selected: settings.lineSpacing,
                                labelOf: (v) => v.toStringAsFixed(1),
                                palette: palette,
                                onSelected: (v) => _commit(
                                  settings.copyWith(lineSpacing: v),
                                ),
                              ),
                            ],
                          );
                          final marginsSection = Column(
                            key: const ValueKey<String>(
                              'reader_margins_section',
                            ),
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _SectionHeading('Margins', palette: palette),
                              _SegmentedRow<ReaderMargins>(
                                values: ReaderMargins.values,
                                selected: settings.margins,
                                labelOf: (m) => m.label,
                                palette: palette,
                                onSelected: (m) =>
                                    _commit(settings.copyWith(margins: m)),
                              ),
                            ],
                          );
                          if (constraints.maxWidth <
                              310 * textScale.clamp(1.0, 2.5)) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [lineSpacingSection, marginsSection],
                            );
                          }
                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(child: lineSpacingSection),
                              const SizedBox(width: 14),
                              Expanded(child: marginsSection),
                            ],
                          );
                        },
                      ),
                      _SectionHeading('Layout', palette: palette),
                      _ToggleRow(
                        label: 'Justify and hyphenate',
                        value: settings.justify,
                        palette: palette,
                        onChanged: (v) =>
                            _commit(settings.copyWith(justify: v)),
                      ),
                      _ToggleRow(
                        label: 'Indent paragraphs (book style)',
                        value: settings.indent,
                        palette: palette,
                        onChanged: (v) =>
                            _commit(settings.copyWith(indent: v)),
                      ),
                      _ToggleRow(
                        label: 'Scroll instead of pages',
                        value: settings.scroll,
                        palette: palette,
                        onChanged: (v) =>
                            _commit(settings.copyWith(scroll: v)),
                      ),
                      _ToggleRow(
                        label: 'Drop cap at chapter openings',
                        value: settings.dropCap,
                        palette: palette,
                        showDivider: false,
                        onChanged: (v) =>
                            _commit(settings.copyWith(dropCap: v)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          ),
        );
      },
    );
  }
}

class _SectionHeading extends StatelessWidget {
  final String label;
  final ReaderPalette palette;
  final double topMargin;
  final String? trailing;

  const _SectionHeading(
    this.label, {
    required this.palette,
    this.topMargin = 14,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(top: topMargin, bottom: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Flexible(
            child: Text(
              label.toUpperCase(),
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.72,
                color: palette.muted,
              ),
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Text(
              trailing!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: palette.muted,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ThemeSwatchRow extends StatelessWidget {
  final ReaderTheme selected;
  final CustomReaderThemeColors customColors;
  final bool hasSavedCustomColors;
  final String fontFamily;
  final List<String> fontFamilyFallback;
  final ReaderPalette palette;
  final Brightness platformBrightness;
  final ValueChanged<ReaderTheme> onSelected;

  const _ThemeSwatchRow({
    required this.selected,
    required this.customColors,
    required this.hasSavedCustomColors,
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.palette,
    required this.platformBrightness,
    required this.onSelected,
  });

  double _maxLabelWordWidth(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final baseStyle = DefaultTextStyle.of(context).style.copyWith(
      fontSize: 11,
      fontWeight:
          MediaQuery.boldTextOf(context) ? FontWeight.bold : FontWeight.w600,
    );
    var maxWidth = 0.0;
    for (final theme in ReaderTheme.values) {
      for (final word in theme.label.split(' ')) {
        if (word.isEmpty) continue;
        final painter = TextPainter(
          text: TextSpan(text: word, style: baseStyle),
          textDirection: textDirection,
          textScaler: textScaler,
          maxLines: 1,
        )..layout();
        if (painter.width > maxWidth) {
          maxWidth = painter.width;
        }
        painter.dispose();
      }
    }
    return maxWidth;
  }

  @override
  Widget build(BuildContext context) {
    final maxWordWidth = _maxLabelWordWidth(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 8.0;
        const runSpacing = 10.0;
        // Each swatch adds 2 * (2.0 padding + 2.0 border) = 8 px for the
        // selection ring around the inner circle.
        const ringOverhead = 8.0;
        // Pick the widest balanced column count (`6 -> 4 -> 3 -> 2 -> 1`)
        // whose slot fits both a comfortable 44 px swatch + ring (60 px min)
        // and the widest single word across all theme labels so no word wraps
        // mid-word. Allows 6-across on tablets/desktop when width permits.
        final minSlotWidth = math.max(60.0, maxWordWidth + 4.0);
        var columns = 1;
        for (final candidate in const [6, 4, 3, 2]) {
          final slotWidth =
              (constraints.maxWidth - (candidate - 1) * spacing) / candidate;
          if (slotWidth >= minSlotWidth) {
            columns = candidate;
            break;
          }
        }
        final itemWidth = math.max(
          0.0,
          (constraints.maxWidth - (columns - 1) * spacing) / columns,
        );
        final diameter = (itemWidth - ringOverhead).clamp(32.0, 44.0);
        return Wrap(
          key: const ValueKey<String>('reader_theme_swatch_grid'),
          spacing: spacing,
          runSpacing: runSpacing,
          crossAxisAlignment: WrapCrossAlignment.start,
          children: [
            for (final theme in ReaderTheme.values)
              SizedBox(
                width: itemWidth,
                child: _ThemeSwatch(
                  theme: theme,
                  customColors: customColors,
                  hasSavedCustomColors: hasSavedCustomColors,
                  selected: theme == selected,
                  diameter: diameter,
                  fontFamily: fontFamily,
                  fontFamilyFallback: fontFamilyFallback,
                  activePalette: palette,
                  platformBrightness: platformBrightness,
                  onTap: () => onSelected(theme),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ThemeSwatch extends StatelessWidget {
  final ReaderTheme theme;
  final CustomReaderThemeColors customColors;
  final bool hasSavedCustomColors;
  final bool selected;
  final double diameter;
  final String fontFamily;
  final List<String> fontFamilyFallback;
  final ReaderPalette activePalette;
  final Brightness platformBrightness;
  final VoidCallback onTap;

  const _ThemeSwatch({
    required this.theme,
    required this.customColors,
    required this.hasSavedCustomColors,
    required this.selected,
    required this.diameter,
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.activePalette,
    required this.platformBrightness,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final isUnsetCustom =
        theme == ReaderTheme.custom && !hasSavedCustomColors;
    final preview = resolveReaderPalette(
      theme,
      platformBrightness,
      customColors: customColors,
    );

    final circle = Container(
      key: ValueKey<String>('reader_theme_swatch_${theme.name}'),
      width: diameter,
      height: diameter,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isUnsetCustom ? activePalette.background : preview.background,
        shape: BoxShape.circle,
        border: Border.all(
          color: activePalette.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.22)
              : const Color.fromRGBO(0, 0, 0, 0.14),
        ),
      ),
      child: isUnsetCustom
          ? Icon(
              Icons.palette_outlined,
              size: (diameter * 0.48).clamp(16.0, 20.0),
              color: activePalette.ink,
            )
          : Text(
              'Aa',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontFamily: fontFamily,
                fontFamilyFallback: fontFamilyFallback,
                fontSize: 16,
                fontWeight: FontWeight.w500,
                color: preview.ink,
              ),
            ),
    );

    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: '${theme.label} theme',
      onTap: onTap,
      child: GestureDetector(
        key: ValueKey<String>('reader_theme_button_${theme.name}'),
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
          child: SizedBox(
            width: double.infinity,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  padding: const EdgeInsets.all(2.0),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color:
                          selected ? activePalette.accent : Colors.transparent,
                      width: 2.0,
                    ),
                  ),
                  child: circle,
                ),
                const SizedBox(height: 4),
                Text(
                  theme.label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected ? activePalette.ink : activePalette.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FontGrid extends StatelessWidget {
  final ReaderFont selected;
  final ReaderPalette palette;
  final ValueChanged<ReaderFont> onSelected;

  const _FontGrid({
    required this.selected,
    required this.palette,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final scaledTitle = MediaQuery.textScalerOf(context).scale(17);
    if (scaledTitle > 25.5) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < ReaderFont.values.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _FontCard(
              font: ReaderFont.values[i],
              selected: selected == ReaderFont.values[i],
              palette: palette,
              onTap: () => onSelected(ReaderFont.values[i]),
            ),
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _FontCard(
                font: ReaderFont.literata,
                selected: selected == ReaderFont.literata,
                palette: palette,
                onTap: () => onSelected(ReaderFont.literata),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _FontCard(
                font: ReaderFont.sourceSerif,
                selected: selected == ReaderFont.sourceSerif,
                palette: palette,
                onTap: () => onSelected(ReaderFont.sourceSerif),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        _FontCard(
          font: ReaderFont.atkinson,
          selected: selected == ReaderFont.atkinson,
          palette: palette,
          onTap: () => onSelected(ReaderFont.atkinson),
        ),
      ],
    );
  }
}

class _FontCard extends StatelessWidget {
  final ReaderFont font;
  final bool selected;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _FontCard({
    required this.font,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: '${font.label} font, ${font.subtitle}',
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: selected ? 11 : 12,
              vertical: selected ? 9 : 10,
            ),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? palette.accent : palette.line,
                width: selected ? 2 : 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  font.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: font.family,
                    fontFamilyFallback: font.fallbackFamilies,
                    fontSize: 17,
                    color: palette.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  font.subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: palette.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SizeControl extends StatelessWidget {
  final double size;
  final String fontFamily;
  final List<String> fontFamilyFallback;
  final ReaderPalette palette;
  final ValueChanged<double> onPreviewChanged;
  final ValueChanged<double> onCommitted;

  const _SizeControl({
    required this.size,
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.palette,
    required this.onPreviewChanged,
    required this.onCommitted,
  });

  @override
  Widget build(BuildContext context) {
    final canDecrease = size > ReaderSettings.minFontSize;
    final canIncrease = size < ReaderSettings.maxFontSize;
    return Row(
      children: [
        Semantics(
          button: true,
          enabled: canDecrease,
          excludeSemantics: true,
          label: 'Decrease text size',
          child: InkResponse(
            radius: 20,
            onTap: canDecrease
                ? () => onCommitted(
                      (size - 1).clamp(
                        ReaderSettings.minFontSize,
                        ReaderSettings.maxFontSize,
                      ),
                    )
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Text(
                'A',
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontFamily: fontFamily,
                  fontFamilyFallback: fontFamilyFallback,
                  fontSize: 15,
                  color: canDecrease ? palette.ink : palette.muted,
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: palette.accent,
              inactiveTrackColor: palette.line,
              thumbColor: Colors.white,
              overlayColor: palette.accent.withValues(alpha: 0.16),
              trackHeight: 4,
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 10,
                elevation: 2,
              ),
            ),
            child: Slider(
              min: ReaderSettings.minFontSize,
              max: ReaderSettings.maxFontSize,
              divisions:
                  (ReaderSettings.maxFontSize - ReaderSettings.minFontSize)
                      .round(),
              value: size.clamp(
                ReaderSettings.minFontSize,
                ReaderSettings.maxFontSize,
              ),
              label: '${size.round()} pt',
              onChanged: (v) => onPreviewChanged(v.roundToDouble()),
              onChangeEnd: (v) => onCommitted(v.roundToDouble()),
            ),
          ),
        ),
        Semantics(
          button: true,
          enabled: canIncrease,
          excludeSemantics: true,
          label: 'Increase text size',
          child: InkResponse(
            radius: 20,
            onTap: canIncrease
                ? () => onCommitted(
                      (size + 1).clamp(
                        ReaderSettings.minFontSize,
                        ReaderSettings.maxFontSize,
                      ),
                    )
                : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Text(
                'A',
                textScaler: TextScaler.noScaling,
                style: TextStyle(
                  fontFamily: fontFamily,
                  fontFamilyFallback: fontFamilyFallback,
                  fontSize: 24,
                  color: canIncrease ? palette.ink : palette.muted,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SegmentedRow<T> extends StatelessWidget {
  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final ReaderPalette palette;
  final ValueChanged<T> onSelected;

  const _SegmentedRow({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.palette,
    required this.onSelected,
  });

  double _maxLabelWidth(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    final baseStyle = DefaultTextStyle.of(context).style.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    var maxWidth = 0.0;
    for (final value in values) {
      final painter = TextPainter(
        text: TextSpan(text: labelOf(value), style: baseStyle),
        textDirection: textDirection,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      if (painter.width > maxWidth) {
        maxWidth = painter.width;
      }
      painter.dispose();
    }
    return maxWidth;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Subtract the 2 px outer border and 1 px dividers between segments.
        final innerWidth =
            (constraints.maxWidth - 2 - (values.length - 1)).clamp(0.0, double.infinity);
        final slotInnerWidth = (innerWidth / values.length) - 8.0;
        final stackVertically = _maxLabelWidth(context) > slotInnerWidth;

        return Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: palette.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: stackVertically
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < values.length; i++) ...[
                      if (i > 0) Container(height: 1, color: palette.line),
                      _SegmentItem(
                        label: labelOf(values[i]),
                        selected: values[i] == selected,
                        palette: palette,
                        onTap: () => onSelected(values[i]),
                      ),
                    ],
                  ],
                )
              : IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < values.length; i++) ...[
                        if (i > 0) Container(width: 1, color: palette.line),
                        Expanded(
                          child: _SegmentItem(
                            label: labelOf(values[i]),
                            selected: values[i] == selected,
                            palette: palette,
                            onTap: () => onSelected(values[i]),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
        );
      },
    );
  }
}

class _SegmentItem extends StatelessWidget {
  final String label;
  final bool selected;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _SegmentItem({
    required this.label,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      excludeSemantics: true,
      label: label,
      child: Material(
        color: selected ? palette.line : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 34),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
              child: Center(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: palette.ink,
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

class _ToggleRow extends StatelessWidget {
  final String label;
  final bool value;
  final ReaderPalette palette;
  final bool showDivider;
  final ValueChanged<bool> onChanged;

  const _ToggleRow({
    required this.label,
    required this.value,
    required this.palette,
    this.showDivider = true,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: showDivider
          ? BoxDecoration(
              border: Border(
                bottom: BorderSide(color: palette.line, width: 0.5),
              ),
            )
          : null,
      child: InkWell(
        onTap: () => onChanged(!value),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(fontSize: 14, color: palette.ink),
                ),
              ),
              Switch(
                value: value,
                activeThumbColor: Colors.white,
                activeTrackColor: palette.accent,
                inactiveThumbColor: Colors.white,
                inactiveTrackColor: palette.line,
                trackOutlineColor: const WidgetStatePropertyAll(
                  Colors.transparent,
                ),
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
