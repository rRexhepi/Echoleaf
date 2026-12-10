import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../platform/form_factor.dart';
import '../theme.dart';

/// Adaptive top header used by every screen.
///
/// Mobile: 44pt iOS-style strip with circular icon buttons.
/// Desktop: Material AppBar with denser chrome and explicit action buttons.
///
/// Both variants honour `leading` (typically a back arrow), `actions`
/// (right-side icons), and `title`.
class AppHeader extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final AppHeaderAction? leading;
  final List<AppHeaderAction> actions;

  const AppHeader({
    super.key,
    required this.title,
    this.leading,
    this.actions = const [],
  });

  /// Read off the platform view rather than a BuildContext-backed
  /// MediaQuery: Scaffold reads [preferredSize] before `build`. Returns
  /// 0 when no view is attached (tests, early boot).
  static double _topInsetLogical() {
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null) return 0.0;
    return view.padding.top / view.devicePixelRatio;
  }

  @override
  Size get preferredSize => isMobile
      ? Size.fromHeight(44 + _topInsetLogical())
      : const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    return isMobile
        ? SafeArea(
            top: true,
            bottom: false,
            child:
                _MobileHeader(title: title, leading: leading, actions: actions),
          )
        : _DesktopHeader(title: title, leading: leading, actions: actions);
  }
}

class AppHeaderAction {
  final IconData icon;
  final VoidCallback onTap;
  final String? tooltip;
  const AppHeaderAction({
    required this.icon,
    required this.onTap,
    this.tooltip,
  });
}

FoldFreeSpan? _resolveHeaderTitleSpan({
  required double totalWidth,
  required double leadingReserved,
  required double actionsReserved,
  required List<FoldFeature> localVerticalFolds,
}) {
  if (localVerticalFolds.isEmpty) return null;
  final panes = computeFoldFreeSpans(totalWidth, localVerticalFolds);
  if (panes.length < 2) return null;

  final maxRight = math.max(leadingReserved, totalWidth - actionsReserved);
  const creaseMargin = 8.0;
  final candidates = <FoldFreeSpan>[];
  for (final pane in panes) {
    final start = math.max(
      leadingReserved,
      pane.start > 0.5 ? pane.start + creaseMargin : pane.start,
    );
    final end = math.min(
      maxRight,
      pane.end < totalWidth - 0.5 ? pane.end - creaseMargin : pane.end,
    );
    if (end > start) {
      candidates.add(FoldFreeSpan(start: start, end: end));
    }
  }
  if (candidates.isEmpty) return null;
  for (final span in candidates) {
    if (span.length >= 96.0) return span;
  }
  var widest = candidates.first;
  for (var i = 1; i < candidates.length; i++) {
    if (candidates[i].length > widest.length) widest = candidates[i];
  }
  return widest;
}

class _MobileHeader extends StatelessWidget {
  final String title;
  final AppHeaderAction? leading;
  final List<AppHeaderAction> actions;
  const _MobileHeader({
    required this.title,
    required this.leading,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final media = MediaQuery.of(context);
    final metrics = WindowMetrics.of(context);
    final titleStyle = TextStyle(
      color: colors.ink,
      fontSize: 14,
      fontWeight: FontWeight.w600,
    );

    if (!metrics.hasVerticalFold) {
      return Material(
        color: colors.canvas,
        child: SizedBox(
          height: 44,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Row(
              children: [
                if (leading != null)
                  _CircleIcon(action: leading!, colors: colors),
                Expanded(
                  child: Text(
                    title,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: titleStyle,
                  ),
                ),
                for (final a in actions) _CircleIcon(action: a, colors: colors),
                if (actions.isEmpty) const SizedBox(width: 36),
              ],
            ),
          ),
        ),
      );
    }

    return Material(
      color: colors.canvas,
      child: SizedBox(
        height: 44,
        child: ViewportOriginLayoutBuilder(
          fallbackOrigin: (_, _) =>
              Offset(media.viewPadding.left, media.viewPadding.top),
          builder: (context, constraints, localOrigin) {
            final localFolds = projectFoldsToLocal(
              metrics.verticalFolds,
              localOrigin: localOrigin,
              localSize: constraints.biggest,
            );
            final leadingReserved = 8.0 + (leading != null ? 44.0 : 4.0);
            final actionsReserved = 8.0 + actions.length * 36.0;
            final titleSpan = _resolveHeaderTitleSpan(
              totalWidth: constraints.maxWidth,
              leadingReserved: leadingReserved,
              actionsReserved: actionsReserved,
              localVerticalFolds: localFolds,
            );

            return Stack(
              children: [
                if (leading != null)
                  Positioned(
                    left: 8,
                    top: 4,
                    bottom: 4,
                    child: _CircleIcon(action: leading!, colors: colors),
                  ),
                if (titleSpan != null)
                  Positioned(
                    left: titleSpan.start,
                    width: titleSpan.length,
                    top: 0,
                    bottom: 0,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        title,
                        textAlign: TextAlign.start,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                  )
                else
                  Positioned(
                    left: leadingReserved,
                    right: actionsReserved,
                    top: 0,
                    bottom: 0,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        title,
                        textAlign: TextAlign.start,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: titleStyle,
                      ),
                    ),
                  ),
                if (actions.isNotEmpty)
                  Positioned(
                    right: 8,
                    top: 4,
                    bottom: 4,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final a in actions)
                          _CircleIcon(action: a, colors: colors),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _DesktopHeader extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final AppHeaderAction? leading;
  final List<AppHeaderAction> actions;
  const _DesktopHeader({
    required this.title,
    required this.leading,
    required this.actions,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final metrics = WindowMetrics.of(context);
    final leadingWidget = leading == null
        ? null
        : IconButton(
            icon: Icon(leading!.icon),
            tooltip: leading!.tooltip,
            onPressed: leading!.onTap,
          );
    final actionWidgets = [
      for (final a in actions)
        IconButton(
          icon: Icon(a.icon),
          tooltip: a.tooltip,
          onPressed: a.onTap,
        ),
    ];

    if (!metrics.hasVerticalFold) {
      return AppBar(
        title: Text(title),
        backgroundColor: colors.canvas,
        leading: leadingWidget,
        actions: actionWidgets,
      );
    }

    final hasLeading =
        leading != null ||
        (ModalRoute.of(context)?.impliesAppBarDismissal ?? false);
    final leadingSlotWidth = hasLeading ? 56.0 : 0.0;
    final leadingReserved = hasLeading ? 56.0 : 16.0;
    final actionsReserved = actions.length * 48.0 + 8.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final localFolds = projectFoldsToLocal(
          metrics.verticalFolds,
          localOrigin: Offset.zero,
          localSize: Size(constraints.maxWidth, kToolbarHeight),
        );
        final titleSpan = _resolveHeaderTitleSpan(
          totalWidth: constraints.maxWidth,
          leadingReserved: leadingReserved,
          actionsReserved: actionsReserved,
          localVerticalFolds: localFolds,
        );
        if (titleSpan == null) {
          return AppBar(
            title: Text(title),
            backgroundColor: colors.canvas,
            leading: leadingWidget,
            actions: actionWidgets,
          );
        }
        return AppBar(
          centerTitle: false,
          titleSpacing: 0,
          leadingWidth: hasLeading ? 56.0 : null,
          backgroundColor: colors.canvas,
          leading: leadingWidget,
          actions: actionWidgets,
          title: Padding(
            padding: EdgeInsets.only(
              left: math.max(0.0, titleSpan.start - leadingSlotWidth),
            ),
            child: SizedBox(
              width: titleSpan.length,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _CircleIcon extends StatelessWidget {
  final AppHeaderAction action;
  final InkAndEchoColors colors;
  const _CircleIcon({required this.action, required this.colors});

  @override
  Widget build(BuildContext context) {
    final btn = Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: action.onTap,
        child: Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          child: Icon(action.icon, size: 18, color: colors.inkSoft),
        ),
      ),
    );
    return action.tooltip == null
        ? btn
        : Tooltip(message: action.tooltip!, child: btn);
  }
}
