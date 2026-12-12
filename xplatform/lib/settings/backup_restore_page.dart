import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;
import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../backup/backup_errors.dart';
import '../backup/backup_format.dart';
import '../backup/backup_settings_store.dart';
import '../backup/backup_worker.dart';
import '../backup/free_space.dart';
import '../library/book_removal_backup.dart' show AppFileExporter;
import '../platform/form_factor.dart';
import '../state/library_store.dart';
import '../theme.dart';
import '../widgets/app_dialog.dart';
import '../widgets/app_file_io.dart';
import '../widgets/app_list.dart';

/// Picks a backup file to restore; the same shape as `pickAppFile`.
typedef BackupFilePicker =
    Future<File?> Function({
      required String dialogTitle,
      required List<String> allowedExtensions,
    });

/// Restores settings.json; the same shape as `restoreBackupSettings`.
typedef BackupSettingsRestorer =
    Future<Object?> Function(
      SharedPreferences prefs,
      Object? settings, {
      LibraryStore? store,
    });

/// Android's file picker copies a picked file into the app cache and keeps
/// it until asked; a backup can be gigabytes. Deletes [picked] when it is
/// such a copy (inside [cache]), and nothing else: another picker copy may
/// still be in use (an audio attach reading its parts).
Future<void> deletePickedBackupCopy(
  File? picked, {
  required Directory cache,
}) async {
  if (picked == null) return;
  final folder = cache.absolute.uri.normalizePath().path;
  final file = picked.absolute.uri.normalizePath().path;
  final inCache = file.startsWith(folder.endsWith('/') ? folder : '$folder/');
  if (!inCache) return;
  try {
    if (await picked.exists()) await picked.delete();
  } catch (_) {}
}

Future<void> _deletePickedCopy(File? picked) async {
  if (!Platform.isAndroid || picked == null) return;
  try {
    await deletePickedBackupCopy(picked, cache: await getTemporaryDirectory());
  } catch (_) {}
}

String _books(int n) => n == 1 ? '1 book' : '$n books';

/// The restore end summary (FORMAT.md section 13), in its order: restored,
/// waiting for files (not here), here waiting for audio, settings, notes,
/// then one `{title}: {reason}` line per skipped book and per note.
List<String> restoreSummaryLines(
  LibraryRestoreReport report, {
  required bool settingsIncluded,
}) => [
  'Restored ${_books(report.restored)}.',
  if (report.waiting > 0) '${report.waiting} waiting for their files.',
  if (report.waitingForAudio > 0)
    '${report.waitingForAudio} here waiting for their audio.',
  if (settingsIncluded)
    report.settingsRestored
        ? 'Settings and themes restored.'
        : 'Settings and themes not restored: '
              '${report.settingsNotRestoredReason ?? 'they could not be saved here'}.',
  if (report.notesNotRestored > 0)
    '${report.notesNotRestored} notes could not be restored.',
  for (final skip in report.skipped) '${skip.title}: ${skip.reason}',
  for (final note in report.notes)
    if (note.reason.isNotEmpty) '${note.title}: ${note.reason}',
];

/// The backup end summary (FORMAT.md section 13), then a line for each
/// book whose read-along could not be saved.
List<String> backupSummaryLines(LibraryBackupResult result) => [
  'Backed up ${_books(result.books)}.',
  if (result.notesNotBackedUp > 0)
    '${result.notesNotBackedUp} notes could not be backed up.',
  for (final title in result.syncNotBackedUp)
    '$title: its read-along could not be backed up',
];

/// Settings > Backup & Restore (brief 41): Back Up Library…, Restore from
/// Backup…, the last backup's date, and the books waiting for their files.
class BackupRestoreFolder extends StatefulWidget {
  const BackupRestoreFolder({
    super.key,
    required this.store,
    this.exporter,
    this.picker,
    this.appVersion,
    this.clearPickedFiles,
    this.restoreSettings,
  });

  final LibraryStore store;
  final AppFileExporter? exporter;
  final BackupFilePicker? picker;
  final Future<String> Function()? appVersion;
  final Future<void> Function(File? picked)? clearPickedFiles;
  final BackupSettingsRestorer? restoreSettings;

  @override
  State<BackupRestoreFolder> createState() => _BackupRestoreFolderState();
}

enum _BackupKind { data, dataAndFiles }

class _BackupRestoreFolderState extends State<BackupRestoreFolder> {
  DateTime? _lastBackup;
  List<PendingBackupEntry> _waiting = const [];
  bool _busy = false;

  /// The file picked for the restore running now.
  File? _picked;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    DateTime? last;
    try {
      last = lastLibraryBackupAt(await SharedPreferences.getInstance());
    } catch (_) {}
    List<PendingBackupEntry> waiting = const [];
    try {
      waiting = await widget.store.pendingBackupEntries();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _lastBackup = last;
      _waiting = waiting;
    });
  }

  Future<String> _version() async {
    final override = widget.appVersion;
    if (override != null) return override();
    try {
      return (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      return '0.0.0';
    }
  }

  static String _date(DateTime when) {
    const months = [
      'January', 'February', 'March', 'April', 'May', 'June', 'July',
      'August', 'September', 'October', 'November', 'December',
    ];
    final local = when.toLocal();
    return '${months[local.month - 1]} ${local.day}, ${local.year}';
  }

  Future<void> _message(String title, String message) => showAppDialog<void>(
    context: context,
    builder: (dialog) => _dialogFrame(
      dialog,
      title: title,
      content: SingleChildScrollView(
        child: Text(message, style: TextStyle(color: dialog.colors.inkSoft)),
      ),
      actions: [
        TextButton(
          key: const ValueKey<String>('backup_message_ok'),
          onPressed: () => Navigator.of(dialog).pop(),
          child: Text('OK', style: TextStyle(color: dialog.colors.accent)),
        ),
      ],
    ),
  );

  // Back Up Library…

  Future<void> _backUp() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final data = await widget.store.estimateLibraryBackup(withFiles: false);
      final files = await widget.store.estimateLibraryBackup(withFiles: true);
      if (!mounted) return;
      final kind = await _askBackupKind(data, files);
      if (kind == null || !mounted) return;
      final withFiles = kind == _BackupKind.dataAndFiles;
      final prefs = await SharedPreferences.getInstance();
      final settings = await settingsForBackup(prefs);
      final version = await _version();
      if (!mounted) return;
      final cancel = LibraryBackupCancel();
      final progress = ValueNotifier<LibraryBackupProgress>(
        const LibraryBackupProgress('Getting your books ready'),
      );
      LibraryBackupResult? result;
      final exporter = widget.exporter ?? shareOrSaveAppFile;
      final now = DateTime.now();
      final AppFileExportOutcome outcome;
      try {
        outcome = await exporter(
          context: context,
          dialogTitle: 'Back Up Library',
          fileName: BackupFormat.fileName(now),
          mimeType: 'application/zip',
          allowedExtensions: const [BackupFormat.fileExtension],
          writeFile: (destination) async {
            if (!mounted) throw const BackupCancelled();
            final dialog = _showProgress(
              title: 'Backing Up',
              progress: progress,
              onCancel: cancel.cancel,
            );
            try {
              result = await widget.store.writeLibraryBackup(
                destination,
                withFiles: withFiles,
                appVersion: version,
                settings: settings,
                tempCopy: isMobile,
                cancel: cancel,
                onProgress: (p) => progress.value = p,
              );
            } finally {
              _closeProgress(dialog);
            }
          },
        );
      } on BackupCancelled {
        return;
      } on LibraryBackupFailure catch (error) {
        if (mounted) await _message('Backup not saved', error.message);
        return;
      } catch (error) {
        if (mounted) {
          await _message('Backup not saved', 'The backup could not be saved.');
        }
        return;
      } finally {
        progress.dispose();
      }
      final done = result;
      if (done == null ||
          outcome == AppFileExportOutcome.cancelled ||
          !mounted) {
        return;
      }
      await rememberLibraryBackup(prefs, now);
      await _refresh();
      if (!mounted) return;
      await _message('Backup saved', backupSummaryLines(done).join('\n'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<_BackupKind?> _askBackupKind(
    LibraryBackupEstimate data,
    LibraryBackupEstimate files,
  ) {
    var selected = _BackupKind.data;
    return showAppDialog<_BackupKind>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialog) {
          final colors = context.colors;
          Widget option(_BackupKind kind, String title, String note) {
            final on = selected == kind;
            return Semantics(
              container: true,
              selected: on,
              inMutuallyExclusiveGroup: true,
              button: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setDialog(() => selected = kind),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        on ? Icons.radio_button_checked : Icons.radio_button_off,
                        size: 20,
                        color: on ? colors.accent : colors.inkMuted,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: TextStyle(color: colors.ink, fontSize: 14)),
                            const SizedBox(height: 2),
                            Text(note, style: TextStyle(color: colors.inkMuted, fontSize: 12)),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          return _dialogFrame(
            context,
            title: 'Back Up Library',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                option(
                  _BackupKind.data,
                  'Library data (small)',
                  'Notes, places, read-along and settings for '
                      '${data.books == 1 ? '1 book' : '${data.books} books'}. '
                      'About ${formatBackupSize(data.totalBytes)}.',
                ),
                option(
                  _BackupKind.dataAndFiles,
                  'Library data plus book and audio files',
                  'Everything, ready for a new device. '
                      'About ${formatBackupSize(files.totalBytes)}.',
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(),
                child: Text('Cancel', style: TextStyle(color: colors.inkSoft)),
              ),
              TextButton(
                key: const ValueKey<String>('backup_continue'),
                onPressed: () => Navigator.of(dialog).pop(selected),
                child: Text('Continue', style: TextStyle(color: colors.accent)),
              ),
            ],
          );
        },
      ),
    );
  }

  // Restore from Backup…

  Future<void> _restore() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _restoreFlow();
    } finally {
      // The picked copy (Android keeps one in the cache) is not needed
      // once the restore is over, whatever happened.
      await (widget.clearPickedFiles ?? _deletePickedCopy)(_picked);
      _picked = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFlow() async {
    final pick = widget.picker ?? pickAppFile;
    final File? file;
    try {
      file = await pick(
        dialogTitle: 'Restore from Backup',
        allowedExtensions: const [BackupFormat.fileExtension],
      );
      _picked = file;
    } catch (error) {
      if (mounted) {
        await _message(
          'Restore',
          isOutOfSpace(error)
              ? 'There is not enough free space for this.'
              : 'The backup file could not be opened.',
        );
      }
      return;
    }
    if (file == null || !mounted) return;
    final reading = ValueNotifier<LibraryBackupProgress>(
      const LibraryBackupProgress('Reading the backup'),
    );
    final readingDialog = _showProgress(title: 'Restore', progress: reading);
    LibraryRestorePreview preview;
    try {
      preview = await widget.store.previewLibraryRestore(file);
    } on BackupArchiveRefused catch (error) {
      _closeProgress(readingDialog);
      reading.dispose();
      if (mounted) await _message('Cannot restore', error.message);
      return;
    } catch (_) {
      _closeProgress(readingDialog);
      reading.dispose();
      if (mounted) await _message('Cannot restore', BackupMessages.notValid);
      return;
    }
    _closeProgress(readingDialog);
    reading.dispose();
    if (!mounted) return;
    final choice = await _askRestore(preview);
    if (choice == null || !mounted) return;
    final progress = ValueNotifier<LibraryBackupProgress>(
      const LibraryBackupProgress('Restoring'),
    );
    final dialog = _showProgress(title: 'Restoring', progress: progress);
    LibraryRestoreReport report;
    try {
      report = await widget.store.restoreLibraryBackup(
        preview,
        placesChoice: choice.places,
        onProgress: (p) => progress.value = p,
      );
    } catch (error) {
      _closeProgress(dialog);
      progress.dispose();
      if (mounted) {
        await _message(
          'Cannot restore',
          error is LibraryBackupFailure
              ? error.message
              : 'The backup could not be restored.',
        );
      }
      return;
    }
    if (!preview.settingsIncluded) {
      // Nothing to say about settings.
    } else if (!choice.settings) {
      report.settingsNotRestoredReason = 'you chose to leave them out';
    } else {
      // Its own step: a settings failure leaves the books restored and is
      // said in the summary.
      try {
        final settings = await widget.store.readBackupSettings(preview);
        if (settings == null) {
          report.settingsNotRestoredReason =
              "the backup's settings could not be read";
        } else {
          await (widget.restoreSettings ?? restoreBackupSettings)(
            await SharedPreferences.getInstance(),
            settings,
            store: widget.store,
          );
          report.settingsRestored = true;
        }
      } catch (error) {
        debugPrint('library restore: settings not restored: $error');
        report.settingsRestored = false;
        report.settingsNotRestoredReason = 'they could not be saved here';
      }
    }
    _closeProgress(dialog);
    progress.dispose();
    await _refresh();
    if (!mounted) return;
    await _message(
      'Restore finished',
      restoreSummaryLines(
        report,
        settingsIncluded: preview.settingsIncluded,
      ).join('\n'),
    );
  }

  Future<({bool settings, PlacesChoice places})?> _askRestore(
    LibraryRestorePreview preview,
  ) {
    var settings = true;
    var places = PlacesChoice.keepMine;
    return showAppDialog<({bool settings, PlacesChoice places})>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialog) {
          final colors = context.colors;
          final lineStyle = TextStyle(color: colors.inkSoft, fontSize: 14);
          Widget placeOption(PlacesChoice value, String label) {
            final on = places == value;
            return Semantics(
              container: true,
              selected: on,
              inMutuallyExclusiveGroup: true,
              button: true,
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: () => setDialog(() => places = value),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        on ? Icons.radio_button_checked : Icons.radio_button_off,
                        size: 20,
                        color: on ? colors.accent : colors.inkMuted,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(label, style: TextStyle(color: colors.ink, fontSize: 14)),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }

          final needFiles = preview.needFiles;
          return _dialogFrame(
            context,
            title: 'Restore from Backup',
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('This backup has ${_books(preview.bookCount)}.', style: lineStyle),
                  if (preview.alreadyHere > 0)
                    Text(
                      preview.alreadyHere == 1
                          ? '1 is already here.'
                          : '${preview.alreadyHere} are already here.',
                      style: lineStyle,
                    ),
                  if (needFiles > 0)
                    Text(
                      needFiles == 1
                          ? '1 needs its book file. It will be filled in when you import it.'
                          : '$needFiles need their book files. They will be filled in when you import them.',
                      style: lineStyle,
                    ),
                  Text(
                    preview.settingsIncluded
                        ? 'It includes settings and themes.'
                        : 'It has no settings.',
                    style: lineStyle,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Nothing on this device is removed.',
                    style: TextStyle(color: colors.inkMuted, fontSize: 12),
                  ),
                  if (preview.settingsIncluded)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Material(
                        type: MaterialType.transparency,
                        child: AppSwitchTile(
                          title: const Text('Also restore settings and themes'),
                          value: settings,
                          onChanged: (v) => setDialog(() => settings = v),
                        ),
                      ),
                    ),
                  if (preview.placesDiffer) ...[
                    const SizedBox(height: 8),
                    Text(
                      'Some books are at a different place in the backup.',
                      style: TextStyle(color: colors.ink, fontSize: 14, fontWeight: FontWeight.w500),
                    ),
                    placeOption(PlacesChoice.keepMine, 'Keep my places here'),
                    placeOption(PlacesChoice.useBackup, "Use the backup's places"),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialog).pop(),
                child: Text('Cancel', style: TextStyle(color: colors.inkSoft)),
              ),
              TextButton(
                key: const ValueKey<String>('restore_confirm'),
                onPressed: () => Navigator.of(dialog).pop((settings: settings, places: places)),
                child: Text('Restore', style: TextStyle(color: colors.accent)),
              ),
            ],
          );
        },
      ),
    );
  }

  // Progress

  Route<void>? _showProgress({
    required String title,
    required ValueNotifier<LibraryBackupProgress> progress,
    VoidCallback? onCancel,
  }) {
    late final Route<void> route;
    var cancelled = false;
    route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => PopScope(
        canPop: false,
        child: ValueListenableBuilder<LibraryBackupProgress>(
          valueListenable: progress,
          builder: (context, value, _) {
            final colors = context.colors;
            return _dialogFrame(
              context,
              title: title,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    cancelled ? 'Stopping…' : value.message,
                    style: TextStyle(color: colors.inkSoft),
                  ),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: value.fraction,
                    color: colors.accent,
                    backgroundColor: colors.hairline,
                  ),
                ],
              ),
              actions: [
                if (onCancel != null)
                  StatefulBuilder(
                    builder: (context, setButton) => TextButton(
                      key: const ValueKey<String>('backup_progress_cancel'),
                      onPressed: cancelled
                          ? null
                          : () {
                              setButton(() => cancelled = true);
                              onCancel();
                            },
                      child: Text('Cancel', style: TextStyle(color: colors.inkSoft)),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
    Navigator.of(context, rootNavigator: true).push(route);
    return route;
  }

  void _closeProgress(Route<void>? route) {
    if (route == null || !route.isActive) return;
    route.navigator?.removeRoute(route);
  }

  Widget _dialogFrame(
    BuildContext context, {
    required String title,
    required Widget content,
    required List<Widget> actions,
  }) {
    final colors = context.colors;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: kAppActionSheetMaxWidth),
        child: AlertDialog(
          backgroundColor: colors.canvas,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: colors.hairline),
          ),
          title: Text(title, style: TextStyle(color: colors.ink, fontSize: 16)),
          content: content,
          actions: actions,
        ),
      ),
    );
  }

  // Waiting entries

  Future<void> _forget(PendingBackupEntry? entry) async {
    final all = entry == null;
    final confirmed = await showAppConfirmDialog(
      context: context,
      title: all ? 'Forget all waiting books?' : 'Forget ${entry.title}?',
      message: all
          ? 'Their notes, places and read-along from the backup will not be '
                'restored when you import them. Nothing else changes.'
          : 'Its notes, place and read-along from the backup will not be '
                'restored when you import it. Nothing else changes.',
      confirmLabel: 'Forget',
      destructive: true,
    );
    if (!confirmed) return;
    if (all) {
      await widget.store.forgetAllPendingBackups();
    } else {
      await widget.store.forgetPendingBackup(entry);
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final noteStyle = TextStyle(color: colors.inkMuted, fontSize: 12);
    Widget action(IconData icon, String label, VoidCallback onTap, Key key) =>
        Semantics(
          button: true,
          enabled: !_busy,
          child: AppListTile(
            key: key,
            leading: Icon(icon, size: 20, color: _busy ? colors.inkMuted : colors.accent),
            title: Text(
              label,
              style: TextStyle(color: _busy ? colors.inkMuted : colors.accent),
            ),
            onTap: _busy ? null : onTap,
          ),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        action(
          Icons.backup_outlined,
          'Back Up Library…',
          _backUp,
          const ValueKey<String>('backup_library'),
        ),
        action(
          Icons.settings_backup_restore,
          'Restore from Backup…',
          _restore,
          const ValueKey<String>('restore_library'),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: Text(
            _lastBackup == null
                ? 'No backup yet.'
                : 'Last backup: ${_date(_lastBackup!)}',
            style: noteStyle,
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Text(
            'A backup keeps your notes, places, read-along and settings in one '
            'file. Save it somewhere safe. Nothing leaves this device unless '
            'you save it elsewhere.',
            style: noteStyle,
          ),
        ),
        if (_waiting.isNotEmpty) ...[
          Divider(height: 24, indent: 16, endIndent: 16, color: colors.hairline),
          AppSectionHeader(
            _waiting.length == 1
                ? 'Waiting for their files: 1 book'
                : 'Waiting for their files: ${_waiting.length} books',
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: Text(
              'Import these books (and attach their audio) to bring back their '
              'notes, places and read-along.',
              style: noteStyle,
            ),
          ),
          for (final entry in _waiting)
            AppListTile(
              title: Text(entry.title),
              subtitle: Text(
                entry.stage == PendingStage.waitingForAudio
                    ? (entry.reason ?? 'Waiting for its audio')
                    : 'Waiting for its book file',
              ),
              trailing: TextButton(
                onPressed: () => _forget(entry),
                child: Text('Forget', style: TextStyle(color: colors.accent)),
              ),
            ),
          if (_waiting.length > 1)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: TextButton(
                  onPressed: () => _forget(null),
                  child: Text('Forget All', style: TextStyle(color: colors.accent)),
                ),
              ),
            ),
        ],
      ],
    );
  }
}
