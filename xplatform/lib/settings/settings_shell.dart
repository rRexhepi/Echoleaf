import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../platform/form_factor.dart';
import '../theme.dart';
import '../widgets/app_header.dart';
import '../widgets/app_scaffold.dart';

/// Width threshold (in logical pixels / dp) at which Settings switches from
/// single-pane route navigation to the two-pane folder list + detail shell.
const double kSettingsWideBreakpoint = 700.0;

/// Minimum shortest-side (dp) for a mobile device to be treated as a tablet
/// rather than a phone (Material's standard 600 dp tablet cutoff).
const double kSettingsTabletShortestSide = 600.0;

/// Width of the left folder-list column in wide two-pane layout.
const double kSettingsSidebarWidth = 280.0;

/// Shared layout-eligibility decision for [SettingsShell] and
/// [SettingsDetailRoutePage].
///
/// Desktop windows use two-pane whenever [availableWidth] reaches
/// [kSettingsWideBreakpoint]. Mobile form factors keep phones single-pane even
/// in landscape (where width can exceed 700 dp while shortest side stays phone
/// height < 600 dp), while genuine tablets and unfolded foldables use two-pane
/// at >= 700 dp.
bool shouldUseWideSettingsLayout({
  required double availableWidth,
  required Size viewportSize,
  bool? mobileFormFactor,
}) {
  if (availableWidth < kSettingsWideBreakpoint) return false;
  final mobile = mobileFormFactor ?? isMobile;
  if (mobile && viewportSize.shortestSide < kSettingsTabletShortestSide) {
    return false;
  }
  return true;
}

/// Slot-composing adaptive shell for Settings.
///
/// - When [shouldUseWideSettingsLayout] is true: shows the folder list on the
///   left and the active folder's content on the right, pinning the divider to
///   a vertical fold/hinge when present (or splitting folders above / controls
///   below a horizontal tabletop fold).
/// - Otherwise: shows the folder list; tapping a folder pushes a route built
///   with [SettingsDetailRoutePage] so native transitions and normal/predictive
///   Back gestures work without interception.
/// - When collapsing from wide to narrow (e.g. folding a foldable to its cover
///   screen), invokes [onCollapseToNarrow] once this route is current so the
///   active folder is pushed and retained instead of lost.
class SettingsShell extends StatefulWidget {
  final String rootTitle;
  final String detailTitle;
  final VoidCallback onExitSettings;
  final Widget Function(BuildContext context, bool isWide) folderListBuilder;
  final Widget Function(BuildContext context, bool isWide) detailBuilder;
  final VoidCallback? onCollapseToNarrow;
  final bool? mobileFormFactorOverride;

  const SettingsShell({
    super.key,
    required this.rootTitle,
    required this.detailTitle,
    required this.onExitSettings,
    required this.folderListBuilder,
    required this.detailBuilder,
    this.onCollapseToNarrow,
    this.mobileFormFactorOverride,
  });

  @override
  State<SettingsShell> createState() => _SettingsShellState();
}

class _SettingsShellState extends State<SettingsShell> {
  bool? _wasWide;
  bool _pendingCollapsePush = false;
  bool _collapseCallbackScheduled = false;

  void _handleWideTransition({
    required bool isWide,
    required bool isCurrentRoute,
  }) {
    if (_wasWide == true && !isWide) {
      _pendingCollapsePush = true;
    } else if (isWide) {
      _pendingCollapsePush = false;
    }
    _wasWide = isWide;

    if (_pendingCollapsePush &&
        !isWide &&
        isCurrentRoute &&
        !_collapseCallbackScheduled &&
        widget.onCollapseToNarrow != null) {
      _collapseCallbackScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _collapseCallbackScheduled = false;
        if (!mounted || !_pendingCollapsePush) return;
        final route = ModalRoute.of(context);
        if (route != null && !route.isCurrent) return;
        final box = context.findRenderObject() as RenderBox?;
        final viewportSize = MediaQuery.sizeOf(context);
        final currentWidth = box != null && box.hasSize
            ? box.size.width
            : viewportSize.width;
        final stillWide = shouldUseWideSettingsLayout(
          availableWidth: currentWidth,
          viewportSize: viewportSize,
          mobileFormFactor: widget.mobileFormFactorOverride,
        );
        _pendingCollapsePush = false;
        if (!stillWide) {
          widget.onCollapseToNarrow?.call();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewportSize = MediaQuery.sizeOf(context);
    final metrics = WindowMetrics.of(context);
    // Subscribe to route-currency changes so a deferred wide -> narrow collapse
    // fires right after any open popup menu or child route closes.
    final isCurrentRoute = ModalRoute.of(context)?.isCurrent ?? true;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = shouldUseWideSettingsLayout(
          availableWidth: constraints.maxWidth,
          viewportSize: viewportSize,
          mobileFormFactor: widget.mobileFormFactorOverride,
        );
        _handleWideTransition(isWide: isWide, isCurrentRoute: isCurrentRoute);
        if (isWide) {
          return _buildWide(context, metrics);
        }
        return _buildNarrowRoot(context);
      },
    );
  }

  Widget _buildWide(BuildContext context, WindowMetrics metrics) {
    final colors = context.colors;
    final media = MediaQuery.of(context);
    final mobileLayout = widget.mobileFormFactorOverride ?? isMobile;

    return AppScaffold(
      mobileFormFactorOverride: widget.mobileFormFactorOverride,
      header: AppHeader(
        title: widget.rootTitle,
        leading: AppHeaderAction(
          icon: Icons.chevron_left,
          onTap: widget.onExitSettings,
          tooltip: 'Back',
        ),
      ),
      body: ViewportOriginLayoutBuilder(
        fallbackOrigin: (_, bodyConstraints) => Offset(
          mobileLayout ? media.viewPadding.left : 0.0,
          math.max(
            0.0,
            media.size.height -
                bodyConstraints.maxHeight -
                media.viewInsets.bottom,
          ),
        ),
        builder: (bodyContext, bodyConstraints, localOrigin) {
          final bodySize = bodyConstraints.biggest;

          // Tabletop (horizontal half-opened fold or horizontal hinge):
          // folders in the upper viewing half, interactive controls below.
          final tabletop = metrics.tabletopFold?.toLocal(
            localOrigin: localOrigin,
            localSize: bodySize,
          );
          if (tabletop != null &&
              tabletop.start >= 180.0 &&
              bodySize.height - tabletop.end >= 220.0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: tabletop.start,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: widget.folderListBuilder(bodyContext, true),
                    ),
                  ),
                ),
                SizedBox(
                  height: math.max(1.0, tabletop.thickness),
                  child: Center(
                    child: Divider(
                      height: 1,
                      thickness: 1,
                      color: colors.hairline,
                    ),
                  ),
                ),
                Expanded(
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: _buildDetailColumn(bodyContext, colors),
                    ),
                  ),
                ),
              ],
            );
          }

          // Constrain sidebar and detail panes strictly within fold-free spans
          // when one or more vertical folds/hinges split the viewport (handles
          // 50/50 Folds, off-center folds, and multi-fold trifolds).
          final localVerticalFolds = projectFoldsToLocal(
            metrics.verticalFolds,
            localOrigin: localOrigin,
            localSize: bodySize,
          );
          if (localVerticalFolds.isNotEmpty) {
            final panes = computeFoldFreeSpans(
              bodySize.width,
              localVerticalFolds,
            );
            final splitLayout = _buildVerticalFoldWideLayout(
              bodyContext,
              colors,
              panes: panes,
              totalWidth: bodySize.width,
            );
            if (splitLayout != null) {
              return splitLayout;
            }
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: kSettingsSidebarWidth,
                child: widget.folderListBuilder(bodyContext, true),
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: colors.hairline,
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: _buildDetailColumn(bodyContext, colors),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget? _buildVerticalFoldWideLayout(
    BuildContext context,
    InkAndEchoColors colors, {
    required List<FoldFreeSpan> panes,
    required double totalWidth,
  }) {
    if (panes.length < 2) return null;

    // 1. Prefer two distinct fold-free panes (sidebar + detail), keeping
    // detail strictly within its single pane so it never straddles a second
    // fold on a trifold.
    FoldFreeSpan? sidebarPane;
    FoldFreeSpan? detailPane;
    for (var i = 0; i < panes.length - 1; i++) {
      final candidateSidebar = panes[i];
      if (candidateSidebar.length < 200.0) continue;
      FoldFreeSpan? bestDetail;
      for (var j = i + 1; j < panes.length; j++) {
        final candidateDetail = panes[j];
        if (candidateDetail.length < 220.0) continue;
        if (bestDetail == null || candidateDetail.length > bestDetail.length) {
          bestDetail = candidateDetail;
        }
      }
      if (bestDetail != null) {
        sidebarPane = candidateSidebar;
        detailPane = bestDetail;
        break;
      }
    }

    if (sidebarPane != null && detailPane != null) {
      final leadingGap = sidebarPane.start;
      final betweenGap = math.max(0.0, detailPane.start - sidebarPane.end);
      final dividerWidth = math.max(1.0, betweenGap);
      // When the fold is zero-width (betweenGap == 0), trim 1 px from the
      // trailing edge of the sidebar slot so total width stays exact.
      final sidebarWidth = betweenGap >= 1.0
          ? sidebarPane.length
          : math.max(0.0, sidebarPane.length - 1.0);
      final trailingGap = math.max(0.0, totalWidth - detailPane.end);

      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (leadingGap > 0) SizedBox(width: leadingGap),
          SizedBox(
            width: sidebarWidth,
            child: widget.folderListBuilder(context, true),
          ),
          SizedBox(
            width: dividerWidth,
            child: Center(
              child: VerticalDivider(
                width: 1,
                thickness: 1,
                color: colors.hairline,
              ),
            ),
          ),
          SizedBox(
            width: detailPane.length,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: _buildDetailColumn(context, colors),
              ),
            ),
          ),
          if (trailingGap > 0) SizedBox(width: trailingGap),
        ],
      );
    }

    // 2. Off-center fold where one side is too narrow to host a pane: keep
    // both sidebar and detail strictly inside the widest fold-free pane.
    var widest = panes.first;
    for (var i = 1; i < panes.length; i++) {
      if (panes[i].length > widest.length) widest = panes[i];
    }
    if (widest.length < 440.0) return null;

    final sidebarWidth = widest.length >= kSettingsSidebarWidth + 280.0
        ? kSettingsSidebarWidth
        : (widest.length * 0.38).clamp(180.0, kSettingsSidebarWidth).toDouble();
    final trailingGap = math.max(0.0, totalWidth - widest.end);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widest.start > 0) SizedBox(width: widest.start),
        SizedBox(
          width: widest.length,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: sidebarWidth,
                child: widget.folderListBuilder(context, true),
              ),
              VerticalDivider(
                width: 1,
                thickness: 1,
                color: colors.hairline,
              ),
              Expanded(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: _buildDetailColumn(context, colors),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (trailingGap > 0) SizedBox(width: trailingGap),
      ],
    );
  }

  Widget _buildDetailColumn(BuildContext context, InkAndEchoColors colors) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(
            widget.detailTitle,
            style: TextStyle(
              color: colors.ink,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Expanded(child: widget.detailBuilder(context, true)),
      ],
    );
  }

  Widget _buildNarrowRoot(BuildContext context) {
    return AppScaffold(
      mobileFormFactorOverride: widget.mobileFormFactorOverride,
      header: AppHeader(
        title: widget.rootTitle,
        leading: AppHeaderAction(
          icon: Icons.chevron_left,
          onTap: widget.onExitSettings,
          tooltip: 'Back',
        ),
      ),
      body: widget.folderListBuilder(context, false),
    );
  }
}

/// Route-backed narrow folder page pushed on top of [SettingsShell].
///
/// Rebuilds whenever [revision] notifies (scheduled post-frame when the host
/// Settings widget updates) and automatically pops back to the two-pane
/// [SettingsShell] if [shouldUseWideSettingsLayout] becomes true, preserving
/// the currently selected folder.
class SettingsDetailRoutePage extends StatefulWidget {
  final String title;
  final Listenable revision;
  final Widget Function(BuildContext context) bodyBuilder;
  final bool? mobileFormFactorOverride;

  const SettingsDetailRoutePage({
    super.key,
    required this.title,
    required this.revision,
    required this.bodyBuilder,
    this.mobileFormFactorOverride,
  });

  @override
  State<SettingsDetailRoutePage> createState() =>
      _SettingsDetailRoutePageState();
}

class _SettingsDetailRoutePageState extends State<SettingsDetailRoutePage> {
  bool _popScheduledForWide = false;

  @override
  Widget build(BuildContext context) {
    final viewportSize = MediaQuery.sizeOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = shouldUseWideSettingsLayout(
          availableWidth: constraints.maxWidth,
          viewportSize: viewportSize,
          mobileFormFactor: widget.mobileFormFactorOverride,
        );
        if (isWide) {
          final isCurrent = ModalRoute.of(context)?.isCurrent ?? false;
          if (isCurrent && !_popScheduledForWide) {
            _popScheduledForWide = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              final route = ModalRoute.of(context);
              if (route != null && route.isCurrent) {
                Navigator.of(context).pop();
              } else {
                _popScheduledForWide = false;
              }
            });
          }
        } else {
          _popScheduledForWide = false;
        }
        // Keep rendering the narrow page until the route is actually popped so
        // any open popup menu above it never sits over a blank screen.
        return AppScaffold(
          mobileFormFactorOverride: widget.mobileFormFactorOverride,
          header: AppHeader(
            title: widget.title,
            leading: AppHeaderAction(
              icon: Icons.chevron_left,
              onTap: () => Navigator.of(context).pop(),
              tooltip: 'Back',
            ),
          ),
          body: ListenableBuilder(
            listenable: widget.revision,
            builder: (context, _) => widget.bodyBuilder(context),
          ),
        );
      },
    );
  }
}
