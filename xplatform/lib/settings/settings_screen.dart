import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../annotations/annotation_types.dart';
import '../main.dart' show AppThemeChoice;
import '../reader/page_turn_mode.dart';
import '../reader/read_along_tracker.dart';
import '../reader/reader_settings.dart';
import '../theme.dart';
import '../whisper/transcription_model.dart';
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
      Uri.parse('https://github.com/rRexhepi/echoleaf-app/issues');
  static final Uri emailDeveloperUri = Uri.parse(
    'mailto:rexhep.rexhepi.5@gmail.com?subject=Echoleaf%20feedback',
  );

  final AppThemeChoice currentTheme;
  final ValueChanged<AppThemeChoice> onThemeChanged;
  final PageTurnMode pageTurnMode;
  final ValueChanged<PageTurnMode>? onPageTurnModeChanged;
  final HighlightColor defaultHighlightColor;
  final ValueChanged<HighlightColor> onDefaultHighlightColorChanged;
  final bool swipeToFlipEnabled;
  final ValueChanged<bool> onSwipeToFlipChanged;
  final ReadAlongMode readAlongMode;
  final ValueChanged<ReadAlongMode> onReadAlongModeChanged;
  final TranscriptionPerformance transcriptionPerformance;
  final ValueChanged<TranscriptionPerformance>
      onTranscriptionPerformanceChanged;
  final TranscriptionModel transcriptionModel;
  final ValueChanged<TranscriptionModel>? onTranscriptionModelChanged;
  final ExternalUrlLauncher urlLauncher;

  const SettingsScreen({
    super.key,
    required this.currentTheme,
    required this.onThemeChanged,
    this.pageTurnMode = PageTurnMode.curl,
    this.onPageTurnModeChanged,
    required this.defaultHighlightColor,
    required this.onDefaultHighlightColorChanged,
    required this.swipeToFlipEnabled,
    required this.onSwipeToFlipChanged,
    required this.readAlongMode,
    required this.onReadAlongModeChanged,
    required this.transcriptionPerformance,
    required this.onTranscriptionPerformanceChanged,
    this.transcriptionModel = TranscriptionModel.standard,
    this.onTranscriptionModelChanged,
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

  static String _pageTurnLabel(PageTurnMode m) {
    switch (m) {
      case PageTurnMode.curl:
        return 'Curl';
      case PageTurnMode.slide:
        return 'Slide';
      case PageTurnMode.none:
        return 'None';
    }
  }

  static String _pageTurnSubtitle(PageTurnMode m) {
    switch (m) {
      case PageTurnMode.curl:
        return 'Paper curl animation.';
      case PageTurnMode.slide:
        return 'Horizontal slide that follows your finger.';
      case PageTurnMode.none:
        return 'Instant page change with no animation.';
    }
  }

  static String _readAlongLabel(ReadAlongMode m) {
    switch (m) {
      case ReadAlongMode.off:
        return 'Off';
      case ReadAlongMode.word:
        return 'Word (approximate)';
      case ReadAlongMode.sentence:
        return 'Sentence';
    }
  }

  static String _modelLabel(TranscriptionModel m) {
    switch (m) {
      case TranscriptionModel.standard:
        return 'Standard (more accurate)';
      case TranscriptionModel.fast:
        return 'Fast (less accurate)';
    }
  }

  static String _modelSubtitle(TranscriptionModel m) {
    switch (m) {
      case TranscriptionModel.standard:
        return 'Default. Uses Whisper base.en for stronger word matching.';
      case TranscriptionModel.fast:
        return 'Uses Whisper tiny.en for quicker alignment on slower devices. '
            'You can re-align a book with Standard later.';
    }
  }

  static String _perfLabel(TranscriptionPerformance p) {
    switch (p) {
      case TranscriptionPerformance.max:
        return 'Max';
      case TranscriptionPerformance.balanced:
        return 'Balanced';
      case TranscriptionPerformance.light:
        return 'Low CPU';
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
    final workers = cfg.workerCount == 1
        ? '1 worker'
        : '${cfg.workerCount} workers';
    switch (p) {
      case TranscriptionPerformance.max:
        return 'Most CPU ($workers × ${cfg.threadsPerWorker} threads). '
            'Finishes sooner, but the device runs warmer.';
      case TranscriptionPerformance.balanced:
        return 'Moderate CPU ($totalThreads threads, $workers). '
            'Keeps the device responsive.';
      case TranscriptionPerformance.light:
        return 'Fewest threads ($totalThreads threads). Slower, and leaves '
            'headroom for other apps.';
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
          AppListTile(
            title: const Text('Page turn'),
            subtitle: Text(
              'Applies to taps, drags, arrow keys, and read-along.',
              style: TextStyle(color: colors.inkMuted),
            ),
          ),
          RadioGroup<PageTurnMode>(
            groupValue: pageTurnMode,
            onChanged: (v) {
              if (v != null) onPageTurnModeChanged?.call(v);
            },
            child: Column(
              children: [
                for (final mode in PageTurnMode.values)
                  AppListTile(
                    leading: Radio<PageTurnMode>(
                      value: mode,
                      activeColor: colors.accent,
                    ),
                    title: Text(_pageTurnLabel(mode)),
                    subtitle: Text(
                      _pageTurnSubtitle(mode),
                      style: TextStyle(color: colors.inkMuted),
                    ),
                    onTap: () => onPageTurnModeChanged?.call(mode),
                  ),
              ],
            ),
          ),
          if (isDesktop)
            AppSwitchTile(
              title: const Text('Swipe to turn page'),
              subtitle: const Text(
                'Off by default on desktop so text selection works. '
                'Edge taps and arrow keys still flip the page.',
              ),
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
          const AppSectionHeader('Read-along'),
          AppListTile(
            title: const Text('Follow the narration'),
            subtitle: Text(
              'Word tints each spoken word. Sentence underlines the sentence '
              'being read. Needs an aligned audiobook.',
              style: TextStyle(color: colors.inkMuted),
            ),
          ),
          RadioGroup<ReadAlongMode>(
            groupValue: readAlongMode,
            onChanged: (v) {
              if (v != null) onReadAlongModeChanged(v);
            },
            child: Column(
              children: [
                for (final mode in ReadAlongMode.values)
                  AppListTile(
                    leading: Radio<ReadAlongMode>(
                      value: mode,
                      activeColor: colors.accent,
                    ),
                    title: Text(_readAlongLabel(mode)),
                    onTap: () => onReadAlongModeChanged(mode),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const AppSectionHeader('Transcription'),
          AppListTile(
            title: const Text('Transcription model'),
            subtitle: Text(
              'Downloaded on first use. Takes effect on the next alignment.',
              style: TextStyle(color: colors.inkMuted),
            ),
          ),
          RadioGroup<TranscriptionModel>(
            groupValue: transcriptionModel,
            onChanged: (v) {
              if (v != null) onTranscriptionModelChanged?.call(v);
            },
            child: Column(
              children: [
                for (final m in TranscriptionModel.values)
                  AppListTile(
                    leading: Radio<TranscriptionModel>(
                      value: m,
                      activeColor: colors.accent,
                    ),
                    title: Text(_modelLabel(m)),
                    subtitle: Text(
                      _modelSubtitle(m),
                      style: TextStyle(color: colors.inkMuted),
                    ),
                    onTap: () => onTranscriptionModelChanged?.call(m),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          AppListTile(
            title: const Text('CPU usage'),
            subtitle: Text(
              '${_deviceSummary()} '
              'Controls how many CPU threads Whisper uses during alignment. '
              'Independent of the model above.',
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
            title: Text('Echoleaf'),
            subtitle: Text(
              'Audiobook + ebook sync reader. Cross-platform port from the Apple build.',
            ),
          ),
          AppListTile(
            title: const Text('Licences'),
            subtitle: const Text(
              'Open-source software and bundled font licences (SIL OFL 1.1).',
            ),
            trailing: Icon(
              Icons.chevron_right,
              size: 18,
              color: colors.inkMuted,
            ),
            onTap: () {
              registerBundledFontLicenses();
              showLicensePage(
                context: context,
                applicationName: 'Echoleaf',
              );
            },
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
