import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:url_launcher/url_launcher.dart';

import '../platform/form_factor.dart';
import '../theme.dart';
import 'update_service.dart';

typedef UpdateUrlLauncher = Future<bool> Function(
  Uri uri, {
  LaunchMode mode,
});

typedef UpdateAnnouncementSender = Future<void> Function(
  BuildContext context,
  String message,
);

/// Reading-themed update banner shown at the top of the library (and inside
/// Settings > About when an update is available).
///
/// Follows `context.colors` so it automatically adapts to Parchment, Midnight
/// Blue, Pale Sage, Custom, Light, and Dark themes.
class UpdateNoticeBanner extends StatefulWidget {
  final AppUpdateRelease release;
  final Uri downloadUri;
  final VoidCallback? onLater;
  final UpdateUrlLauncher urlLauncher;
  final bool announceOnce;
  final bool Function(AppSemanticVersion version)? claimAnnouncement;
  final UpdateAnnouncementSender? announcer;
  final EdgeInsetsGeometry margin;

  const UpdateNoticeBanner({
    super.key,
    required this.release,
    required this.downloadUri,
    this.onLater,
    this.urlLauncher = launchUrl,
    this.announceOnce = true,
    this.claimAnnouncement,
    this.announcer,
    this.margin = const EdgeInsets.fromLTRB(16, 12, 16, 4),
  });

  static String titleForVersion(AppSemanticVersion version) =>
      'Echoleaf ${version.canonical} is available';

  static Future<void> _defaultAnnounce(
    BuildContext context,
    String message,
  ) async {
    final view = View.maybeOf(context);
    if (view == null) return;
    await SemanticsService.sendAnnouncement(
      view,
      message,
      Directionality.of(context),
    );
  }

  @override
  State<UpdateNoticeBanner> createState() => _UpdateNoticeBannerState();
}

class _UpdateNoticeBannerState extends State<UpdateNoticeBanner> {
  String? _scheduledAnnouncementVersion;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeScheduleAnnouncement();
  }

  @override
  void didUpdateWidget(covariant UpdateNoticeBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.release.version != widget.release.version ||
        (!oldWidget.announceOnce && widget.announceOnce)) {
      _maybeScheduleAnnouncement();
    }
  }

  bool get _isRouteCurrent => ModalRoute.of(context)?.isCurrent ?? true;

  void _maybeScheduleAnnouncement() {
    if (!widget.announceOnce) return;
    if (!_isRouteCurrent) return;
    final version = widget.release.version;
    if (_scheduledAnnouncementVersion == version.canonical) return;
    _scheduledAnnouncementVersion = version.canonical;
    final message = UpdateNoticeBanner.titleForVersion(version);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!_isRouteCurrent) {
        if (_scheduledAnnouncementVersion == version.canonical) {
          _scheduledAnnouncementVersion = null;
        }
        return;
      }
      final shouldAnnounce = widget.claimAnnouncement?.call(version) ?? true;
      if (!shouldAnnounce) return;
      final sender = widget.announcer ?? UpdateNoticeBanner._defaultAnnounce;
      unawaited(sender(context, message));
    });
  }

  Future<void> _openExternal(Uri uri) async {
    bool launched = false;
    try {
      launched = await widget.urlLauncher(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      launched = false;
    }
    if (!launched && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text('Could not open $uri')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final title = UpdateNoticeBanner.titleForVersion(widget.release.version);
    final tapTargetSize = isMobile
        ? MaterialTapTargetSize.padded
        : MaterialTapTargetSize.shrinkWrap;
    final buttonShape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );

    return Padding(
      padding: widget.margin,
      child: FocusTraversalGroup(
        child: Semantics(
          container: true,
          child: Material(
            key: const ValueKey<String>('update_notice_banner'),
            color: colors.canvasCool,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: colors.hairline),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: colors.canvasDeep,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          Icons.new_releases_outlined,
                          size: 18,
                          color: colors.accent,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          title,
                          style: TextStyle(
                            color: colors.ink,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1.25,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: colors.accent,
                          foregroundColor: colors.onAccent,
                          shape: buttonShape,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          minimumSize: const Size(0, 36),
                          tapTargetSize: tapTargetSize,
                          textStyle: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: () => _openExternal(widget.downloadUri),
                        child: const Text('Download'),
                      ),
                      OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: colors.ink,
                          side: BorderSide(color: colors.hairlineStrong),
                          shape: buttonShape,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          minimumSize: const Size(0, 36),
                          tapTargetSize: tapTargetSize,
                          textStyle: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        onPressed: () =>
                            _openExternal(widget.release.releaseUrl),
                        child: const Text("What's new"),
                      ),
                      if (widget.onLater != null)
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: colors.inkMuted,
                            shape: buttonShape,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 36),
                            tapTargetSize: tapTargetSize,
                            textStyle: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          onPressed: widget.onLater,
                          child: const Text('Later'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
