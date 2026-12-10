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

  if (isMobile) {
    final result = await showAppModalBottomSheet<bool>(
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
                const SizedBox(height: 8),
                Text(message, style: TextStyle(color: colors.inkSoft)),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: TextButton(
                        onPressed: () => Navigator.of(sheet).pop(false),
                        child: Text(
                          cancelLabel,
                          style: TextStyle(color: colors.inkSoft),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextButton(
                        onPressed: () => Navigator.of(sheet).pop(true),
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
    return result == true;
  }

  final result = await showAppDialog<bool>(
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
        content: Text(message, style: TextStyle(color: colors.inkSoft)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(false),
            child: Text(cancelLabel, style: TextStyle(color: colors.inkSoft)),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialog).pop(true),
            child: Text(confirmLabel, style: TextStyle(color: accent)),
          ),
        ],
      ),
    ),
  );
  return result == true;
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
  _FoldSafeDialogRoute({
    required super.context,
    required super.builder,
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

/// Constrains a modal page to a single pane when a flat zero-width fold is
/// present (which Flutter's [DisplayFeatureSubScreen] does not split
/// automatically).
///
/// When no flat fold is present, or when [DisplayFeatureSubScreen] already
/// splits the screen (tabletop, book posture, physical hinge), this widget is a
/// pass-through.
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

class _FlatFoldModalSubScreen extends StatelessWidget {
  final Offset? anchorPoint;
  final Widget child;

  const _FlatFoldModalSubScreen({
    required this.anchorPoint,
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
    final flatPane = (media == null || media.displayFeatures.isEmpty)
        ? null
        : _resolveFlatFoldModalSubScreen(media, resolvedAnchor!);
    final effectiveSubScreen = media == null
        ? null
        : (flatPane ??
              _resolveEffectiveModalSubScreen(media, resolvedAnchor!));
    final padding = (flatPane == null || media == null)
        ? EdgeInsets.zero
        : EdgeInsets.only(
            left: math.max(0.0, flatPane.left),
            top: math.max(0.0, flatPane.top),
            right: math.max(0.0, media.size.width - flatPane.right),
            bottom: math.max(0.0, media.size.height - flatPane.bottom),
          );
    final mediaData = media == null
        ? null
        : (flatPane == null ? media : media.removeDisplayFeatures(flatPane));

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

Rect? _resolveFlatFoldModalSubScreen(
  MediaQueryData media,
  Offset anchorPoint, {
  double minVerticalPaneWidth = 300.0,
  double minHorizontalPaneHeight = 360.0,
}) {
  final full = Offset.zero & media.size;
  final frameworkScreens = DisplayFeatureSubScreen.subScreensInBounds(
    full,
    DisplayFeatureSubScreen.avoidBounds(media),
  ).toList();
  // Let DisplayFeatureSubScreen handle half-opened folds and physical hinges.
  if (frameworkScreens.length > 1) return null;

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
          if (pane.width >= minVerticalPaneWidth) pane,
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
          if (pane.height -
                  math.max(
                    0.0,
                    media.viewInsets.bottom - (media.size.height - pane.bottom),
                  ) >=
              minHorizontalPaneHeight)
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
