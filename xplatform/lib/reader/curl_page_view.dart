import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_shaders/flutter_shaders.dart';

import 'page_turn_mode.dart';
import 'reader_layout.dart' show alignSpreadAnchor;

/// Explicit horizontal leaf placement for spread mode in [CurlPageView]-local
/// coordinates. Supports unequal leaf widths and physical fold/hinge gaps
/// without placing either leaf across the fold.
@immutable
class CurlSpreadGeometry {
  const CurlSpreadGeometry({
    required this.leftStart,
    required this.leftWidth,
    required this.rightStart,
    required this.rightWidth,
  });

  final double leftStart;
  final double leftWidth;
  final double rightStart;
  final double rightWidth;

  double get leftEnd => leftStart + leftWidth;
  double get rightEnd => rightStart + rightWidth;

  Rect rectForSide(LeafSide side, double height) {
    switch (side) {
      case LeafSide.left:
        return Rect.fromLTWH(leftStart, 0, leftWidth, height);
      case LeafSide.right:
        return Rect.fromLTWH(rightStart, 0, rightWidth, height);
      case LeafSide.single:
        return Rect.fromLTWH(0, 0, rightEnd, height);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CurlSpreadGeometry &&
          other.leftStart == leftStart &&
          other.leftWidth == leftWidth &&
          other.rightStart == rightStart &&
          other.rightWidth == rightWidth;

  @override
  int get hashCode =>
      Object.hash(leftStart, leftWidth, rightStart, rightWidth);
}

// Velocity threshold (logical px/s) that lets a quick flick commit or cancel
// a drag even before crossing [CurlPageView.commitThreshold].
const double _kFlingVelocity = 300.0;

// Cap synchronous snapshot rasterization on high-DPR Android screens at 2.0x
// to bound single-page curl capture cost.
const double _kAndroidSnapshotMaxPixelRatio = 2.0;

/// Computes the snapshot rasterization pixel ratio for [devicePixelRatio].
/// High-DPR Android devices are capped at 2.0x to bound single-page curl
/// capture cost; desktop uses full DPR.
@visibleForTesting
double snapshotPixelRatioFor(
  double devicePixelRatio, {
  required bool isAndroid,
}) {
  if (isAndroid) {
    return devicePixelRatio.clamp(1.0, _kAndroidSnapshotMaxPixelRatio);
  }
  return devicePixelRatio;
}

/// Direction of a page-turn gesture.
enum CurlDirection {
  /// Right→left turn that reveals the next page. Triggered by a leftward drag.
  forward,

  /// Left→right turn that reveals the previous page. Triggered by a rightward
  /// drag.
  backward,
}

/// Slot a leaf occupies in the viewport. In spread mode the inner edge
/// is the spine; the host uses this to drop padding and the inner
/// corner rounding so the two cards meet flush.
enum LeafSide { single, left, right }

class LeafSideScope extends InheritedWidget {
  const LeafSideScope({super.key, required this.side, required super.child});
  final LeafSide side;
  static LeafSide of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<LeafSideScope>()?.side ??
      LeafSide.single;
  @override
  bool updateShouldNotify(LeafSideScope oldWidget) => side != oldWidget.side;
}

/// External handle for [CurlPageView]. Mirrors enough of `PageController`
/// that the reader uses it as a drop-in replacement.
///
/// Page semantics: `controller.page` is the global page index, **always**.
/// In spread mode the displayed pair is `(p, p+1)` where `p` is rounded
/// down to the nearest even number — so advancing the page means `+2`,
/// not `+1`.
class CurlPageController extends ChangeNotifier {
  CurlPageController({int initialPage = 0}) : _page = initialPage;

  int _page;
  _CurlPageViewState? _attached;

  int get page => _page;
  bool get hasClients => _attached != null;
  bool get isUserInteracting => _attached?._isUserInteracting ?? false;

  /// Whether a drag or animated turn is still moving the displayed leaves.
  bool get isTurning => _attached?._isTurning ?? false;

  /// Logical current page, or the committed destination of an in-flight turn.
  /// Keyboard and rapid-turn callers can step from this index so consecutive
  /// turns chain smoothly instead of re-targeting the same page.
  int get effectivePage => _attached?._effectiveCurrentPage ?? _page;

  /// Snap to [page] immediately without playing a page-turn transition.
  void jumpToPage(int page) {
    _page = page;
    _attached?._snapTo(page);
    notifyListeners();
  }

  /// Synchronize [page] and clear any stale curl/slide transient state without
  /// triggering `setState` on the attached [CurlPageView]. Safe to call during
  /// a parent `LayoutBuilder` pass or inside a parent `setState` that is
  /// already rebuilding [CurlPageView] with a new `pageCount` / geometry.
  void resetToPageSilently(int page) {
    _page = page;
    _attached?._resetTransientState();
  }

  /// Transition to [page] using the active [PageTurnMode] (curl, slide, or
  /// instant snap for [PageTurnMode.none]).
  ///
  /// Pass [fromUser] = `true` for manual user-triggered turns (edge taps,
  /// keyboard navigation, fast flicks) so [isUserInteracting] stays true while
  /// the transition is in flight.
  Future<void> animateToPage(int page, {bool fromUser = false}) async {
    final state = _attached;
    if (state == null) {
      _page = page;
      notifyListeners();
      return;
    }
    await state._animateTo(page, fromUser: fromUser);
  }
}

/// Horizontal pager supporting three [PageTurnMode] transitions across taps,
/// keyboard navigation, drags, and programmatic [CurlPageController.animateToPage]:
/// - [PageTurnMode.curl]: GLSL cylindrical paper curl (single) or rigid
///   spine-hinged leaf rotation (spread).
/// - [PageTurnMode.slide]: horizontal page slide that tracks the finger 1:1
///   and settles smoothly without snapshots or shaders.
/// - [PageTurnMode.none]: instant page change on tap, keyboard, programmatic
///   turn, or drag past threshold/flick.
class CurlPageView extends StatefulWidget {
  const CurlPageView({
    super.key,
    required this.controller,
    required this.pageCount,
    required this.pageBuilder,
    this.onPageChanged,
    this.onMiddleTap,
    this.onUserTurnInteraction,
    this.spread = false,
    this.spreadGutter,
    this.spreadGeometry,
    this.spreadParity = 0,
    this.commitThreshold = 0.35,
    this.commitDuration = const Duration(milliseconds: 360),
    this.slideDuration = const Duration(milliseconds: 260),
    this.springBackDuration = const Duration(milliseconds: 240),
    this.edgeTapFraction = 0.25,
    this.pageTurnMode = PageTurnMode.curl,
    this.swipeEnabled = true,
    this.pageInsets = EdgeInsets.zero,
  });

  final CurlPageController controller;

  /// Total number of *individual* pages in the document. In spread mode
  /// the view pairs them: page `2k` on the left, `2k+1` on the right.
  final int pageCount;

  /// Builds a single page given its global index.
  final IndexedWidgetBuilder pageBuilder;

  /// Called when the *displayed* page changes. Receives the new global
  /// page index (left page in spread mode).
  final ValueChanged<int>? onPageChanged;

  /// Tap outside the edge-flip zones; the host wires this to chrome toggle.
  final VoidCallback? onMiddleTap;

  /// Fired when the user starts a manual page turn (horizontal drag, edge
  /// tap, or valid `fromUser: true` turn such as keyboard navigation). Middle
  /// taps do not trigger this callback.
  final VoidCallback? onUserTurnInteraction;

  /// Fraction of viewport width on each side that flips a page on tap.
  final double edgeTapFraction;

  /// Transition style for taps, drags, keyboard navigation, and
  /// `controller.animateToPage`.
  final PageTurnMode pageTurnMode;

  /// When false, horizontal drag never turns pages — turns happen only via
  /// edge taps, keyboard, or `controller.animateToPage`. Lets desktop users
  /// drag-select text without fighting the page gesture.
  final bool swipeEnabled;

  /// Leaf-bounds to card-bounds insets. The shader uses these so the
  /// curling rectangle matches the resting card.
  final EdgeInsets pageInsets;

  /// Two-page layout. When `false`, displays one page at a time.
  final bool spread;

  /// Optional separator widget shown between the two pages in spread mode.
  final Widget? spreadGutter;

  /// Optional explicit horizontal bounds for the left and right spread leaves
  /// (e.g. split at an off-center fold or thick hinge). When `null`, leaves
  /// split symmetrically at half the viewport width.
  final CurlSpreadGeometry? spreadGeometry;

  /// Anchor parity in spread mode (`0` for `(0,1),(2,3)...`; `1` for
  /// `(1,2),(3,4)...` when unfolding places an even page on the right leaf).
  final int spreadParity;

  /// Drag travel as a fraction of the page width that the user must cross
  /// before release commits to the next/previous page (unless flicked).
  final double commitThreshold;

  /// Duration of the curl commit animation.
  final Duration commitDuration;

  /// Duration of the slide settle / programmatic slide animation.
  final Duration slideDuration;

  /// Duration of the snap-back animation when a drag is released without
  /// committing.
  final Duration springBackDuration;

  @override
  State<CurlPageView> createState() => _CurlPageViewState();
}

class _CurlPageViewState extends State<CurlPageView>
    with TickerProviderStateMixin {
  late final AnimationController _anim;
  int _transitionToken = 0;
  CurlDirection? _activeDirection;
  int? _targetPage;

  // Touch position in viewport coordinates.
  double _originX = 0;
  double _originY = 0;
  double _pointerX = 0;
  double _pointerY = 0;

  // Slide horizontal translation in viewport coordinates, driven via
  // ValueNotifier so drag moves and animation ticks move only Transform layers
  // without rebuilding page subtrees.
  final ValueNotifier<double> _slideOffsetNotifier = ValueNotifier<double>(0.0);
  double? _slideAnimFrom;
  double? _slideAnimTo;

  // Flipping leaf's intrinsic dimensions (half the viewport in spread
  // mode, full in single mode).
  double _leafWidth = 1;
  double _leafHeight = 1;

  // Total viewport width seen by the GestureDetector.
  double _viewportWidth = 1;

  Offset? _animFrom;
  Offset? _animTo;
  bool _isDragging = false;
  bool _isProgrammatic = false;
  bool _userTurnAnimating = false;
  bool _commitPending = false;
  bool _dragLocked = false;

  bool get _isUserInteracting =>
      _isDragging || _userTurnAnimating || _dragLocked;

  bool get _isTurning => _isUserInteracting || _isProgrammatic;

  int get _effectiveCurrentPage =>
      (_commitPending && _targetPage != null) ? _targetPage! : _currentPage;

  // Front of the flipping leaf, captured once on curl start so the
  // shader doesn't re-rasterise the page tree every frame.
  ui.Image? _flippingSnapshot;
  final GlobalKey _flippingKey = GlobalKey();

  // Back of the flipping leaf (spread mode only — holds the incoming opposite
  // page of the next/previous spread).
  ui.Image? _backSnapshot;
  final GlobalKey _backKey = GlobalKey();

  // Per-page RepaintBoundary keys, kept around so a page's layer stays
  // cached when it moves between the static and flipping slots.
  final Map<int, GlobalKey> _pageBoundaryKeys = {};

  @override
  void initState() {
    super.initState();
    _anim = AnimationController(vsync: this)..addListener(_onAnimTick);
    widget.controller._attached = this;
  }

  @override
  void didUpdateWidget(covariant CurlPageView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      if (old.controller._attached == this) {
        old.controller._attached = null;
      }
      widget.controller._attached = this;
      _resetTransientState();
    }
    if (old.pageTurnMode != widget.pageTurnMode ||
        old.spread != widget.spread ||
        old.spreadGeometry != widget.spreadGeometry ||
        old.spreadParity != widget.spreadParity ||
        (old.swipeEnabled && !widget.swipeEnabled && _isDragging)) {
      _resetTransientState();
    }
  }

  @override
  void dispose() {
    _transitionToken++;
    _anim.dispose();
    _slideOffsetNotifier.dispose();
    _disposeSnapshot();
    if (widget.controller._attached == this) {
      widget.controller._attached = null;
    }
    super.dispose();
  }

  // --- Page index helpers -------------------------------------------------

  int get _step => widget.spread ? 2 : 1;

  int _alignPage(int page) =>
      widget.spread ? alignSpreadAnchor(page, widget.spreadParity) : page;

  int get _currentPage => _alignPage(widget.controller._page);

  bool _hasPage(int idx) => idx >= 0 && idx < widget.pageCount;

  int _adjacentTarget(CurlDirection dir) {
    if (dir == CurlDirection.forward) {
      return _currentPage + _step;
    }
    final raw = _currentPage - _step;
    if (widget.spread && _currentPage > 0 && raw < 0) {
      return 0;
    }
    return raw;
  }

  bool _canTurn(CurlDirection dir) {
    final target = _adjacentTarget(dir);
    return target != _currentPage && _hasPage(target);
  }

  /// Page revealed underneath the curling leaf — i.e. what the bottom
  /// layer should show on the flipping side.
  int? get _revealedPage {
    final dir = _activeDirection;
    if (dir == null) return null;
    final target = _targetPage ?? _adjacentTarget(dir);
    if (widget.spread) {
      // Forward: right page (2k+1) flips away -> new right page (target + 1).
      // Backward: left page (2k) flips away -> new left page (target).
      return dir == CurlDirection.forward ? target + 1 : target;
    }
    return target;
  }

  GlobalKey _boundaryKeyFor(int idx) =>
      _pageBoundaryKeys.putIfAbsent(idx, GlobalKey.new);

  // Page printed on the back of the flipping leaf. Needed in spread mode
  // where the back face reveals the opposite half of the target spread.
  // Single-page mode uses parchment `backColor` so it avoids both a second
  // synchronous snapshot on Android and showing a duplicate copy of the
  // incoming page on the back of the curling leaf.
  int? get _backOfLeafPage {
    if (!widget.spread) return null;
    final dir = _activeDirection;
    if (dir == null) return null;
    final target = _targetPage ?? _adjacentTarget(dir);
    return dir == CurlDirection.forward ? target : target + 1;
  }

  // --- Snapshot management ------------------------------------------------

  double _snapshotPixelRatio() => snapshotPixelRatioFor(
        MediaQuery.of(context).devicePixelRatio,
        isAndroid: Platform.isAndroid,
      );

  ui.Image? _captureBoundary(GlobalKey key) {
    final boundary =
        key.currentContext?.findRenderObject() as RenderRepaintBoundary?;
    if (boundary == null) return null;
    try {
      return boundary.toImageSync(pixelRatio: _snapshotPixelRatio());
    } catch (_) {
      return null;
    }
  }

  void _captureFlippingSnapshot() {
    _disposeSnapshot();
    _flippingSnapshot = _captureBoundary(_flippingKey);
    if (widget.spread) {
      _backSnapshot = _captureBoundary(_backKey);
    }
  }

  void _disposeSnapshot() {
    _flippingSnapshot?.dispose();
    _flippingSnapshot = null;
    _backSnapshot?.dispose();
    _backSnapshot = null;
  }

  void _resetTransientState({bool bumpToken = true}) {
    if (bumpToken) _transitionToken++;
    _anim.stop();
    _activeDirection = null;
    _targetPage = null;
    _isDragging = false;
    _isProgrammatic = false;
    _userTurnAnimating = false;
    _commitPending = false;
    _dragLocked = false;
    _animFrom = null;
    _animTo = null;
    _slideOffsetNotifier.value = 0;
    _slideAnimFrom = null;
    _slideAnimTo = null;
    _disposeSnapshot();
  }

  void _commitInFlightTurn() {
    final committed = _targetPage;
    if (!_commitPending || committed == null) return;
    _commitPending = false;
    if (widget.controller._page != committed) {
      widget.controller._page = committed;
      widget.onPageChanged?.call(committed);
    }
  }

  // --- Controller plumbing ------------------------------------------------

  void _snapTo(int page) {
    _resetTransientState();
    _pointerX = _originX;
    _pointerY = _originY;
    if (mounted) setState(() {});
  }

  Future<void> _animateTo(
    int target, {
    bool fromUser = false,
    bool notifyUserInteraction = true,
  }) async {
    if (target < 0 || target >= widget.pageCount) return;
    // Protect active drags, drag settles, and user-initiated turns from late
    // programmatic follow calls (e.g. read-along).
    if (!fromUser && _isUserInteracting) return;

    final landed = _alignPage(target);
    if (_commitPending && _targetPage == landed) {
      if (fromUser && !_userTurnAnimating) {
        _userTurnAnimating = true;
        if (notifyUserInteraction) {
          widget.onUserTurnInteraction?.call();
        }
      }
      return;
    }

    // Returning to the in-flight turn's origin reverses or springs back
    // directly without committing or recording the intermediate page.
    if (_activeDirection != null &&
        _targetPage != null &&
        landed == _currentPage) {
      if (!_commitPending && !_isDragging) {
        if (fromUser && !_userTurnAnimating) {
          _userTurnAnimating = true;
          if (notifyUserInteraction) {
            widget.onUserTurnInteraction?.call();
          }
        }
        return;
      }
      if (fromUser && notifyUserInteraction) {
        widget.onUserTurnInteraction?.call();
      }
      final token = ++_transitionToken;
      _anim.stop();
      _isDragging = false;
      _dragLocked = false;
      _commitPending = false;
      _isProgrammatic = true;
      _userTurnAnimating = fromUser;

      if (widget.pageTurnMode == PageTurnMode.slide) {
        final completed = await _tweenSlideTo(0.0, widget.springBackDuration);
        if (!completed || !mounted || token != _transitionToken) return;
        setState(() {
          _resetTransientState(bumpToken: false);
        });
        return;
      }

      if (widget.pageTurnMode == PageTurnMode.curl &&
          _flippingSnapshot != null) {
        final completed = await _tweenPointerTo(
          Offset(_originX, _originY),
          widget.springBackDuration,
        );
        if (!completed || !mounted || token != _transitionToken) return;
        setState(() {
          _pointerX = _originX;
          _pointerY = _originY;
          _resetTransientState(bumpToken: false);
        });
        return;
      }

      _resetTransientState(bumpToken: false);
      if (mounted) setState(() {});
      return;
    }

    // Commit any already-decided in-flight turn so rapid taps, keyboard turns,
    // or superseding turns progress smoothly from the committed page instead
    // of snapping back to the previous page.
    _commitInFlightTurn();

    final current = _currentPage;
    if (landed == current) {
      if (_activeDirection != null || _dragLocked || _isProgrammatic) {
        _resetTransientState();
        if (mounted) setState(() {});
      }
      return;
    }

    if (fromUser && notifyUserInteraction) {
      widget.onUserTurnInteraction?.call();
    }

    _resetTransientState();

    if (widget.pageTurnMode == PageTurnMode.none) {
      setState(() {
        widget.controller._page = landed;
      });
      widget.onPageChanged?.call(landed);
      return;
    }

    final dir =
        landed > current ? CurlDirection.forward : CurlDirection.backward;
    final token = _transitionToken;
    _isProgrammatic = true;
    _userTurnAnimating = fromUser;
    _commitPending = true;
    _activeDirection = dir;
    _targetPage = landed;

    if (widget.pageTurnMode == PageTurnMode.slide) {
      _slideOffsetNotifier.value = 0;
      setState(() {});
      final dest =
          dir == CurlDirection.forward ? -_viewportWidth : _viewportWidth;
      final completed = await _tweenSlideTo(dest, widget.slideDuration);
      if (!completed || !mounted || token != _transitionToken) return;
      setState(() {
        widget.controller._page = landed;
        _resetTransientState(bumpToken: false);
      });
      widget.onPageChanged?.call(landed);
      return;
    }

    // PageTurnMode.curl
    setState(() {
      _originX = _originForDir(dir);
      _originY = _cardRect().center.dy;
      _pointerX = _originX;
      _pointerY = _originY;
    });
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || token != _transitionToken) return;
    _captureFlippingSnapshot();
    final destX = _commitDestForDir(dir);
    final completed = await _tweenPointerTo(
      Offset(destX, _originY),
      widget.commitDuration,
    );
    if (!completed || !mounted || token != _transitionToken) return;
    setState(() {
      widget.controller._page = landed;
      _pointerX = _originX;
      _pointerY = _originY;
      _resetTransientState(bumpToken: false);
    });
    widget.onPageChanged?.call(landed);
  }

  // Leading edge x of the flipping leaf.
  double _originForDir(CurlDirection dir) =>
      dir == CurlDirection.forward ? _cardRect().right : _cardRect().left;

  /// Destination x for a full curl commit.
  ///
  /// Spread mode (`page_curl_card.frag`) maps `progress = dx / pageW` across
  /// `[0, 2]`, while single-page paper curl (`page_curl_paper.frag`) finishes
  /// rolling completely off the opposite edge once `dragLen > pageW + r`
  /// (`r = 0.06 * pageW`).
  double _commitDestForDir(CurlDirection dir) {
    final pageW = _cardRect().width;
    final travel = widget.spread ? 2.0 * pageW : 1.15 * pageW;
    return dir == CurlDirection.forward ? _originX - travel : _originX + travel;
  }

  // Insets adjusted per side. The spine edge gets zero inset in spread
  // mode so the two cards meet flush.
  EdgeInsets _effectivePageInsets(LeafSide side) {
    final p = widget.pageInsets;
    switch (side) {
      case LeafSide.single:
        return p;
      case LeafSide.left:
        return EdgeInsets.fromLTRB(p.left, p.top, 0, p.bottom);
      case LeafSide.right:
        return EdgeInsets.fromLTRB(0, p.top, p.right, p.bottom);
    }
  }

  Rect _leafRectForSide(LeafSide side) {
    if (!widget.spread || side == LeafSide.single) {
      return Rect.fromLTWH(0, 0, _viewportWidth, _leafHeight);
    }
    final geo = widget.spreadGeometry;
    if (geo != null) {
      return geo.rectForSide(side, _leafHeight);
    }
    return side == LeafSide.right
        ? Rect.fromLTWH(_leafWidth, 0, _viewportWidth - _leafWidth, _leafHeight)
        : Rect.fromLTWH(0, 0, _leafWidth, _leafHeight);
  }

  // Card rect for a leaf at [side] in viewport coords.
  Rect _cardRectForSide(LeafSide side) {
    final p = _effectivePageInsets(side);
    final leaf = _leafRectForSide(side);
    return Rect.fromLTRB(
      leaf.left + p.left,
      p.top,
      leaf.right - p.right,
      leaf.bottom - p.bottom,
    );
  }

  // Side of the currently-flipping leaf. Single mode is always single.
  LeafSide _flippingSide() {
    if (!widget.spread) return LeafSide.single;
    return _activeDirection == CurlDirection.forward
        ? LeafSide.right
        : LeafSide.left;
  }

  // Card rect of the flipping leaf; feeds the shader's container uniform.
  Rect _cardRect() => _cardRectForSide(_flippingSide());

  bool _shouldCommit({
    required double signedDx,
    required double referenceWidth,
    required double signedVelocity,
  }) {
    final width = referenceWidth.clamp(1.0, double.infinity);
    final fraction = signedDx / width;
    if (signedVelocity <= -_kFlingVelocity) return false;
    if (signedVelocity >= _kFlingVelocity && signedDx >= 0) return true;
    return fraction >= widget.commitThreshold;
  }

  // --- Drag handling ------------------------------------------------------

  void _onDragStart(DragStartDetails d) {
    final hadInFlight = _activeDirection != null ||
        _dragLocked ||
        _isProgrammatic ||
        _commitPending;
    _commitInFlightTurn();
    _resetTransientState();
    _isDragging = true;
    widget.onUserTurnInteraction?.call();
    _pointerX = d.localPosition.dx;
    _pointerY = d.localPosition.dy;
    _originX = _pointerX;
    _originY = _pointerY;
    if (hadInFlight || widget.pageTurnMode == PageTurnMode.curl) {
      setState(() {});
    }
  }

  void _onDragUpdate(DragUpdateDetails d) {
    if (_dragLocked || !_isDragging) return;
    final rawX = d.localPosition.dx;
    _pointerY = d.localPosition.dy;

    switch (widget.pageTurnMode) {
      case PageTurnMode.none:
        _pointerX = rawX;
        return;

      case PageTurnMode.slide:
        _pointerX = rawX;
        final rawDx = _pointerX - _originX;
        CurlDirection? nextDir;
        int? nextTarget;
        double nextOffset = 0;
        if (rawDx < 0) {
          if (_canTurn(CurlDirection.forward)) {
            nextDir = CurlDirection.forward;
            nextTarget = _adjacentTarget(CurlDirection.forward);
            nextOffset = rawDx.clamp(-_viewportWidth, 0.0);
          }
        } else if (rawDx > 0) {
          if (_canTurn(CurlDirection.backward)) {
            nextDir = CurlDirection.backward;
            nextTarget = _adjacentTarget(CurlDirection.backward);
            nextOffset = rawDx.clamp(0.0, _viewportWidth);
          }
        }
        final layoutChanged =
            nextDir != _activeDirection || nextTarget != _targetPage;
        _activeDirection = nextDir;
        _targetPage = nextTarget;
        _slideOffsetNotifier.value = nextOffset;
        if (layoutChanged) {
          setState(() {});
        }
        return;

      case PageTurnMode.curl:
        if (_activeDirection == null) {
          if (rawX < _originX - 4 && _canTurn(CurlDirection.forward)) {
            _activeDirection = CurlDirection.forward;
            _targetPage = _adjacentTarget(CurlDirection.forward);
          } else if (rawX > _originX + 4 && _canTurn(CurlDirection.backward)) {
            _activeDirection = CurlDirection.backward;
            _targetPage = _adjacentTarget(CurlDirection.backward);
          }
          if (_activeDirection != null) {
            final token = _transitionToken;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted ||
                  token != _transitionToken ||
                  _activeDirection == null ||
                  _flippingSnapshot != null) {
                return;
              }
              _captureFlippingSnapshot();
              setState(() {});
            });
          }
        }
        // Keep pointer monotonic in the locked curl direction so crossing back
        // over the touch origin cannot invert the fold axis.
        if (_activeDirection == CurlDirection.forward) {
          _pointerX = rawX.clamp(0.0, _originX);
        } else if (_activeDirection == CurlDirection.backward) {
          _pointerX = rawX.clamp(_originX, _viewportWidth);
        } else {
          _pointerX = rawX.clamp(0.0, _viewportWidth);
        }
        setState(() {});
        return;
    }
  }

  void _onDragCancel() {
    if (!_isDragging) return;
    _resetTransientState();
    _pointerX = _originX;
    _pointerY = _originY;
    if (mounted) setState(() {});
  }

  void _onTapUp(TapUpDetails d) {
    if (_isDragging) return;
    final x = d.localPosition.dx;
    final edge = _viewportWidth * widget.edgeTapFraction;
    final base = _effectiveCurrentPage;
    if (x < edge) {
      final rawTarget = base - _step;
      final target = (widget.spread && base > 0 && rawTarget < 0) ? 0 : rawTarget;
      if (target != base && _hasPage(target)) {
        _animateTo(target, fromUser: true);
        return;
      }
    } else if (x > _viewportWidth - edge) {
      final target = base + _step;
      if (_hasPage(target)) {
        _animateTo(target, fromUser: true);
        return;
      }
    }
    if (!_dragLocked) {
      widget.onMiddleTap?.call();
    }
  }

  void _onDragEnd(DragEndDetails d) {
    if (!_isDragging) return;
    _isDragging = false;
    final velocity = d.primaryVelocity ?? 0.0;

    switch (widget.pageTurnMode) {
      case PageTurnMode.none:
        final delta = _pointerX - _originX;
        CurlDirection? dir;
        if (delta < 0 || (delta == 0 && velocity < 0)) {
          dir = CurlDirection.forward;
        } else if (delta > 0 || (delta == 0 && velocity > 0)) {
          dir = CurlDirection.backward;
        }
        _pointerX = _originX;
        _pointerY = _originY;
        if (dir == null || !_canTurn(dir)) return;
        final signedDx = dir == CurlDirection.forward ? -delta : delta;
        final signedVelocity =
            dir == CurlDirection.forward ? -velocity : velocity;
        if (_shouldCommit(
          signedDx: signedDx,
          referenceWidth: _cardRect().width,
          signedVelocity: signedVelocity,
        )) {
          final target = _adjacentTarget(dir);
          setState(() {
            widget.controller._page = target;
          });
          widget.onPageChanged?.call(target);
        }
        return;

      case PageTurnMode.slide:
        var dir = _activeDirection;
        var layoutChanged = false;
        if (dir == null && velocity.abs() >= _kFlingVelocity) {
          final flickDir =
              velocity < 0 ? CurlDirection.forward : CurlDirection.backward;
          if (_canTurn(flickDir)) {
            dir = flickDir;
            _activeDirection = dir;
            _targetPage = _adjacentTarget(dir);
            layoutChanged = true;
          }
        }
        if (dir == null) {
          _resetTransientState();
          setState(() {});
          return;
        }
        final target = _targetPage ?? _adjacentTarget(dir);
        final currentOffset = _slideOffsetNotifier.value;
        final signedDx =
            dir == CurlDirection.forward ? -currentOffset : currentOffset;
        final signedVelocity =
            dir == CurlDirection.forward ? -velocity : velocity;
        final commit = _hasPage(target) &&
            _shouldCommit(
              signedDx: signedDx,
              referenceWidth: _cardRect().width,
              signedVelocity: signedVelocity,
            );
        final token = _transitionToken;
        _dragLocked = true;
        _commitPending = commit;
        if (layoutChanged) {
          setState(() {});
        }
        if (commit) {
          final dest =
              dir == CurlDirection.forward ? -_viewportWidth : _viewportWidth;
          _tweenSlideTo(dest, widget.slideDuration).then((completed) {
            if (!completed || !mounted || token != _transitionToken) return;
            setState(() {
              widget.controller._page = target;
              _resetTransientState(bumpToken: false);
            });
            widget.onPageChanged?.call(target);
          });
        } else {
          _tweenSlideTo(0.0, widget.springBackDuration).then((completed) {
            if (!completed || !mounted || token != _transitionToken) return;
            setState(() {
              _resetTransientState(bumpToken: false);
            });
          });
        }
        return;

      case PageTurnMode.curl:
        final dir = _activeDirection;
        if (dir == null) {
          if (velocity.abs() >= _kFlingVelocity) {
            final flickDir =
                velocity < 0 ? CurlDirection.forward : CurlDirection.backward;
            if (_canTurn(flickDir)) {
              unawaited(
                _animateTo(
                  _adjacentTarget(flickDir),
                  fromUser: true,
                  notifyUserInteraction: false,
                ),
              );
              return;
            }
          }
          _resetTransientState();
          setState(() {});
          return;
        }
        final target = _targetPage ?? _adjacentTarget(dir);
        final signedDx = dir == CurlDirection.forward
            ? (_originX - _pointerX)
            : (_pointerX - _originX);
        final signedVelocity =
            dir == CurlDirection.forward ? -velocity : velocity;
        final commit = _hasPage(target) &&
            _shouldCommit(
              signedDx: signedDx,
              referenceWidth: _cardRect().width,
              signedVelocity: signedVelocity,
            );
        final token = _transitionToken;
        _dragLocked = true;
        _commitPending = commit;
        if (commit) {
          unawaited(
            _finishCurlDragCommit(dir: dir, target: target, token: token),
          );
        } else {
          _tweenPointerTo(
            Offset(_originX, _originY),
            widget.springBackDuration,
          ).then((completed) {
            if (!completed || !mounted || token != _transitionToken) return;
            setState(() {
              _pointerX = _originX;
              _pointerY = _originY;
              _resetTransientState(bumpToken: false);
            });
          });
        }
        return;
    }
  }

  // --- Animation plumbing -------------------------------------------------

  Future<void> _finishCurlDragCommit({
    required CurlDirection dir,
    required int target,
    required int token,
  }) async {
    // In spread mode `_flippingKey` and `_backKey` only land on the active
    // leaf after a rebuild with `_activeDirection` set. Wait for endOfFrame
    // when no snapshot is ready yet so fast flicks don't capture the wrong
    // leaf or miss `_backSnapshot`, while avoiding a duplicate capture if the
    // queued post-frame callback already ran.
    if (_flippingSnapshot == null) {
      if (mounted) setState(() {});
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || token != _transitionToken) return;
      if (_flippingSnapshot == null) {
        _captureFlippingSnapshot();
        if (mounted) setState(() {});
      }
    }
    final destX = _commitDestForDir(dir);
    final completed = await _tweenPointerTo(
      Offset(destX, _originY),
      widget.commitDuration,
    );
    if (!completed || !mounted || token != _transitionToken) return;
    setState(() {
      widget.controller._page = target;
      _pointerX = _originX;
      _pointerY = _originY;
      _resetTransientState(bumpToken: false);
    });
    widget.onPageChanged?.call(target);
  }

  Future<bool> _tweenPointerTo(Offset dest, Duration duration) async {
    _slideAnimFrom = null;
    _slideAnimTo = null;
    _animFrom = Offset(_pointerX, _pointerY);
    _animTo = dest;
    _anim.duration = duration;
    try {
      await _anim.forward(from: 0).orCancel;
      return true;
    } on TickerCanceled {
      return false;
    }
  }

  Future<bool> _tweenSlideTo(double dest, Duration duration) async {
    _animFrom = null;
    _animTo = null;
    _slideAnimFrom = _slideOffsetNotifier.value;
    _slideAnimTo = dest;
    _anim.duration = duration;
    try {
      await _anim.forward(from: 0).orCancel;
      return true;
    } on TickerCanceled {
      return false;
    }
  }

  void _onAnimTick() {
    final slideFrom = _slideAnimFrom;
    final slideTo = _slideAnimTo;
    if (slideFrom != null && slideTo != null) {
      final t = Curves.easeOutCubic.transform(_anim.value);
      _slideOffsetNotifier.value = slideFrom + (slideTo - slideFrom) * t;
      return;
    }
    final from = _animFrom;
    final to = _animTo;
    if (from == null || to == null) return;
    final t = Curves.easeOut.transform(_anim.value);
    _pointerX = from.dx + (to.dx - from.dx) * t;
    _pointerY = from.dy + (to.dy - from.dy) * t;
    if (mounted) setState(() {});
  }

  // --- Build --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final dir = _activeDirection;
    final snapshot = _flippingSnapshot;
    final brightness = Theme.of(context).brightness;
    final backColor = brightness == Brightness.dark
        ? const Color.fromARGB(255, 27, 24, 21)
        : const Color.fromARGB(255, 244, 239, 230);

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewportWidth = constraints.maxWidth;
        final viewportHeight = constraints.maxHeight;
        _viewportWidth = viewportWidth;
        _leafWidth = widget.spread ? viewportWidth / 2 : viewportWidth;
        _leafHeight = viewportHeight;

        final List<Widget> stackChildren;
        switch (widget.pageTurnMode) {
          case PageTurnMode.none:
            stackChildren = _buildBaseLayout();
          case PageTurnMode.slide:
            stackChildren = _buildSlideLayers(dir);
          case PageTurnMode.curl:
            stackChildren = [
              // Hidden back-leaf goes BEHIND the base layout so the
              // static / flipping card covers it visually. It still
              // paints (so its RepaintBoundary captures), which we need
              // for the spread curl shader's back-face sampler.
              ..._buildHiddenBackLeafLayer(),
              ..._buildBaseLayout(),
              ..._buildRevealLayer(dir),
              if (dir != null && snapshot != null)
                _buildCurlLayer(
                  dir: dir,
                  snapshot: snapshot,
                  backSnapshot: _backSnapshot,
                  backColor: backColor,
                ),
            ];
        }

        return Listener(
          onPointerCancel: widget.swipeEnabled ? (_) => _onDragCancel() : null,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            dragStartBehavior: DragStartBehavior.down,
            onHorizontalDragStart: widget.swipeEnabled ? _onDragStart : null,
            onHorizontalDragUpdate: widget.swipeEnabled ? _onDragUpdate : null,
            onHorizontalDragEnd: widget.swipeEnabled ? _onDragEnd : null,
            onHorizontalDragCancel: widget.swipeEnabled ? _onDragCancel : null,
            onTapUp: _onTapUp,
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.hardEdge,
              children: stackChildren,
            ),
          ),
        );
      },
    );
  }

  List<Widget> _buildSlideLayers(CurlDirection? dir) {
    final currentAnchor = _currentPage;
    final incomingAnchor = (dir != null &&
            _targetPage != null &&
            _targetPage != currentAnchor &&
            _hasPage(_targetPage!))
        ? _targetPage!
        : null;

    Widget buildSlot(
      int anchor,
      double baseOffset, {
      required bool interactive,
    }) {
      return Positioned.fill(
        key: ValueKey('slide-slot-$anchor'),
        child: IgnorePointer(
          ignoring: !interactive,
          child: ValueListenableBuilder<double>(
            valueListenable: _slideOffsetNotifier,
            child: _buildSlideSpread(anchor),
            builder: (_, offset, child) => Transform.translate(
              offset: Offset(offset + baseOffset, 0),
              child: child,
            ),
          ),
        ),
      );
    }

    return [
      buildSlot(currentAnchor, 0.0, interactive: true),
      if (incomingAnchor != null)
        buildSlot(
          incomingAnchor,
          dir == CurlDirection.forward ? _viewportWidth : -_viewportWidth,
          interactive: false,
        ),
    ];
  }

  Widget _buildSlideSpread(int baseIdx) {
    if (!widget.spread) {
      return _buildIndexedCard(baseIdx, LeafSide.single);
    }
    final leftIdx = _alignPage(baseIdx);
    final rightIdx = leftIdx + 1;
    final leftRect = _leafRectForSide(LeafSide.left);
    final rightRect = _leafRectForSide(LeafSide.right);
    return Stack(
      fit: StackFit.expand,
      children: [
        Positioned.fromRect(
          key: ValueKey('slide-leaf-$leftIdx'),
          rect: leftRect,
          child: _hasPage(leftIdx)
              ? _buildIndexedCard(leftIdx, LeafSide.left)
              : const SizedBox.shrink(),
        ),
        Positioned.fromRect(
          key: ValueKey('slide-leaf-$rightIdx'),
          rect: rightRect,
          child: _hasPage(rightIdx)
              ? _buildIndexedCard(rightIdx, LeafSide.right)
              : const SizedBox.shrink(),
        ),
      ],
    );
  }

  Widget _buildIndexedCard(int idx, LeafSide side) {
    final insets = _effectivePageInsets(side);
    Widget card = RepaintBoundary(
      key: ValueKey('page-card-$idx'),
      child: LeafSideScope(
        side: side,
        child: Builder(builder: (ctx) => widget.pageBuilder(ctx, idx)),
      ),
    );
    if (insets != EdgeInsets.zero) {
      card = Padding(padding: insets, child: card);
    }
    return _clipShadowToSide(card, side);
  }

  Widget _buildUnkeyedCard(int idx, LeafSide side) {
    final insets = _effectivePageInsets(side);
    Widget card = RepaintBoundary(
      child: LeafSideScope(
        side: side,
        child: Builder(builder: (ctx) => widget.pageBuilder(ctx, idx)),
      ),
    );
    if (insets != EdgeInsets.zero) {
      card = Padding(padding: insets, child: card);
    }
    return _clipShadowToSide(card, side);
  }

  /// The page content at rest. In spread mode that's two side-by-side
  /// pages; in single mode just one. In curl mode these stay in the tree
  /// during a turn (the *static* side keeps showing uninterrupted, the
  /// *flipping* side gets covered by the curl layer). Non-curl modes key
  /// leaves stably by index so direction changes never churn widgets.
  List<Widget> _buildBaseLayout() {
    final page = widget.controller._page;
    final dir = _activeDirection;

    if (widget.pageTurnMode != PageTurnMode.curl) {
      if (!widget.spread) {
        return [
          Positioned.fill(
            key: ValueKey('page-slot-$page'),
            child: _buildIndexedCard(page, LeafSide.single),
          ),
        ];
      }
      final leftIdx = _alignPage(page);
      final rightIdx = leftIdx + 1;
      final leftRect = _leafRectForSide(LeafSide.left);
      final rightRect = _leafRectForSide(LeafSide.right);
      return [
        Positioned.fromRect(
          key: ValueKey('page-slot-$leftIdx'),
          rect: leftRect,
          child: _hasPage(leftIdx)
              ? _buildIndexedCard(leftIdx, LeafSide.left)
              : const SizedBox.shrink(),
        ),
        Positioned.fromRect(
          key: ValueKey('page-slot-$rightIdx'),
          rect: rightRect,
          child: _hasPage(rightIdx)
              ? _buildIndexedCard(rightIdx, LeafSide.right)
              : const SizedBox.shrink(),
        ),
      ];
    }

    if (!widget.spread) {
      return [
        Positioned.fill(
          child: _hostedPage(
            page,
            key: _flippingKey,
            captureKey: _boundaryKeyFor(page),
          ),
        ),
      ];
    }

    final leftIdx = _alignPage(page);
    final rightIdx = leftIdx + 1;

    final isBackward = dir == CurlDirection.backward;
    final flippingIdx = isBackward ? leftIdx : rightIdx;
    final staticIdx = isBackward ? rightIdx : leftIdx;
    final flippingSide = isBackward ? LeafSide.left : LeafSide.right;
    final staticSide = isBackward ? LeafSide.right : LeafSide.left;

    return [
      Positioned.fromRect(
        rect: _leafRectForSide(staticSide),
        child: _hasPage(staticIdx)
            ? _hostedPage(
                staticIdx,
                key: ValueKey('static-$staticIdx'),
                captureKey: _boundaryKeyFor(staticIdx),
                side: staticSide,
              )
            : const SizedBox.shrink(),
      ),
      Positioned.fromRect(
        rect: _leafRectForSide(flippingSide),
        child: _hasPage(flippingIdx)
            ? _hostedPage(
                flippingIdx,
                key: _flippingKey,
                captureKey: _boundaryKeyFor(flippingIdx),
                side: flippingSide,
              )
            : const SizedBox.shrink(),
      ),
    ];
  }

  // Two nested RepaintBoundaries per leaf: an inner one keyed by page
  // index (so the layer stays cached when the page moves between slots)
  // and an outer one keyed by role (_flippingKey / "static-N") so the
  // gesture code can grab "whatever's currently flipping". Side insets
  // are applied as outer Padding so the boundaries tightly bound the
  // card -- the snapshot then matches the shader's container rect.
  Widget _hostedPage(
    int idx, {
    required Key key,
    required GlobalKey captureKey,
    LeafSide side = LeafSide.single,
  }) {
    final boundaries = RepaintBoundary(
      key: key,
      child: RepaintBoundary(
        key: captureKey,
        child: LeafSideScope(
          side: side,
          // The Builder is here so pageBuilder's BuildContext is BELOW
          // the LeafSideScope; without it LeafSideScope.of() can't find
          // the scope.
          child: Builder(builder: (ctx) => widget.pageBuilder(ctx, idx)),
        ),
      ),
    );
    final insets = _effectivePageInsets(side);
    final padded = insets == EdgeInsets.zero
        ? boundaries
        : Padding(padding: insets, child: boundaries);
    return _clipShadowToSide(padded, side);
  }

  // Clips a leaf's painting so its drop shadow stops at the spine.
  // Without this the right leaf (drawn on top) casts a visible shadow
  // onto the left leaf's inner edge but not vice-versa, making the
  // left page look like it's lower in 3-space.
  Widget _clipShadowToSide(Widget child, LeafSide side) {
    if (side == LeafSide.single) return child;
    return ClipRect(
      clipper: _SpineSideClipper(side: side),
      child: child,
    );
  }

  // The page revealed underneath the curl. Single mode fills the
  // viewport; spread mode is clipped to the flipping side (the static
  // page on the other half is already drawn).
  //
  // Gated on `_flippingSnapshot != null` to skip the 1-frame gap
  // between setting `_activeDirection` and the post-frame snapshot
  // capture. Without the gate, the new page paints on top of the
  // still-flat flipping leaf for a frame, which reads as a page swap
  // at the instant the curl starts.
  List<Widget> _buildRevealLayer(CurlDirection? dir) {
    if (dir == null || _flippingSnapshot == null) return const [];
    final idx = _revealedPage;
    if (idx == null || !_hasPage(idx)) return const [];
    final side = !widget.spread
        ? LeafSide.single
        : (dir == CurlDirection.forward ? LeafSide.right : LeafSide.left);
    final revealCard = _buildUnkeyedCard(idx, side);
    if (!widget.spread) {
      return [Positioned.fill(child: revealCard)];
    }
    return [
      Positioned.fromRect(
        rect: _leafRectForSide(side),
        child: revealCard,
      ),
    ];
  }

  // Card-sized RepaintBoundary holding the page on the back of the
  // flipping leaf (spread mode only). Sits behind the base layout so the
  // static / flipping card covers it visually, but its layer still paints
  // (Opacity(0) would short-circuit paint and leave the snapshot empty).
  List<Widget> _buildHiddenBackLeafLayer() {
    final backIdx = _backOfLeafPage;
    final dir = _activeDirection;
    if (backIdx == null || dir == null || !_hasPage(backIdx)) return const [];
    final side = dir == CurlDirection.forward ? LeafSide.left : LeafSide.right;
    return [
      Positioned.fromRect(
        rect: _cardRectForSide(side),
        child: IgnorePointer(
          child: RepaintBoundary(
            key: _backKey,
            child: LeafSideScope(
              side: side,
              child: Builder(
                builder: (ctx) => widget.pageBuilder(ctx, backIdx),
              ),
            ),
          ),
        ),
      ),
    ];
  }

  Widget _buildCurlLayer({
    required CurlDirection dir,
    required ui.Image snapshot,
    required ui.Image? backSnapshot,
    required Color backColor,
  }) {
    final card = _cardRect();
    final Offset shaderOrigin;
    final Offset shaderPointer;
    if (widget.spread) {
      shaderOrigin = Offset(_originX, _originY);
      shaderPointer = Offset(_pointerX, _pointerY);
    } else {
      // Anchor single-page paper curl to the card's leading edge and drive
      // the fold axis by monotonic horizontal drag travel. This prevents
      // mid-screen drags from leaving an unpeeled strip behind the touch
      // origin and keeps vertical thumb drift from twisting the fold.
      final edgeX = dir == CurlDirection.forward ? card.right : card.left;
      final travel = dir == CurlDirection.forward
          ? (_originX - _pointerX).clamp(0.0, double.infinity)
          : (_pointerX - _originX).clamp(0.0, double.infinity);
      final foldX =
          dir == CurlDirection.forward ? edgeX - travel : edgeX + travel;
      shaderOrigin = Offset(edgeX, _originY);
      shaderPointer = Offset(foldX, _originY);
    }
    // Spans the full viewport. The shader emits transparent outside the
    // container rect so the static page sibling shows through, except in
    // the curl zone where the cylinder has rolled past the spine.
    return Positioned.fill(
      child: _CurlLayer(
        snapshot: snapshot,
        backSnapshot: backSnapshot,
        pointer: shaderPointer,
        origin: shaderOrigin,
        direction: dir,
        backColor: backColor,
        container: card,
        shaderAssetKey: widget.spread
            ? 'shaders/page_curl_card.frag'
            : 'shaders/page_curl_paper.frag',
      ),
    );
  }
}

// Clips a leaf's painting so its drop shadow stops at the spine edge.
// Outside edges get a margin so the soft shadow still renders.
class _SpineSideClipper extends CustomClipper<Rect> {
  const _SpineSideClipper({required this.side});
  final LeafSide side;
  static const double extra = 30;

  @override
  Rect getClip(Size size) {
    switch (side) {
      case LeafSide.single:
        return Rect.fromLTRB(
            -extra, -extra, size.width + extra, size.height + extra);
      case LeafSide.left:
        // Spine on the right: clip flush there, leave room on the other sides.
        return Rect.fromLTRB(-extra, -extra, size.width, size.height + extra);
      case LeafSide.right:
        // Spine on the left: clip flush at x=0.
        return Rect.fromLTRB(0, -extra, size.width + extra, size.height + extra);
    }
  }

  @override
  bool shouldReclip(_SpineSideClipper old) => old.side != side;
}

class _CurlLayer extends StatelessWidget {
  const _CurlLayer({
    required this.snapshot,
    required this.backSnapshot,
    required this.pointer,
    required this.origin,
    required this.direction,
    required this.backColor,
    required this.container,
    required this.shaderAssetKey,
  });

  final ui.Image snapshot;
  final ui.Image? backSnapshot;
  final Offset pointer;
  final Offset origin;
  final CurlDirection direction;
  final Color backColor;
  final Rect container;
  final String shaderAssetKey;

  @override
  Widget build(BuildContext context) {
    return ShaderBuilder(
      (context, shader, _) {
        return CustomPaint(
          painter: _CurlPainter(
            snapshot: snapshot,
            backSnapshot: backSnapshot,
            shader: shader,
            pointer: pointer,
            origin: origin,
            direction: direction,
            backColor: backColor,
            container: container,
          ),
          size: Size.infinite,
        );
      },
      assetKey: shaderAssetKey,
    );
  }
}

class _CurlPainter extends CustomPainter {
  _CurlPainter({
    required this.snapshot,
    required this.backSnapshot,
    required this.shader,
    required this.pointer,
    required this.origin,
    required this.direction,
    required this.backColor,
    required this.container,
  });

  final ui.Image snapshot;
  final ui.Image? backSnapshot;
  final ui.FragmentShader shader;
  final Offset pointer;
  final Offset origin;
  final CurlDirection direction;
  final Color backColor;
  final Rect container;

  @override
  void paint(Canvas canvas, Size size) {
    final hasBack = backSnapshot != null;
    shader.setFloatUniforms((u) {
      // Uniforms in declaration order — see shaders/page_curl_*.frag.
      u.setSize(size);
      u.setOffset(pointer);
      u.setOffset(origin);
      u.setFloats(
          [container.left, container.top, container.right, container.bottom]);
      u.setFloat(0.0);
      u.setFloat(direction == CurlDirection.forward ? 0.0 : 1.0);
      u.setFloat(backColor.r);
      u.setFloat(backColor.g);
      u.setFloat(backColor.b);
      u.setFloat(backColor.a);
      u.setFloat(hasBack ? 1.0 : 0.0);
    });
    shader.setImageSampler(0, snapshot);
    // Sampler 1 must always be bound; the hasBack uniform decides
    // whether the shader actually reads it. Fall back to the front
    // snapshot when there's no real back yet.
    shader.setImageSampler(1, backSnapshot ?? snapshot);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = shader,
    );
  }

  @override
  bool shouldRepaint(covariant _CurlPainter old) =>
      old.snapshot != snapshot ||
      old.backSnapshot != backSnapshot ||
      old.pointer != pointer ||
      old.origin != origin ||
      old.direction != direction ||
      old.backColor != backColor ||
      old.container != container;
}
