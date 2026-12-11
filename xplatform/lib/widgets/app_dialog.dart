import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../platform/form_factor.dart';
import '../reader/reader_settings.dart';
import '../reader/reader_theme.dart';
import '../theme.dart';

/// Default max content width for modal bottom sheets on wide / unfolded screens.
const double kAppModalSheetMaxWidth = 560.0;

/// Compact max content width for confirmation and action-list sheets.
const double kAppActionSheetMaxWidth = 480.0;

/// Default max content width for modal dialogs on wide / unfolded screens.
const double kAppModalDialogMaxWidth = 520.0;

/// Resolves the default fold-safe [DisplayFeatureSubScreen.anchorPoint].
///
/// Anchors controls below a horizontal half-opened fold (tabletop) by setting
/// `dy = double.maxFinite` when [preferBottomOnHorizontalFold] is true; when
/// false, preserves [preferredAnchor.dy] or falls back to `0.0` (top pane,
/// clear of the soft keyboard in tabletop). Preserves [preferredAnchor.dx] (or
/// picks the trailing side for LTR/RTL) across vertical splits.
Offset resolveFoldSafeModalAnchor(
  BuildContext context, {
  Offset? preferredAnchor,
  bool preferBottomOnHorizontalFold = true,
}) {
  final direction = Directionality.maybeOf(context) ?? TextDirection.ltr;
  final defaultDx = direction == TextDirection.rtl ? 0.0 : double.maxFinite;
  final dx = preferredAnchor?.dx ?? defaultDx;
  final dy = preferBottomOnHorizontalFold
      ? double.maxFinite
      : (preferredAnchor?.dy ?? 0.0);
  return Offset(dx, dy);
}

/// Returns the live effective modal sub-screen rect in viewport coordinates for
/// the enclosing centralized modal route (`showAppDialog`,
/// `showAppModalBottomSheet`, `showAppGeneralDialog`).
///
/// Subscribes to posture, fold, and viewport changes while the modal stays
/// open. Falls back to the full viewport rect when called outside a
/// centralized modal route.
Rect appModalSubScreenOf(BuildContext context) {
  final scoped = _AppModalSubScreenScope.maybeOf(context);
  if (scoped != null) return scoped;
  return Offset.zero & MediaQuery.sizeOf(context);
}

/// Returns the effective modal sub-screen rect in viewport coordinates for
/// [anchorPoint] (resolving the default fold-safe anchor when omitted).
///
/// Accounts for both Flutter's [DisplayFeatureSubScreen] (tabletop, book
/// posture, physical hinge) and flat zero-width folds handled by
/// [_FlatFoldModalSubScreen].
Rect resolveAppModalSubScreen(
  BuildContext context, {
  Offset? anchorPoint,
  bool preferBottomOnHorizontalFold = true,
}) {
  final media = MediaQuery.of(context);
  final resolvedAnchor = resolveFoldSafeModalAnchor(
    context,
    preferredAnchor: anchorPoint,
    preferBottomOnHorizontalFold: preferBottomOnHorizontalFold,
  );
  return _resolveEffectiveModalSubScreen(media, resolvedAnchor);
}

/// Centralized fold-safe modal bottom sheet.
///
/// - Below a horizontal half-opened fold (tabletop): anchors in the bottom half
///   via [DisplayFeatureSubScreen.anchorPoint] so interactive controls stay
///   below the crease.
/// - On vertical folds (book posture, hinge, or flat unfolded Fold): stays
///   within one side pane rather than straddling the crease.
/// - On wide windows: caps sheet width via [constraints] / [maxWidth] so
///   controls never stretch full width, while preserving existing phone and
///   desktop behavior and Back/pop semantics.
Future<T?> showAppModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  String? barrierLabel,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  double? maxWidth = kAppModalSheetMaxWidth,
  Color? barrierColor,
  bool isScrollControlled = false,
  double scrollControlDisabledMaxHeightRatio = 9.0 / 16.0,
  bool useRootNavigator = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  bool useSafeArea = false,
  RouteSettings? routeSettings,
  AnimationController? transitionAnimationController,
  Offset? anchorPoint,
  bool preferBottomOnHorizontalFold = true,
  AnimationStyle? sheetAnimationStyle,
  bool? requestFocus,
}) {
  assert(debugCheckHasMediaQuery(context));
  assert(debugCheckHasMaterialLocalizations(context));

  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final localizations = MaterialLocalizations.of(context);
  final resolvedAnchor = resolveFoldSafeModalAnchor(
    context,
    preferredAnchor: anchorPoint,
    preferBottomOnHorizontalFold: preferBottomOnHorizontalFold,
  );
  final effectiveConstraints =
      constraints ??
      (maxWidth != null ? BoxConstraints(maxWidth: maxWidth) : null);

  return navigator.push<T>(
    _FoldSafeModalBottomSheetRoute<T>(
      builder: builder,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      isScrollControlled: isScrollControlled,
      scrollControlDisabledMaxHeightRatio: scrollControlDisabledMaxHeightRatio,
      barrierLabel: barrierLabel ?? localizations.scrimLabel,
      barrierOnTapHint: localizations.scrimOnTapHint(
        localizations.bottomSheetLabel,
      ),
      backgroundColor: backgroundColor,
      elevation: elevation,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: effectiveConstraints,
      isDismissible: isDismissible,
      modalBarrierColor:
          barrierColor ?? Theme.of(context).bottomSheetTheme.modalBarrierColor,
      enableDrag: enableDrag,
      showDragHandle: showDragHandle,
      settings: routeSettings,
      transitionAnimationController: transitionAnimationController,
      anchorPoint: resolvedAnchor,
      useSafeArea: useSafeArea,
      sheetAnimationStyle: sheetAnimationStyle,
      requestFocus: requestFocus,
    ),
  );
}

/// Centralized fold-safe Material dialog.
///
/// Anchors below a horizontal half-opened fold (tabletop), avoids straddling a
/// flat vertical fold on unfolded foldables, and caps wide dialog width while
/// preserving standard desktop/phone sizing and Back/pop behavior.
/// Set [allowKeyboardPaneFallback] for text-entry dialogs that may need a
/// larger pane to fit the editor and keyboard.
Future<T?> showAppDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  bool preferBottomOnHorizontalFold = true,
  bool allowKeyboardPaneFallback = false,
  double? maxWidth = kAppModalDialogMaxWidth,
  TraversalEdgeBehavior? traversalEdgeBehavior,
  bool fullscreenDialog = false,
  bool? requestFocus,
  AnimationStyle? animationStyle,
}) {
  assert(debugCheckHasMaterialLocalizations(context));

  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final themes = InheritedTheme.capture(from: context, to: navigator.context);
  final resolvedAnchor = resolveFoldSafeModalAnchor(
    context,
    preferredAnchor: anchorPoint,
    preferBottomOnHorizontalFold: preferBottomOnHorizontalFold,
  );
  final effectiveBarrierColor =
      barrierColor ??
      DialogTheme.of(context).barrierColor ??
      Theme.of(context).dialogTheme.barrierColor ??
      Colors.black54;

  Widget constrainedBuilder(BuildContext dialogContext) {
    final child = builder(dialogContext);
    if (maxWidth == null) return child;
    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }

  return navigator.push<T>(
    _FoldSafeDialogRoute<T>(
      context: context,
      builder: constrainedBuilder,
      barrierColor: effectiveBarrierColor,
      barrierDismissible: barrierDismissible,
      barrierLabel: barrierLabel,
      useSafeArea: useSafeArea,
      settings: routeSettings,
      themes: themes,
      anchorPoint: resolvedAnchor,
      allowKeyboardPaneFallback: allowKeyboardPaneFallback,
      traversalEdgeBehavior:
          traversalEdgeBehavior ?? TraversalEdgeBehavior.closedLoop,
      requestFocus: requestFocus,
      animationStyle: animationStyle,
      fullscreenDialog: fullscreenDialog,
    ),
  );
}

/// Centralized fold-safe general dialog (popovers, anchored menus).
///
/// Preserves custom transitions, barriers, and dismissal semantics while
/// anchoring below a horizontal half-opened fold and staying within one pane
/// across vertical folds.
Future<T?> showAppGeneralDialog<T extends Object?>({
  required BuildContext context,
  required RoutePageBuilder pageBuilder,
  bool barrierDismissible = false,
  String? barrierLabel,
  Color barrierColor = const Color(0x80000000),
  Duration transitionDuration = const Duration(milliseconds: 200),
  RouteTransitionsBuilder? transitionBuilder,
  bool useRootNavigator = true,
  bool fullscreenDialog = false,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  bool preferBottomOnHorizontalFold = true,
  bool? requestFocus,
}) {
  assert(!barrierDismissible || barrierLabel != null);
  final resolvedAnchor = resolveFoldSafeModalAnchor(
    context,
    preferredAnchor: anchorPoint,
    preferBottomOnHorizontalFold: preferBottomOnHorizontalFold,
  );
  return Navigator.of(context, rootNavigator: useRootNavigator).push<T>(
    _FoldSafeRawDialogRoute<T>(
      pageBuilder: pageBuilder,
      barrierDismissible: barrierDismissible,
      barrierLabel: barrierLabel,
      barrierColor: barrierColor,
      transitionDuration: transitionDuration,
      transitionBuilder: transitionBuilder,
      settings: routeSettings,
      anchorPoint: resolvedAnchor,
      requestFocus: requestFocus,
      fullscreenDialog: fullscreenDialog,
    ),
  );
}

/// What the user chose in [showAppConfirmChoiceDialog].
enum AppConfirmChoice { cancel, confirm, alternate }

/// The route result as a choice. Callers that pop the dialog themselves may
/// still pop `true` or `false`, as before the third button.
AppConfirmChoice _confirmChoiceOf(Object? result) => switch (result) {
  AppConfirmChoice choice => choice,
  true => AppConfirmChoice.confirm,
  _ => AppConfirmChoice.cancel,
};

/// Adaptive confirmation prompt. Returns `true` if the user accepted,
/// `false` (or `null`) on cancel/dismiss.
///
/// Mobile: modal bottom sheet (matches Material/iOS conventions for
/// destructive confirms on touch devices).
/// Desktop: standard dialog with Cancel/Confirm buttons.
///
/// When [palette] is supplied (e.g. from book-scoped surfaces in the reader),
/// the dialog draws strictly in that [ReaderPalette] rather than the app theme.
Future<bool> showAppConfirmDialog({
  required BuildContext context,
  required String title,
  required String message,
  String cancelLabel = 'Cancel',
  String confirmLabel = 'Confirm',
  bool destructive = false,
  ReaderPalette? palette,
  Offset? anchorPoint,
}) async =>
    await showAppConfirmChoiceDialog(
      context: context,
      title: title,
      message: message,
      cancelLabel: cancelLabel,
      confirmLabel: confirmLabel,
      destructive: destructive,
      palette: palette,
      anchorPoint: anchorPoint,
    ) ==
    AppConfirmChoice.confirm;

/// [showAppConfirmDialog] with an optional third button, [alternateLabel],
/// between Cancel and Confirm (on mobile, a full-width row above them).
/// Dismissing counts as [AppConfirmChoice.cancel].
Future<AppConfirmChoice> showAppConfirmChoiceDialog({
  required BuildContext context,
  required String title,
  required String message,
  String cancelLabel = 'Cancel',
  String confirmLabel = 'Confirm',
  String? alternateLabel,
  bool destructive = false,
  ReaderPalette? palette,
  Offset? anchorPoint,
  @visibleForTesting bool? mobileOverride,
}) async {
  final colors = palette != null
      ? readerColorsFromPalette(palette)
      : context.colors;
  final accent = destructive ? Colors.redAccent : colors.accent;
  final scopedTheme = palette != null
      ? buildReaderThemeData(palette, platform: Theme.of(context).platform)
      : null;

  Widget wrapScope(Widget child) =>
      scopedTheme != null ? Theme(data: scopedTheme, child: child) : child;

  Widget alternateButton(BuildContext route) => TextButton(
    key: const ValueKey<String>('app_confirm_alternate'),
    onPressed: () => Navigator.of(route).pop(AppConfirmChoice.alternate),
    child: Text(alternateLabel!, style: TextStyle(color: colors.accent)),
  );

  if (mobileOverride ?? isMobile) {
    final result = await showAppModalBottomSheet<Object>(
      context: context,
      backgroundColor: colors.canvas,
      isScrollControlled: true,
      maxWidth: kAppActionSheetMaxWidth,
      anchorPoint: anchorPoint,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        side: BorderSide(color: colors.hairline),
      ),
      builder: (sheet) => wrapScope(
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: colors.hairlineStrong,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Text(
                  title,
                  style: TextStyle(
                    color: colors.ink,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (message.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(message, style: TextStyle(color: colors.inkSoft)),
                ],
                const SizedBox(height: 20),
                if (alternateLabel != null) ...[
                  alternateButton(sheet),
                  const SizedBox(height: 4),
                ],
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        onPressed: () =>
                            Navigator.of(sheet).pop(AppConfirmChoice.cancel),
                        child: Text(
                          cancelLabel,
                          style: TextStyle(color: colors.inkSoft),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextButton(
                        onPressed: () =>
                            Navigator.of(sheet).pop(AppConfirmChoice.confirm),
                        child: Text(
                          confirmLabel,
                          style: TextStyle(color: accent),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return _confirmChoiceOf(result);
  }

  final result = await showAppDialog<Object>(
    context: context,
    anchorPoint: anchorPoint,
    maxWidth: kAppActionSheetMaxWidth,
    builder: (dialog) => wrapScope(
      AlertDialog(
        backgroundColor: colors.canvas,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: colors.hairline),
        ),
        title: Text(title, style: TextStyle(color: colors.ink, fontSize: 16)),
        content: message.isEmpty
            ? null
            : Text(message, style: TextStyle(color: colors.inkSoft)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(AppConfirmChoice.cancel),
            child: Text(cancelLabel, style: TextStyle(color: colors.inkSoft)),
          ),
          if (alternateLabel != null) alternateButton(dialog),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(AppConfirmChoice.confirm),
            child: Text(confirmLabel, style: TextStyle(color: accent)),
          ),
        ],
      ),
    ),
  );
  return _confirmChoiceOf(result);
}

class _FoldSafeModalBottomSheetRoute<T> extends ModalBottomSheetRoute<T> {
  _FoldSafeModalBottomSheetRoute({
    required super.builder,
    super.capturedThemes,
    super.barrierLabel,
    super.barrierOnTapHint,
    super.backgroundColor,
    super.elevation,
    super.shape,
    super.clipBehavior,
    super.constraints,
    super.modalBarrierColor,
    super.isDismissible = true,
    super.enableDrag = true,
    super.showDragHandle,
    required super.isScrollControlled,
    super.scrollControlDisabledMaxHeightRatio,
    super.settings,
    super.transitionAnimationController,
    super.anchorPoint,
    super.useSafeArea = false,
    super.sheetAnimationStyle,
    super.requestFocus,
  });

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _FlatFoldModalSubScreen(
      anchorPoint: anchorPoint,
      child: super.buildPage(context, animation, secondaryAnimation),
    );
  }
}

class _FoldSafeDialogRoute<T> extends DialogRoute<T> {
  final bool allowKeyboardPaneFallback;

  _FoldSafeDialogRoute({
    required super.context,
    required super.builder,
    required this.allowKeyboardPaneFallback,
    super.themes,
    super.barrierColor = Colors.black54,
    super.barrierDismissible = true,
    super.barrierLabel,
    super.useSafeArea = true,
    super.settings,
    super.anchorPoint,
    super.traversalEdgeBehavior,
    super.fullscreenDialog = false,
    super.requestFocus,
    super.animationStyle,
  });

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _FlatFoldModalSubScreen(
      anchorPoint: anchorPoint,
      allowKeyboardPaneFallback: allowKeyboardPaneFallback,
      child: super.buildPage(context, animation, secondaryAnimation),
    );
  }
}

class _FoldSafeRawDialogRoute<T> extends RawDialogRoute<T> {
  _FoldSafeRawDialogRoute({
    required super.pageBuilder,
    super.barrierDismissible = true,
    super.barrierColor = const Color(0x80000000),
    super.barrierLabel,
    super.transitionDuration = const Duration(milliseconds: 200),
    super.transitionBuilder,
    super.settings,
    super.requestFocus,
    super.anchorPoint,
    super.traversalEdgeBehavior,
    super.fullscreenDialog = false,
  });

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _FlatFoldModalSubScreen(
      anchorPoint: anchorPoint,
      child: super.buildPage(context, animation, secondaryAnimation),
    );
  }
}

class _AppModalSubScreenScope extends InheritedWidget {
  final Rect? subScreen;

  const _AppModalSubScreenScope({
    required this.subScreen,
    required super.child,
  });

  static Rect? maybeOf(BuildContext context) {
    return context
        .dependOnInheritedWidgetOfExactType<_AppModalSubScreenScope>()
        ?.subScreen;
  }

  @override
  bool updateShouldNotify(_AppModalSubScreenScope oldWidget) =>
      subScreen != oldWidget.subScreen;
}

/// Handles flat zero-width folds and allows opted-in text-entry dialogs to
/// choose a viable alternate pane on half-opened folds or physical hinges.
class _FlatFoldModalSubScreen extends StatelessWidget {
  final Offset? anchorPoint;
  final bool allowKeyboardPaneFallback;
  final Widget child;

  const _FlatFoldModalSubScreen({
    required this.anchorPoint,
    this.allowKeyboardPaneFallback = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.maybeOf(context);
    final resolvedAnchor = media == null
        ? anchorPoint
        : (anchorPoint ??
              resolveFoldSafeModalAnchor(
                context,
                preferBottomOnHorizontalFold: true,
              ));
    final overridePane = (media == null || media.displayFeatures.isEmpty)
        ? null
        : _resolveOverrideModalSubScreen(
            media,
            resolvedAnchor!,
            allowKeyboardPaneFallback: allowKeyboardPaneFallback,
          );
    final effectiveSubScreen = media == null
        ? null
        : (overridePane ??
              _resolveEffectiveModalSubScreen(media, resolvedAnchor!));
    final padding = (overridePane == null || media == null)
        ? EdgeInsets.zero
        : EdgeInsets.only(
            left: math.max(0.0, overridePane.left),
            top: math.max(0.0, overridePane.top),
            right: math.max(0.0, media.size.width - overridePane.right),
            bottom: math.max(0.0, media.size.height - overridePane.bottom),
          );
    final mediaData = media == null
        ? null
        : (overridePane == null
              ? media
              : media.removeDisplayFeatures(overridePane));

    // Always return the same wrapper shape so Flutter does not remount
    // stateful descendants (preserving typed text, focus, and scroll) when
    // fold state or keyboard insets change while a modal is open.
    return _AppModalSubScreenScope(
      subScreen: effectiveSubScreen,
      child: Padding(
        padding: padding,
        child: mediaData == null
            ? child
            : MediaQuery(data: mediaData, child: child),
      ),
    );
  }
}

const double _kMinModalPaneWidth = 300.0;
const double _kMinModalPaneHeight = 320.0;

double _usableSubScreenHeight(MediaQueryData media, Rect pane) {
  final bottomInset = math.max(
    0.0,
    media.viewInsets.bottom - (media.size.height - pane.bottom),
  );
  return math.max(0.0, pane.height - bottomInset);
}

double _usableSubScreenWidth(MediaQueryData media, Rect pane) {
  final leftInset = math.max(0.0, media.viewInsets.left - pane.left);
  final rightInset = math.max(
    0.0,
    media.viewInsets.right - (media.size.width - pane.right),
  );
  return math.max(0.0, pane.width - leftInset - rightInset);
}

bool _isViableModalPane(
  MediaQueryData media,
  Rect pane, {
  double minWidth = _kMinModalPaneWidth,
  double minHeight = _kMinModalPaneHeight,
}) {
  return _usableSubScreenWidth(media, pane) >= minWidth &&
      _usableSubScreenHeight(media, pane) >= minHeight;
}

/// Picks a viable fold-safe sub-screen from [panes] for [anchorPoint].
///
/// Keeps the closest pane to [anchorPoint] whenever it has enough usable width
/// and height after accounting for [MediaQueryData.viewInsets] (such as the
/// soft keyboard). Otherwise falls back to the closest viable alternate pane,
/// or the pane with the largest usable space if none meets both minimums.
Rect _selectModalSubScreen(
  MediaQueryData media,
  List<Rect> panes,
  Offset anchorPoint, {
  double minWidth = _kMinModalPaneWidth,
  double minHeight = _kMinModalPaneHeight,
}) {
  final preferred = _closestRectToPoint(panes, anchorPoint);
  if (_isViableModalPane(
    media,
    preferred,
    minWidth: minWidth,
    minHeight: minHeight,
  )) {
    return preferred;
  }

  final eligible = [
    for (final pane in panes)
      if (_isViableModalPane(
        media,
        pane,
        minWidth: minWidth,
        minHeight: minHeight,
      ))
        pane,
  ];
  if (eligible.isNotEmpty) {
    return _closestRectToPoint(eligible, anchorPoint);
  }

  var best = preferred;
  var bestMinDim = math.min(
    _usableSubScreenWidth(media, best),
    _usableSubScreenHeight(media, best),
  );
  var bestArea =
      _usableSubScreenWidth(media, best) * _usableSubScreenHeight(media, best);
  var bestDist = _distanceToRect(anchorPoint, best);

  for (final pane in panes) {
    final w = _usableSubScreenWidth(media, pane);
    final h = _usableSubScreenHeight(media, pane);
    final minDim = math.min(w, h);
    final area = w * h;
    final dist = _distanceToRect(anchorPoint, pane);
    final isBetter =
        minDim > bestMinDim + 0.5 ||
        ((minDim - bestMinDim).abs() <= 0.5 && area > bestArea + 0.5) ||
        ((minDim - bestMinDim).abs() <= 0.5 &&
            (area - bestArea).abs() <= 0.5 &&
            dist < bestDist);
    if (isBetter) {
      best = pane;
      bestMinDim = minDim;
      bestArea = area;
      bestDist = dist;
    }
  }
  return best;
}

Rect? _resolveOverrideModalSubScreen(
  MediaQueryData media,
  Offset anchorPoint, {
  required bool allowKeyboardPaneFallback,
  double minVerticalPaneWidth = _kMinModalPaneWidth,
  double minHorizontalPaneHeight = _kMinModalPaneHeight,
}) {
  final full = Offset.zero & media.size;
  final capped = _capPointToSize(anchorPoint, media.size);
  final frameworkScreens = DisplayFeatureSubScreen.subScreensInBounds(
    full,
    DisplayFeatureSubScreen.avoidBounds(media),
  ).toList();
  if (frameworkScreens.length > 1) {
    if (!allowKeyboardPaneFallback) return null;
    final frameworkDefault = _closestRectToPoint(frameworkScreens, capped);
    final selected = _selectModalSubScreen(
      media,
      frameworkScreens,
      capped,
      minWidth: minVerticalPaneWidth,
      minHeight: minHorizontalPaneHeight,
    );
    // Let DisplayFeatureSubScreen handle it directly when the preferred pane
    // already fits; otherwise override with the viable fold-safe alternate.
    return selected == frameworkDefault ? null : selected;
  }

  return _resolveFlatFoldModalSubScreen(
    media,
    capped,
    minVerticalPaneWidth: minVerticalPaneWidth,
    minHorizontalPaneHeight: minHorizontalPaneHeight,
  );
}

Rect? _resolveFlatFoldModalSubScreen(
  MediaQueryData media,
  Offset anchorPoint, {
  double minVerticalPaneWidth = _kMinModalPaneWidth,
  double minHorizontalPaneHeight = _kMinModalPaneHeight,
}) {
  final metrics = WindowMetrics.resolve(
    size: media.size,
    displayFeatures: media.displayFeatures,
  );
  if (!metrics.hasFolds) return null;

  final capped = _capPointToSize(anchorPoint, media.size);
  if (metrics.hasVerticalFold) {
    final panes = [
      for (final span in metrics.horizontalPanes)
        Rect.fromLTRB(span.start, 0, span.end, media.size.height),
    ];
    if (panes.length > 1) {
      final eligible = [
        for (final pane in panes)
          if (_usableSubScreenWidth(media, pane) >= minVerticalPaneWidth) pane,
      ];
      if (eligible.isNotEmpty) {
        return _closestRectToPoint(eligible, capped);
      }
    }
  }
  if (metrics.hasHorizontalFold) {
    final panes = [
      for (final span in metrics.verticalPanes)
        Rect.fromLTRB(0, span.start, media.size.width, span.end),
    ];
    if (panes.length > 1) {
      final eligible = [
        for (final pane in panes)
          if (_usableSubScreenHeight(media, pane) >= minHorizontalPaneHeight)
            pane,
      ];
      if (eligible.isNotEmpty) {
        return _closestRectToPoint(eligible, capped);
      }
    }
  }
  return null;
}

Rect _resolveEffectiveModalSubScreen(MediaQueryData media, Offset anchorPoint) {
  final full = Offset.zero & media.size;
  final capped = _capPointToSize(anchorPoint, media.size);
  final frameworkScreens = DisplayFeatureSubScreen.subScreensInBounds(
    full,
    DisplayFeatureSubScreen.avoidBounds(media),
  ).toList();
  if (frameworkScreens.length > 1) {
    return _closestRectToPoint(frameworkScreens, capped);
  }
  return _resolveFlatFoldModalSubScreen(media, capped) ?? full;
}

Offset _capPointToSize(Offset point, Size size) {
  return Offset(
    point.dx.clamp(0.0, math.max(0.0, size.width)).toDouble(),
    point.dy.clamp(0.0, math.max(0.0, size.height)).toDouble(),
  );
}

Rect _closestRectToPoint(List<Rect> rects, Offset point) {
  var best = rects.first;
  var bestDist = _distanceToRect(point, best);
  for (var i = 1; i < rects.length; i++) {
    final dist = _distanceToRect(point, rects[i]);
    if (dist < bestDist) {
      best = rects[i];
      bestDist = dist;
    }
  }
  return best;
}

double _distanceToRect(Offset point, Rect rect) {
  final dx = point.dx < rect.left
      ? rect.left - point.dx
      : (point.dx > rect.right ? point.dx - rect.right : 0.0);
  final dy = point.dy < rect.top
      ? rect.top - point.dy
      : (point.dy > rect.bottom ? point.dy - rect.bottom : 0.0);
  return math.sqrt(dx * dx + dy * dy);
}
