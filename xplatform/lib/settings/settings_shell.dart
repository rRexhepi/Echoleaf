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
/// height < 600 dp), while genuine tablets use two-pane at >= 700 dp.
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
///   left and the active folder's content on the right.
/// - Otherwise: shows the folder list; tapping a folder pushes a route built
///   with [SettingsDetailRoutePage] so native transitions and normal/predictive
///   Back gestures work without interception.
class SettingsShell extends StatelessWidget {
  final String rootTitle;
  final String detailTitle;
  final VoidCallback onExitSettings;
  final Widget Function(BuildContext context, bool isWide) folderListBuilder;
  final Widget Function(BuildContext context, bool isWide) detailBuilder;
  final bool? mobileFormFactorOverride;

  const SettingsShell({
    super.key,
    required this.rootTitle,
    required this.detailTitle,
    required this.onExitSettings,
    required this.folderListBuilder,
    required this.detailBuilder,
    this.mobileFormFactorOverride,
  });

  @override
  Widget build(BuildContext context) {
    final viewportSize = MediaQuery.sizeOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = shouldUseWideSettingsLayout(
          availableWidth: constraints.maxWidth,
          viewportSize: viewportSize,
          mobileFormFactor: mobileFormFactorOverride,
        );
        if (isWide) {
          return _buildWide(context);
        }
        return _buildNarrowRoot(context);
      },
    );
  }

  Widget _buildWide(BuildContext context) {
    final colors = context.colors;
    return AppScaffold(
      mobileFormFactorOverride: mobileFormFactorOverride,
      header: AppHeader(
        title: rootTitle,
        leading: AppHeaderAction(
          icon: Icons.chevron_left,
          onTap: onExitSettings,
          tooltip: 'Back',
        ),
      ),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: kSettingsSidebarWidth,
            child: folderListBuilder(context, true),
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
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
                      child: Text(
                        detailTitle,
                        style: TextStyle(
                          color: colors.ink,
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    Expanded(child: detailBuilder(context, true)),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNarrowRoot(BuildContext context) {
    return AppScaffold(
      mobileFormFactorOverride: mobileFormFactorOverride,
      header: AppHeader(
        title: rootTitle,
        leading: AppHeaderAction(
          icon: Icons.chevron_left,
          onTap: onExitSettings,
          tooltip: 'Back',
        ),
      ),
      body: folderListBuilder(context, false),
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
