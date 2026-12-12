import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../alignment/sync_backup.dart' show SyncBackupProgress;
import '../annotations/annotation_exchange.dart';
import '../persistence/json_file.dart';
import 'backup_format.dart';
import 'backup_merge.dart';

/// A waiting entry exists in the folder but this build cannot read it.
class PendingEntryUnreadable implements Exception {
  const PendingEntryUnreadable();

  /// The end-summary reason (FORMAT.md section 8).
  static const reason = 'waiting entry from a newer version kept';

  @override
  String toString() => reason;
}

/// One waiting entry as read from disk.
class PendingBackupRecord {
  const PendingBackupRecord({
    required this.folder,
    required this.entry,
    required this.state,
    required this.syncFile,
    required this.coverFile,
  });

  final Directory folder;
  final PendingBackupEntry entry;
  final BackupBookState state;

  /// `sync.inkecho-sync.json`, null when the entry has none.
  final File? syncFile;

  /// `cover.jpg` or `cover.png`, null when none.
  final File? coverFile;
}

/// The pending entries of section 8, under `<app support>/PendingBackup/`.
/// An entry holds only `pending.json`, `state.json`,
/// `sync.inkecho-sync.json` and `cover.<ext>`, written through a staging
/// folder and a rename.
class PendingBackupStore {
  PendingBackupStore(this.root);

  final Directory root;

  /// Staging and swap folders in use right now in this process; anything
  /// else of that shape is left from a crash.
  static final Set<String> _active = {};

  /// Deletes `.staging-*` and `.old-*` folders a crash left behind.
  Future<void> sweepLeftovers() async {
    if (!await root.exists()) return;
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory || _active.contains(entity.path)) continue;
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (name.startsWith('.old-') && await _restoreIfOnlyCopy(entity)) {
        continue;
      }
      if (name.startsWith('.staging-') || name.startsWith('.old-')) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  static const _syncName = 'sync.inkecho-sync.json';
  static final _folderPattern = RegExp(r'^([0-9a-f]{64}|book-[a-z0-9-]{1,64})$');

  static bool isValidFolderName(String name) => _folderPattern.hasMatch(name);

  /// A crash between moving an entry aside and moving its new copy in
  /// leaves the only copy in `.old-*`: put it back under its own folder.
  Future<bool> _restoreIfOnlyCopy(Directory old) async {
    try {
      final entry = PendingBackupEntry.tryParse(
        await readJsonFile(File('${old.path}/pending.json')),
      );
      if (entry == null || !isValidFolderName(entry.folderName)) return false;
      final target = Directory('${root.path}/${entry.folderName}');
      if (await target.exists()) return false;
      await old.rename(target.path);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<PendingBackupRecord>> list() async {
    if (!await root.exists()) return const [];
    final out = <PendingBackupRecord>[];
    await for (final entity in root.list(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!isValidFolderName(name)) continue;
      final record = await read(name);
      if (record != null) out.add(record);
    }
    // Oldest backup first; entries of one backup by title, then folder,
    // so the order never depends on how the file system lists folders.
    out.sort((a, b) {
      final byDate = a.entry.backupCreatedAt.compareTo(b.entry.backupCreatedAt);
      if (byDate != 0) return byDate;
      final byTitle = a.entry.title.compareTo(b.entry.title);
      if (byTitle != 0) return byTitle;
      return a.entry.folderName.compareTo(b.entry.folderName);
    });
    return out;
  }

  Future<PendingBackupRecord?> read(String folderName) async {
    if (!isValidFolderName(folderName)) return null;
    final folder = Directory('${root.path}/$folderName');
    try {
      final entry = PendingBackupEntry.tryParse(
        await readJsonFile(File('${folder.path}/pending.json')),
      );
      if (entry == null || entry.folderName != folderName) return null;
      final state = BackupBookState.fromJson(
        await readJsonFile(File('${folder.path}/state.json')),
      );
      final sync = File('${folder.path}/$_syncName');
      File? cover;
      for (final ext in const ['jpg', 'png']) {
        final f = File('${folder.path}/cover.$ext');
        if (await f.exists()) cover = f;
      }
      return PendingBackupRecord(
        folder: folder,
        entry: entry,
        state: state,
        syncFile: await sync.exists() ? sync : null,
        coverFile: cover,
      );
    } catch (_) {
      return null;
    }
  }

  /// Writes [entry] with its data, merging into an entry already in the
  /// same folder by the section 7 rules: annotations merge without
  /// deleting, the newer place wins, an existing sync file and cover stay.
  Future<void> put({
    required PendingBackupEntry entry,
    required BackupBookState state,
    Uint8List? syncBytes,
    File? syncSource,
    Uint8List? coverBytes,
    String? coverExtension,
    File? coverSource,
  }) async {
    final folderName = entry.folderName;
    if (!isValidFolderName(folderName)) {
      throw const FormatException('Invalid waiting entry.');
    }
    await root.create(recursive: true);
    final existing = await read(folderName);
    if (existing == null &&
        await Directory('${root.path}/$folderName').exists()) {
      // An entry this build cannot read (a newer version's stage, a
      // damaged state): never replace it (section 8).
      throw const PendingEntryUnreadable();
    }
    var merged = entry;
    var mergedState = state;
    if (existing != null) {
      // Section 8: keep the existing file hashes when there are any, take
      // the newer backup's places choice and date.
      final old = existing.entry;
      // The existing entry wins only when strictly newer: on a tie the
      // incoming choice is the person's latest pick.
      final newer = old.backupCreatedAt.isAfter(entry.backupCreatedAt)
          ? old
          : entry;
      merged = entry.copyWith(
        backupCreatedAt: newer.backupCreatedAt,
        placesChoice: newer.placesChoice,
        fingerprint: BackupFingerprint(
          wordListSha256: entry.fingerprint.wordListSha256,
          ebookFileSha256:
              old.fingerprint.ebookFileSha256 ?? entry.fingerprint.ebookFileSha256,
          ebookSourceSha256: old.fingerprint.ebookSourceSha256 ??
              entry.fingerprint.ebookSourceSha256,
        ),
      );
      mergedState = mergePendingStates(existing.state, state);
    }
    final staging = await root.createTemp('.staging-');
    _active.add(staging.path);
    try {
      await writeJsonFileAtomically(
        File('${staging.path}/pending.json'),
        merged.toJson(),
      );
      await writeJsonFileAtomically(
        File('${staging.path}/state.json'),
        mergedState.toJson(),
      );
      final syncTarget = File('${staging.path}/$_syncName');
      if (existing?.syncFile != null) {
        await existing!.syncFile!.copy(syncTarget.path);
      } else if (syncBytes != null) {
        await syncTarget.writeAsBytes(syncBytes, flush: true);
      } else if (syncSource != null) {
        await syncSource.copy(syncTarget.path);
      }
      if (existing?.coverFile != null) {
        final name = existing!.coverFile!.uri.pathSegments.last;
        await existing.coverFile!.copy('${staging.path}/$name');
      } else if (coverBytes != null && coverExtension != null) {
        await File('${staging.path}/cover.$coverExtension')
            .writeAsBytes(coverBytes, flush: true);
      } else if (coverSource != null && coverExtension != null) {
        await coverSource.copy('${staging.path}/cover.$coverExtension');
      }
      await _swapIn(staging, folderName);
    } finally {
      _active.remove(staging.path);
      if (await staging.exists()) {
        try {
          await staging.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  /// Moves an entry to another stage (waiting for its ebook, then for its
  /// audio once the book is here), keeping its sync file.
  Future<void> move(PendingBackupRecord record, PendingBackupEntry next) async {
    await put(
      entry: next,
      state: record.state,
      syncSource: record.syncFile,
      coverSource: record.coverFile,
      coverExtension: record.coverFile?.uri.pathSegments.last.split('.').last,
    );
    if (next.folderName != record.entry.folderName) {
      await forget(record.entry.folderName);
    }
  }

  Future<void> _swapIn(Directory staging, String folderName) async {
    final target = Directory('${root.path}/$folderName');
    Directory? old;
    if (await target.exists()) {
      old = Directory('${root.path}/.old-${DateTime.now().microsecondsSinceEpoch}');
      _active.add(old.path);
      await target.rename(old.path);
    }
    try {
      await staging.rename(target.path);
    } catch (_) {
      if (old != null) await old.rename(target.path);
      rethrow;
    }
    if (old != null) {
      try {
        await old.delete(recursive: true);
      } catch (_) {}
      _active.remove(old.path);
    }
  }

  /// Forget deletes the entry and nothing else.
  Future<void> forget(String folderName) async {
    if (!isValidFolderName(folderName)) return;
    final folder = Directory('${root.path}/$folderName');
    if (await folder.exists()) await folder.delete(recursive: true);
  }

  Future<void> forgetAll() async {
    for (final record in await list()) {
      await forget(record.entry.folderName);
    }
  }
}

/// Merges two waiting states for the same book (no book here to place
/// annotations against): annotations by id and anchor, the newer place.
BackupBookState mergePendingStates(BackupBookState a, BackupBookState b) {
  final annotations = AnnotationIdMerge.mergePortable(
    a.annotations.items,
    b.annotations.items,
  );
  SyncBackupProgress? place = a.place;
  final other = b.place;
  if (other != null &&
      (place == null ||
          other.updatedAt.millisecondsSinceEpoch >
              place.updatedAt.millisecondsSinceEpoch)) {
    place = other;
  }
  return BackupBookState(
    annotations: SharedAnnotationList(List.unmodifiable(annotations)),
    place: place,
    chapters: a.chapters ?? b.chapters,
    convertedSource: a.convertedSource ?? b.convertedSource,
    audioOriginalName: a.audioOriginalName ?? b.audioOriginalName,
  );
}

/// The pending.json bytes, for tests and fixtures.
String encodePendingEntry(PendingBackupEntry entry) =>
    const JsonEncoder.withIndent('  ').convert(entry.toJson());
