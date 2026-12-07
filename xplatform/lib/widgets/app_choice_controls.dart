import 'package:flutter/material.dart';

import '../platform/form_factor.dart';
import '../theme.dart';

/// Compact single-row folder entry for top-level Settings navigation.
///
/// Combines a leading icon, folder title, optional current-value summary, and
/// trailing disclosure chevron (when not in a two-pane selected list) with an
/// actionable merged screen-reader label such as `"Reading, Slide, Amber"`.
class AppFolderTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? summary;
  final String? semanticSummary;
  final bool selected;
  final bool showChevron;
  final VoidCallback onTap;

  const AppFolderTile({
    super.key,
    required this.icon,
    required this.title,
    this.summary,
    this.semanticSummary,
    this.selected = false,
    this.showChevron = true,
    required this.onTap,
  });

  String get _semanticLabel {
    final spokenSummary = semanticSummary ?? summary;
    if (spokenSummary == null || spokenSummary.isEmpty) {
      return title;
    }
    return '$title, $spokenSummary';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final verticalPadding = isMobile ? 13.0 : 10.0;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      label: _semanticLabel,
      child: Material(
        color: selected ? colors.canvasCool : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: ExcludeSemantics(
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 16,
                vertical: verticalPadding,
              ),
              child: Row(
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected ? colors.canvasDeep : colors.canvasCool,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Icon(
                      icon,
                      size: 18,
                      color: selected ? colors.accent : colors.inkSoft,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            color: colors.ink,
                            fontSize: 15,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                        if (summary != null && summary!.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            summary!,
                            style: TextStyle(
                              color: colors.inkMuted,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (showChevron) ...[
                    const SizedBox(width: 8),
                    Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: colors.inkMuted,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact segmented control for short mutually exclusive choices (2–3 items).
///
/// Renders horizontally at normal text scales and stacks vertically at large
/// accessibility text scales so labels never clip or overflow.
class AppSegmentedControl<T> extends StatelessWidget {
  final List<T> values;
  final T selected;
  final String Function(T value) labelOf;
  final ValueChanged<T> onChanged;

  const AppSegmentedControl({
    super.key,
    required this.values,
    required this.selected,
    required this.labelOf,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final scaledFontSize = MediaQuery.textScalerOf(context).scale(13);
    final stackVertically = scaledFontSize > 22;

    return Container(
      decoration: BoxDecoration(
        color: colors.canvasCool,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: colors.hairline),
      ),
      clipBehavior: Clip.antiAlias,
      child: stackVertically
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < values.length; i++) ...[
                  if (i > 0) Container(height: 1, color: colors.hairline),
                  _AppSegmentCell(
                    label: labelOf(values[i]),
                    selected: values[i] == selected,
                    colors: colors,
                    onTap: () => onChanged(values[i]),
                  ),
                ],
              ],
            )
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < values.length; i++) ...[
                    if (i > 0) Container(width: 1, color: colors.hairline),
                    Expanded(
                      child: _AppSegmentCell(
                        label: labelOf(values[i]),
                        selected: values[i] == selected,
                        colors: colors,
                        onTap: () => onChanged(values[i]),
                      ),
                    ),
                  ],
                ],
              ),
            ),
    );
  }
}

class _AppSegmentCell extends StatelessWidget {
  final String label;
  final bool selected;
  final InkAndEchoColors colors;
  final VoidCallback onTap;

  const _AppSegmentCell({
    required this.label,
    required this.selected,
    required this.colors,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final minHeight = isMobile ? 40.0 : 34.0;
    return Semantics(
      container: true,
      button: true,
      selected: selected,
      inMutuallyExclusiveGroup: true,
      label: label,
      child: Material(
        color: selected ? colors.accent : Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: ExcludeSemantics(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: minHeight),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
                child: Center(
                  child: Text(
                    label,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected ? colors.onAccent : colors.ink,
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

/// Compact single-row menu picker for choices with 4+ options or notes.
///
/// Displays the setting title on the left and the currently selected option in
/// a right-aligned pill with a picker chevron (stacking vertically at large
/// accessibility text scales so long values never truncate). Uses [showMenu]
/// directly so a selection made while the host window resizes across the
/// wide/narrow breakpoint still applies even if the trigger widget unmounts.
class AppChoicePicker<T> extends StatelessWidget {
  final String label;
  final List<T> values;
  final T selected;
  final String Function(T value) titleOf;
  final String? Function(T value)? noteOf;
  final ValueChanged<T> onChanged;

  const AppChoicePicker({
    super.key,
    required this.label,
    required this.values,
    required this.selected,
    required this.titleOf,
    this.noteOf,
    required this.onChanged,
  });

  Future<void> _openMenu(BuildContext context) async {
    final colors = context.colors;
    final callback = onChanged;
    final triggerBox = context.findRenderObject() as RenderBox?;
    final overlayBox =
        Navigator.of(context).overlay?.context.findRenderObject() as RenderBox?;
    final RelativeRect position;
    if (triggerBox != null && overlayBox != null && triggerBox.hasSize) {
      final topLeft = triggerBox.localToGlobal(
        Offset.zero,
        ancestor: overlayBox,
      );
      final bottomRight = triggerBox.localToGlobal(
        triggerBox.size.bottomRight(Offset.zero),
        ancestor: overlayBox,
      );
      position = RelativeRect.fromRect(
        Rect.fromPoints(topLeft, bottomRight),
        Offset.zero & overlayBox.size,
      );
    } else {
      position = RelativeRect.fill;
    }

    final picked = await showMenu<T>(
      context: context,
      initialValue: selected,
      position: position,
      color: colors.canvas,
      items: [
        for (final value in values)
          PopupMenuItem<T>(
            value: value,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 22,
                  child: value == selected
                      ? Icon(Icons.check, size: 16, color: colors.accent)
                      : null,
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        titleOf(value),
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: 14,
                          fontWeight: value == selected
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                      if (noteOf?.call(value) case final note?
                          when note.isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          note,
                          style: TextStyle(
                            color: colors.inkMuted,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
    if (picked != null) {
      callback(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final selectedTitle = titleOf(selected);
    final verticalPadding = isMobile ? 12.0 : 8.0;
    final scaledFontSize = MediaQuery.textScalerOf(context).scale(13);
    final stackVertically = scaledFontSize > 22;

    Widget buildPill() {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: colors.canvasCool,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.hairline),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                selectedTitle,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.unfold_more,
              size: 16,
              color: colors.accent,
            ),
          ],
        ),
      );
    }

    return Semantics(
      container: true,
      button: true,
      label: '$label, $selectedTitle',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _openMenu(context),
          child: ExcludeSemantics(
            child: LayoutBuilder(
              builder: (context, constraints) {
                return Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: verticalPadding,
                  ),
                  child: stackVertically
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              label,
                              style: TextStyle(
                                color: colors.ink,
                                fontSize: 14,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            const SizedBox(height: 8),
                            buildPill(),
                          ],
                        )
                      : Row(
                          children: [
                            Expanded(
                              child: Text(
                                label,
                                style: TextStyle(
                                  color: colors.ink,
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: ((constraints.maxWidth - 32) * 0.6)
                                    .clamp(0.0, double.infinity),
                              ),
                              child: buildPill(),
                            ),
                          ],
                        ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
