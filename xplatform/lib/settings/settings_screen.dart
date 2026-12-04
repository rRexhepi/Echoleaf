import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../annotations/annotation_types.dart';
import '../main.dart' show AppThemeChoice;
import '../theme.dart';
import '../whisper/whisper_config.dart';
import '../widgets/app_header.dart';
import '../widgets/app_list.dart';
import '../widgets/app_scaffold.dart';

typedef ExternalUrlLauncher = Future<bool> Function(
  Uri uri, {
  LaunchMode mode,
});

class SettingsScreen extends StatelessWidget {
  static final Uri donateUri = Uri.parse(r'https://cash.app/$Rexhep');
  static final Uri reportProblemUri =
      Uri.parse('https://github.com/rRexhepi/ink-and-echo-app/issues');
  static final Uri emailDeveloperUri = Uri.parse(
    'mailto:rexhep.rexhepi.5@gmail.com?subject=Ink%20and%20Echo%20feedback',
  );

  final AppThemeChoice currentTheme;
  final ValueChanged<AppThemeChoice> onThemeChanged;
  final bool animationsEnabled;
  final ValueChanged<bool> onAnimationsChanged;
  final HighlightColor defaultHighlightColor;
  final ValueChanged<HighlightColor> onDefaultHighlightColorChanged;
  final bool swipeToFlipEnabled;
  final ValueChanged<bool> onSwipeToFlipChanged;
  final TranscriptionPerformance transcriptionPerformance;
  final ValueChanged<TranscriptionPerformance>
      onTranscriptionPerformanceChanged;
  final ExternalUrlLauncher urlLauncher;

  const SettingsScreen({
    super.key,
    required this.currentTheme,
    required this.onThemeChanged,
    required this.animationsEnabled,
    required this.onAnimationsChanged,
    required this.defaultHighlightColor,
    required this.onDefaultHighlightColorChanged,
    required this.swipeToFlipEnabled,
    required this.onSwipeToFlipChanged,
    required this.transcriptionPerformance,
    required this.onTranscriptionPerformanceChanged,
    this.urlLauncher = launchUrl,
  });

  static String _themeLabel(AppThemeChoice c) {
    switch (c) {
      case AppThemeChoice.system:
        return 'Match system';
      case AppThemeChoice.light:
        return 'Light';
      case AppThemeChoice.dark:
        return 'Dark';
    }
  }

  static String _perfLabel(TranscriptionPerformance p) {
    switch (p) {
      case TranscriptionPerformance.max:
        return 'Max';
      case TranscriptionPerformance.balanced:
        return 'Balanced';
      case TranscriptionPerformance.light:
        return 'Light';
    }
  }

  static String _deviceSummary() {
    final cores = Platform.numberOfProcessors;
    final ram = WhisperConfig.totalRamMb;
    if (ram == null) return 'Detected: $cores cores.';
    final gb = (ram / 1024).toStringAsFixed(ram >= 4000 ? 0 : 1);
    return 'Detected: $cores cores, $gb GB RAM.';
  }

  static String _perfSubtitle(TranscriptionPerformance p) {
    final cfg = WhisperConfig.forLevel(p);
    final totalThreads = cfg.workerCount * cfg.threadsPerWorker;
    final ramMb = cfg.workerCount * 270;
    switch (p) {
      case TranscriptionPerformance.max:
        return 'Fastest. ${cfg.workerCount} workers × '
            '${cfg.threadsPerWorker} threads (~$ramMb MB RAM).';
      case TranscriptionPerformance.balanced:
        return 'Default. $totalThreads threads, single worker '
            '(~$ramMb MB RAM). Phone stays responsive.';
      case TranscriptionPerformance.light:
        return 'Smallest footprint. 2 threads. Pick when running other '
            'apps in the foreground.';
    }
  }

  Future<void> _openSupportLink(BuildContext context, Uri uri) async {
    bool launched = false;
    try {
      launched = await urlLauncher(
        uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      launched = false;
    }
    if (!launched && context.mounted) {
      final target = uri.scheme == 'mailto' ? uri.path : uri.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open $target')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isDesktop =
        Platform.isWindows || Platform.isLinux || Platform.isMacOS;
    return AppScaffold(
      header: AppHeader(
        title: 'Settings',
        leading: AppHeaderAction(
          icon: Icons.chevron_left,
          onTap: () => Navigator.of(context).pop(),
          tooltip: 'Back',
        ),
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(
          0,
          8,
          0,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          const AppSectionHeader('Appearance'),
          RadioGroup<AppThemeChoice>(
            groupValue: currentTheme,
            onChanged: (v) {
              if (v != null) onThemeChanged(v);
            },
            child: Column(
              children: [
                for (final choice in AppThemeChoice.values)
                  AppListTile(
                    leading: Radio<AppThemeChoice>(
                      value: choice,
                      activeColor: colors.accent,
                    ),
                    title: Text(_themeLabel(choice)),
                    onTap: () => onThemeChanged(choice),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const AppSectionHeader('Reading'),
          AppSwitchTile(
            title: const Text('Page-turn animations'),
            subtitle: const Text(
                'Curl on tap and arrow keys. Drag always shows the curl.'),
            value: animationsEnabled,
            onChanged: onAnimationsChanged,
          ),
          if (isDesktop)
            AppSwitchTile(
              title: const Text('Swipe to turn page'),
              subtitle: const Text(
                  'Off by default on desktop so text selection works. '
                  'Edge taps and arrow keys still flip the page.'),
              value: swipeToFlipEnabled,
              onChanged: onSwipeToFlipChanged,
            ),
          AppListTile(
            title: const Text('Default highlight color'),
            subtitle: Text(
              'Used when you highlight from the text-selection menu.',
              style: TextStyle(color: colors.inkMuted),
            ),
            trailing: _HighlightSwatchRow(
              selected: defaultHighlightColor,
              onChanged: onDefaultHighlightColorChanged,
              colors: colors,
            ),
          ),
          const SizedBox(height: 8),
          const AppSectionHeader('Transcription'),
          AppListTile(
            title: const Text('Performance'),
            subtitle: Text(
              '${_deviceSummary()} '
              'Audiobook transcription uses Whisper on the CPU. Higher '
              'levels run more threads in parallel — faster, but the '
              'device runs hotter and other apps slow down.',
              style: TextStyle(color: colors.inkMuted),
            ),
          ),
          RadioGroup<TranscriptionPerformance>(
            groupValue: transcriptionPerformance,
            onChanged: (v) {
              if (v != null) onTranscriptionPerformanceChanged(v);
            },
            child: Column(
              children: [
                for (final p in TranscriptionPerformance.values)
                  AppListTile(
                    leading: Radio<TranscriptionPerformance>(
                      value: p,
                      activeColor: colors.accent,
                    ),
                    title: Text(_perfLabel(p)),
                    subtitle: Text(
                      _perfSubtitle(p),
                      style: TextStyle(color: colors.inkMuted),
                    ),
                    onTap: () => onTranscriptionPerformanceChanged(p),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const AppSectionHeader('About'),
          const AppListTile(
            title: Text('Ink and Echo'),
            subtitle: Text(
                'Audiobook + ebook sync reader. Cross-platform port from the Apple build.'),
          ),
          const SizedBox(height: 8),
          const AppSectionHeader('Support'),
          _SupportLinkTile(
            icon: Icons.favorite_border,
            label: 'Donate',
            onTap: () => _openSupportLink(context, donateUri),
          ),
          _SupportLinkTile(
            icon: Icons.bug_report_outlined,
            label: 'Report a problem',
            onTap: () => _openSupportLink(context, reportProblemUri),
          ),
          _SupportLinkTile(
            icon: Icons.mail_outline,
            label: 'Email the developer',
            onTap: () => _openSupportLink(context, emailDeveloperUri),
          ),
        ],
      ),
    );
  }
}

class _SupportLinkTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _SupportLinkTile({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      link: true,
      child: AppListTile(
        leading: Icon(icon, size: 20, color: colors.accent),
        title: Text(
          label,
          style: TextStyle(color: colors.accent),
        ),
        onTap: onTap,
      ),
    );
  }
}

class _HighlightSwatchRow extends StatelessWidget {
  final HighlightColor selected;
  final ValueChanged<HighlightColor> onChanged;
  final InkAndEchoColors colors;

  const _HighlightSwatchRow({
    required this.selected,
    required this.onChanged,
    required this.colors,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final c in HighlightColor.values)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: GestureDetector(
              onTap: () => onChanged(c),
              child: Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: c.swatch,
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: c == selected ? colors.ink : colors.hairline,
                    width: c == selected ? 2 : 1,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
