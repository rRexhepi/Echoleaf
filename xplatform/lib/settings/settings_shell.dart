import 'package:flutter/material.dart';

import '../theme.dart';
import '../widgets/app_header.dart';
import '../widgets/app_scaffold.dart';

/// Width threshold (in logical pixels / dp) at which Settings switches from
/// single-pane route navigation to the two-pane folder list + detail shell.
const double kSettingsWideBreakpoint = 700.0;

/// Width of the left folder-list column in wide two-pane layout.
const double kSettingsSidebarWidth = 280.0;

/// Slot-composing adaptive shell for Settings.
///
/// - At widths >= [kSettingsWideBreakpoint]: shows the folder list on the left
///   and the active folder's content on the right.
/// - Below [kSettingsWideBreakpoint]: shows the folder list; tapping a folder
///   pushes a route built with [SettingsDetailRoutePage] so native transitions
///   and normal/predictive Back gestures work without interception.
class SettingsShell extends StatelessWidget {
  final String rootTitle;
  final String detailTitle;
  final VoidCallback onExitSettings;
  final Widget Function(BuildContext context, bool isWide) folderListBuilder;
  final Widget Function(BuildContext context, bool isWide) detailBuilder;

  const SettingsShell({
    super.key,
    required this.rootTitle,
    required this.detailTitle,
    required this.onExitSettings,
    required this.folderListBuilder,
    required this.detailBuilder,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth >= kSettingsWideBreakpoint;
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
/// [SettingsShell] if the window is resized to >= [kSettingsWideBreakpoint],
/// preserving the currently selected folder.
class SettingsDetailRoutePage extends StatefulWidget {
  final String title;
  final Listenable revision;
  final Widget Function(BuildContext context) bodyBuilder;

  const SettingsDetailRoutePage({
    super.key,
    required this.title,
    required this.revision,
    required this.bodyBuilder,
  });

  @override
  State<SettingsDetailRoutePage> createState() =>
      _SettingsDetailRoutePageState();
}

class _SettingsDetailRoutePageState extends State<SettingsDetailRoutePage> {
  bool _popScheduledForWide = false;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= kSettingsWideBreakpoint) {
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
          return const SizedBox.shrink();
        }
        _popScheduledForWide = false;
        return AppScaffold(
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
