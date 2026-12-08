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
      body: LayoutBuilder(
        builder: (bodyContext, bodyConstraints) {
          final bodySize = bodyConstraints.biggest;
          final bodyLeft = mobileLayout ? media.padding.left : 0.0;
          final bodyTop = math.max(0.0, media.size.height - bodySize.height);
          final localOrigin = Offset(bodyLeft, bodyTop);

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

          // Pin the sidebar divider to the leading vertical fold/hinge when
          // both sides have enough room (handles Fold 50/50 and trifolds).
          final verticalFold =
              (metrics.verticalFolds.isNotEmpty
                      ? metrics.verticalFolds.first
                      : null)
                  ?.toLocal(localOrigin: localOrigin, localSize: bodySize);
          final pinToFold =
              verticalFold != null &&
              verticalFold.start >= 220.0 &&
              bodySize.width - verticalFold.end >= 280.0;
          final sidebarWidth = pinToFold
              ? verticalFold.start
              : kSettingsSidebarWidth;
          final dividerWidth = pinToFold
              ? math.max(1.0, verticalFold.thickness)
              : 1.0;

          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                width: sidebarWidth,
                child: widget.folderListBuilder(bodyContext, true),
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
