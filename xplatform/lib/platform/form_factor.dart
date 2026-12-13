import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show listEquals, visibleForTesting;
import 'package:flutter/widgets.dart';

enum FormFactor { mobile, desktop }

/// Lets a test run desktop-only code as a phone or tablet, or the reverse.
@visibleForTesting
FormFactor? debugFormFactorOverride;

FormFactor get currentFormFactor {
  final override = debugFormFactorOverride;
  if (override != null) return override;
  if (Platform.isAndroid || Platform.isIOS) return FormFactor.mobile;
  return FormFactor.desktop;
}

bool get isMobile => currentFormFactor == FormFactor.mobile;
bool get isDesktop => currentFormFactor == FormFactor.desktop;

/// Window width size classes: compact (< 600), medium (600..839), expanded (>= 840).
enum WindowWidthClass {
  compact,
  medium,
  expanded;

  bool get isAtLeastMedium => index >= WindowWidthClass.medium.index;
  bool get isAtLeastExpanded => index >= WindowWidthClass.expanded.index;
}

/// Window height size classes: compact (< 480), medium (480..899), expanded (>= 900).
enum WindowHeightClass { compact, medium, expanded }

WindowWidthClass windowWidthClassFor(double width) {
  if (width < 600.0) return WindowWidthClass.compact;
  if (width < 840.0) return WindowWidthClass.medium;
  return WindowWidthClass.expanded;
}

WindowHeightClass windowHeightClassFor(double height) {
  if (height < 480.0) return WindowHeightClass.compact;
  if (height < 900.0) return WindowHeightClass.medium;
  return WindowHeightClass.expanded;
}

enum FoldOrientation { vertical, horizontal }

enum FoldPosture { flat, halfOpened, unknown }

enum DevicePosture { normal, flat, book, tabletop }

/// One fold-free 1D span `[start, end]` along an axis.
@immutable
class FoldFreeSpan {
  final double start;
  final double end;

  const FoldFreeSpan({required this.start, required this.end});

  double get length => math.max(0.0, end - start);
  double get center => (start + end) / 2.0;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FoldFreeSpan && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);
}

/// Validated fold or hinge splitting a window or local pane (cutouts excluded).
@immutable
class FoldFeature {
  final Rect bounds;
  final ui.DisplayFeatureType type;
  final FoldOrientation orientation;
  final FoldPosture posture;

  const FoldFeature({
    required this.bounds,
    required this.type,
    required this.orientation,
    required this.posture,
  });

  bool get isHinge => type == ui.DisplayFeatureType.hinge;
  bool get isVertical => orientation == FoldOrientation.vertical;
  bool get isHorizontal => orientation == FoldOrientation.horizontal;
  bool get isFlat => posture == FoldPosture.flat;
  bool get isHalfOpened => posture == FoldPosture.halfOpened;
  bool get isSeparating => isHinge || isHalfOpened;

  double get thickness => isVertical ? bounds.width : bounds.height;
  double get start => isVertical ? bounds.left : bounds.top;
  double get end => isVertical ? bounds.right : bounds.bottom;
  double get center => (start + end) / 2.0;

  /// Projects [bounds] into a descendant box at [localOrigin] with [localSize],
  /// returning `null` if the fold does not split that box.
  FoldFeature? toLocal({required Offset localOrigin, required Size localSize}) {
    if (localSize.width <= 0 || localSize.height <= 0) return null;
    final shifted = bounds.shift(-localOrigin);
    if (isVertical) {
      if (shifted.left <= 0 || shifted.right >= localSize.width) return null;
      if (shifted.bottom <= 0 || shifted.top >= localSize.height) return null;
      final top = shifted.top.clamp(0.0, localSize.height).toDouble();
      final bottom = shifted.bottom.clamp(0.0, localSize.height).toDouble();
      if (bottom <= top) return null;
      return FoldFeature(
        bounds: Rect.fromLTRB(shifted.left, top, shifted.right, bottom),
        type: type,
        orientation: orientation,
        posture: posture,
      );
    }
    if (shifted.top <= 0 || shifted.bottom >= localSize.height) return null;
    if (shifted.right <= 0 || shifted.left >= localSize.width) return null;
    final left = shifted.left.clamp(0.0, localSize.width).toDouble();
    final right = shifted.right.clamp(0.0, localSize.width).toDouble();
    if (right <= left) return null;
    return FoldFeature(
      bounds: Rect.fromLTRB(left, shifted.top, right, shifted.bottom),
      type: type,
      orientation: orientation,
      posture: posture,
    );
  }

  /// Parses [feature] against [windowSize], ignoring cutouts, unknown types,
  /// edge-aligned features, and degenerate bounds. Accepts zero-width creases.
  static FoldFeature? tryFromDisplayFeature(
    ui.DisplayFeature feature, {
    required Size windowSize,
  }) {
    if (feature.type != ui.DisplayFeatureType.fold &&
        feature.type != ui.DisplayFeatureType.hinge) {
      return null;
    }
    if (windowSize.width <= 0 || windowSize.height <= 0) return null;
    final b = feature.bounds;
    if (!b.left.isFinite ||
        !b.top.isFinite ||
        !b.right.isFinite ||
        !b.bottom.isFinite ||
        b.right < b.left ||
        b.bottom < b.top ||
        b.width == b.height) {
      return null;
    }

    final FoldOrientation orientation;
    final Rect clampedBounds;
    if (b.height > b.width) {
      if (b.left <= 0 ||
          b.right >= windowSize.width ||
          b.bottom <= 0 ||
          b.top >= windowSize.height) {
        return null;
      }
      final top = b.top.clamp(0.0, windowSize.height).toDouble();
      final bottom = b.bottom.clamp(0.0, windowSize.height).toDouble();
      if (bottom <= top) return null;
      orientation = FoldOrientation.vertical;
      clampedBounds = Rect.fromLTRB(b.left, top, b.right, bottom);
    } else {
      if (b.top <= 0 ||
          b.bottom >= windowSize.height ||
          b.right <= 0 ||
          b.left >= windowSize.width) {
        return null;
      }
      final left = b.left.clamp(0.0, windowSize.width).toDouble();
      final right = b.right.clamp(0.0, windowSize.width).toDouble();
      if (right <= left) return null;
      orientation = FoldOrientation.horizontal;
      clampedBounds = Rect.fromLTRB(left, b.top, right, b.bottom);
    }

    final posture = switch (feature.state) {
      ui.DisplayFeatureState.postureFlat => FoldPosture.flat,
      ui.DisplayFeatureState.postureHalfOpened => FoldPosture.halfOpened,
      ui.DisplayFeatureState.unknown => FoldPosture.unknown,
    };
    return FoldFeature(
      bounds: clampedBounds,
      type: feature.type,
      orientation: orientation,
      posture: posture,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FoldFeature &&
          other.bounds == bounds &&
          other.type == type &&
          other.orientation == orientation &&
          other.posture == posture;

  @override
  int get hashCode => Object.hash(bounds, type, orientation, posture);
}

List<FoldFeature> projectFoldsToLocal(
  List<FoldFeature> folds, {
  required Offset localOrigin,
  required Size localSize,
}) {
  if (folds.isEmpty) return const [];
  return [
    for (final f in folds)
      ?f.toLocal(localOrigin: localOrigin, localSize: localSize),
  ];
}

/// Computes sorted fold-free spans within `[0, totalExtent]` across [folds].
List<FoldFreeSpan> computeFoldFreeSpans(
  double totalExtent,
  List<FoldFeature> folds,
) {
  if (totalExtent <= 0) return const [];
  if (folds.isEmpty) return [FoldFreeSpan(start: 0.0, end: totalExtent)];
  final sorted = [...folds]..sort((a, b) => a.start.compareTo(b.start));
  final spans = <FoldFreeSpan>[];
  var cursor = 0.0;
  for (final fold in sorted) {
    final s = fold.start.clamp(0.0, totalExtent).toDouble();
    final e = fold.end.clamp(s, totalExtent).toDouble();
    if (s > cursor) spans.add(FoldFreeSpan(start: cursor, end: s));
    if (e > cursor) cursor = e;
  }
  if (cursor < totalExtent) {
    spans.add(FoldFreeSpan(start: cursor, end: totalExtent));
  }
  return spans;
}

/// Window size classes and validated fold/hinge features from [MediaQuery].
@immutable
class WindowMetrics {
  final Size size;
  final WindowWidthClass widthClass;
  final WindowHeightClass heightClass;
  final List<FoldFeature> folds;

  const WindowMetrics({
    required this.size,
    required this.widthClass,
    required this.heightClass,
    required this.folds,
  });

  factory WindowMetrics.resolve({
    required Size size,
    required List<ui.DisplayFeature> displayFeatures,
  }) {
    final folds = <FoldFeature>[
      for (final feature in displayFeatures)
        ?FoldFeature.tryFromDisplayFeature(feature, windowSize: size),
    ]..sort((a, b) {
        final cmp = a.start.compareTo(b.start);
        return cmp != 0 ? cmp : a.end.compareTo(b.end);
      });
    return WindowMetrics(
      size: size,
      widthClass: windowWidthClassFor(size.width),
      heightClass: windowHeightClassFor(size.height),
      folds: List<FoldFeature>.unmodifiable(folds),
    );
  }

  factory WindowMetrics.of(BuildContext context) => WindowMetrics.resolve(
        size: MediaQuery.sizeOf(context),
        displayFeatures: MediaQuery.displayFeaturesOf(context),
      );

  List<FoldFeature> get verticalFolds => [
        for (final f in folds)
          if (f.isVertical) f,
      ];

  List<FoldFeature> get horizontalFolds => [
        for (final f in folds)
          if (f.isHorizontal) f,
      ];

  bool get hasFolds => folds.isNotEmpty;
  bool get hasVerticalFold => folds.any((f) => f.isVertical);
  bool get hasHorizontalFold => folds.any((f) => f.isHorizontal);

  bool get isCompactWidth => widthClass == WindowWidthClass.compact;
  bool get isCompactHeight => heightClass == WindowHeightClass.compact;
  bool get isCoverOrSmallScreen => isCompactWidth && isCompactHeight;
  bool get supportsSideBySide => widthClass.isAtLeastMedium && !isCompactHeight;

  /// First half-opened horizontal fold (tabletop) or occluding horizontal hinge.
  FoldFeature? get tabletopFold {
    for (final f in folds) {
      if (f.isHorizontal && f.isHalfOpened) return f;
    }
    for (final f in folds) {
      if (f.isHorizontal && f.isHinge) return f;
    }
    return null;
  }

  /// First half-opened vertical fold (book posture).
  FoldFeature? get bookFold {
    for (final f in folds) {
      if (f.isVertical && f.isHalfOpened) return f;
    }
    return null;
  }

  /// Half-opened vertical fold if present, else the vertical fold closest to center.
  FoldFeature? get primaryVerticalFold {
    final bf = bookFold;
    if (bf != null) return bf;
    FoldFeature? best;
    var bestDist = double.infinity;
    final midX = size.width / 2.0;
    for (final f in folds) {
      if (!f.isVertical) continue;
      final dist = (f.center - midX).abs();
      if (dist < bestDist) {
        bestDist = dist;
        best = f;
      }
    }
    return best;
  }

  DevicePosture get posture {
    if (tabletopFold != null && tabletopFold!.isHalfOpened) {
      return DevicePosture.tabletop;
    }
    if (bookFold != null) return DevicePosture.book;
    if (folds.isNotEmpty) return DevicePosture.flat;
    return DevicePosture.normal;
  }

  bool get isTabletop => tabletopFold != null;
  bool get isBookPosture => bookFold != null;

  List<FoldFreeSpan> get horizontalPanes =>
      computeFoldFreeSpans(size.width, verticalFolds);
  List<FoldFreeSpan> get verticalPanes =>
      computeFoldFreeSpans(size.height, horizontalFolds);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WindowMetrics &&
          other.size == size &&
          other.widthClass == widthClass &&
          other.heightClass == heightClass &&
          listEquals(other.folds, folds);

  @override
  int get hashCode =>
      Object.hash(size, widthClass, heightClass, Object.hashAll(folds));
}

/// A [LayoutBuilder] that also supplies its measured global origin in logical
/// viewport coordinates with the route at rest.
///
/// On the first layout pass before a render box has been positioned, it uses
/// [fallbackOrigin] (defaulting to [Offset.zero]). It measures the origin
/// post-frame and keeps that geometry through route transitions.
class ViewportOriginLayoutBuilder extends StatefulWidget {
  final Offset Function(BuildContext context, BoxConstraints constraints)?
  fallbackOrigin;
  final Widget Function(
    BuildContext context,
    BoxConstraints constraints,
    Offset localOrigin,
  )
  builder;

  const ViewportOriginLayoutBuilder({
    super.key,
    this.fallbackOrigin,
    required this.builder,
  });

  @override
  State<ViewportOriginLayoutBuilder> createState() =>
      _ViewportOriginLayoutBuilderState();
}

class _ViewportOriginLayoutBuilderState
    extends State<ViewportOriginLayoutBuilder> {
  ModalRoute<Object?>? _route;
  ValueNotifier<bool>? _userGestureInProgress;
  Offset? _measuredOrigin;
  bool _measureScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == _route) return;

    _removeRouteListeners();
    _route = route;
    _measuredOrigin = null;
    _route?.animation?.addStatusListener(_onRouteAnimationStatusChanged);
    _route?.secondaryAnimation?.addStatusListener(
      _onRouteAnimationStatusChanged,
    );
    _userGestureInProgress = route?.navigator?.userGestureInProgressNotifier;
    _userGestureInProgress?.addListener(_onUserGestureChanged);
  }

  void _removeRouteListeners() {
    _route?.animation?.removeStatusListener(_onRouteAnimationStatusChanged);
    _route?.secondaryAnimation?.removeStatusListener(
      _onRouteAnimationStatusChanged,
    );
    _userGestureInProgress?.removeListener(_onUserGestureChanged);
  }

  @override
  void dispose() {
    _removeRouteListeners();
    super.dispose();
  }

  void _onRouteAnimationStatusChanged(AnimationStatus status) {
    if (!status.isAnimating) _scheduleMeasure();
  }

  void _onUserGestureChanged() {
    if (_userGestureInProgress?.value == false) _scheduleMeasure();
  }

  void _scheduleMeasure() {
    if (_measureScheduled) return;
    _measureScheduled = true;
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) {
      _measureScheduled = false;
      // localToGlobal includes route paint transforms while a page enters,
      // sits behind a covering page, or follows a back gesture.
      if (!mounted ||
          _route?.animation?.isCompleted == false ||
          _route?.secondaryAnimation?.isDismissed == false ||
          _userGestureInProgress?.value == true) {
        return;
      }
      final ro = context.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize || !ro.attached) return;
      final origin = ro.localToGlobal(Offset.zero);
      if (!origin.isFinite) return;
      if (_measuredOrigin == null ||
          (origin.dx - _measuredOrigin!.dx).abs() > 0.5 ||
          (origin.dy - _measuredOrigin!.dy).abs() > 0.5) {
        setState(() => _measuredOrigin = origin);
      }
    });
    binding.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) {
    _scheduleMeasure();
    return LayoutBuilder(
      builder: (layoutContext, constraints) {
        _scheduleMeasure();
        final origin =
            _measuredOrigin ??
            widget.fallbackOrigin?.call(layoutContext, constraints) ??
            Offset.zero;
        return widget.builder(layoutContext, constraints, origin);
      },
    );
  }
}
