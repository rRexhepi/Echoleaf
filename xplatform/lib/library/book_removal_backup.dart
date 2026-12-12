import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../alignment/sync_backup.dart';
import '../annotations/annotation_exchange.dart';
import '../annotations/annotation_store.dart';
import '../persistence/library_storage.dart';
import '../state/library_store.dart';
import '../widgets/app_file_io.dart';

/// The export the Remove confirmation offers first (brief 40 C10): a sync
/// backup, which carries the annotations and the place, when the book has a
/// sync; otherwise its annotations when it has any.
enum RemovalBackup {
  sync('Export Backup First'),
  annotations('Export Annotations First');

  const RemovalBackup(this.buttonLabel);

  final String buttonLabel;
}

/// The same shape as `shareOrSaveAppFile`, so tests can stand in for it.
typedef AppFileExporter =
    Future<AppFileExportOutcome> Function({
      required BuildContext context,
      required String dialogTitle,
      required String fileName,
      required String mimeType,
      required List<String> allowedExtensions,
      required Future<void> Function(File destination) writeFile,
    });

/// Which export to offer before removing [book], or null for none.
Future<RemovalBackup?> removalBackupFor(
  LibraryStore store,
  StoredBook book,
) async {
  final current = store.latestBook(book);
  final alignmentPath = current.alignmentPath;
  final audioPath = current.audioPath;
  if (alignmentPath != null && audioPath != null) {
    try {
      if (await File(alignmentPath).exists() && await File(audioPath).exists()) {
        return RemovalBackup.sync;
      }
    } catch (_) {
      // Unreadable path: fall through to annotations so removal still works.
    }
  }
  try {
    await AnnotationStore.flushQueueFor(store.storage, current.id);
    final items = await AnnotationStore.readForBookBestEffort(
      store.storage,
      current.id,
    );
    return items.isEmpty ? null : RemovalBackup.annotations;
  } catch (_) {
    // Unreadable annotations: nothing to export, and removal still works.
    return null;
  }
}

Future<String> _defaultAppVersion() async {
  try {
    return (await PackageInfo.fromPlatform()).version;
  } catch (_) {
    return '0.0.0';
  }
}

/// Exports [book]'s [backup] from the library, without an open reader. A sync
/// backup reads the audiobook's length without a player loaded, and writes 0
/// (unknown) when nothing can read it. Throws a
/// [FormatException] with a message for the user when it cannot export.
Future<AppFileExportOutcome> exportRemovalBackup({
  required BuildContext context,
  required LibraryStore store,
  required StoredBook book,
  required RemovalBackup backup,
  AppFileExporter? exporter,
  Future<String> Function()? appVersion,
}) async {
  final export = exporter ?? shareOrSaveAppFile;
  final version = await (appVersion ?? _defaultAppVersion)();
  final current = store.latestBook(book);
  switch (backup) {
    case RemovalBackup.sync:
      final durationSeconds = await store.audioDurationSecondsForExport(
        current,
      );
      if (!context.mounted) return AppFileExportOutcome.cancelled;
      return export(
        context: context,
        dialogTitle: 'Export sync backup',
        fileName: syncBackupFileName(current.title),
        mimeType: 'application/json',
        allowedExtensions: const ['json'],
        writeFile: (destination) => store.exportSyncBackup(
          current,
          destination,
          appVersion: version,
          durationSeconds: durationSeconds,
          allowUnknownDuration: true,
        ),
      );
    case RemovalBackup.annotations:
      if (!context.mounted) return AppFileExportOutcome.cancelled;
      return export(
        context: context,
        dialogTitle: 'Export annotations',
        fileName: annotationsFileName(current.title),
        mimeType: 'application/json',
        allowedExtensions: const ['json'],
        writeFile: (destination) async {
          await AnnotationStore.flushQueueFor(store.storage, current.id);
          final items = await AnnotationStore.readForBookBestEffort(
            store.storage,
            current.id,
          );
          await SharedAnnotationFile.forBook(
            platform: Platform.operatingSystem,
            version: version,
            title: current.title,
            author: current.author,
            segments: current.segments,
            annotations: items,
          ).writeToFile(destination);
        },
      );
  }
}
