import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/app_dialog.dart';
import 'reader_settings.dart';
import 'reader_theme.dart';

/// Platform channel for desktop native colour pickers (Windows `ChooseColorW`,
/// Linux GTK colour chooser).
///
/// Method `pickColor` accepts a direct `int` `0xRRGGBB` argument and returns
/// an `int` `0xRRGGBB` colour or `null` when the user cancels.
const MethodChannel kReaderColorPickerChannel = MethodChannel(
  'com.rexhep.inkandecho/reader_color_picker',
);

/// Concrete built-in themes offered in the Custom theme editor's "Start from"
/// picker (excludes `system` and `custom`).
const List<ReaderTheme> kCustomThemeStartFromPresets = [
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
];

/// Callback signature for choosing a single opaque RGB colour.
typedef ReaderColorPickerCallback = Future<Color?> Function(
  BuildContext context, {
  required String title,
  required Color initialColor,
  required ReaderPalette sheetPalette,
});

/// Picks an opaque RGB colour using the native desktop bridge on Windows and
/// Linux (falling back gracefully if unavailable) or the accessible Flutter
/// Material RGB/hex dialog on Android and other platforms.
Future<Color?> pickReaderColor(
  BuildContext context, {
  required String title,
  required Color initialColor,
  required ReaderPalette sheetPalette,
  MethodChannel channel = kReaderColorPickerChannel,
}) async {
  final platform = Theme.of(context).platform;
  final useDesktopNativePicker =
      !kIsWeb &&
      (platform == TargetPlatform.windows || platform == TargetPlatform.linux);
  if (useDesktopNativePicker) {
    try {
      final result = await channel.invokeMethod<int>(
        'pickColor',
        <String, Object>{
          'color': CustomReaderThemeColors.toRgb24(initialColor),
          'isDark': sheetPalette.isDark,
          'accent': CustomReaderThemeColors.toRgb24(sheetPalette.accent),
          'onAccent': CustomReaderThemeColors.toRgb24(sheetPalette.onAccent),
        },
      );
      if (result == null) return null;
      return CustomReaderThemeColors.fromRgb24(result);
    } on MissingPluginException {
      // Fall through to Flutter Material color dialog when native bridge is
      // absent (e.g. widget tests or unbridged embedders).
    } on PlatformException {
      // Native picker reported a real runtime error (e.g. already_active,
      // invalid_args, no_window, picker_failed); keep the current color and
      // avoid opening a second color picker dialog.
      return null;
    }
    if (!context.mounted) return null;
  }
  return showMaterialRgbColorDialog(
    context,
    title: title,
    initialColor: initialColor,
    sheetPalette: sheetPalette,
  );
}

/// Curated opaque starting swatches for fast selection inside the Material RGB
/// colour dialog.
const List<Color> _kQuickPickSwatches = [
  Color(0xFFF4EFE6),
  Color(0xFFFFFFFF),
  Color(0xFFEADCC8),
  Color(0xFFE0EADB),
  Color(0xFFE2E7EC),
  Color(0xFFF1E2E6),
  Color(0xFF363E49),
  Color(0xFF14243E),
  Color(0xFF2A170B),
  Color(0xFF141210),
  Color(0xFF000000),
  Color(0xFF1F1A14),
  Color(0xFFE6DFD5),
  Color(0xFF8B5A2B),
  Color(0xFF31728A),
  Color(0xFFEBC177),
];

/// Accessible Flutter Material RGB/hex colour dialog with live sample and
/// reversible Cancel.
Future<Color?> showMaterialRgbColorDialog(
  BuildContext context, {
  required String title,
  required Color initialColor,
  required ReaderPalette sheetPalette,
}) {
  final scopedTheme = buildReaderThemeData(
    sheetPalette,
    platform: Theme.of(context).platform,
  );
  return showAppDialog<Color>(
    context: context,
    maxWidth: 420.0,
    preferBottomOnHorizontalFold: false,
    allowKeyboardPaneFallback: true,
    builder: (dialogContext) => Theme(
      data: scopedTheme,
      child: _MaterialRgbColorDialog(
        title: title,
        initialColor: initialColor,
        sheetPalette: sheetPalette,
      ),
    ),
  );
}

class _MaterialRgbColorDialog extends StatefulWidget {
  final String title;
  final Color initialColor;
  final ReaderPalette sheetPalette;

  const _MaterialRgbColorDialog({
    required this.title,
    required this.initialColor,
    required this.sheetPalette,
  });

  @override
  State<_MaterialRgbColorDialog> createState() =>
      _MaterialRgbColorDialogState();
}

class _MaterialRgbColorDialogState extends State<_MaterialRgbColorDialog> {
  late int _r;
  late int _g;
  late int _b;
  late final TextEditingController _hexController;
  String? _hexError;

  @override
  void initState() {
    super.initState();
    final rgb = CustomReaderThemeColors.toRgb24(widget.initialColor);
    _r = (rgb >> 16) & 0xFF;
    _g = (rgb >> 8) & 0xFF;
    _b = rgb & 0xFF;
    _hexController = TextEditingController(text: _currentHex);
  }

  @override
  void dispose() {
    _hexController.dispose();
    super.dispose();
  }

  Color get _currentColor => Color.fromARGB(255, _r, _g, _b);

  String get _currentHex => CustomReaderThemeColors.formatRgbHex(_currentColor);

  void _setRgb(int r, int g, int b, {bool syncText = true}) {
    setState(() {
      _r = r.clamp(0, 255);
      _g = g.clamp(0, 255);
      _b = b.clamp(0, 255);
      _hexError = null;
      if (syncText) {
        final hex = _currentHex;
        _hexController.value = TextEditingValue(
          text: hex,
          selection: TextSelection.collapsed(offset: hex.length),
        );
      }
    });
  }

  void _onHexChanged(String value) {
    final parsed = CustomReaderThemeColors.tryParseRgbHex(value);
    if (parsed == null) {
      setState(() {
        _hexError = 'Enter 6 hex digits (e.g. F4EFE6)';
      });
      return;
    }
    final rgb = CustomReaderThemeColors.toRgb24(parsed);
    _setRgb(
      (rgb >> 16) & 0xFF,
      (rgb >> 8) & 0xFF,
      rgb & 0xFF,
      syncText: false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.sheetPalette;
    final sample = _currentColor;
    final sampleText = readerBestContrastColor(sample);

    return AlertDialog(
      key: const ValueKey<String>('custom_color_picker_dialog'),
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      backgroundColor: palette.background,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: palette.line),
      ),
      title: Text(
        widget.title,
        style: TextStyle(
          color: palette.ink,
          fontSize: 18,
          fontWeight: FontWeight.w600,
        ),
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                key: const ValueKey<String>('custom_color_dialog_sample'),
                height: 58,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: sample,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: palette.line),
                ),
                child: Text(
                  '#$_currentHex',
                  style: TextStyle(
                    color: sampleText,
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                    letterSpacing: 0.8,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey<String>('custom_color_hex_input'),
                controller: _hexController,
                onChanged: _onHexChanged,
                textCapitalization: TextCapitalization.characters,
                maxLength: 7,
                style: TextStyle(color: palette.ink),
                decoration: InputDecoration(
                  labelText: 'Hex color',
                  labelStyle: TextStyle(color: palette.muted),
                  prefixText: '#',
                  prefixStyle: TextStyle(color: palette.muted),
                  counterText: '',
                  errorText: _hexError,
                  isDense: true,
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: palette.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: palette.accent, width: 1.5),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              _RgbChannelSlider(
                key: const ValueKey<String>('custom_color_slider_r'),
                label: 'Red',
                value: _r,
                activeColor: const Color(0xFFD14B4B),
                palette: palette,
                onChanged: (v) => _setRgb(v, _g, _b),
              ),
              _RgbChannelSlider(
                key: const ValueKey<String>('custom_color_slider_g'),
                label: 'Green',
                value: _g,
                activeColor: const Color(0xFF3E8E4B),
                palette: palette,
                onChanged: (v) => _setRgb(_r, v, _b),
              ),
              _RgbChannelSlider(
                key: const ValueKey<String>('custom_color_slider_b'),
                label: 'Blue',
                value: _b,
                activeColor: const Color(0xFF3A73C4),
                palette: palette,
                onChanged: (v) => _setRgb(_r, _g, v),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final swatch in _kQuickPickSwatches)
                    Builder(
                      builder: (_) {
                        final hex = CustomReaderThemeColors.formatRgbHex(
                          swatch,
                        );
                        final isSelected = sample == swatch;
                        void pickSwatch() {
                          final rgb = CustomReaderThemeColors.toRgb24(swatch);
                          _setRgb(
                            (rgb >> 16) & 0xFF,
                            (rgb >> 8) & 0xFF,
                            rgb & 0xFF,
                          );
                        }

                        return Semantics(
                          button: true,
                          selected: isSelected,
                          excludeSemantics: true,
                          label: 'Quick pick #$hex',
                          onTap: pickSwatch,
                          child: InkResponse(
                            key: ValueKey<String>('custom_quick_pick_$hex'),
                            radius: 22,
                            onTap: pickSwatch,
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minWidth: 44,
                                minHeight: 44,
                              ),
                              child: Center(
                                child: Container(
                                  width: 30,
                                  height: 30,
                                  decoration: BoxDecoration(
                                    color: swatch,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: isSelected
                                          ? palette.accent
                                          : palette.line,
                                      width: isSelected ? 2.5 : 1,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ),
              ],
            ),
      ),
      actions: [
        TextButton(
          key: const ValueKey<String>('custom_color_dialog_cancel'),
          onPressed: () => Navigator.of(context).pop<Color?>(null),
          style: TextButton.styleFrom(foregroundColor: palette.muted),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey<String>('custom_color_dialog_select'),
          onPressed: _hexError == null
              ? () => Navigator.of(context).pop<Color>(sample)
              : null,
          style: FilledButton.styleFrom(
            backgroundColor: palette.accent,
            foregroundColor: palette.onAccent,
          ),
          child: const Text('Select'),
        ),
      ],
    );
  }
}

class _RgbChannelSlider extends StatelessWidget {
  final String label;
  final int value;
  final Color activeColor;
  final ReaderPalette palette;
  final ValueChanged<int> onChanged;

  const _RgbChannelSlider({
    super.key,
    required this.label,
    required this.value,
    required this.activeColor,
    required this.palette,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 2,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: palette.muted,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                '$value',
                textAlign: TextAlign.end,
                style: TextStyle(
                  color: palette.ink,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: activeColor,
              inactiveTrackColor: palette.line,
              thumbColor: activeColor,
              overlayColor: activeColor.withValues(alpha: 0.16),
              trackHeight: 4,
            ),
            child: Slider(
              min: 0,
              max: 255,
              divisions: 255,
              value: value.toDouble(),
              semanticFormatterCallback: (v) => '$label ${v.round()}',
              onChanged: (v) => onChanged(v.round()),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens the live Custom theme editor modal sheet.
///
/// Returns the applied [CustomReaderThemeColors], or `null` if cancelled.
Future<CustomReaderThemeColors?> showCustomThemeEditor(
  BuildContext context, {
  required CustomReaderThemeColors initialColors,
  required ReaderFont font,
  required double fontSize,
  ReaderColorPickerCallback? colorPicker,
}) {
  return showAppModalBottomSheet<CustomReaderThemeColors>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    maxWidth: 480.0,
    backgroundColor: Colors.transparent,
    barrierColor: const Color.fromRGBO(0, 0, 0, 0.28),
    builder: (sheetContext) => CustomThemeEditorSheet(
      initialColors: initialColors,
      font: font,
      fontSize: fontSize,
      colorPicker: colorPicker,
    ),
  );
}

/// Live Custom theme editor with Page/Text/Accent pickers, "Start from"
/// built-in theme presets, live read-along word/sentence preview, and the
/// Good / Low / Hard to read readability guard.
class CustomThemeEditorSheet extends StatefulWidget {
  final CustomReaderThemeColors initialColors;
  final ReaderFont font;
  final double fontSize;
  final ReaderColorPickerCallback? colorPicker;

  const CustomThemeEditorSheet({
    super.key,
    required this.initialColors,
    required this.font,
    required this.fontSize,
    this.colorPicker,
  });

  @override
  State<CustomThemeEditorSheet> createState() => _CustomThemeEditorSheetState();
}

class _CustomThemeEditorSheetState extends State<CustomThemeEditorSheet> {
  late CustomReaderThemeColors _draft;

  @override
  void initState() {
    super.initState();
    _draft = widget.initialColors;
  }

  Future<void> _pickColor({
    required String title,
    required Color initial,
    required ReaderPalette sheetPalette,
    required ValueChanged<Color> onPicked,
  }) async {
    final picker = widget.colorPicker ?? pickReaderColor;
    final picked = await picker(
      context,
      title: title,
      initialColor: initial,
      sheetPalette: sheetPalette,
    );
    if (!mounted || picked == null) return;
    setState(() {
      onPicked(picked);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final effectiveFontSize =
        ReaderSettings.normalizeFontSize(widget.fontSize) ??
        ReaderSettings.defaultCompactFontSize;
    final previewPalette = _draft.derivePalette();
    final status = _draft.contrastStatus;
    final canSave = _draft.canSave;
    final rawRatio = _draft.rawContrast;
    final isAccentAdjusted =
        _draft.accent != null &&
        CustomReaderThemeColors.formatRgbHex(_draft.accent!) !=
            CustomReaderThemeColors.formatRgbHex(previewPalette.accent);

    final String accentSubtitle;
    if (_draft.accent == null) {
      accentSubtitle =
          'Automatic · #${CustomReaderThemeColors.formatRgbHex(previewPalette.accent)}';
    } else if (isAccentAdjusted) {
      accentSubtitle =
          'Picked #${CustomReaderThemeColors.formatRgbHex(_draft.accent!)} · Effective #${CustomReaderThemeColors.formatRgbHex(previewPalette.accent)}';
    } else {
      accentSubtitle =
          'Custom · #${CustomReaderThemeColors.formatRgbHex(_draft.accent!)}';
    }

    return Theme(
      data: buildReaderThemeData(
        previewPalette,
        platform: Theme.of(context).platform,
      ),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Material(
            key: const ValueKey<String>('custom_theme_editor_surface'),
          color: previewPalette.background,
          elevation: 16,
          shadowColor: const Color.fromRGBO(0, 0, 0, 0.22),
          borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
          clipBehavior: Clip.antiAlias,
          child: DefaultTextStyle.merge(
            style: TextStyle(color: previewPalette.ink, fontSize: 14),
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(20, 10, 20, 24 + bottomInset),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 38,
                      height: 5,
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: previewPalette.line,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final scaledTitle = MediaQuery.textScalerOf(
                        context,
                      ).scale(16);
                      final stackHeader =
                          constraints.maxWidth < 340 || scaledTitle > 22;
                      final cancelBtn = TextButton(
                        key: const ValueKey<String>('custom_theme_cancel'),
                        onPressed: () => Navigator.of(
                          context,
                        ).pop<CustomReaderThemeColors?>(null),
                        style: TextButton.styleFrom(
                          foregroundColor: previewPalette.muted,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(48, 44),
                        ),
                        child: const Text('Cancel'),
                      );
                      final applyBtn = FilledButton(
                        key: const ValueKey<String>('custom_theme_apply'),
                        onPressed: canSave
                            ? () => Navigator.of(
                                context,
                              ).pop<CustomReaderThemeColors>(_draft)
                            : null,
                        style: FilledButton.styleFrom(
                          backgroundColor: previewPalette.accent,
                          foregroundColor: previewPalette.onAccent,
                          disabledBackgroundColor: previewPalette.line,
                          disabledForegroundColor: previewPalette.muted,
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          minimumSize: const Size(64, 44),
                        ),
                        child: const Text('Apply'),
                      );
                      final titleWidget = Text(
                        'Custom theme',
                        key: const ValueKey<String>('custom_theme_title'),
                        textAlign: stackHeader
                            ? TextAlign.start
                            : TextAlign.center,
                        style: TextStyle(
                          color: previewPalette.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      );
                      if (stackHeader) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            titleWidget,
                            const SizedBox(height: 8),
                            Wrap(
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 8,
                              children: [cancelBtn, applyBtn],
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          cancelBtn,
                          Expanded(child: titleWidget),
                          applyBtn,
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 12),
                  _CustomThemePreviewCard(
                    palette: previewPalette,
                    font: widget.font,
                    fontSize: effectiveFontSize,
                    pageHex: CustomReaderThemeColors.formatRgbHex(_draft.page),
                  ),
                  const SizedBox(height: 12),
                  _ContrastGuardCard(
                    status: status,
                    rawRatio: rawRatio,
                    palette: previewPalette,
                    onFixContrast: status == CustomThemeContrastStatus.good
                        ? null
                        : () => setState(() {
                            _draft = _draft.withFixedContrast();
                          }),
                  ),
                  const SizedBox(height: 14),
                  _EditorSectionLabel('Colors', palette: previewPalette),
                  const SizedBox(height: 6),
                  Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: previewPalette.line),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ColorPickerRow(
                          key: const ValueKey<String>('custom_theme_pick_page'),
                          label: 'Page',
                          subtitle:
                              '#${CustomReaderThemeColors.formatRgbHex(_draft.page)}',
                          swatchColor: _draft.page,
                          palette: previewPalette,
                          showDivider: true,
                          onTap: () => _pickColor(
                            title: 'Choose Page color',
                            initial: _draft.page,
                            sheetPalette: previewPalette,
                            onPicked: (c) => _draft = _draft.copyWith(page: c),
                          ),
                        ),
                        _ColorPickerRow(
                          key: const ValueKey<String>('custom_theme_pick_text'),
                          label: 'Text',
                          subtitle:
                              '#${CustomReaderThemeColors.formatRgbHex(_draft.text)}',
                          swatchColor: _draft.text,
                          palette: previewPalette,
                          showDivider: true,
                          onTap: () => _pickColor(
                            title: 'Choose Text color',
                            initial: _draft.text,
                            sheetPalette: previewPalette,
                            onPicked: (c) => _draft = _draft.copyWith(text: c),
                          ),
                        ),
                        _ColorPickerRow(
                          key: const ValueKey<String>(
                            'custom_theme_pick_accent',
                          ),
                          label: 'Accent',
                          subtitle: accentSubtitle,
                          swatchColor: previewPalette.accent,
                          palette: previewPalette,
                          showDivider: false,
                          trailingAction: _draft.accent != null
                              ? TextButton(
                                  key: const ValueKey<String>(
                                    'custom_theme_accent_auto',
                                  ),
                                  onPressed: () => setState(() {
                                    _draft = _draft.copyWith(clearAccent: true);
                                  }),
                                  style: TextButton.styleFrom(
                                    foregroundColor: previewPalette.accent,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 8,
                                    ),
                                    minimumSize: const Size(44, 36),
                                  ),
                                  child: const Text('Auto'),
                                )
                              : null,
                          onTap: () => _pickColor(
                            title: 'Choose Accent color',
                            initial: _draft.accent ?? previewPalette.accent,
                            sheetPalette: previewPalette,
                            onPicked: (c) =>
                                _draft = _draft.copyWith(accent: c),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  _EditorSectionLabel('Bookmark', palette: previewPalette),
                  const SizedBox(height: 6),
                  _BookmarkSection(
                    draft: _draft,
                    palette: previewPalette,
                    onChanged: (next) => setState(() => _draft = next),
                    onPickCustom: () => _pickColor(
                      title: 'Choose Bookmark color',
                      initial: previewPalette.bookmark.color,
                      sheetPalette: previewPalette,
                      onPicked: (c) =>
                          _draft = _draft.copyWith(bookmarkColor: c),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _EditorSectionLabel('Start from', palette: previewPalette),
                  const SizedBox(height: 8),
                  Wrap(
                    key: const ValueKey<String>('custom_theme_start_from_row'),
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final theme in kCustomThemeStartFromPresets)
                        Builder(
                          builder: (_) {
                            final preset = resolveReaderPalette(
                              theme,
                              Brightness.light,
                            );
                            // A preset sets the colours; the bookmark
                            // choices stay.
                            final presetColors =
                                CustomReaderThemeColors.fromBuiltIn(
                                  preset,
                                ).copyWith(
                                  bookmarkTip: _draft.bookmarkTip,
                                  bookmarkColor: _draft.bookmarkColor,
                                  matchAccentBookmark:
                                      _draft.bookmarkColor == null,
                                  bookmarkFinish: _draft.bookmarkFinish,
                                );
                            return _StartFromChip(
                              theme: theme,
                              selected: _draft == presetColors,
                              sheetPalette: previewPalette,
                              onTap: () {
                                setState(() {
                                  _draft = presetColors;
                                });
                              },
                            );
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
      ),
    );
  }
}

class _EditorSectionLabel extends StatelessWidget {
  final String label;
  final ReaderPalette palette;

  const _EditorSectionLabel(this.label, {required this.palette});

  @override
  Widget build(BuildContext context) {
    return Text(
      label.toUpperCase(),
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.72,
        color: palette.muted,
      ),
    );
  }
}

class _CustomThemePreviewCard extends StatelessWidget {
  final ReaderPalette palette;
  final ReaderFont font;
  final double fontSize;
  final String pageHex;

  const _CustomThemePreviewCard({
    required this.palette,
    required this.font,
    required this.fontSize,
    required this.pageHex,
  });

  @override
  Widget build(BuildContext context) {
    final proseStyle = TextStyle(
      fontFamily: font.family,
      fontFamilyFallback: font.fallbackFamilies,
      fontSize: fontSize,
      height: 1.6,
      color: palette.ink,
    );

    final card = Container(
      key: const ValueKey<String>('custom_theme_live_preview'),
      decoration: BoxDecoration(
        color: palette.background,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            // The end inset keeps the header clear of the hanging ribbon.
            padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 44, 8),
            decoration: BoxDecoration(
              color: palette.chrome,
              border: Border(bottom: BorderSide(color: palette.line)),
            ),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  'Custom',
                  style: TextStyle(
                    color: palette.accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  '#$pageHex',
                  style: TextStyle(color: palette.muted, fontSize: 11),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'THE SELFISH GIANT',
                  style: TextStyle(
                    color: palette.muted,
                    fontSize: 11,
                    letterSpacing: 0.8,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                const SizedBox(height: 6),
                // The paragraph's margin mark, as the reader draws it; the
                // end inset keeps the prose clear of the hanging ribbon.
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 30),
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      PositionedDirectional(
                        start: -11,
                        top: 4,
                        child: ReaderBookmarkRibbon(
                          key: const ValueKey<String>(
                            'custom_theme_preview_bookmark_mark',
                          ),
                          style: palette.bookmark,
                          size: const Size(8, 13),
                        ),
                      ),
                      Text.rich(
                        key: const ValueKey<String>('custom_theme_preview_prose'),
                        TextSpan(
                          style: proseStyle,
                          children: [
                            const TextSpan(
                              text:
                                  'Every afternoon, as they were coming from school, the children used to go and play in the Giant’s garden. ',
                            ),
                            TextSpan(
                              text: 'It was a large lovely ',
                              style: proseStyle.copyWith(
                                decoration: TextDecoration.underline,
                                decorationColor: palette.underline,
                                decorationThickness: 2.0,
                              ),
                            ),
                            TextSpan(
                              text: 'garden',
                              style: proseStyle.copyWith(
                                color: palette.wordInk,
                                backgroundColor: palette.word,
                                decoration: TextDecoration.underline,
                                decorationColor: palette.underline,
                                decorationThickness: 2.0,
                              ),
                            ),
                            TextSpan(
                              text: ', with soft green grass.',
                              style: proseStyle.copyWith(
                                decoration: TextDecoration.underline,
                                decorationColor: palette.underline,
                                decorationThickness: 2.0,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: palette.line)),
            ),
            child: Row(
              children: [
                Container(
                  width: 28,
                  height: 3,
                  decoration: BoxDecoration(
                    color: palette.accent,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '6 min left in chapter',
                    style: TextStyle(color: palette.muted, fontSize: 11),
                  ),
                ),
                Container(
                  key: const ValueKey<String>('custom_theme_preview_accent'),
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: palette.accent,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Icons.play_arrow,
                    size: 15,
                    color: palette.onAccent,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Stack(
      children: [
        card,
        PositionedDirectional(
          top: 0,
          end: 18,
          child: Semantics(
            label: 'Bookmark: ${palette.bookmark.accessibilityDescription}',
            child: ReaderBookmarkRibbon(
              key: const ValueKey<String>('custom_theme_bookmark_preview'),
              style: palette.bookmark,
              size: const Size(14, 72),
              shadow: true,
            ),
          ),
        ),
      ],
    );
  }
}

class _ContrastGuardCard extends StatelessWidget {
  final CustomThemeContrastStatus status;
  final double rawRatio;
  final ReaderPalette palette;
  final VoidCallback? onFixContrast;

  const _ContrastGuardCard({
    required this.status,
    required this.rawRatio,
    required this.palette,
    required this.onFixContrast,
  });

  @override
  Widget build(BuildContext context) {
    final String? warningText;
    switch (status) {
      case CustomThemeContrastStatus.good:
        warningText = null;
      case CustomThemeContrastStatus.low:
        warningText =
            'Below 4.5:1 contrast. You can still apply it, or tap Fix contrast for easier reading.';
      case CustomThemeContrastStatus.hardToRead:
        warningText =
            'Below 3:1 contrast and cannot be applied. Preview shows repaired text; pick clearer colors or tap Fix contrast.';
    }

    return Container(
      key: const ValueKey<String>('custom_theme_contrast_card'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: palette.chrome,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'Readability: ',
                    style: TextStyle(color: palette.muted, fontSize: 13),
                  ),
                  Text(
                    status.label,
                    key: const ValueKey<String>('custom_theme_contrast_status'),
                    style: TextStyle(
                      color: status == CustomThemeContrastStatus.good
                          ? palette.ink
                          : palette.accent,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    ' · ${rawRatio.toStringAsFixed(1)}:1',
                    style: TextStyle(color: palette.muted, fontSize: 12),
                  ),
                ],
              ),
              if (onFixContrast != null)
                OutlinedButton(
                  key: const ValueKey<String>('custom_theme_fix_contrast'),
                  onPressed: onFixContrast,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: palette.accent,
                    side: BorderSide(color: palette.accent),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    minimumSize: const Size(44, 34),
                    tapTargetSize: MaterialTapTargetSize.padded,
                  ),
                  child: const Text('Fix contrast'),
                ),
            ],
          ),
          if (warningText != null) ...[
            const SizedBox(height: 6),
            Text(
              warningText,
              style: TextStyle(color: palette.muted, fontSize: 12),
            ),
          ],
        ],
      ),
    );
  }
}

class _ColorPickerRow extends StatelessWidget {
  final String label;
  final String subtitle;
  final Color swatchColor;
  final ReaderPalette palette;
  final bool showDivider;
  final Widget? trailingAction;
  final VoidCallback onTap;

  const _ColorPickerRow({
    super.key,
    required this.label,
    required this.subtitle,
    required this.swatchColor,
    required this.palette,
    required this.showDivider,
    this.trailingAction,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: showDivider
          ? BoxDecoration(
              border: Border(bottom: BorderSide(color: palette.line)),
            )
          : null,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                excludeSemantics: true,
                label: 'Choose $label color, $subtitle',
                onTap: onTap,
                child: InkWell(
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            color: swatchColor,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: palette.isDark
                                  ? const Color.fromRGBO(255, 255, 255, 0.28)
                                  : const Color.fromRGBO(0, 0, 0, 0.18),
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                label,
                                style: TextStyle(
                                  color: palette.ink,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                subtitle,
                                style: TextStyle(
                                  color: palette.muted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (trailingAction == null)
                          Icon(
                            Icons.chevron_right,
                            size: 18,
                            color: palette.muted,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (trailingAction != null)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: trailingAction!,
              ),
          ],
        ),
      ),
    );
  }
}

class _StartFromChip extends StatelessWidget {
  final ReaderTheme theme;
  final bool selected;
  final ReaderPalette sheetPalette;
  final VoidCallback onTap;

  const _StartFromChip({
    required this.theme,
    required this.selected,
    required this.sheetPalette,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final preset = resolveReaderPalette(theme, Brightness.light);
    return Semantics(
      button: true,
      selected: selected,
      label: 'Start from ${theme.label}',
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          key: ValueKey<String>('custom_theme_start_from_${theme.name}'),
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: selected ? sheetPalette.accent : sheetPalette.line,
                  width: selected ? 1.5 : 1.0,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 20,
                    height: 20,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: preset.background,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: sheetPalette.isDark
                            ? const Color.fromRGBO(255, 255, 255, 0.24)
                            : const Color.fromRGBO(0, 0, 0, 0.16),
                      ),
                    ),
                    child: Text(
                      'A',
                      textScaler: TextScaler.noScaling,
                      style: TextStyle(
                        color: preset.ink,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      theme.label,
                      style: TextStyle(
                        color: sheetPalette.ink,
                        fontSize: 12,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w400,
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

/// The Custom theme's bookmark customizer (brief 40 C18): Shape, Color and
/// Finish. TalkBack names each choice and which one is selected.
class _BookmarkSection extends StatelessWidget {
  final CustomReaderThemeColors draft;
  final ReaderPalette palette;
  final ValueChanged<CustomReaderThemeColors> onChanged;
  final VoidCallback onPickCustom;

  const _BookmarkSection({
    required this.draft,
    required this.palette,
    required this.onChanged,
    required this.onPickCustom,
  });

  bool get _isCustomColor {
    final chosen = draft.bookmarkColor;
    if (chosen == null) return false;
    final hex = CustomReaderThemeColors.formatRgbHex(chosen);
    return !ReaderBookmarkSwatch.customChoices.any(
      (s) => CustomReaderThemeColors.formatRgbHex(s.color) == hex,
    );
  }

  static const TextStyle _shapeCaption = TextStyle(fontSize: 12);
  static const double _shapeGap = 8;
  static const double _shapeCaptionInset = 6;

  /// The four shapes, four to a row while their captions fit whole, then two,
  /// then one (large text sizes), so a caption never breaks mid-word.
  Widget _shapeRow(ReaderBookmarkStyle style) => LayoutBuilder(
    builder: (context, constraints) {
      final columns = _shapeColumns(context, constraints.maxWidth);
      const tips = ReaderBookmarkTip.values;
      return Column(
        key: ValueKey<String>('custom_theme_bookmark_shapes_$columns'),
        children: [
          for (var start = 0; start < tips.length; start += columns) ...[
            if (start > 0) const SizedBox(height: _shapeGap),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final tip in tips.skip(start).take(columns)) ...[
                  if (tip != tips[start]) const SizedBox(width: _shapeGap),
                  Expanded(child: _shapeTile(tip, style)),
                ],
              ],
            ),
          ],
        ],
      );
    },
  );

  /// The most shapes per row (4, 2 or 1) whose widest caption fits a tile.
  int _shapeColumns(BuildContext context, double width) {
    final scaler = MediaQuery.textScalerOf(context);
    final captionStyle = DefaultTextStyle.of(context).style.merge(_shapeCaption);
    var widest = 0.0;
    for (final tip in ReaderBookmarkTip.values) {
      final painter = TextPainter(
        text: TextSpan(text: tip.title, style: captionStyle),
        textScaler: scaler,
        textDirection: Directionality.of(context),
        maxLines: 1,
      )..layout();
      if (painter.width > widest) widest = painter.width;
      painter.dispose();
    }
    for (final columns in const [4, 2]) {
      final tile = (width - _shapeGap * (columns - 1)) / columns;
      if (widest + _shapeCaptionInset * 2 <= tile) return columns;
    }
    return 1;
  }

  Widget _shapeTile(ReaderBookmarkTip tip, ReaderBookmarkStyle style) =>
      _BookmarkChoice(
        key: ValueKey<String>('custom_theme_bookmark_shape_${tip.name}'),
        label: '${tip.title} shape',
        selected: draft.bookmarkTip == tip,
        palette: palette,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        onTap: () => onChanged(draft.copyWith(bookmarkTip: tip)),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: 8,
            horizontal: _shapeCaptionInset,
          ),
          child: Column(
            children: [
              ReaderBookmarkRibbon(
                style: ReaderBookmarkStyle(
                  tip: tip,
                  chosenColor: style.chosenColor,
                  colorName: style.colorName,
                  finish: style.finish,
                  paper: style.paper,
                ),
                size: const Size(14, 40),
              ),
              const SizedBox(height: 4),
              Text(
                tip.title,
                textAlign: TextAlign.center,
                style: _shapeCaption.copyWith(
                  color: draft.bookmarkTip == tip
                      ? palette.ink
                      : palette.muted,
                ),
              ),
            ],
          ),
        ),
      );

  /// [color] as a bookmark draws it on this page.
  Color _drawn(Color color) => readerReadableColor(
    color,
    palette.background,
    ReaderBookmarkStyle.minimumContrast,
  );

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        color: palette.ink,
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final style = palette.bookmark;
    final chosen = draft.bookmarkColor;
    final adjusted =
        chosen != null &&
        CustomReaderThemeColors.formatRgbHex(chosen) !=
            CustomReaderThemeColors.formatRgbHex(style.color);
    return Container(
      key: const ValueKey<String>('custom_theme_bookmark_section'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _label('Shape'),
          _shapeRow(style),
          const SizedBox(height: 14),
          _label('Color'),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _swatch(
                key: 'accent',
                label: 'Match accent color',
                fill: palette.accent,
                selected: chosen == null,
                onTap: () =>
                    onChanged(draft.copyWith(matchAccentBookmark: true)),
                mark: Text(
                  'A',
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    color: palette.onAccent,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              for (final swatch in ReaderBookmarkSwatch.customChoices)
                _swatch(
                  key: CustomReaderThemeColors.formatRgbHex(swatch.color),
                  label: '${swatch.name} color',
                  // Shown as it will draw on this page, after the 3:1 repair.
                  fill: _drawn(swatch.color),
                  selected:
                      chosen != null &&
                      CustomReaderThemeColors.formatRgbHex(chosen) ==
                          CustomReaderThemeColors.formatRgbHex(swatch.color),
                  onTap: () =>
                      onChanged(draft.copyWith(bookmarkColor: swatch.color)),
                ),
              _BookmarkChoice(
                key: const ValueKey<String>(
                  'custom_theme_bookmark_color_custom',
                ),
                label: _isCustomColor
                    ? 'Custom bookmark color, '
                          '#${CustomReaderThemeColors.formatRgbHex(chosen!)}'
                    : 'Custom bookmark color',
                selected: _isCustomColor,
                palette: palette,
                shape: const StadiumBorder(),
                onTap: onPickCustom,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_isCustomColor) ...[
                          Container(
                            width: 16,
                            height: 16,
                            decoration: BoxDecoration(
                              color: style.color,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          'Custom…',
                          style: TextStyle(color: palette.ink, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
          if (adjusted) ...[
            const SizedBox(height: 6),
            Text(
              'The preview adjusts the bookmark color so it stands out on '
              'the page.',
              key: const ValueKey<String>('custom_theme_bookmark_adjusted'),
              style: TextStyle(color: palette.muted, fontSize: 12),
            ),
          ],
          const SizedBox(height: 14),
          _label('Finish'),
          Row(
            children: [
              for (final finish in ReaderBookmarkFinish.values) ...[
                if (finish != ReaderBookmarkFinish.values.first)
                  const SizedBox(width: 8),
                Expanded(
                  child: _BookmarkChoice(
                    key: ValueKey<String>(
                      'custom_theme_bookmark_finish_${finish.name}',
                    ),
                    label: '${finish.title} finish',
                    selected: draft.bookmarkFinish == finish,
                    palette: palette,
                    shape: const StadiumBorder(),
                    onTap: () =>
                        onChanged(draft.copyWith(bookmarkFinish: finish)),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 40),
                      child: Center(
                        child: Text(
                          finish.title,
                          style: TextStyle(
                            color: palette.ink,
                            fontSize: 13,
                            fontWeight: draft.bookmarkFinish == finish
                                ? FontWeight.w600
                                : FontWeight.w400,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _swatch({
    required String key,
    required String label,
    required Color fill,
    required bool selected,
    required VoidCallback onTap,
    Widget? mark,
  }) {
    return _BookmarkChoice(
      key: ValueKey<String>('custom_theme_bookmark_color_$key'),
      label: label,
      selected: selected,
      palette: palette,
      shape: const CircleBorder(),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Container(
          width: 32,
          height: 32,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: fill,
            shape: BoxShape.circle,
            border: Border.all(
              color: palette.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.28)
                  : const Color.fromRGBO(0, 0, 0, 0.18),
            ),
          ),
          child: mark,
        ),
      ),
    );
  }
}

/// One selectable option in the bookmark customizer: a button with a
/// selected outline, announced by [label] with its selected state.
class _BookmarkChoice extends StatelessWidget {
  final String label;
  final bool selected;
  final ReaderPalette palette;
  final OutlinedBorder shape;
  final VoidCallback onTap;
  final Widget child;

  const _BookmarkChoice({
    super.key,
    required this.label,
    required this.selected,
    required this.palette,
    required this.shape,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final border = shape.copyWith(
      side: BorderSide(
        color: selected ? palette.ink : palette.line,
        width: selected ? 2 : 1,
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      excludeSemantics: true,
      onTap: onTap,
      child: Material(
        color: Colors.transparent,
        shape: border,
        child: InkWell(customBorder: shape, onTap: onTap, child: child),
      ),
    );
  }
}
