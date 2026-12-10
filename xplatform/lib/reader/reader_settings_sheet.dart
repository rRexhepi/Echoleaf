import 'dart:async' show unawaited;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../widgets/app_dialog.dart';
import 'custom_theme_editor.dart';
import 'reader_settings.dart';
import 'reader_theme.dart';

/// Named built-in reading themes shown in the 4-column preset grid (exact
/// shared fixture order, excluding [ReaderTheme.custom] which has its own
/// full-width row below the grid).
const List<ReaderTheme> kNamedReaderThemePresets = [
  ReaderTheme.paper,
  ReaderTheme.white,
  ReaderTheme.sepia,
  ReaderTheme.sage,
  ReaderTheme.mist,
  ReaderTheme.blush,
  ReaderTheme.slate,
  ReaderTheme.midnight,
  ReaderTheme.amberNight,
  ReaderTheme.dark,
  ReaderTheme.black,
  ReaderTheme.system,
];

/// Opens the `Aa` reading-settings surface backed by [activeReaderSettings]
/// and [activeReaderSettingsTab], persisted via [SharedPreferences].
///
/// - On compact/wide phones ([isCompactReaderContext]): opens a roughly
///   half-height modal bottom sheet that expands and scrolls at large text
///   sizes.
/// - On tablets and desktop (iPad, Catalyst, Windows, Linux): opens a
///   top-right `Aa`-associated popover keeping the book visible without
///   changing page layout.
Future<void> showReaderSettingsSheet(
  BuildContext context, {
  ValueNotifier<ReaderSettings>? settingsNotifier,
  ValueNotifier<ReaderSettingsTab>? tabNotifier,
  SharedPreferences? prefs,
  ReaderColorPickerCallback? colorPicker,
}) {
  final isPhoneSheet = isCompactReaderContext(context);
  if (isPhoneSheet) {
    return showAppModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      maxWidth: kAppModalSheetMaxWidth,
      backgroundColor: Colors.transparent,
      barrierColor: const Color.fromRGBO(0, 0, 0, 0.22),
      builder: (sheetContext) => ReaderSettingsSheet(
        settingsNotifier: settingsNotifier,
        tabNotifier: tabNotifier,
        prefs: prefs,
        colorPicker: colorPicker,
        isPopover: false,
      ),
    );
  }

  return showAppGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss reading settings',
    barrierColor: const Color.fromRGBO(0, 0, 0, 0.14),
    transitionDuration: const Duration(milliseconds: 160),
    pageBuilder: (dialogContext, animation, secondaryAnimation) {
      return SafeArea(
        top: false,
        bottom: false,
        child: LayoutBuilder(
          builder: (layoutContext, constraints) {
            final media = MediaQuery.of(layoutContext);
            final subScreen = appModalSubScreenOf(layoutContext);
            final shiftedBelowHorizontalFold = subScreen.top > 0;
            final topInset = media.padding.top;
            final bottomInset = media.padding.bottom;
            final topOffset = shiftedBelowHorizontalFold
                ? 12.0
                : topInset + 56.0;
            final availWidth = constraints.hasBoundedWidth
                ? constraints.maxWidth
                : media.size.width;
            final availHeight = constraints.hasBoundedHeight
                ? constraints.maxHeight
                : media.size.height;
            final maxPopoverWidth = math.min(
              396.0,
              math.max(260.0, availWidth - 32.0),
            );
            final maxPopoverHeight = math.max(
              220.0,
              availHeight - topOffset - bottomInset - 16.0,
            );
            return Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  16,
                  topOffset,
                  16,
                  bottomInset + 16,
                ),
                child: ConstrainedBox(
                  key: const ValueKey<String>(
                    'reader_settings_popover_container',
                  ),
                  constraints: BoxConstraints(
                    maxWidth: maxPopoverWidth,
                    maxHeight: maxPopoverHeight,
                  ),
                  child: ReaderSettingsSheet(
                    settingsNotifier: settingsNotifier,
                    tabNotifier: tabNotifier,
                    prefs: prefs,
                    colorPicker: colorPicker,
                    isPopover: true,
                  ),
                ),
              ),
            );
          },
        ),
      );
    },
    transitionBuilder: (context, animation, secondaryAnimation, child) {
      final curved = CurvedAnimation(
        parent: animation,
        curve: Curves.easeOutCubic,
      );
      return FadeTransition(
        opacity: curved,
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
          alignment: Alignment.topRight,
          child: child,
        ),
      );
    },
  );
}

const double _kThemeGridSpacing = 6.0;

double _measureMaxPresetWordWidth(BuildContext context) {
  final textScaler = MediaQuery.textScalerOf(context);
  final textDirection = Directionality.of(context);
  final baseStyle = DefaultTextStyle.of(context).style.copyWith(
    fontSize: 11,
    fontWeight:
        MediaQuery.boldTextOf(context) ? FontWeight.bold : FontWeight.w600,
  );
  var maxWidth = 0.0;
  for (final theme in kNamedReaderThemePresets) {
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

int _presetGridColumns(double availableWidth, double maxWordWidth) {
  final minSlotWidth = math.max(68.0, maxWordWidth + 12.0);
  for (final candidate in const [4, 3, 2]) {
    final slotWidth =
        (availableWidth - (candidate - 1) * _kThemeGridSpacing) / candidate;
    if (slotWidth >= minSlotWidth) {
      return candidate;
    }
  }
  return 1;
}

/// Tabbed `Aa` Reading settings sheet / popover for themes, fonts, point size,
/// line spacing, margins, and layout toggles.
///
/// Chrome labels and controls retain the system UI font; only reading-face
/// previews (`Aa` swatches and font cards) use the bundled reading fonts.
class ReaderSettingsSheet extends StatelessWidget {
  final ValueNotifier<ReaderSettings>? settingsNotifier;
  final ValueNotifier<ReaderSettingsTab>? tabNotifier;
  final SharedPreferences? prefs;
  final ReaderColorPickerCallback? colorPicker;
  final bool isPopover;
  final VoidCallback? onClose;

  const ReaderSettingsSheet({
    super.key,
    this.settingsNotifier,
    this.tabNotifier,
    this.prefs,
    this.colorPicker,
    this.isPopover = false,
    this.onClose,
  });

  ValueNotifier<ReaderSettings> get _notifier =>
      settingsNotifier ?? activeReaderSettings;

  ValueNotifier<ReaderSettingsTab> get _tabNotifier =>
      tabNotifier ?? activeReaderSettingsTab;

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

  void _selectTab(ReaderSettingsTab tab) {
    final notifier = _tabNotifier;
    if (notifier.value == tab) return;
    if (identical(notifier, activeReaderSettingsTab)) {
      unawaited(updateReaderSettingsTab(tab, prefs: prefs));
    } else {
      notifier.value = tab;
      if (prefs != null) {
        unawaited(saveReaderSettingsTab(prefs!, tab));
      }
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
    final media = MediaQuery.of(context);
    final bottomInset = isPopover ? 0.0 : media.padding.bottom;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14.0;
    final maxPhoneSheetHeight = math.max(
      320.0,
      (media.size.height - media.padding.top) * 0.90,
    );
    // One stable phone sheet height across Themes, Text, and Layout so the
    // pinned header and tab strip never jump when switching tabs: roughly
    // half-height at default scale with a fit floor sized to the actual preset
    // row count so all three tabs fit without clipping or scrolling, expanding
    // smoothly up to 90% at larger accessibility text scales.
    final sheetWidthForFit = math.min(480.0, media.size.width);
    final presetCols = _presetGridColumns(
      math.max(0.0, sheetWidthForFit - 32.0),
      _measureMaxPresetWordWidth(context),
    );
    final presetRows = (kNamedReaderThemePresets.length / presetCols).ceil();
    final themesFitFloor =
        214.0 + (presetRows * 80.0) + ((presetRows - 1) * _kThemeGridSpacing) + bottomInset;
    final basePhoneHeight = math.max(
      media.size.height * 0.50,
      themesFitFloor,
    );
    final targetPhoneSheetHeight = textScale <= 1.15
        ? math.min(maxPhoneSheetHeight, basePhoneHeight)
        : math.min(
            maxPhoneSheetHeight,
            math.max(
              media.size.height * 0.58,
              basePhoneHeight * textScale.clamp(1.0, 2.0),
            ),
          );

    return ValueListenableBuilder<ReaderSettings>(
      valueListenable: _notifier,
      builder: (context, settings, _) {
        final palette = settings.resolvePalette(platformBrightness);
        final effectiveSize = settings.fontSize(compact: compact);

        return ValueListenableBuilder<ReaderSettingsTab>(
          valueListenable: _tabNotifier,
          builder: (context, activeTab, _) {
            final borderRadius = isPopover
                ? BorderRadius.circular(18)
                : const BorderRadius.vertical(top: Radius.circular(22));

            Widget buildSurface({required bool expandBody}) {
              final tabBody = KeyedSubtree(
                key: const ValueKey<String>('reader_settings_tab_body_scroll'),
                child: SingleChildScrollView(
                  key: ValueKey<String>(
                    'reader_settings_tab_body_scroll_${activeTab.name}',
                  ),
                  padding: EdgeInsets.fromLTRB(
                    16,
                    12,
                    16,
                    12 + bottomInset,
                  ),
                  child: switch (activeTab) {
                    ReaderSettingsTab.themes => _ThemesTabBody(
                      settings: settings,
                      palette: palette,
                      platformBrightness: platformBrightness,
                      onSelectPreset: (theme) =>
                          _commit(settings.copyWith(theme: theme)),
                      onTapCustom: () {
                        if (settings.hasSavedCustomColors) {
                          _commit(
                            settings.copyWith(theme: ReaderTheme.custom),
                          );
                        } else {
                          unawaited(
                            _openCustomThemeEditor(
                              context,
                              settings,
                              compact: compact,
                            ),
                          );
                        }
                      },
                      onEditCustom: () => unawaited(
                        _openCustomThemeEditor(
                          context,
                          settings,
                          compact: compact,
                        ),
                      ),
                    ),
                    ReaderSettingsTab.text => _TextTabBody(
                      settings: settings,
                      palette: palette,
                      onSelectFont: (font) =>
                          _commit(settings.copyWith(font: font)),
                      onSelectLineSpacing: (spacing) => _commit(
                        settings.copyWith(lineSpacing: spacing),
                      ),
                    ),
                    ReaderSettingsTab.layout => _LayoutTabBody(
                      settings: settings,
                      palette: palette,
                      onSelectMargins: (margins) =>
                          _commit(settings.copyWith(margins: margins)),
                      onSelectTwoPages: (twoPages) =>
                          _commit(settings.copyWith(twoPages: twoPages)),
                      onToggleJustify: (v) =>
                          _commit(settings.copyWith(justify: v)),
                      onToggleIndent: (v) =>
                          _commit(settings.copyWith(indent: v)),
                      onToggleDropCap: (v) =>
                          _commit(settings.copyWith(dropCap: v)),
                      onToggleScroll: (v) =>
                          _commit(settings.copyWith(scroll: v)),
                    ),
                  },
                ),
              );

              return Material(
                key: const ValueKey<String>('reader_settings_sheet_surface'),
                color: palette.background,
                elevation: isPopover ? 14 : 16,
                shadowColor: const Color.fromRGBO(0, 0, 0, 0.24),
                shape: RoundedRectangleBorder(
                  borderRadius: borderRadius,
                  side: isPopover
                      ? BorderSide(color: palette.line)
                      : BorderSide.none,
                ),
                clipBehavior: Clip.antiAlias,
                child: DefaultTextStyle.merge(
                  style: TextStyle(
                    color: palette.ink,
                    fontSize: 14,
                  ),
                  child: Column(
                    mainAxisSize: expandBody
                        ? MainAxisSize.max
                        : MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (!isPopover)
                        Center(
                          child: Container(
                            width: 38,
                            height: 4,
                            margin: const EdgeInsets.only(top: 10, bottom: 4),
                            decoration: BoxDecoration(
                              color: palette.line,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          16,
                          isPopover ? 10 : 2,
                          8,
                          4,
                        ),
                        child: _SettingsHeaderRow(
                          size: effectiveSize,
                          palette: palette,
                          onSizeChanged: (nextSize) => _commit(
                            settings.copyWith(size: nextSize),
                            forcePersist: true,
                          ),
                          onClose:
                              onClose ?? () => Navigator.of(context).maybePop(),
                        ),
                      ),
                      _SettingsTabStrip(
                        selected: activeTab,
                        palette: palette,
                        onSelected: _selectTab,
                      ),
                      if (expandBody)
                        Expanded(child: tabBody)
                      else
                        Flexible(fit: FlexFit.loose, child: tabBody),
                    ],
                  ),
                ),
              );
            }

            final Widget content;
            if (isPopover) {
              content = buildSurface(expandBody: false);
            } else {
              // Keep heightFactor: 1.0 so taps above the phone sheet hit the
              // modal barrier and dismiss cleanly rather than being swallowed.
              content = LayoutBuilder(
                builder: (context, constraints) {
                  final availableHeight = constraints.hasBoundedHeight
                      ? math.min(targetPhoneSheetHeight, constraints.maxHeight)
                      : targetPhoneSheetHeight;
                  final maxWidth = constraints.hasBoundedWidth
                      ? math.min(480.0, constraints.maxWidth)
                      : 480.0;
                  return Align(
                    alignment: Alignment.bottomCenter,
                    widthFactor: 1.0,
                    heightFactor: 1.0,
                    child: SizedBox(
                      width: maxWidth,
                      height: availableHeight,
                      child: buildSurface(expandBody: true),
                    ),
                  );
                },
              );
            }

            return Theme(
              data: buildReaderThemeData(
                palette,
                platform: Theme.of(context).platform,
              ),
              child: content,
            );
          },
        );
      },
    );
  }
}

class _SettingsHeaderRow extends StatelessWidget {
  final double size;
  final ReaderPalette palette;
  final ValueChanged<double> onSizeChanged;
  final VoidCallback onClose;

  const _SettingsHeaderRow({
    required this.size,
    required this.palette,
    required this.onSizeChanged,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wrapToTwoRows =
            textScale > 1.35 || constraints.maxWidth < 330.0 * textScale;

        final title = Semantics(
          header: true,
          child: Text(
            'Reading settings',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: palette.ink,
            ),
          ),
        );

        final stepper = _SizeStepper(
          size: size,
          palette: palette,
          expanded: wrapToTwoRows,
          onChanged: onSizeChanged,
        );

        final closeButton = _CloseButton(
          palette: palette,
          onTap: onClose,
        );

        if (wrapToTwoRows) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(child: title),
                  closeButton,
                ],
              ),
              const SizedBox(height: 6),
              stepper,
            ],
          );
        }

        return Row(
          children: [
            Expanded(child: title),
            const SizedBox(width: 8),
            stepper,
            const SizedBox(width: 2),
            closeButton,
          ],
        );
      },
    );
  }
}

class _SizeStepper extends StatelessWidget {
  final double size;
  final ReaderPalette palette;
  final bool expanded;
  final ValueChanged<double> onChanged;

  const _SizeStepper({
    required this.size,
    required this.palette,
    this.expanded = false,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final canDecrease = size > ReaderSettings.minFontSize;
    final canIncrease = size < ReaderSettings.maxFontSize;
    final rounded = size.round();
    final readoutLabel = '$rounded pt';
    final chrome = readerSurfaceChrome(palette);

    final decrease = _StepperAction(
      key: const ValueKey<String>('reader_size_decrease_button'),
      label: 'A\u2212',
      semanticLabel: 'Decrease text size',
      semanticValue: readoutLabel,
      enabled: canDecrease,
      compactPadding: expanded,
      palette: palette,
      onTap: canDecrease
          ? () => onChanged(
              (size - 1).clamp(
                ReaderSettings.minFontSize,
                ReaderSettings.maxFontSize,
              ),
            )
          : null,
    );

    final readout = Semantics(
      label: 'Text size',
      value: readoutLabel,
      excludeSemantics: true,
      child: ConstrainedBox(
        key: const ValueKey<String>('reader_size_readout'),
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: expanded ? 4 : 8,
            vertical: 6,
          ),
          child: Center(
            child: Text(
              readoutLabel,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: palette.ink,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );

    final increase = _StepperAction(
      key: const ValueKey<String>('reader_size_increase_button'),
      label: 'A+',
      semanticLabel: 'Increase text size',
      semanticValue: readoutLabel,
      enabled: canIncrease,
      compactPadding: expanded,
      palette: palette,
      onTap: canIncrease
          ? () => onChanged(
              (size + 1).clamp(
                ReaderSettings.minFontSize,
                ReaderSettings.maxFontSize,
              ),
            )
          : null,
    );

    return Container(
      key: const ValueKey<String>('reader_size_stepper'),
      decoration: BoxDecoration(
        color: chrome,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (expanded) Expanded(child: decrease) else decrease,
            Container(width: 1, color: palette.line),
            if (expanded) Expanded(child: readout) else readout,
            Container(width: 1, color: palette.line),
            if (expanded) Expanded(child: increase) else increase,
          ],
        ),
      ),
    );
  }
}

class _StepperAction extends StatefulWidget {
  final String label;
  final String semanticLabel;
  final String semanticValue;
  final bool enabled;
  final bool compactPadding;
  final ReaderPalette palette;
  final VoidCallback? onTap;

  const _StepperAction({
    super.key,
    required this.label,
    required this.semanticLabel,
    required this.semanticValue,
    required this.enabled,
    this.compactPadding = false,
    required this.palette,
    required this.onTap,
  });

  @override
  State<_StepperAction> createState() => _StepperActionState();
}

class _StepperActionState extends State<_StepperAction> {
  bool _focused = false;

  Object? _activate(Intent intent) {
    widget.onTap?.call();
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Semantics(
      button: true,
      enabled: widget.enabled,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      label: widget.semanticLabel,
      value: widget.semanticValue,
      onTap: widget.onTap,
      child: Actions(
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: _activate),
          ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
            onInvoke: _activate,
          ),
        },
        child: Focus(
          // Keep focusable even at the 14 pt / 32 pt boundary so keyboard/D-pad
          // focus does not drop out of the stepper when hitting a cap.
          canRequestFocus: true,
          onFocusChange: (focused) => setState(() => _focused = focused),
          child: Material(
            color: _focused
                ? palette.ink.withValues(alpha: 0.12)
                : Colors.transparent,
            child: InkWell(
              canRequestFocus: false,
              onTap: widget.onTap,
              child: Container(
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                decoration: _focused
                    ? BoxDecoration(
                        border: Border.all(color: palette.ink, width: 2.0),
                      )
                    : null,
                padding: EdgeInsets.symmetric(
                  horizontal: widget.compactPadding ? 4 : 10,
                  vertical: 6,
                ),
                child: Center(
                  child: Text(
                    widget.label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: widget.enabled ? palette.accent : palette.muted,
                    ),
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

class _CloseButton extends StatefulWidget {
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _CloseButton({required this.palette, required this.onTap});

  @override
  State<_CloseButton> createState() => _CloseButtonState();
}

class _CloseButtonState extends State<_CloseButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Semantics(
      button: true,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      label: 'Close',
      onTap: widget.onTap,
      child: Tooltip(
        message: 'Close',
        child: Material(
          color: _focused
              ? palette.ink.withValues(alpha: 0.12)
              : Colors.transparent,
          shape: CircleBorder(
            side: _focused
                ? BorderSide(color: palette.ink, width: 2.0)
                : BorderSide.none,
          ),
          child: InkWell(
            key: const ValueKey<String>('reader_settings_close_button'),
            customBorder: const CircleBorder(),
            onTap: widget.onTap,
            onFocusChange: (focused) => setState(() => _focused = focused),
            focusColor: Colors.transparent,
            child: SizedBox(
              width: 48,
              height: 48,
              child: Center(
                child: Icon(
                  Icons.close,
                  size: 20,
                  color: palette.ink,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsTabStrip extends StatelessWidget {
  final ReaderSettingsTab selected;
  final ReaderPalette palette;
  final ValueChanged<ReaderSettingsTab> onSelected;

  const _SettingsTabStrip({
    required this.selected,
    required this.palette,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey<String>('reader_settings_tab_strip'),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: palette.line, width: 1),
        ),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final tab in ReaderSettingsTab.values)
              Expanded(
                child: _SettingsTabButton(
                  key: ValueKey<String>('reader_settings_tab_${tab.name}'),
                  tab: tab,
                  selected: tab == selected,
                  palette: palette,
                  onTap: () => onSelected(tab),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SettingsTabButton extends StatefulWidget {
  final ReaderSettingsTab tab;
  final bool selected;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _SettingsTabButton({
    super.key,
    required this.tab,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  State<_SettingsTabButton> createState() => _SettingsTabButtonState();
}

class _SettingsTabButtonState extends State<_SettingsTabButton> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Semantics(
      button: true,
      selected: widget.selected,
      inMutuallyExclusiveGroup: true,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      label: widget.tab.label,
      onTap: widget.onTap,
      child: Material(
        color: _focused
            ? palette.ink.withValues(alpha: 0.10)
            : Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(() => _focused = focused),
          focusColor: Colors.transparent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            decoration: BoxDecoration(
              border: _focused
                  ? Border(
                      top: BorderSide(color: palette.ink, width: 2.0),
                      left: BorderSide(color: palette.ink, width: 2.0),
                      right: BorderSide(color: palette.ink, width: 2.0),
                      bottom: BorderSide(
                        color: widget.selected ? palette.accent : palette.ink,
                        width: 2.5,
                      ),
                    )
                  : Border(
                      bottom: BorderSide(
                        color: widget.selected
                            ? palette.accent
                            : Colors.transparent,
                        width: 2.5,
                      ),
                    ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
            child: Center(
              child: Text(
                widget.tab.label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: widget.selected
                      ? FontWeight.w600
                      : FontWeight.w500,
                  color: widget.selected ? palette.accent : palette.muted,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ThemesTabBody extends StatelessWidget {
  final ReaderSettings settings;
  final ReaderPalette palette;
  final Brightness platformBrightness;
  final ValueChanged<ReaderTheme> onSelectPreset;
  final VoidCallback onTapCustom;
  final VoidCallback onEditCustom;

  const _ThemesTabBody({
    required this.settings,
    required this.palette,
    required this.platformBrightness,
    required this.onSelectPreset,
    required this.onTapCustom,
    required this.onEditCustom,
  });

  @override
  Widget build(BuildContext context) {
    final maxWordWidth = _measureMaxPresetWordWidth(context);
    return Column(
      key: const ValueKey<String>('reader_themes_tab_body'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            const spacing = _kThemeGridSpacing;
            const runSpacing = 6.0;
            // Four columns at normal phone/popover width & size; step down to
            // 3 -> 2 -> 1 at larger accessibility text scales or narrow widths
            // so no single word ever breaks mid-word.
            final columns = _presetGridColumns(
              constraints.maxWidth,
              maxWordWidth,
            );
            final itemWidth = math.max(
              0.0,
              (constraints.maxWidth - (columns - 1) * spacing) / columns,
            );
            final diameter = (itemWidth - 16.0).clamp(32.0, 36.0);
            return Wrap(
              key: const ValueKey<String>('reader_theme_swatch_grid'),
              spacing: spacing,
              runSpacing: runSpacing,
              crossAxisAlignment: WrapCrossAlignment.start,
              children: [
                for (final theme in kNamedReaderThemePresets)
                  SizedBox(
                    width: itemWidth,
                    child: _ThemePresetTile(
                      theme: theme,
                      selected: settings.theme == theme,
                      diameter: diameter,
                      fontFamily: settings.font.family,
                      fontFamilyFallback: settings.font.fallbackFamilies,
                      activePalette: palette,
                      platformBrightness: platformBrightness,
                      onTap: () => onSelectPreset(theme),
                    ),
                  ),
              ],
            );
          },
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Divider(height: 1, thickness: 1, color: palette.line),
        ),
        _CustomThemeRow(
          customColors: settings.customColors,
          hasSavedCustomColors: settings.hasSavedCustomColors,
          selected: settings.theme == ReaderTheme.custom,
          fontFamily: settings.font.family,
          fontFamilyFallback: settings.font.fallbackFamilies,
          activePalette: palette,
          onTapRow: onTapCustom,
          onTapEdit: onEditCustom,
        ),
      ],
    );
  }
}

class _ThemePresetTile extends StatefulWidget {
  final ReaderTheme theme;
  final bool selected;
  final double diameter;
  final String fontFamily;
  final List<String> fontFamilyFallback;
  final ReaderPalette activePalette;
  final Brightness platformBrightness;
  final VoidCallback onTap;

  const _ThemePresetTile({
    required this.theme,
    required this.selected,
    required this.diameter,
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.activePalette,
    required this.platformBrightness,
    required this.onTap,
  });

  @override
  State<_ThemePresetTile> createState() => _ThemePresetTileState();
}

class _ThemePresetTileState extends State<_ThemePresetTile> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final activePalette = widget.activePalette;
    final preview = resolveReaderPalette(
      widget.theme,
      widget.platformBrightness,
    );
    final selectedTint = activePalette.accent.withValues(
      alpha: activePalette.isDark ? 0.14 : 0.10,
    );

    final circle = Container(
      key: ValueKey<String>('reader_theme_swatch_${widget.theme.name}'),
      width: widget.diameter,
      height: widget.diameter,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: preview.background,
        shape: BoxShape.circle,
        border: Border.all(
          color: activePalette.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.22)
              : const Color.fromRGBO(0, 0, 0, 0.14),
        ),
      ),
      child: Text(
        'Aa',
        textScaler: TextScaler.noScaling,
        style: TextStyle(
          fontFamily: widget.fontFamily,
          fontFamilyFallback: widget.fontFamilyFallback,
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: preview.ink,
        ),
      ),
    );

    return Semantics(
      button: true,
      selected: widget.selected,
      inMutuallyExclusiveGroup: true,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      label: '${widget.theme.label} theme',
      onTap: widget.onTap,
      child: Material(
        color: widget.selected
            ? selectedTint
            : _focused
            ? activePalette.ink.withValues(alpha: 0.08)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(
            color: _focused
                ? activePalette.ink
                : widget.selected
                ? activePalette.accent
                : Colors.transparent,
            width: _focused
                ? 2.0
                : widget.selected
                ? 1.5
                : 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('reader_theme_button_${widget.theme.name}'),
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(() => _focused = focused),
          focusColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  circle,
                  const SizedBox(height: 4),
                  Text(
                    widget.theme.label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.15,
                      fontWeight: widget.selected
                          ? FontWeight.w600
                          : FontWeight.w400,
                      color: widget.selected
                          ? activePalette.ink
                          : activePalette.muted,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CustomThemeRow extends StatefulWidget {
  final CustomReaderThemeColors customColors;
  final bool hasSavedCustomColors;
  final bool selected;
  final String fontFamily;
  final List<String> fontFamilyFallback;
  final ReaderPalette activePalette;
  final VoidCallback onTapRow;
  final VoidCallback onTapEdit;

  const _CustomThemeRow({
    required this.customColors,
    required this.hasSavedCustomColors,
    required this.selected,
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.activePalette,
    required this.onTapRow,
    required this.onTapEdit,
  });

  @override
  State<_CustomThemeRow> createState() => _CustomThemeRowState();
}

class _CustomThemeRowState extends State<_CustomThemeRow> {
  bool _rowFocused = false;
  bool _editFocused = false;

  @override
  Widget build(BuildContext context) {
    final activePalette = widget.activePalette;
    final isUnset = !widget.hasSavedCustomColors;
    final preview = widget.customColors.derivePalette();
    final selectedTint = activePalette.accent.withValues(
      alpha: activePalette.isDark ? 0.14 : 0.10,
    );

    final swatch = Container(
      key: const ValueKey<String>('reader_theme_swatch_custom'),
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: isUnset ? activePalette.background : preview.background,
        shape: BoxShape.circle,
        border: Border.all(
          color: activePalette.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.22)
              : const Color.fromRGBO(0, 0, 0, 0.14),
        ),
      ),
      child: isUnset
          ? Icon(
              Icons.palette_outlined,
              size: 18,
              color: activePalette.ink,
            )
          : Text(
              'Aa',
              textScaler: TextScaler.noScaling,
              style: TextStyle(
                fontFamily: widget.fontFamily,
                fontFamilyFallback: widget.fontFamilyFallback,
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: preview.ink,
              ),
            ),
    );

    return Container(
      key: const ValueKey<String>('reader_theme_custom_row'),
      decoration: BoxDecoration(
        color: widget.selected
            ? selectedTint
            : _rowFocused
            ? activePalette.ink.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: _rowFocused
              ? activePalette.ink
              : widget.selected
              ? activePalette.accent
              : Colors.transparent,
          width: _rowFocused
              ? 2.0
              : widget.selected
              ? 1.5
              : 1.0,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              selected: widget.selected,
              inMutuallyExclusiveGroup: true,
              focusable: true,
              focused: _rowFocused,
              excludeSemantics: true,
              label: '${ReaderTheme.custom.label} theme',
              onTap: widget.onTapRow,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  key: const ValueKey<String>('reader_theme_button_custom'),
                  onTap: widget.onTapRow,
                  onFocusChange: (focused) =>
                      setState(() => _rowFocused = focused),
                  focusColor: Colors.transparent,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          swatch,
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              ReaderTheme.custom.label,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: activePalette.ink,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (widget.hasSavedCustomColors)
            Semantics(
              button: true,
              focusable: true,
              focused: _editFocused,
              excludeSemantics: true,
              label: 'Edit Custom theme',
              onTap: widget.onTapEdit,
              child: Material(
                color: _editFocused
                    ? activePalette.ink.withValues(alpha: 0.10)
                    : Colors.transparent,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: _editFocused
                      ? BorderSide(color: activePalette.ink, width: 2.0)
                      : BorderSide.none,
                ),
                child: InkWell(
                  key: const ValueKey<String>(
                    'reader_theme_custom_edit_button',
                  ),
                  borderRadius: BorderRadius.circular(8),
                  onTap: widget.onTapEdit,
                  onFocusChange: (focused) =>
                      setState(() => _editFocused = focused),
                  focusColor: Colors.transparent,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Center(
                        child: Text(
                          'Edit',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: activePalette.accent,
                          ),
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
}

class _TextTabBody extends StatelessWidget {
  final ReaderSettings settings;
  final ReaderPalette palette;
  final ValueChanged<ReaderFont> onSelectFont;
  final ValueChanged<double> onSelectLineSpacing;

  const _TextTabBody({
    required this.settings,
    required this.palette,
    required this.onSelectFont,
    required this.onSelectLineSpacing,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey<String>('reader_text_tab_body'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _FontGrid(
          selected: settings.font,
          palette: palette,
          onSelected: onSelectFont,
        ),
        const SizedBox(height: 16),
        _LabeledSegmentedRow<double>(
          sectionKey: const ValueKey<String>('reader_line_spacing_section'),
          label: 'Line spacing',
          values: ReaderSettings.lineSpacingOptions,
          selected: settings.lineSpacing,
          labelOf: (v) => v.toStringAsFixed(1),
          semanticLabelOf: (v) => 'Line spacing ${v.toStringAsFixed(1)}',
          palette: palette,
          onSelected: onSelectLineSpacing,
        ),
      ],
    );
  }
}

class _LayoutTabBody extends StatelessWidget {
  final ReaderSettings settings;
  final ReaderPalette palette;
  final ValueChanged<ReaderMargins> onSelectMargins;
  final ValueChanged<ReaderTwoPagesMode> onSelectTwoPages;
  final ValueChanged<bool> onToggleJustify;
  final ValueChanged<bool> onToggleIndent;
  final ValueChanged<bool> onToggleDropCap;
  final ValueChanged<bool> onToggleScroll;

  const _LayoutTabBody({
    required this.settings,
    required this.palette,
    required this.onSelectMargins,
    required this.onSelectTwoPages,
    required this.onToggleJustify,
    required this.onToggleIndent,
    required this.onToggleDropCap,
    required this.onToggleScroll,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey<String>('reader_layout_tab_body'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _LabeledSegmentedRow<ReaderMargins>(
          sectionKey: const ValueKey<String>('reader_margins_section'),
          label: 'Margins',
          values: ReaderMargins.values,
          selected: settings.margins,
          labelOf: (m) => m.label,
          semanticLabelOf: (m) => '${m.label} margins',
          palette: palette,
          onSelected: onSelectMargins,
        ),
        const SizedBox(height: 8),
        _LabeledSegmentedRow<ReaderTwoPagesMode>(
          sectionKey: const ValueKey<String>('reader_two_pages_section'),
          label: 'Two pages',
          values: ReaderTwoPagesMode.values,
          selected: settings.twoPages,
          labelOf: (m) => m.label,
          semanticLabelOf: (m) => 'Two pages ${m.label}',
          palette: palette,
          onSelected: onSelectTwoPages,
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8, bottom: 2),
          child: Divider(height: 1, thickness: 1, color: palette.line),
        ),
        _ToggleRow(
          label: 'Justify and hyphenate',
          value: settings.justify,
          palette: palette,
          onChanged: onToggleJustify,
        ),
        _ToggleRow(
          label: 'Indent paragraphs',
          value: settings.indent,
          palette: palette,
          onChanged: onToggleIndent,
        ),
        _ToggleRow(
          label: 'Drop caps at chapter openings',
          value: settings.dropCap,
          palette: palette,
          onChanged: onToggleDropCap,
        ),
        _ToggleRow(
          label: 'Scroll instead of pages',
          value: settings.scroll,
          palette: palette,
          showDivider: false,
          onChanged: onToggleScroll,
        ),
      ],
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
    final scaledTitle = MediaQuery.textScalerOf(context).scale(15);
    return LayoutBuilder(
      builder: (context, constraints) {
        final singleColumn = scaledTitle > 24.0 || constraints.maxWidth < 250.0;
        if (singleColumn) {
          return Column(
            key: const ValueKey<String>('reader_font_grid'),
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

        const spacing = 8.0;
        final cardWidth = (constraints.maxWidth - spacing) / 2.0;
        return Wrap(
          key: const ValueKey<String>('reader_font_grid'),
          spacing: spacing,
          runSpacing: spacing,
          children: [
            for (final font in ReaderFont.values)
              SizedBox(
                width: cardWidth,
                child: _FontCard(
                  font: font,
                  selected: selected == font,
                  palette: palette,
                  onTap: () => onSelected(font),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _FontCard extends StatefulWidget {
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
  State<_FontCard> createState() => _FontCardState();
}

class _FontCardState extends State<_FontCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final selectedTint = palette.accent.withValues(
      alpha: palette.isDark ? 0.14 : 0.10,
    );
    return Semantics(
      button: true,
      selected: widget.selected,
      inMutuallyExclusiveGroup: true,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      label: '${widget.font.family} font, ${widget.font.subtitle}',
      onTap: widget.onTap,
      child: Material(
        color: widget.selected
            ? selectedTint
            : _focused
            ? palette.ink.withValues(alpha: 0.08)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(
            color: _focused
                ? palette.ink
                : widget.selected
                ? palette.accent
                : palette.line,
            width: _focused
                ? 2.0
                : widget.selected
                ? 1.5
                : 1.0,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('reader_font_card_${widget.font.name}'),
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(() => _focused = focused),
          focusColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 52),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  Text(
                    'Aa',
                    textScaler: TextScaler.noScaling,
                    style: TextStyle(
                      fontFamily: widget.font.family,
                      fontFamilyFallback: widget.font.fallbackFamilies,
                      fontSize: 18,
                      fontWeight: FontWeight.w500,
                      color: palette.ink,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      widget.font.family,
                      style: TextStyle(
                        fontFamily: widget.font.family,
                        fontFamilyFallback: widget.font.fallbackFamilies,
                        fontSize: 14,
                        height: 1.2,
                        fontWeight: widget.selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: palette.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LabeledSegmentedRow<T> extends StatelessWidget {
  final Key sectionKey;
  final String label;
  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final String Function(T) semanticLabelOf;
  final ReaderPalette palette;
  final ValueChanged<T> onSelected;

  const _LabeledSegmentedRow({
    required this.sectionKey,
    required this.label,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.semanticLabelOf,
    required this.palette,
    required this.onSelected,
  });

  double _measureTextWidth(
    BuildContext context,
    String text,
    TextStyle style,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final labelStyle = TextStyle(
      fontSize: 14,
      fontWeight: FontWeight.w500,
      color: palette.ink,
    );
    final segmentStyle = DefaultTextStyle.of(context).style.copyWith(
      fontSize: 13,
      fontWeight: FontWeight.w600,
    );
    final labelWidth = _measureTextWidth(context, label, labelStyle);
    var maxSegWidth = 0.0;
    for (final v in values) {
      final w = _measureTextWidth(context, labelOf(v), segmentStyle);
      if (w > maxSegWidth) maxSegWidth = w;
    }
    final minSegmentWidth = math.max(48.0, maxSegWidth + 14.0);
    final neededSegmentedWidth =
        minSegmentWidth * values.length + (values.length - 1) + 2;

    return LayoutBuilder(
      key: sectionKey,
      builder: (context, constraints) {
        final stackLabelAbove =
            labelWidth + 14.0 + neededSegmentedWidth > constraints.maxWidth;
        final control = _SegmentedRow<T>(
          values: values,
          selected: selected,
          labelOf: labelOf,
          semanticLabelOf: semanticLabelOf,
          palette: palette,
          onSelected: onSelected,
        );
        if (stackLabelAbove) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: labelStyle),
              const SizedBox(height: 8),
              control,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: Text(label, style: labelStyle)),
            const SizedBox(width: 12),
            SizedBox(
              width: math.min(
                constraints.maxWidth - labelWidth - 14.0,
                math.max(neededSegmentedWidth, constraints.maxWidth * 0.56),
              ),
              child: control,
            ),
          ],
        );
      },
    );
  }
}

class _SegmentedRow<T> extends StatelessWidget {
  final List<T> values;
  final T selected;
  final String Function(T) labelOf;
  final String Function(T) semanticLabelOf;
  final ReaderPalette palette;
  final ValueChanged<T> onSelected;

  const _SegmentedRow({
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.semanticLabelOf,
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
        final innerWidth =
            (constraints.maxWidth - 2 - (values.length - 1)).clamp(
              0.0,
              double.infinity,
            );
        final slotInnerWidth = (innerWidth / values.length) - 8.0;
        final stackVertically = _maxLabelWidth(context) > slotInnerWidth;

        return Container(
          decoration: BoxDecoration(
            color: readerSurfaceChrome(palette),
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
                        semanticLabel: semanticLabelOf(values[i]),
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
                            semanticLabel: semanticLabelOf(values[i]),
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

class _SegmentItem extends StatefulWidget {
  final String label;
  final String semanticLabel;
  final bool selected;
  final ReaderPalette palette;
  final VoidCallback onTap;

  const _SegmentItem({
    required this.label,
    required this.semanticLabel,
    required this.selected,
    required this.palette,
    required this.onTap,
  });

  @override
  State<_SegmentItem> createState() => _SegmentItemState();
}

class _SegmentItemState extends State<_SegmentItem> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    // Focus ring contrasts strongly against BOTH selected (accent fill ->
    // onAccent ring) and unselected (page/chrome fill -> ink ring) states.
    final focusRingColor = widget.selected ? palette.onAccent : palette.ink;
    return Semantics(
      button: true,
      selected: widget.selected,
      inMutuallyExclusiveGroup: true,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      label: widget.semanticLabel,
      onTap: widget.onTap,
      child: Material(
        color: widget.selected
            ? palette.accent
            : _focused
            ? palette.ink.withValues(alpha: 0.10)
            : Colors.transparent,
        child: InkWell(
          onTap: widget.onTap,
          onFocusChange: (focused) => setState(() => _focused = focused),
          focusColor: Colors.transparent,
          child: Container(
            constraints: const BoxConstraints(minHeight: 48),
            decoration: _focused
                ? BoxDecoration(
                    border: Border.all(color: focusRingColor, width: 2.0),
                  )
                : null,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Center(
              child: Text(
                widget.label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: widget.selected
                      ? FontWeight.w600
                      : FontWeight.w500,
                  color: widget.selected ? palette.onAccent : palette.ink,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToggleRow extends StatefulWidget {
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
  State<_ToggleRow> createState() => _ToggleRowState();
}

class _ToggleRowState extends State<_ToggleRow> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return Semantics(
      toggled: widget.value,
      focusable: true,
      focused: _focused,
      label: widget.label,
      excludeSemantics: true,
      onTap: () => widget.onChanged(!widget.value),
      child: Container(
        decoration: BoxDecoration(
          color: _focused
              ? palette.ink.withValues(alpha: 0.08)
              : Colors.transparent,
          borderRadius: _focused ? BorderRadius.circular(8) : null,
          border: _focused
              ? Border.all(color: palette.ink, width: 2.0)
              : widget.showDivider
              ? Border(
                  bottom: BorderSide(color: palette.line, width: 0.5),
                )
              : null,
        ),
        child: InkWell(
          onTap: () => widget.onChanged(!widget.value),
          onFocusChange: (focused) => setState(() => _focused = focused),
          focusColor: Colors.transparent,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.label,
                      style: TextStyle(fontSize: 14, color: palette.ink),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ExcludeSemantics(
                    child: Focus(
                      canRequestFocus: false,
                      descendantsAreFocusable: false,
                      child: Switch(
                        value: widget.value,
                        activeThumbColor: palette.onAccent,
                        activeTrackColor: palette.accent,
                        inactiveThumbColor: palette.ink,
                        inactiveTrackColor: palette.line,
                        trackOutlineColor: const WidgetStatePropertyAll(
                          Colors.transparent,
                        ),
                        onChanged: widget.onChanged,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
