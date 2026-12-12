import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../annotations/annotation_types.dart';
import '../help/help_page.dart';
import '../main.dart' show AppThemeChoice;
import '../onboarding/onboarding_screen.dart';
import '../reader/page_turn_mode.dart';
import '../reader/read_along_tracker.dart';
import '../reader/reader_settings.dart';
import '../library/book_removal_backup.dart' show AppFileExporter;
import '../state/library_store.dart';
import '../theme.dart';
import '../update/update_banner.dart';
import '../update/update_service.dart';
import '../whisper/alignment_choice.dart';
import '../whisper/transcription_model.dart';
import '../whisper/whisper_transcriber.dart';
import '../widgets/app_choice_controls.dart';
import '../widgets/app_list.dart';
import 'backup_restore_page.dart';
import 'settings_shell.dart';

typedef ExternalUrlLauncher = Future<bool> Function(
  Uri uri, {
  LaunchMode mode,
});

typedef AppVersionLoader = Future<String?> Function();

typedef AlignmentModelDownloadedChecker = Future<bool> Function(
  TranscriptionModel model,
);

/// Top-level Settings folders, shared in the same order and names across all
/// platforms.
enum SettingsFolder {
  appearance(title: 'Appearance', icon: Icons.palette_outlined),
  reading(title: 'Reading', icon: Icons.menu_book_outlined),
  readAlongAndAudio(title: 'Read-along & Audio', icon: Icons.graphic_eq),
  backupRestore(
    title: 'Backup & Restore',
    icon: Icons.settings_backup_restore,
  ),
  support(title: 'Support', icon: Icons.favorite_border),
  about(title: 'About', icon: Icons.info_outline);

  const SettingsFolder({required this.title, required this.icon});

  final String title;
  final IconData icon;
}

class SettingsScreen extends StatefulWidget {
  static final Uri donateUri = Uri.parse(r'https://cash.app/$Rexhep');
  static final Uri reportProblemUri =
      Uri.parse('https://github.com/rRexhepi/echoleaf-app/issues');
  static final Uri emailDeveloperUri = Uri.parse(
    'mailto:rexhep.rexhepi.5@gmail.com?subject=Echoleaf%20feedback',
  );
  static final Uri privacyPolicyUri =
      Uri.parse('https://rrexhepi.github.io/echoleaf-app/privacy.html');

  final AppThemeChoice currentTheme;
  final ValueChanged<AppThemeChoice> onThemeChanged;
  final PageTurnMode pageTurnMode;
  final ValueChanged<PageTurnMode>? onPageTurnModeChanged;
  final HighlightColor defaultHighlightColor;
  final ValueChanged<HighlightColor> onDefaultHighlightColorChanged;
  final bool swipeToFlipEnabled;
  final ValueChanged<bool> onSwipeToFlipChanged;

  /// Platform capability passed by the caller: desktop exposes the "Swipe to
  /// turn page" preference, while mobile hides it.
  final bool supportsSwipeToFlip;
  final ReadAlongMode readAlongMode;
  final ValueChanged<ReadAlongMode> onReadAlongModeChanged;
  final AlignmentChoice alignmentChoice;
  final ValueChanged<AlignmentChoice>? onAlignmentChoiceChanged;
  final ExternalUrlLauncher urlLauncher;

  /// Optional preloaded package version (e.g. `'0.2.2'` or `'v0.2.2'`). When
  /// omitted, [SettingsScreen] loads it asynchronously via [appVersionLoader]
  /// (defaulting to `PackageInfo.fromPlatform()`).
  final String? appVersion;
  final AppVersionLoader? appVersionLoader;

  /// Checks whether the ONNX/token cache files for a given
  /// [TranscriptionModel] exist on disk. Defaults to
  /// [WhisperTranscriber.isModelCachedOnDisk].
  final AlignmentModelDownloadedChecker? modelDownloadedChecker;
  final UpdateController? updateController;

  /// The library Backup & Restore works on; the folder is hidden without it.
  final LibraryStore? libraryStore;
  @visibleForTesting
  final AppFileExporter? backupExporter;
  @visibleForTesting
  final BackupFilePicker? backupPicker;
  @visibleForTesting
  final bool? mobileFormFactorOverride;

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
    this.supportsSwipeToFlip = false,
    required this.readAlongMode,
    required this.onReadAlongModeChanged,
    this.alignmentChoice = AlignmentChoice.normal,
    this.onAlignmentChoiceChanged,
    this.urlLauncher = launchUrl,
    this.appVersion,
    this.appVersionLoader,
    this.modelDownloadedChecker,
    this.updateController,
    this.libraryStore,
    @visibleForTesting this.backupExporter,
    @visibleForTesting this.backupPicker,
    @visibleForTesting this.mobileFormFactorOverride,
  });

  static const List<AppThemeChoice> themeDisplayOrder = [
    AppThemeChoice.reading,
    AppThemeChoice.light,
    AppThemeChoice.dark,
    AppThemeChoice.system,
  ];

  static const List<ReadAlongMode> readAlongDisplayOrder = [
    ReadAlongMode.word,
    ReadAlongMode.sentence,
    ReadAlongMode.off,
  ];

  static String themeLabel(AppThemeChoice c) {
    switch (c) {
      case AppThemeChoice.reading:
        return 'Match reading theme';
      case AppThemeChoice.light:
        return 'Light';
      case AppThemeChoice.dark:
        return 'Dark';
      case AppThemeChoice.system:
        return 'Match Device';
    }
  }

  static String themeNote(AppThemeChoice c) {
    switch (c) {
      case AppThemeChoice.reading:
        return 'Follows your current reading theme across the app.';
      case AppThemeChoice.light:
        return 'Always use the light appearance.';
      case AppThemeChoice.dark:
        return 'Always use the dark appearance.';
      case AppThemeChoice.system:
        return 'Matches your device appearance.';
    }
  }

  /// The App theme footer, word for word as Apple's Settings › Appearance.
  static const appThemeFooter = 'Page colors and fonts are in Aa in the reader.';

  static String get readerThemesNote =>
      'Try ${ReaderTheme.sage.label} or ${ReaderTheme.midnight.label}. '
      'Use ${ReaderTheme.system.label} to follow your device’s appearance, '
      'or choose ${ReaderTheme.custom.label} to make your own theme.';

  static String pageTurnLabel(PageTurnMode m) {
    switch (m) {
      case PageTurnMode.curl:
        return 'Curl';
      case PageTurnMode.slide:
        return 'Slide';
      case PageTurnMode.none:
        return 'None';
    }
  }

  static String pageTurnSubtitle(PageTurnMode m) {
    switch (m) {
      case PageTurnMode.curl:
        return 'Paper curl animation.';
      case PageTurnMode.slide:
        return 'Horizontal slide that follows your finger.';
      case PageTurnMode.none:
        return 'Instant page change with no animation.';
    }
  }

  static String readAlongLabel(ReadAlongMode m) {
    switch (m) {
      case ReadAlongMode.off:
        return 'Off';
      case ReadAlongMode.word:
        return 'Word';
      case ReadAlongMode.sentence:
        return 'Sentence';
    }
  }

  static String readAlongNote(ReadAlongMode m) {
    switch (m) {
      case ReadAlongMode.word:
        return 'Tints each spoken word (approximate). Needs an aligned audiobook.';
      case ReadAlongMode.sentence:
        return 'Underlines the sentence being read. Needs an aligned audiobook.';
      case ReadAlongMode.off:
        return 'Read-along highlighting is turned off.';
    }
  }

  static String? formatVersion(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    return trimmed.startsWith('v') ? trimmed : 'v$trimmed';
  }

  static Future<String?> _defaultLoadAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return info.version;
    } catch (_) {
      return null;
    }
  }

  static Future<bool> _defaultIsModelDownloaded(
    TranscriptionModel model,
  ) async {
    try {
      return await WhisperTranscriber.isModelCachedOnDisk(model);
    } catch (_) {
      return false;
    }
  }

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SettingsFolder _selectedFolder = SettingsFolder.appearance;
  final ValueNotifier<int> _detailRevision = ValueNotifier<int>(0);
  bool _detailRouteOpen = false;
  bool _detailSyncScheduled = false;
  String? _loadedVersion;
  final Map<TranscriptionModel, bool> _modelDownloaded = {};
  int _cacheCheckGeneration = 0;
  bool _cacheCheckInFlight = false;

  @override
  void initState() {
    super.initState();
    _loadedVersion = SettingsScreen.formatVersion(widget.appVersion);
    if (_loadedVersion == null) {
      unawaited(_loadVersion());
    }
    widget.updateController?.addListener(_onUpdateChanged);
    unawaited(_refreshModelCacheStatus());
  }

  void _onUpdateChanged() {
    if (!mounted) return;
    setState(() {});
    if (_detailRouteOpen) _scheduleDetailSync();
  }

  @override
  void didUpdateWidget(SettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.appVersion != oldWidget.appVersion) {
      final formatted = SettingsScreen.formatVersion(widget.appVersion);
      if (formatted != null) {
        _loadedVersion = formatted;
      } else if (widget.appVersionLoader != oldWidget.appVersionLoader) {
        _loadedVersion = null;
        unawaited(_loadVersion());
      }
    } else if (widget.appVersionLoader != oldWidget.appVersionLoader &&
        widget.appVersion == null) {
      unawaited(_loadVersion());
    }
    if (widget.modelDownloadedChecker != oldWidget.modelDownloadedChecker) {
      _modelDownloaded.clear();
      unawaited(_refreshModelCacheStatus());
    } else if (widget.alignmentChoice != oldWidget.alignmentChoice) {
      unawaited(_refreshModelCacheStatus());
    } else if (_selectedFolder == SettingsFolder.readAlongAndAudio &&
        _modelDownloaded[widget.alignmentChoice.model] != true &&
        !_cacheCheckInFlight) {
      // Re-check when a parent rebuild (e.g. LibraryStore alignment start/end
      // notifications) happens while Read-along & Audio is open and the model
      // isn't cached yet.
      unawaited(_refreshModelCacheStatus());
    }
    if (widget.updateController != oldWidget.updateController) {
      oldWidget.updateController?.removeListener(_onUpdateChanged);
      widget.updateController?.addListener(_onUpdateChanged);
    }
    if (_detailRouteOpen) {
      _scheduleDetailSync();
    }
  }

  @override
  void dispose() {
    widget.updateController?.removeListener(_onUpdateChanged);
    _detailRevision.dispose();
    super.dispose();
  }

  void _scheduleDetailSync() {
    if (_detailSyncScheduled) return;
    _detailSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _detailSyncScheduled = false;
      if (!mounted || !_detailRouteOpen) return;
      _detailRevision.value++;
    });
  }

  Future<void> _loadVersion() async {
    final loader =
        widget.appVersionLoader ?? SettingsScreen._defaultLoadAppVersion;
    String? raw;
    try {
      raw = await loader();
    } catch (_) {
      raw = null;
    }
    final formatted = SettingsScreen.formatVersion(raw);
    if (!mounted || formatted == _loadedVersion) return;
    setState(() => _loadedVersion = formatted);
    if (_detailRouteOpen) _scheduleDetailSync();
  }

  Future<void> _refreshModelCacheStatus() async {
    final generation = ++_cacheCheckGeneration;
    _cacheCheckInFlight = true;
    final checker =
        widget.modelDownloadedChecker ??
        SettingsScreen._defaultIsModelDownloaded;
    final results = <TranscriptionModel, bool>{};
    try {
      for (final model in TranscriptionModel.values) {
        try {
          results[model] = await checker(model);
        } catch (_) {
          results[model] = false;
        }
      }
    } finally {
      if (generation == _cacheCheckGeneration) {
        _cacheCheckInFlight = false;
      }
    }
    if (!mounted || generation != _cacheCheckGeneration) return;
    final changed =
        _modelDownloaded.length != results.length ||
        results.entries.any((e) => _modelDownloaded[e.key] != e.value);
    if (!changed) return;
    setState(() {
      _modelDownloaded
        ..clear()
        ..addAll(results);
    });
    if (_detailRouteOpen) _scheduleDetailSync();
  }

  String? _folderSummary(SettingsFolder folder) {
    switch (folder) {
      case SettingsFolder.appearance:
        return SettingsScreen.themeLabel(widget.currentTheme);
      case SettingsFolder.reading:
        return '${SettingsScreen.pageTurnLabel(widget.pageTurnMode)} · '
            '${widget.defaultHighlightColor.label}';
      case SettingsFolder.readAlongAndAudio:
        return '${SettingsScreen.readAlongLabel(widget.readAlongMode)} · '
            '${widget.alignmentChoice.title}';
      case SettingsFolder.backupRestore:
      case SettingsFolder.support:
        return null;
      case SettingsFolder.about:
        final version = _effectiveLoadedVersion;
        if (widget.updateController?.availableRelease != null) {
          return version == null
              ? 'Update available'
              : '$version · Update available';
        }
        return version;
    }
  }

  String? get _effectiveLoadedVersion =>
      _loadedVersion ??
      SettingsScreen.formatVersion(
        widget.updateController?.currentVersion?.canonical,
      );

  String? _folderSemanticSummary(SettingsFolder folder) {
    switch (folder) {
      case SettingsFolder.appearance:
        return SettingsScreen.themeLabel(widget.currentTheme);
      case SettingsFolder.reading:
        return '${SettingsScreen.pageTurnLabel(widget.pageTurnMode)}, '
            '${widget.defaultHighlightColor.label}';
      case SettingsFolder.readAlongAndAudio:
        return '${SettingsScreen.readAlongLabel(widget.readAlongMode)}, '
            '${widget.alignmentChoice.title}';
      case SettingsFolder.backupRestore:
      case SettingsFolder.support:
        return null;
      case SettingsFolder.about:
        final version = _effectiveLoadedVersion;
        if (widget.updateController?.availableRelease != null) {
          return version == null
              ? 'Update available'
              : '$version, Update available';
        }
        return version;
    }
  }

  void _selectFolder(SettingsFolder folder, {required bool isWide}) {
    if (folder == SettingsFolder.readAlongAndAudio) {
      unawaited(_refreshModelCacheStatus());
    }
    if (isWide) {
      if (_selectedFolder != folder) {
        setState(() => _selectedFolder = folder);
      }
      return;
    }
    _openFolderRoute(folder);
  }

  void _pushSelectedFolderForNarrow() {
    if (!mounted || _detailRouteOpen) return;
    if (_selectedFolder == SettingsFolder.readAlongAndAudio) {
      unawaited(_refreshModelCacheStatus());
    }
    _openFolderRoute(_selectedFolder);
  }

  void _openFolderRoute(SettingsFolder folder) {
    if (_detailRouteOpen) return;
    if (_selectedFolder != folder) {
      setState(() => _selectedFolder = folder);
    }
    _detailRouteOpen = true;
    Navigator.of(context)
        .push<void>(
          MaterialPageRoute<void>(
            builder: (_) => SettingsDetailRoutePage(
              title: folder.title,
              revision: _detailRevision,
              mobileFormFactorOverride: widget.mobileFormFactorOverride,
              bodyBuilder: (routeContext) {
                if (!mounted) return const SizedBox.shrink();
                return _buildFolderDetail(routeContext, false, folder: folder);
              },
            ),
          ),
        )
        .whenComplete(() {
          _detailRouteOpen = false;
        });
  }

  Future<void> _openSupportLink(BuildContext context, Uri uri) async {
    bool launched = false;
    try {
      launched = await widget.urlLauncher(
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
    return SettingsShell(
      rootTitle: 'Settings',
      detailTitle: _selectedFolder.title,
      onExitSettings: () => Navigator.of(context).pop(),
      onCollapseToNarrow: _pushSelectedFolderForNarrow,
      folderListBuilder: _buildFolderList,
      detailBuilder: (context, isWide) => _buildFolderDetail(context, isWide),
      mobileFormFactorOverride: widget.mobileFormFactorOverride,
    );
  }

  /// The folders shown: Backup & Restore needs the library.
  List<SettingsFolder> get _folders => [
    for (final folder in SettingsFolder.values)
      if (folder != SettingsFolder.backupRestore || widget.libraryStore != null)
        folder,
  ];

  Widget _buildFolderList(BuildContext context, bool isWide) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return ListView.separated(
      key: const PageStorageKey<String>('settings_folder_list'),
      padding: EdgeInsets.fromLTRB(0, 8, 0, 16 + bottomInset),
      itemCount: _folders.length,
      separatorBuilder: (context, _) => Divider(
        height: 1,
        indent: 62,
        color: context.colors.hairline,
      ),
      itemBuilder: (context, index) {
        final folder = _folders[index];
        return AppFolderTile(
          icon: folder.icon,
          title: folder.title,
          summary: _folderSummary(folder),
          semanticSummary: _folderSemanticSummary(folder),
          selected: isWide && folder == _selectedFolder,
          showChevron: !isWide,
          onTap: () => _selectFolder(folder, isWide: isWide),
        );
      },
    );
  }

  Widget _buildFolderDetail(
    BuildContext context,
    bool isWide, {
    SettingsFolder? folder,
  }) {
    final activeFolder = folder ?? _selectedFolder;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final children = switch (activeFolder) {
      SettingsFolder.appearance => _buildAppearanceFolder(context),
      SettingsFolder.reading => _buildReadingFolder(context),
      SettingsFolder.readAlongAndAudio => _buildReadAlongFolder(context),
      SettingsFolder.backupRestore => [
        if (widget.libraryStore != null)
          BackupRestoreFolder(
            store: widget.libraryStore!,
            exporter: widget.backupExporter,
            picker: widget.backupPicker,
          ),
      ],
      SettingsFolder.support => _buildSupportFolder(context),
      SettingsFolder.about => _buildAboutFolder(context),
    };
    return ListView(
      key: PageStorageKey<SettingsFolder>(activeFolder),
      padding: EdgeInsets.fromLTRB(0, 8, 0, 16 + bottomInset),
      children: children,
    );
  }

  List<Widget> _buildAppearanceFolder(BuildContext context) {
    final colors = context.colors;
    final noteStyle = TextStyle(color: colors.inkMuted, fontSize: 13);
    return [
      AppChoicePicker<AppThemeChoice>(
        label: 'App theme',
        values: SettingsScreen.themeDisplayOrder,
        selected: widget.currentTheme,
        titleOf: SettingsScreen.themeLabel,
        noteOf: SettingsScreen.themeNote,
        onChanged: widget.onThemeChanged,
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(
          SettingsScreen.themeNote(widget.currentTheme),
          style: TextStyle(color: colors.inkMuted, fontSize: 12),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(SettingsScreen.appThemeFooter, style: noteStyle),
      ),
      Divider(height: 24, indent: 16, endIndent: 16, color: colors.hairline),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Text(SettingsScreen.readerThemesNote, style: noteStyle),
      ),
    ];
  }

  List<Widget> _buildReadingFolder(BuildContext context) {
    final colors = context.colors;
    return [
      _ControlBlock(
        label: 'Page turn',
        control: AppSegmentedControl<PageTurnMode>(
          values: PageTurnMode.values,
          selected: widget.pageTurnMode,
          labelOf: SettingsScreen.pageTurnLabel,
          onChanged: (mode) => widget.onPageTurnModeChanged?.call(mode),
        ),
        note:
            '${SettingsScreen.pageTurnSubtitle(widget.pageTurnMode)} '
            'Applies to taps, drags, arrow keys, and read-along.',
      ),
      if (widget.supportsSwipeToFlip) ...[
        Divider(height: 16, indent: 16, endIndent: 16, color: colors.hairline),
        AppSwitchTile(
          title: const Text('Swipe to turn page'),
          subtitle: const Text(
            'Off by default on desktop so text selection works. '
            'Edge taps and arrow keys still flip the page.',
          ),
          value: widget.swipeToFlipEnabled,
          onChanged: widget.onSwipeToFlipChanged,
        ),
      ],
      Divider(height: 16, indent: 16, endIndent: 16, color: colors.hairline),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Default highlight color',
                    style: TextStyle(
                      color: colors.ink,
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Text(
                  widget.defaultHighlightColor.label,
                  style: TextStyle(color: colors.inkMuted, fontSize: 13),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _HighlightSwatchRow(
              selected: widget.defaultHighlightColor,
              onChanged: widget.onDefaultHighlightColorChanged,
              colors: colors,
            ),
            const SizedBox(height: 8),
            Text(
              'Used when you highlight from the text-selection menu.',
              style: TextStyle(color: colors.inkMuted, fontSize: 12),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildReadAlongFolder(BuildContext context) {
    final colors = context.colors;
    final model = widget.alignmentChoice.model;
    final downloaded = _modelDownloaded[model] ?? false;

    return [
      _ControlBlock(
        label: 'Follow the narration',
        control: AppSegmentedControl<ReadAlongMode>(
          values: SettingsScreen.readAlongDisplayOrder,
          selected: widget.readAlongMode,
          labelOf: SettingsScreen.readAlongLabel,
          onChanged: widget.onReadAlongModeChanged,
        ),
        note: SettingsScreen.readAlongNote(widget.readAlongMode),
      ),
      Divider(height: 20, indent: 16, endIndent: 16, color: colors.hairline),
      AppChoicePicker<AlignmentChoice>(
        label: 'Alignment',
        values: AlignmentChoice.values,
        selected: widget.alignmentChoice,
        titleOf: (c) => c.title,
        noteOf: (c) => c.note,
        onChanged: (choice) => widget.onAlignmentChoiceChanged?.call(choice),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
        child: Text(
          widget.alignmentChoice.note,
          style: TextStyle(color: colors.inkMuted, fontSize: 12),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                downloaded
                    ? Icons.check_circle_outline
                    : Icons.download_outlined,
                size: 16,
                color: downloaded ? colors.accent : colors.inkMuted,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                downloaded
                    ? 'Alignment model downloaded (${model.modelName}). '
                        'Takes effect on the next alignment.'
                    : 'Model downloads on first use (${model.downloadSizeLabel}). '
                        'Takes effect on the next alignment.',
                style: TextStyle(color: colors.inkMuted, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    ];
  }

  void _openHelp(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const HowToUseEcholeafScreen()),
    );
  }

  /// Replays the welcome tour. It never runs first-run setup again and never
  /// opens the import picker: Close or Done just leave it.
  void _showWelcomeAgain(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (route) => OnboardingScreen(
          replay: true,
          onDone: () => Navigator.of(route).maybePop(),
        ),
      ),
    );
  }

  List<Widget> _buildSupportFolder(BuildContext context) {
    return [
      _SupportLinkTile(
        icon: Icons.help_outline,
        label: kHowToUseEcholeafTitle,
        link: false,
        onTap: () => _openHelp(context),
      ),
      _SupportLinkTile(
        icon: Icons.replay,
        label: 'Show Welcome Again',
        link: false,
        onTap: () => _showWelcomeAgain(context),
      ),
      _SupportLinkTile(
        icon: Icons.favorite_border,
        label: 'Donate',
        onTap: () => _openSupportLink(context, SettingsScreen.donateUri),
      ),
      _SupportLinkTile(
        icon: Icons.bug_report_outlined,
        label: 'Report a problem',
        onTap: () =>
            _openSupportLink(context, SettingsScreen.reportProblemUri),
      ),
      _SupportLinkTile(
        icon: Icons.mail_outline,
        label: 'Email the developer',
        onTap: () =>
            _openSupportLink(context, SettingsScreen.emailDeveloperUri),
      ),
      _SupportLinkTile(
        icon: Icons.privacy_tip_outlined,
        label: 'Privacy Policy',
        onTap: () =>
            _openSupportLink(context, SettingsScreen.privacyPolicyUri),
      ),
    ];
  }

  List<Widget> _buildAboutFolder(BuildContext context) {
    final colors = context.colors;
    final version = _effectiveLoadedVersion;
    final controller = widget.updateController;
    final availableRelease =
        controller != null &&
            controller.enabled &&
            controller.state != UpdateCheckState.failed &&
            controller.state != UpdateCheckState.checking
        ? controller.availableRelease
        : null;

    return [
      AppListTile(
        title: const Text('Version'),
        trailing: Text(
          version ?? '—',
          style: TextStyle(color: colors.inkMuted, fontSize: 14),
        ),
      ),
      if (controller != null) ...[
        Divider(height: 1, indent: 16, endIndent: 16, color: colors.hairline),
        AppSwitchTile(
          title: const Text('Check for updates'),
          subtitle: Text(
            controller.enabled
                ? 'Checks GitHub once a day for new releases.'
                : 'Off. Echoleaf will not contact GitHub.',
          ),
          value: controller.enabled,
          onChanged: (value) => unawaited(controller.setEnabled(value)),
        ),
        Divider(height: 1, indent: 16, endIndent: 16, color: colors.hairline),
        Semantics(
          button: true,
          enabled: controller.enabled && !controller.isChecking,
          child: AppListTile(
            title: Text(
              'Check now',
              style: TextStyle(
                color: controller.enabled && !controller.isChecking
                    ? colors.accent
                    : colors.inkMuted,
                fontWeight: FontWeight.w500,
              ),
            ),
            subtitle: Text(controller.statusMessage),
            trailing: controller.isChecking
                ? SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colors.accent,
                    ),
                  )
                : Icon(
                    Icons.refresh,
                    size: 18,
                    color: controller.enabled && !controller.isChecking
                        ? colors.accent
                        : colors.inkMuted,
                  ),
            onTap: controller.enabled && !controller.isChecking
                ? () => unawaited(controller.checkNow())
                : null,
          ),
        ),
        if (availableRelease != null)
          UpdateNoticeBanner(
            release: availableRelease,
            downloadUri: controller.downloadUri,
            urlLauncher: widget.urlLauncher,
            announceOnce: false,
            margin: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          ),
      ],
      Divider(height: 1, indent: 16, endIndent: 16, color: colors.hairline),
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
            applicationVersion: version,
          );
        },
      ),
    ];
  }
}

class _ControlBlock extends StatelessWidget {
  final String label;
  final Widget control;
  final String note;

  const _ControlBlock({
    required this.label,
    required this.control,
    required this.note,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: colors.ink,
              fontSize: 14,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 10),
          control,
          const SizedBox(height: 8),
          Text(
            note,
            style: TextStyle(color: colors.inkMuted, fontSize: 12),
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

  /// Opens a web page or mail (a link), or a page inside the app (a button).
  final bool link;

  const _SupportLinkTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.link = true,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      link: link,
      button: !link,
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
    return Wrap(
      spacing: 12,
      runSpacing: 8,
      children: [
        for (final c in HighlightColor.values)
          Semantics(
            container: true,
            button: true,
            selected: c == selected,
            inMutuallyExclusiveGroup: true,
            label: c.label,
            child: Tooltip(
              message: c.label,
              excludeFromSemantics: true,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: () => onChanged(c),
                child: ExcludeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: c.swatch,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: c == selected ? colors.ink : colors.hairline,
                          width: c == selected ? 2.5 : 1,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
