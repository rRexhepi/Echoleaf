part of 'library_store.dart';

// Library backup and restore (brief 41, FORMAT.md). The format, zip, merge
// and settings rules are pure code under lib/backup/; this part binds them
// to the library: per-book guards, atomic commits, imports and the waiting
// entries that imports pick up.

/// Progress of a backup or restore, for the progress bar.
class LibraryBackupProgress {
  const LibraryBackupProgress(this.message, {this.done = 0, this.total = 0});

  final String message;
  final int done;
  final int total;

  double? get fraction =>
      total <= 0 ? null : (done / total).clamp(0.0, 1.0).toDouble();
}

/// Cancel for a running backup. A cancelled or failed backup leaves no file.
class LibraryBackupCancel {
  bool _cancelled = false;
  BackupWorkerRun<Object?>? _run;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    _run?.cancel();
  }
}

/// A backup or restore that could not finish, said for the person.
class LibraryBackupFailure implements Exception {
  const LibraryBackupFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The size preview shown before saving.
class LibraryBackupEstimate {
  const LibraryBackupEstimate({
    required this.books,
    required this.dataBytes,
    required this.filesBytes,
  });

  final int books;
  final int dataBytes;
  final int filesBytes;

  int get totalBytes => dataBytes + filesBytes;
}

/// What a finished backup holds.
class LibraryBackupResult {
  const LibraryBackupResult({
    required this.books,
    required this.bytes,
    required this.notesNotBackedUp,
    required this.notes,
  });

  final int books;
  final int bytes;

  /// Notes without a portable form (Flutter keeps every note portable, so
  /// this is 0 unless a book's notes file could not be read).
  final int notesNotBackedUp;

  /// One `{title}: {reason}` line per part left out (FORMAT.md section 13):
  /// a sync file, cover or media file too large to include, or a read-along
  /// that could not be saved. The book itself is backed up.
  final List<BackupSkip> notes;
}

/// One backup book as the restore sees it.
class LibraryRestoreBook {
  const LibraryRestoreBook({
    required this.entry,
    required this.state,
    required this.stateProblem,
    required this.match,
  });

  final BackupBookEntry entry;
  final BackupBookState? state;

  /// `missing` or `damaged` when [state] is null.
  final String? stateProblem;
  final BookMatch? match;
}

/// The summary shown before Restore.
class LibraryRestorePreview {
  const LibraryRestorePreview({
    required this.archive,
    required this.directory,
    required this.manifest,
    required this.books,
    required this.placesDiffer,
  });

  final File archive;
  final BackupZipDirectory directory;
  final BackupManifest manifest;
  final List<LibraryRestoreBook> books;

  /// Whether at least one book here has another place than the backup's
  /// (then the places choice is shown, P2).
  final bool placesDiffer;

  int get bookCount => manifest.books.length + manifest.skipped.length;
  int get alreadyHere => books.where((b) => b.match != null).length;

  /// Books that are not here and that the backup cannot bring.
  int get needFiles => books
      .where(
        (b) =>
            b.match == null &&
            !(manifest.withFiles && b.entry.ebookFile != null),
      )
      .length;

  bool get settingsIncluded => manifest.settingsIncluded;
}

/// What a restore did, for the end summary.
class LibraryRestoreReport {
  int restored = 0;

  /// Books that are not here, waiting for their book files.
  int waiting = 0;

  /// Books here (restored) whose read-along waits for their audio.
  int waitingForAudio = 0;
  int notesNotRestored = 0;
  final List<BackupSkip> skipped = [];

  /// Restored books with a note about one part (sync kept, audio missing).
  final List<BackupSkip> notes = [];
  bool settingsRestored = false;

  /// Why settings were not restored (the switch off, settings.json
  /// unreadable, the save failed), for the summary line.
  String? settingsNotRestoredReason;
}

class _ArchivePart {
  const _ArchivePart({
    required this.name,
    this.bytes,
    this.path,
    this.deflate = false,
    this.size = 0,
    this.bookIndex = -1,
    this.role = 'data',
    this.convertedTo,
    this.convertedFrom,
  });

  final String name;
  final Uint8List? bytes;
  final String? path;
  final bool deflate;
  final int size;
  final int bookIndex;

  /// `data`, `ebook` or `audio`.
  final String role;
  final String? convertedTo;
  final String? convertedFrom;

  int get weight => bytes?.length ?? size;
}

class _PreparedBook {
  _PreparedBook(
    this.manifestEntry,
    this.parts, {
    this.notes = const [],
    this.omitted = false,
  });

  final Map<String, Object?> manifestEntry;
  final List<_ArchivePart> parts;
  final List<BackupSkip> notes;

  /// Left out of the backup entirely (its state.json is over the limit).
  final bool omitted;
}

/// The archive would pass a limit its reader enforces (section 9).
class BackupLimitExceeded implements Exception {
  const BackupLimitExceeded();
}

String _backupErrorKind(Object error) {
  if (error is BackupLimitExceeded) return 'limit';
  if (error is BackupSourceChanged) return 'changed';
  if (isOutOfSpace(error)) return 'nospace';
  if (isFileTooLarge(error)) return 'toobig';
  return 'io';
}

/// The words for a backup write that failed with [error].
LibraryBackupFailure libraryBackupFailureFor(Object error) {
  final kind = error is BackupWorkerError
      ? error.kind
      : (error is BackupSourceChanged ? 'changed' : _backupErrorKind(error));
  return LibraryBackupFailure(switch (kind) {
    'changed' => 'A book changed while it was being backed up. Try again.',
    'nospace' => 'The backup could not be saved because the disk is full.',
    // The destination's file system cannot hold one file this big (FAT32).
    'toobig' => BackupMessages.tooBigForOneFile,
    'limit' => BackupFormat.tooMuchDataMessage,
    _ => 'The backup could not be saved.',
  });
}

/// Builds the archive in a worker isolate: data entries, streamed media,
/// then manifest.json with the media sizes and digests measured on the way.
Future<int> _writeBackupArchive({
  required String stagingPath,
  required DateTime createdAt,
  required List<_ArchivePart> parts,
  required Map<String, Object?> manifest,
  required BackupWorkerContext context,
  bool forceZip64 = false,
}) async {
  final writer = await BackupZipWriter.create(
    File(stagingPath),
    modified: createdAt,
    forceZip64: forceZip64,
  );
  try {
    final books = (manifest['books'] as List).cast<Map<String, Object?>>();
    var dataBytes = 0;
    var filesBytes = 0;
    for (final part in parts) {
      context.throwIfCancelled();
      if (part.role == 'ebook' || part.role == 'audio') {
        final streamed = await writer.addFile(
          part.name,
          File(part.path!),
          expectedBytes: part.size,
          context: context,
        );
        filesBytes += streamed.bytes;
        final book = books[part.bookIndex];
        final files = (book['files'] as Map<String, Object?>?) ?? {};
        book['files'] = files;
        final ref = {
          'path': part.name,
          'bytes': streamed.bytes,
          'sha256': streamed.sha256,
        };
        if (part.role == 'ebook') {
          final fingerprint = book['fingerprint'] as Map<String, Object?>;
          final planned = fingerprint['ebookFileSha256'];
          if (planned != null && planned != streamed.sha256) {
            throw BackupSourceChanged(part.path!);
          }
          files['ebook'] = ref;
        } else {
          files['audio'] = [ref];
          final audio = book['audio'] as Map<String, Object?>;
          if (audio['sha256'] == null) {
            audio['sha256'] = part.convertedTo == streamed.sha256
                ? part.convertedFrom
                : streamed.sha256;
          }
        }
        continue;
      }
      final bytes = part.bytes ?? await File(part.path!).readAsBytes();
      await writer.addBytes(part.name, bytes, deflate: part.deflate);
      dataBytes += bytes.length;
      context.progress(bytes.length);
    }
    manifest['sizes'] = {'dataBytes': dataBytes, 'filesBytes': filesBytes};
    final manifestBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(manifest),
    );
    final limit = checkBackupWriteLimits(
      manifestBytes: manifestBytes.length,
      settingsBytes: parts
          .where((p) => p.name == BackupFormat.settingsName)
          .fold<int>(0, (sum, p) => sum + p.weight),
      stateBytes: [
        for (final p in parts)
          if (p.name.endsWith('/state.json')) p.weight,
      ],
      books: books.length,
    );
    if (limit != null) throw const BackupLimitExceeded();
    await writer.addBytes(BackupFormat.manifestName, manifestBytes);
    await writer.finish();
    return File(stagingPath).length();
  } catch (_) {
    await writer.abort();
    rethrow;
  }
}

/// Opens an archive for a restore: names and limits first, then the
/// manifest (the newer-version refusal), then every book's state.json.
Future<
  ({
    BackupZipDirectory directory,
    BackupManifest manifest,
    Map<String, BackupBookState> states,
    Map<String, String> problems,
  })
>
_readBackupForRestore(String path) async {
  final directory = await BackupZipReader.open(File(path));
  final manifestEntry = directory.find(BackupFormat.manifestName);
  if (manifestEntry == null) throw const BackupArchiveRefused();
  final Uint8List manifestBytes;
  try {
    manifestBytes = await BackupZipReader.readBytes(
      directory,
      manifestEntry,
      limit: BackupFormat.maxManifestBytes,
    );
  } on BackupEntryFailed {
    throw const BackupArchiveRefused();
  }
  final manifest = BackupManifest.parse(manifestBytes);
  checkBackupLayout(directory, {for (final b in manifest.books) b.key});
  checkBackupFileSizes(directory, manifest);
  final states = <String, BackupBookState>{};
  final problems = <String, String>{};
  for (final book in manifest.books) {
    final entry = directory.find(book.statePath);
    if (entry == null) {
      problems[book.key] = 'missing';
      continue;
    }
    try {
      states[book.key] = BackupBookState.parse(
        await BackupZipReader.readBytes(
          directory,
          entry,
          limit: BackupFormat.maxStateBytes,
        ),
      );
    } catch (_) {
      problems[book.key] = 'damaged';
    }
  }
  return (
    directory: directory,
    manifest: manifest,
    states: states,
    problems: problems,
  );
}

// Every isolate call sits in a top-level helper whose closure captures only
// its own sendable arguments: a closure created inside a method would carry
// that method's whole captured scope (callbacks, the store) to the isolate.

Future<String> _hashFileInIsolate(String path) =>
    Isolate.run(() => audioSha256(File(path)));

Future<List<String?>> _hashFilesInIsolate(List<String?> paths) =>
    Isolate.run(() async {
      return [
        for (final p in paths) p == null ? null : await audioSha256(File(p)),
      ];
    });

Future<Map<String, Object?>?> _readSyncAudioJson(String path) =>
    Isolate.run(() async {
      final decoded = await readJsonFile(File(path));
      if (decoded is! Map<String, dynamic>) return null;
      final audio = decoded['audio'];
      return audio is Map<String, dynamic>
          ? Map<String, Object?>.from(audio)
          : null;
    });

Future<bool> _matchesRecordingInIsolate(
  String audioPath, {
  required String expectedSha256,
  required double backupDurationSeconds,
  List<String>? partsSha256,
  double? attachedDurationSeconds,
}) => Isolate.run(() async {
  try {
    await AlignmentService.verifyRecordingDigest(
      File(audioPath),
      expectedSha256: expectedSha256,
      backupDurationSeconds: backupDurationSeconds,
      partsSha256: partsSha256,
      attachedDurationSeconds: attachedDurationSeconds,
    );
    return true;
  } catch (_) {
    return false;
  }
});

Future<({String sha256, List<String>? parts})?> _readSyncAudioInIsolate(
  String path,
) => Isolate.run(() async {
  try {
    final backup = await SyncBackup.readFromFile(File(path));
    return (sha256: backup.audio.sha256, parts: backup.partsSha256);
  } catch (_) {
    return null;
  }
});

Future<
  ({
    BackupZipDirectory directory,
    BackupManifest manifest,
    Map<String, BackupBookState> states,
    Map<String, String> problems,
  })
>
_readBackupInIsolate(String path) =>
    Isolate.run(() => _readBackupForRestore(path));

Future<void> _extractInIsolate(
  BackupZipDirectory directory,
  BackupZipEntry entry,
  File destination,
  int limit,
) => Isolate.run(() async {
  await BackupZipReader.extractTo(directory, entry, destination, limit: limit);
});

Future<Uint8List> _readEntryInIsolate(
  BackupZipDirectory directory,
  BackupZipEntry entry,
  int limit,
) => Isolate.run(() => BackupZipReader.readBytes(directory, entry, limit: limit));

BackupWorkerRun<Object?> _startMediaExtract(
  BackupZipDirectory directory,
  BackupZipEntry entry,
  File destination,
  int limit,
) => startBackupWorker<Object?>(
  (context) async {
    final result = await BackupZipReader.extractTo(
      directory,
      entry,
      destination,
      limit: limit,
      context: context,
    );
    return [result.sha256, result.bytes];
  },
  errorKind: _entryErrorKind,
);

String _entryErrorKind(Object error) =>
    error is BackupEntryFailed ? 'entry' : 'io';

BackupWorkerRun<Object?> _startArchiveWriter({
  required String stagingPath,
  required DateTime createdAt,
  required List<_ArchivePart> parts,
  required Map<String, Object?> manifest,
  required void Function(int bytes) onBytes,
  bool forceZip64 = false,
}) => startBackupWorker<Object?>(
  (context) => _writeBackupArchive(
    stagingPath: stagingPath,
    createdAt: createdAt,
    parts: parts,
    manifest: manifest,
    context: context,
    forceZip64: forceZip64,
  ),
  onProgress: onBytes,
  errorKind: _backupErrorKind,
);

/// The app's own temp folder (the cache on Android), as the share atom
/// uses; the system temp folder only where path_provider has none.
Future<Directory> _backupTempRoot() async {
  try {
    return await getTemporaryDirectory();
  } catch (_) {
    return Directory.systemTemp;
  }
}

/// A crash during a backup leaves `.<name>.partial-<n>` in the chosen
/// folder: delete such files before the next write there (only one backup
/// runs at a time).
final _partialBackup = RegExp(r'^\..+\.echoleaf-backup\.partial-\d+$');

Future<void> _sweepPartialBackups(Directory folder) async {
  try {
    await for (final entity in folder.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!_partialBackup.hasMatch(name)) continue;
      try {
        await entity.delete();
      } catch (_) {}
    }
  } catch (_) {}
}

/// Restore staging folders in use in this process.
final Set<String> _activeRestoreStaging = {};

/// Deletes restore staging folders a crash left behind, and the pending
/// store's own leftovers.
Future<void> _sweepRestoreLeftovers(Directory base) async {
  try {
    await for (final entity in base.list(followLinks: false)) {
      if (entity is! Directory || _activeRestoreStaging.contains(entity.path)) {
        continue;
      }
      final name = entity.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (name.startsWith('.restore-')) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }
    await PendingBackupStore(
      Directory('${base.path}/PendingBackup'),
    ).sweepLeftovers();
  } catch (_) {}
}

/// Beside a book Calibre converted: the SHA-256 of the file picked.
const ebookSourceSidecar = 'ebook-source.sha256';

extension LibraryStoreBackup on LibraryStore {
  /// The converted book's source hash (`ebook-source.sha256`), or null.
  Future<String?> _storedEbookSourceSha(StoredBook book) async {
    try {
      // Never bookDir: preview and pending reads hold no lease.
      final dir = await storage.existingBookDir(book.id);
      if (dir == null) return null;
      final file = File('${dir.path}/$ebookSourceSidecar');
      if (!await file.exists()) return null;
      final value = (await file.readAsString()).trim();
      return BackupFormat.sha256Pattern.hasMatch(value) ? value : null;
    } catch (_) {
      return null;
    }
  }

  Future<PendingBackupStore> _pendingBackupStore() async {
    final base = await storage.appDataDirectory();
    return PendingBackupStore(Directory('${base.path}/PendingBackup'));
  }

  /// "Waiting for their files": the entries a later import will pick up.
  Future<List<PendingBackupEntry>> pendingBackupEntries() async {
    final store = await _pendingBackupStore();
    return [for (final record in await store.list()) record.entry];
  }

  /// Forget deletes the waiting entry and nothing else.
  Future<void> forgetPendingBackup(PendingBackupEntry entry) async {
    await (await _pendingBackupStore()).forget(entry.folderName);
    _catalogRevision++;
    _notifyListenersSafely();
  }

  Future<void> forgetAllPendingBackups() async {
    await (await _pendingBackupStore()).forgetAll();
    _catalogRevision++;
    _notifyListenersSafely();
  }

  Future<File?> _storedEbookFile(StoredBook book) async {
    final dir = await storage.existingBookDir(book.id);
    return dir == null ? null : _ebookFileIn(dir);
  }

  Future<File?> _ebookFileIn(Directory dir) async {
    for (final ext in BackupFormat.ebookExtensions) {
      final file = File('${dir.path}/book.$ext');
      if (await file.exists()) return file;
    }
    return null;
  }

  Future<int> _sizeOf(String? path) async {
    if (path == null) return 0;
    try {
      final file = File(path);
      return await file.exists() ? await file.length() : 0;
    } catch (_) {
      return 0;
    }
  }

  /// The size preview for a backup (FORMAT.md section 9).
  Future<LibraryBackupEstimate> estimateLibraryBackup({
    required bool withFiles,
  }) async {
    await ensureLoaded();
    var data = 4096;
    var files = 0;
    final snapshot = List<StoredBook>.of(_books);
    var count = 0;
    for (final book in snapshot) {
      // Never bookDir here: no lease is held, a delete may be removing it.
      final dir = await storage.existingBookDir(book.id);
      if (dir == null || bookById(book.id) == null) continue;
      count++;
      data += 16 * 1024;
      data += 2 * await _sizeOf(book.alignmentPath);
      data += await _sizeOf('${dir.path}/annotations.json');
      data += await _sizeOf(book.coverPath);
      if (withFiles && bookById(book.id) != null) {
        files += await _sizeOf((await _ebookFileIn(dir))?.path);
        files += await _sizeOf(book.audioPath);
      }
    }
    return LibraryBackupEstimate(
      books: count,
      dataBytes: data,
      filesBytes: files,
    );
  }

  /// Holds a book still while a backup reads it (the per-book file
  /// operation guard): waits for an attach, sync import or removal to end,
  /// then blocks new ones. A running alignment cannot change the ebook or
  /// audio and publishes its alignment atomically, so it is read beside it,
  /// while the lease stays in [_audioOperations] so finishing alignment
  /// mid-backup never drops the guard.
  Future<void Function()> _acquireBookReadLease(StoredBook book) async {
    while (true) {
      final pending = _audioOperations[book.id];
      if (pending != null) {
        await pending.future;
        continue;
      }
      final lease = Completer<void>();
      _audioOperations[book.id] = lease;
      return () {
        if (identical(_audioOperations[book.id], lease)) {
          _audioOperations.remove(book.id);
        }
        if (!lease.isCompleted) lease.complete();
      };
    }
  }

  Future<double?> _probeDurationSeconds(StoredBook book) async {
    final path = book.audioPath;
    if (path == null) return null;
    double? usable(double? s) => s != null && s.isFinite && s > 0 ? s : null;
    try {
      final probe = await _audioProbe(
        File(path),
        fileName: book.audioOriginalFileName,
      );
      final fromProbe = probe.status == AudioProbeStatus.playable
          ? usable(probe.durationSeconds)
          : null;
      if (fromProbe != null) return fromProbe;
    } catch (_) {}
    try {
      return usable(await _ffprobeDuration(path));
    } catch (_) {
      return null;
    }
  }

  static String _keyFor(StoredBook book, int index, Set<String> used) {
    final id = book.id.toLowerCase();
    if (BackupFormat.keyPattern.hasMatch(id) && used.add(id)) return id;
    var n = index + 1;
    while (!used.add('book-$n')) {
      n++;
    }
    return 'book-$n';
  }

  Future<_PreparedBook> _prepareBookForBackup(
    StoredBook book,
    int index, {
    required String key,
    required bool withFiles,
    required String appVersion,
    required Directory temp,
  }) async {
    final pendingWrite = _bookWrites[book.id];
    if (pendingWrite != null) await pendingWrite;
    await AnnotationStore.flushQueueFor(storage, book.id);
    final fresh = latestBook(book);
    final parts = <_ArchivePart>[];
    final notes = <BackupSkip>[];

    var shared = const <SharedAnnotation>[];
    try {
      final items = await AnnotationStore.readForBookStrict(storage, fresh.id);
      shared = SharedAnnotationFile.exportItems(items, fresh.segments);
    } catch (error) {
      debugPrint('library backup: notes read failed for ${fresh.id}: $error');
      notes.add(BackupSkip(fresh.title, 'its notes could not be read'));
    }
    final place = AlignmentService.buildSyncBackupProgress(fresh);

    final ebook = await _storedEbookFile(fresh);
    final ebookExtension = ebook?.path.split('.').last ?? 'epub';
    String? ebookSha;
    var ebookSize = 0;
    if (ebook != null) {
      ebookSize = await ebook.length();
      ebookSha = await _hashFileInIsolate(ebook.path);
    }

    Map<String, Object?>? audioJson;
    Map<String, dynamic>? chapters;
    ConvertedAudioSource? converted;
    var hasSync = false;
    const tooLarge = 'too large to include';
    File? audioFile;
    var audioSize = 0;
    final audioPath = fresh.audioPath;
    if (audioPath != null && await File(audioPath).exists()) {
      audioFile = File(audioPath);
      audioSize = await audioFile.length();
      final dir = audioFile.parent.path;
      try {
        final raw = await readJsonFile(File('$dir/chapters.json'));
        if (raw is Map<String, dynamic>) chapters = raw;
      } catch (_) {}
      try {
        converted = ConvertedAudioSource.tryParse(
          await readJsonFile(File('$dir/audio-source.json')),
        );
      } catch (_) {}
      final name = audioFile.uri.pathSegments.last;
      final dot = name.lastIndexOf('.');
      var extension = dot > 0 ? name.substring(dot + 1).toLowerCase() : '';
      if (!BackupFormat.audioExtensionPattern.hasMatch(extension)) {
        final original = fresh.audioOriginalFileName ?? '';
        final odot = original.lastIndexOf('.');
        extension = odot > 0 ? original.substring(odot + 1).toLowerCase() : '';
      }
      if (!BackupFormat.audioExtensionPattern.hasMatch(extension)) {
        extension = 'audio';
      }
      final partsSha = (await AudioChaptersMetadata.readNextTo(audioFile))
          .partsSha256;
      audioJson = {
        'sha256': null,
        'durationSeconds': 0,
        'originalFileName': fresh.audioOriginalFileName ?? name,
        'partsSha256': ?partsSha,
        'extension': extension,
      };

      final alignmentPath = fresh.alignmentPath;
      if (alignmentPath != null && await File(alignmentPath).exists()) {
        final syncFile = File('${temp.path}/$key.inkecho-sync.json');
        try {
          final duration = await _probeDurationSeconds(fresh) ?? 0;
          await alignment.exportSyncBackup(
            fresh,
            syncFile,
            appVersion: appVersion,
            durationSeconds: duration,
            progress: place,
            includeBookProgress: false,
            annotations: shared,
            allowUnknownDuration: true,
          );
          final info = await _readSyncAudioJson(syncFile.path);
          if (info != null) {
            audioJson['sha256'] = info['sha256'];
            audioJson['durationSeconds'] = info['durationSeconds'] ?? 0;
            if (info['partsSha256'] != null) {
              audioJson['partsSha256'] = info['partsSha256'];
            }
          }
          final syncSize = await syncFile.length();
          // A reader refuses a sync file over its limit: leave it out, the
          // book is still backed up.
          if (syncSize > BackupFormat.maxSyncBytes) {
            notes.add(BackupSkip(fresh.title, tooLarge));
          } else {
            hasSync = true;
            parts.add(
              _ArchivePart(
                name: BackupFormat.syncPath(key),
                path: syncFile.path,
                deflate: true,
                size: syncSize,
              ),
            );
          }
        } catch (error) {
          debugPrint('library backup: sync export failed for ${fresh.id}: $error');
          notes.add(BackupSkip(fresh.title, 'its read-along could not be saved'));
        }
      }
      if (!hasSync) {
        audioJson['durationSeconds'] = await _probeDurationSeconds(fresh) ?? 0;
        if (!withFiles) {
          final digest = await _hashFileInIsolate(audioFile.path);
          audioJson['sha256'] = converted?.convertedSha256 == digest
              ? converted!.sourceSha256
              : digest;
        }
      }
    }

    final state = BackupBookState(
      annotations: SharedAnnotationList(shared),
      place: place,
      chapters: chapters,
      convertedSource: converted,
      audioOriginalName: fresh.audioOriginalFileName,
    );
    final stateBytes = Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(state.toJson())),
    );
    // A reader refuses a state.json over its limit: the book is left out
    // and the rest of the backup is written (section 9).
    if (stateBytes.length > BackupFormat.maxStateBytes) {
      return _PreparedBook(
        const {},
        const [],
        notes: [BackupSkip(fresh.title, tooLarge)],
        omitted: true,
      );
    }
    parts.insert(
      0,
      _ArchivePart(
        name: BackupFormat.statePath(key),
        bytes: stateBytes,
        deflate: true,
      ),
    );

    String? coverEntry;
    final coverPath = fresh.coverPath;
    if (coverPath != null &&
        await _sizeOf(coverPath) > BackupFormat.maxCoverBytes) {
      notes.add(BackupSkip(fresh.title, tooLarge));
    } else if (coverPath != null) {
      final cover = await coverForBackup(
        coverPath,
        maxBytes: BackupFormat.maxCoverBytes,
      );
      if (cover != null) {
        coverEntry = BackupFormat.coverPath(key, cover.extension);
        parts.add(_ArchivePart(name: coverEntry, bytes: cover.bytes));
      }
    }

    // An ebook over its limit: the book goes without any files, neither
    // ebook nor audio (section 9). Audio over its own limit stays out alone.
    final ebookFits = ebookSize <= BackupFormat.maxEbookBytes;
    final audioFits = ebookFits && audioSize <= BackupFormat.maxAudioBytes;
    if (withFiles && ebook != null && !ebookFits) {
      notes.add(BackupSkip(fresh.title, tooLarge));
    } else if (withFiles && audioFile != null && !audioFits) {
      notes.add(BackupSkip(fresh.title, tooLarge));
    }
    if (withFiles &&
        audioFile != null &&
        audioJson != null &&
        audioJson['sha256'] == null &&
        !audioFits) {
      // The audio stays out of the archive: its digest still goes in.
      final digest = await _hashFileInIsolate(audioFile.path);
      audioJson['sha256'] = converted?.convertedSha256 == digest
          ? converted!.sourceSha256
          : digest;
    }
    if (withFiles) {
      if (ebook != null && ebookFits) {
        parts.add(
          _ArchivePart(
            name: BackupFormat.ebookPath(key, ebookExtension),
            path: ebook.path,
            size: ebookSize,
            bookIndex: index,
            role: 'ebook',
          ),
        );
      }
      if (audioFile != null && audioJson != null && audioFits) {
        parts.add(
          _ArchivePart(
            name: BackupFormat.audioPath(key, audioJson['extension'] as String),
            path: audioFile.path,
            size: audioSize,
            bookIndex: index,
            role: 'audio',
            convertedTo: converted?.convertedSha256,
            convertedFrom: converted?.sourceSha256,
          ),
        );
      }
    }
    if (audioJson != null && audioJson['sha256'] == null && !withFiles) {
      audioJson = null;
    }

    final lastRead = lastReadOf(fresh);
    final entry = <String, Object?>{
      'key': key,
      'title': fresh.title,
      'author': fresh.author,
      'addedAt': formatBackupDate(fresh.addedAt),
      if (lastRead != null) 'lastReadAt': formatBackupDate(lastRead),
      'fingerprint': {
        'wordListSha256': bookWordListSha256(fresh.segments),
        'ebookFileSha256': ?ebookSha,
        'ebookSourceSha256': ?(await _storedEbookSourceSha(fresh)),
      },
      'ebook': {'extension': ebookExtension},
      'audio': ?audioJson,
      'hasSync': hasSync,
      if (coverEntry != null) 'cover': {'path': coverEntry},
    };
    return _PreparedBook(entry, parts, notes: notes);
  }

  /// Writes a library backup to [destination] (FORMAT.md). It is built in a
  /// staging file beside [destination] and renamed into place only when
  /// complete; Cancel or a failure deletes every staging file, so the
  /// destination never holds a partial file. [tempCopy] says the file is a
  /// temporary copy handed on later (the share sheet), which doubles the
  /// room needed.
  Future<LibraryBackupResult> writeLibraryBackup(
    File destination, {
    required bool withFiles,
    required String appVersion,
    Map<String, Object?>? settings,
    String? platform,
    bool tempCopy = false,
    void Function(LibraryBackupProgress progress)? onProgress,
    LibraryBackupCancel? cancel,
    @visibleForTesting bool forceZip64 = false,
  }) async {
    await ensureLoaded();
    final books = List<StoredBook>.of(_books);
    final createdAt = truncateToUtcMillis(_clock());
    final name = destination.uri.pathSegments.last;
    final staging = File(
      '${destination.parent.path}/.$name.partial-${DateTime.now().microsecondsSinceEpoch}',
    );
    await _sweepPartialBackups(destination.parent);
    final temp = await (await _backupTempRoot()).createTemp('echoleaf-backup-');
    final releases = <void Function()>[];
    void checkCancel() {
      if (cancel?.isCancelled ?? false) throw const BackupCancelled();
    }

    try {
      if (withFiles) {
        final estimate = await estimateLibraryBackup(withFiles: true);
        final needed = roomNeededFor(estimate.totalBytes) * (tempCopy ? 2 : 1);
        final free = await freeBytesAt(destination.parent);
        if (free != null && free < needed) {
          throw LibraryBackupFailure(notEnoughSpaceMessage(needed));
        }
      }
      final prepared = <_PreparedBook>[];
      final leftOut = <BackupSkip>[];
      final used = <String>{};
      for (var i = 0; i < books.length; i++) {
        checkCancel();
        onProgress?.call(
          LibraryBackupProgress(
            'Getting your books ready (${i + 1} of ${books.length})',
          ),
        );
        final release = await _acquireBookReadLease(books[i]);
        var keepLease = false;
        try {
          final live = bookById(books[i].id);
          if (live == null) {
            leftOut.add(
              BackupSkip(books[i].title, 'it was removed during the backup'),
            );
            continue;
          }
          final book = await _prepareBookForBackup(
            live,
            prepared.length,
            key: _keyFor(live, i, used),
            withFiles: withFiles,
            appVersion: appVersion,
            temp: temp,
          );
          if (book.omitted) {
            leftOut.addAll(book.notes);
          } else {
            prepared.add(book);
            keepLease = withFiles;
          }
        } finally {
          if (keepLease) {
            releases.add(release);
          } else {
            release();
          }
        }
      }
      checkCancel();
      final parts = <_ArchivePart>[
        if (settings != null)
          _ArchivePart(
            name: BackupFormat.settingsName,
            bytes: Uint8List.fromList(
              utf8.encode(const JsonEncoder.withIndent('  ').convert(settings)),
            ),
            deflate: true,
          ),
        for (final book in prepared) ...book.parts,
      ];
      final manifest = <String, Object?>{
        'format': BackupFormat.formatName,
        'formatVersion': BackupFormat.version,
        'createdAt': formatBackupDate(createdAt),
        'app': {
          'platform': platform ?? Platform.operatingSystem,
          'version': appVersion,
        },
        'contents': withFiles
            ? BackupFormat.contentsDataAndFiles
            : BackupFormat.contentsData,
        'settingsIncluded': settings != null,
        'sizes': {'dataBytes': 0, 'filesBytes': 0},
        'books': [for (final book in prepared) book.manifestEntry],
      };
      // Never write what this build's reader would refuse (section 9).
      final limit = checkBackupWriteLimits(
        manifestBytes:
            utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)).length +
            512 * prepared.length,
        settingsBytes: parts
            .where((p) => p.name == BackupFormat.settingsName)
            .fold<int>(0, (sum, p) => sum + p.weight),
        stateBytes: [
          for (final p in parts)
            if (p.name.endsWith('/state.json')) p.weight,
        ],
        books: prepared.length,
      );
      if (limit != null) throw LibraryBackupFailure(limit);
      final total = parts.fold<int>(0, (sum, part) => sum + part.weight);
      var done = 0;
      onProgress?.call(
        LibraryBackupProgress('Saving your backup', total: total),
      );
      final run = _startArchiveWriter(
        stagingPath: staging.path,
        createdAt: createdAt,
        parts: parts,
        manifest: manifest,
        forceZip64: forceZip64,
        onBytes: (bytes) {
          done += bytes;
          onProgress?.call(
            LibraryBackupProgress('Saving your backup', done: done, total: total),
          );
        },
      );
      cancel?._run = run;
      if (cancel?.isCancelled ?? false) run.cancel();
      final bytes = await run.result as int;
      checkCancel();
      await staging.rename(destination.path);
      return LibraryBackupResult(
        books: prepared.length,
        bytes: bytes,
        notesNotBackedUp: 0,
        notes: [...leftOut, for (final book in prepared) ...book.notes],
      );
    } on BackupCancelled {
      rethrow;
    } on LibraryBackupFailure {
      rethrow;
    } on BackupWorkerError catch (error) {
      throw libraryBackupFailureFor(error);
    } catch (error) {
      debugPrint('library backup failed: $error');
      throw libraryBackupFailureFor(error);
    } finally {
      for (final release in releases) {
        release();
      }
      try {
        if (await staging.exists()) await staging.delete();
      } catch (_) {}
      try {
        await temp.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Reads [archive] and matches its books against this library for the
  /// summary shown before Restore. Throws [BackupArchiveRefused] with the
  /// exact refusal for a file that cannot be restored.
  Future<LibraryRestorePreview> previewLibraryRestore(File archive) async {
    await ensureLoaded();
    final read = await _readBackupInIsolate(archive.path);
    final local = List<StoredBook>.of(_books);
    final ebookPaths = <String?>[
      for (final book in local) (await _storedEbookFile(book))?.path,
    ];
    final ebookHashes = await _hashFilesInIsolate(ebookPaths);
    final sourceHashes = [
      for (final book in local) await _storedEbookSourceSha(book),
    ];
    final identities = [
      for (var i = 0; i < local.length; i++)
        LocalBookIdentity(
          id: local[i].id,
          title: local[i].title,
          author: local[i].author,
          addedAt: local[i].addedAt,
          ebookFileSha256: ebookHashes[i],
          ebookSourceSha256: sourceHashes[i],
          lastReadAt: lastReadOf(local[i]),
          wordListSha256: () => bookWordListSha256(local[i].segments),
        ),
    ];
    final books = read.manifest.books;
    final matches = matchBackupBooks([
      for (final b in books)
        (title: b.title, author: b.author, fingerprint: b.fingerprint),
    ], identities);
    final restoreBooks = <LibraryRestoreBook>[];
    var placesDiffer = false;
    for (var i = 0; i < books.length; i++) {
      final state = read.states[books[i].key];
      final match = matches[i];
      restoreBooks.add(
        LibraryRestoreBook(
          entry: books[i],
          state: state,
          stateProblem: read.problems[books[i].key],
          match: match,
        ),
      );
      final here = match == null ? null : bookById(match.localId);
      if (here != null && state != null) {
        final decision = decidePlace(
          sameWordList: match!.sameWordList,
          incoming: state.place,
          local: here,
          choice: PlacesChoice.useBackup,
        );
        if (decision.differs) placesDiffer = true;
      }
    }
    return LibraryRestorePreview(
      archive: archive,
      directory: read.directory,
      manifest: read.manifest,
      books: restoreBooks,
      placesDiffer: placesDiffer,
    );
  }

  /// The backup's settings.json, read only when the person keeps "Also
  /// restore settings and themes" on (T1). Null when it is missing or
  /// unreadable.
  Future<Object?> readBackupSettings(LibraryRestorePreview preview) async {
    if (!preview.manifest.settingsIncluded) return null;
    final entry = preview.directory.find(BackupFormat.settingsName);
    if (entry == null) return null;
    try {
      final bytes = await _readEntryInIsolate(
        preview.directory,
        entry,
        BackupFormat.maxSettingsBytes,
      );
      return jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
  }

  /// Restores [preview]'s books (FORMAT.md sections 7 and 8): merges and
  /// never deletes, one book at a time, a failure in one never stopping the
  /// rest. Settings are restored separately by the caller.
  Future<LibraryRestoreReport> restoreLibraryBackup(
    LibraryRestorePreview preview, {
    required PlacesChoice placesChoice,
    void Function(LibraryBackupProgress progress)? onProgress,
  }) async {
    await ensureLoaded();
    final manifest = preview.manifest;
    final base = await storage.appDataDirectory();
    await base.create(recursive: true);
    final needed = roomNeededFor(
      manifest.dataBytes + (manifest.withFiles ? manifest.filesBytes : 0),
    );
    final free = await freeBytesAt(base);
    if (free != null && free < needed) {
      throw LibraryBackupFailure(notEnoughSpaceMessage(needed));
    }
    final report = LibraryRestoreReport()..skipped.addAll(manifest.skipped);
    await _sweepRestoreLeftovers(base);
    final staging = await base.createTemp('.restore-');
    _activeRestoreStaging.add(staging.path);
    try {
      for (var i = 0; i < preview.books.length; i++) {
        final book = preview.books[i];
        onProgress?.call(
          LibraryBackupProgress(
            'Restoring ${book.entry.title} (${i + 1} of ${preview.books.length})',
            done: i,
            total: preview.books.length,
          ),
        );
        try {
          await _restoreOneBook(preview, book, placesChoice, staging, report);
        } on PendingEntryUnreadable {
          report.skipped.add(
            BackupSkip(book.entry.title, PendingEntryUnreadable.reason),
          );
        } catch (error, stack) {
          debugPrint('library restore: ${book.entry.key} failed: $error\n$stack');
          report.skipped.add(
            BackupSkip(book.entry.title, 'it could not be restored here'),
          );
        }
      }
    } finally {
      try {
        await staging.delete(recursive: true);
      } catch (_) {}
      _activeRestoreStaging.remove(staging.path);
      _catalogRevision++;
      _notifyListenersSafely();
    }
    return report;
  }

  Future<void> _restoreOneBook(
    LibraryRestorePreview preview,
    LibraryRestoreBook book,
    PlacesChoice choice,
    Directory staging,
    LibraryRestoreReport report,
  ) async {
    final entry = book.entry;
    final state = book.state;
    if (state == null) {
      report.skipped.add(
        BackupSkip(
          entry.title,
          book.stateProblem == 'missing'
              ? 'its saved data is missing from the backup'
              : 'its saved data in the backup is damaged',
        ),
      );
      return;
    }
    var local = book.match == null ? null : bookById(book.match!.localId);
    var sameWordList = book.match?.sameWordList ?? false;
    // Whether this restore attached audio to the book (section 8: only then
    // may an older waiting sync for it be deleted).
    var installedAudio = false;
    var importedHere = false;
    if (local == null) {
      final canImport =
          preview.manifest.withFiles && entry.ebookFile != null;
      if (!canImport) {
        await _putWaitingForEbook(preview, entry, state, choice, staging);
        report.waiting++;
        return;
      }
      final imported = await _importBookFromBackup(
        preview,
        entry,
        state,
        staging,
        report,
      );
      if (imported.book == null) {
        await _putWaitingForEbook(
          preview,
          entry,
          state,
          choice,
          staging,
          reason: imported.reason,
        );
        report.waiting++;
        report.notes.add(BackupSkip(entry.title, imported.reason ?? ''));
        return;
      }
      local = imported.book!;
      installedAudio = local.audioPath != null;
      sameWordList =
          bookWordListSha256(local.segments) == entry.fingerprint.wordListSha256;
      // Section 8 holds on this import path too. The older waiting entries
      // go in first and quietly, so the merge below lays this backup's
      // notes over them. This book is new here, so "my places", chosen for
      // the books this device already had, does not decide its place: the
      // newer of the waiting one and this backup's does.
      local = await _applyPendingBackupAfterImport(local, notify: false);
      if (installedAudio && !(entry.hasSync && sameWordList)) {
        local = await _withAudioOperation(local, _applyPendingBackupAfterAttach);
      }
      importedHere = true;
    } else if (local.audioPath == null && preview.manifest.withFiles) {
      // B5: a matched book without audio gets the archive's audio.
      final attached = await _installBackupAudio(
        preview,
        local,
        entry,
        state,
        report,
      );
      if (attached != null) {
        local = attached;
        installedAudio = true;
      }
    }
    await _mergeBackupIntoBook(
      preview,
      latestBook(local),
      entry,
      state,
      sameWordList,
      choice,
      staging,
      report,
      installedAudio: installedAudio,
      importedHere: importedHere,
    );
    report.restored++;
  }

  Future<File?> _extractSmall(
    LibraryRestorePreview preview,
    String name,
    File destination,
    int limit,
  ) async {
    final entry = preview.directory.find(name);
    if (entry == null) return null;
    try {
      await _extractInIsolate(preview.directory, entry, destination, limit);
      return destination;
    } on BackupEntryFailed {
      return null;
    }
  }

  Future<({String sha256, int bytes})> _extractMedia(
    LibraryRestorePreview preview,
    BackupZipEntry entry,
    File destination,
    int limit,
  ) async {
    final run = _startMediaExtract(preview.directory, entry, destination, limit);
    final out = (await run.result as List).cast<Object>();
    return (sha256: out[0] as String, bytes: out[1] as int);
  }

  Future<void> _putWaitingForEbook(
    LibraryRestorePreview preview,
    BackupBookEntry entry,
    BackupBookState state,
    PlacesChoice choice,
    Directory staging, {
    String? reason,
  }) async {
    final store = await _pendingBackupStore();
    File? sync;
    if (entry.hasSync) {
      sync = await _extractSmall(
        preview,
        entry.syncPath,
        File('${staging.path}/${entry.key}.sync.json'),
        BackupFormat.maxSyncBytes,
      );
    }
    File? cover;
    final coverPath = entry.coverPath;
    if (coverPath != null) {
      cover = await _extractSmall(
        preview,
        coverPath,
        File('${staging.path}/${entry.key}.cover'),
        BackupFormat.maxCoverBytes,
      );
    }
    await store.put(
      entry: PendingBackupEntry(
        receivedAt: truncateToUtcMillis(_clock()),
        backupCreatedAt: preview.manifest.createdAt,
        stage: PendingStage.waitingForEbook,
        title: entry.title,
        fingerprint: entry.fingerprint,
        placesChoice: choice,
        reason: reason,
      ),
      state: state,
      syncSource: sync,
      coverSource: cover,
      coverExtension: coverPath?.split('.').last,
    );
    await _dropStaged(cover);
  }

  /// A cover (up to 16 MiB) is not kept staged for the rest of the restore.
  Future<void> _dropStaged(File? file) async {
    try {
      await file?.delete();
    } catch (_) {}
  }

  Future<void> _putWaitingForAudio({
    required StoredBook book,
    required String title,
    required BackupFingerprint fingerprint,
    required BackupBookState state,
    required DateTime backupCreatedAt,
    required PlacesChoice choice,
    required File sync,
    String? reason,
  }) async {
    final store = await _pendingBackupStore();
    await store.put(
      entry: PendingBackupEntry(
        receivedAt: truncateToUtcMillis(_clock()),
        backupCreatedAt: backupCreatedAt,
        stage: PendingStage.waitingForAudio,
        bookId: book.id,
        title: title,
        fingerprint: fingerprint,
        placesChoice: choice,
        reason: reason,
      ),
      state: state,
      syncSource: sync,
    );
  }

  /// B1 with files: the stored ebook, its audio and sidecars, the cover,
  /// and the manifest's title, author and dates.
  Future<({StoredBook? book, String? reason})> _importBookFromBackup(
    LibraryRestorePreview preview,
    BackupBookEntry entry,
    BackupBookState state,
    Directory staging,
    LibraryRestoreReport report,
  ) async {
    final ref = entry.ebookFile!;
    final zipEntry = preview.directory.find(ref.path);
    if (zipEntry == null) {
      return (book: null, reason: 'its book file is missing from the backup');
    }
    if (zipEntry.method != 0 || zipEntry.uncompressedSize != ref.bytes) {
      return (book: null, reason: 'its book file in the backup is damaged');
    }
    final file = File('${staging.path}/${entry.key}.${entry.ebookExtension}');
    try {
      final streamed = await _extractMedia(
        preview,
        zipEntry,
        file,
        BackupFormat.maxEbookBytes,
      );
      if (streamed.sha256 != ref.sha256 || streamed.bytes != ref.bytes) {
        return (book: null, reason: 'its book file in the backup is damaged');
      }
    } on BackupWorkerError {
      return (book: null, reason: 'its book file in the backup is damaged');
    }
    final imported = await _importBook(
      file,
      originalFileName: 'book.${entry.ebookExtension}',
      applyPendingBackup: false,
    );
    // The import copied it into the book's folder: do not keep a second
    // copy (up to 1 GiB) for the rest of the restore.
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
    if (imported == null) {
      final reason = _lastError ?? 'it could not be opened here';
      _lastError = null;
      return (book: null, reason: reason);
    }
    // A book Calibre converted on the other device keeps the hash of the
    // file picked there, so that file still matches this book here.
    final sourceSha = entry.fingerprint.ebookSourceSha256;
    if (sourceSha != null) {
      try {
        final dir = await storage.bookDir(imported.id);
        await File('${dir.path}/$ebookSourceSidecar').writeAsString(sourceSha);
      } catch (_) {}
    }
    String? coverPath = imported.coverPath;
    final coverName = entry.coverPath;
    if (coverName != null) {
      final dir = await storage.bookDir(imported.id);
      final cover = await _extractSmall(
        preview,
        coverName,
        File('${dir.path}/cover.incoming'),
        BackupFormat.maxCoverBytes,
      );
      if (cover != null) {
        coverPath = (await cover.rename('${dir.path}/cover')).path;
      }
    }
    var book = await _updateBook(
      imported,
      (latest) => StoredBook(
        id: latest.id,
        title: entry.title,
        author: entry.author,
        segments: latest.segments,
        coverPath: coverPath,
        audioPath: latest.audioPath,
        audioOriginalFileName: latest.audioOriginalFileName,
        alignmentPath: latest.alignmentPath,
        addedAt: entry.addedAt ?? latest.addedAt,
        currentSegmentIndex: latest.currentSegmentIndex,
        currentPageInChapter: latest.currentPageInChapter,
        currentWordIndex: latest.currentWordIndex,
        currentGlobalWordIndex: latest.currentGlobalWordIndex,
        totalWordCount: latest.totalWordCount,
        totalPageCount: latest.totalPageCount,
        currentAudioSeconds: latest.currentAudioSeconds,
        lastPlayedAt: latest.lastPlayedAt,
        lastOpenedAt: entry.lastReadAt ?? latest.lastOpenedAt,
        progressUpdatedAt: latest.progressUpdatedAt,
      ),
    );
    book = await _installBackupAudio(preview, book, entry, state, report) ?? book;
    return (book: book, reason: null);
  }

  /// Installs the archive's audio and sidecars beside the book through the
  /// same staged commit an attach uses. Null when there is none or it fails.
  Future<StoredBook?> _installBackupAudio(
    LibraryRestorePreview preview,
    StoredBook book,
    BackupBookEntry entry,
    BackupBookState state,
    LibraryRestoreReport report,
  ) async {
    final audio = entry.audio;
    if (audio == null || entry.audioFiles.length != 1) return null;
    final ref = entry.audioFiles.single;
    final zipEntry = preview.directory.find(ref.path);
    if (zipEntry == null) {
      report.notes.add(BackupSkip(entry.title, 'its audio is missing from the backup'));
      return null;
    }
    if (zipEntry.method != 0 || zipEntry.uncompressedSize != ref.bytes) {
      report.notes.add(BackupSkip(entry.title, 'its audio in the backup is damaged'));
      return null;
    }
    if (isAudioBusy(book.id)) {
      report.notes.add(
        BackupSkip(entry.title, 'its audio was not restored while the book syncs'),
      );
      return null;
    }
    try {
      return await _withAudioOperation(book, (current) async {
        final dir = await storage.bookDir(current.id);
        final incoming = File('${dir.path}/audiobook.incoming');
        final chapters = File('${dir.path}/chapters.incoming.json');
        final source = File('${dir.path}/audio-source.incoming.json');
        try {
          final streamed = await _extractMedia(
            preview,
            zipEntry,
            incoming,
            BackupFormat.maxAudioBytes,
          );
          if (streamed.sha256 != ref.sha256 || streamed.bytes != ref.bytes) {
            throw BackupEntryFailed(ref.path, 'damaged');
          }
          await _validateAudioFile(incoming, fileName: 'audiobook.${audio.extension}');
          if (state.chapters != null) {
            await writeJsonFileAtomically(chapters, state.chapters!);
          }
          if (state.convertedSource != null) {
            await writeJsonFileAtomically(source, state.convertedSource!.toJson());
          }
          final attached = await _commitStagedAudio(
            current: current,
            dir: dir,
            incomingAudio: incoming,
            destAudio: File('${dir.path}/audiobook.${audio.extension}'),
            incomingChapters: state.chapters != null ? chapters : null,
            incomingAudioSource: state.convertedSource != null ? source : null,
            originalFileName: state.audioOriginalName ?? audio.displayFileName,
          );
          // As any attach, a waiting sync for this book may now apply;
          // unless this backup brings its own sync for the same text, which
          // the merge handles next (and which then clears the waiting one).
          final bringsOwnSync =
              entry.hasSync &&
              bookWordListSha256(attached.segments) ==
                  entry.fingerprint.wordListSha256;
          if (bringsOwnSync) return attached;
          return await _applyPendingBackupAfterAttach(attached);
        } finally {
          for (final f in [incoming, chapters, source]) {
            try {
              if (await f.exists()) await f.delete();
            } catch (_) {}
          }
        }
      });
    } catch (error) {
      report.notes.add(
        BackupSkip(
          entry.title,
          error is AudioAttachException
              ? 'its audio cannot be played here'
              : 'its audio in the backup is damaged',
        ),
      );
      return null;
    }
  }

  Future<bool> _hasUsableCover(StoredBook book) async {
    final path = book.coverPath;
    return path != null && await File(path).exists();
  }

  /// Installs [source] as [book]'s cover when [book] has none (never replaces
  /// an existing cover), verifying its image signature first.
  Future<void> _installCoverIfMissing(StoredBook book, File source) async {
    final current = latestBook(book);
    if (await _hasUsableCover(current)) return;
    try {
      // A waiting entry's cover is a file on disk: sized before it is read.
      if (await source.length() > BackupFormat.maxCoverBytes) return;
      final bytes = await source.readAsBytes();
      if (sniffCoverFormat(bytes) == null) return;
      // No lease on the book here: never recreate a folder just deleted.
      final dir = await storage.existingBookDir(current.id);
      if (dir == null) return;
      final incoming = File('${dir.path}/cover.incoming');
      try {
        await incoming.writeAsBytes(bytes, flush: true);
        final dest = File('${dir.path}/cover');
        await renameJsonFileWithRetry(() => incoming.rename(dest.path));
        await _updateBook(
          current,
          (latest) => latest.copyWith(coverPath: dest.path),
        );
      } finally {
        try {
          if (await incoming.exists()) await incoming.delete();
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _mergeBackupIntoBook(
    LibraryRestorePreview preview,
    StoredBook local,
    BackupBookEntry entry,
    BackupBookState state,
    bool sameWordList,
    PlacesChoice choice,
    Directory staging,
    LibraryRestoreReport report, {
    required bool installedAudio,
    required bool importedHere,
  }) async {
    // Annotations: M2 then M1 (section 7).
    if (state.annotations.items.isNotEmpty || state.annotations.malformedCount > 0) {
      try {
        final merged = await AnnotationStore.mergeBackupIntoBookOnDisk(
          storage: storage,
          book: local,
          incoming: state.annotations,
          sameBook: sameWordList,
        );
        report.notesNotRestored += merged.summary.unplaced;
      } on FormatException {
        report.notes.add(
          BackupSkip(local.title, 'its notes could not be saved here'),
        );
      }
    }
    // Place: P0 to P3. When this book already had local audio, hold any
    // incoming audioSeconds until the local file verifies as the same
    // recording (otherwise leave the audio position dropped).
    final localBeforePlace = latestBook(local);
    final existingAudioPath = installedAudio
        ? null
        : localBeforePlace.audioPath;
    final hasExistingAudio =
        existingAudioPath != null && await File(existingAudioPath).exists();
    final verifyRecording =
        hasExistingAudio && (entry.hasSync || entry.audio != null);
    final decision = decidePlace(
      sameWordList: sameWordList,
      incoming: state.place,
      local: localBeforePlace,
      choice: choice,
      newerWins: importedHere,
    );
    ({double seconds, int progressEpoch})? heldAudio;
    if (decision.writes) {
      heldAudio = await _commitLibraryBackupPlace(
        localBeforePlace,
        decision,
        backupDurationSeconds: entry.audio?.durationSeconds,
        holdAudioSeconds: verifyRecording,
      );
    }
    Future<void> verifyEntryAudioAndRestore() async {
      final held = heldAudio;
      final recording = entry.audio;
      if (held == null || recording == null || existingAudioPath == null) {
        return;
      }
      final current = latestBook(local);
      if (current.audioPath != existingAudioPath) return;
      final matches = await _matchesRecordingInIsolate(
        existingAudioPath,
        expectedSha256: recording.sha256,
        backupDurationSeconds: recording.durationSeconds,
        partsSha256: recording.partsSha256,
        attachedDurationSeconds: await _probeDurationSeconds(current),
      );
      if (matches) {
        await _restoreVerifiedAudioSeconds(
          latestBook(local),
          held.seconds,
          expectedProgressEpoch: held.progressEpoch,
          expectedAudioPath: existingAudioPath,
        );
      }
    }
    // Cover: fill in when the matched local book has none (never replaces one).
    final coverName = entry.coverPath;
    if (coverName != null && !await _hasUsableCover(latestBook(local))) {
      final extracted = await _extractSmall(
        preview,
        coverName,
        File('${staging.path}/${entry.key}.cover'),
        BackupFormat.maxCoverBytes,
      );
      if (extracted != null) {
        await _installCoverIfMissing(latestBook(local), extracted);
        await _dropStaged(extracted);
      }
    }
    // Sync data: S1 to S3, only for the same text (P0).
    if (!entry.hasSync) {
      await verifyEntryAudioAndRestore();
      return;
    }
    if (!sameWordList) {
      report.notes.add(
        BackupSkip(local.title, 'its read-along data was left out because the book text differs'),
      );
      return;
    }
    final sync = await _extractSmall(
      preview,
      entry.syncPath,
      File('${staging.path}/${entry.key}.sync.json'),
      BackupFormat.maxSyncBytes,
    );
    // The attach left an older waiting sync alone because this backup brings
    // its own. That one is unusable or goes through S1/S3 below: either way
    // the older one is dropped, never applied in its place (section 8).
    Future<void> dropOlderSync() async {
      if (installedAudio) await _forgetWaitingForAudio(latestBook(local));
    }

    if (sync == null) {
      await dropOlderSync();
      report.notes.add(
        BackupSkip(local.title, 'its read-along data is missing from the backup'),
      );
      await verifyEntryAudioAndRestore();
      return;
    }
    final syncAudio = await _readSyncAudioInIsolate(sync.path);
    final manifestAudio = entry.audio;
    if (syncAudio == null ||
        (manifestAudio != null &&
            (manifestAudio.sha256 != syncAudio.sha256 ||
                (manifestAudio.partsSha256?.join(',') ?? '') !=
                    (syncAudio.parts?.join(',') ?? '')))) {
      await dropOlderSync();
      report.notes.add(
        BackupSkip(local.title, 'its read-along data does not match its audio'),
      );
      await verifyEntryAudioAndRestore();
      return;
    }
    final audioVerified = await _restoreBackupSync(
      latestBook(local),
      sync,
      title: entry.title,
      fingerprint: entry.fingerprint,
      state: state,
      backupCreatedAt: preview.manifest.createdAt,
      choice: choice,
      report: report,
      installedAudio: installedAudio,
    );
    if (audioVerified == true && heldAudio != null && existingAudioPath != null) {
      await _restoreVerifiedAudioSeconds(
        latestBook(local),
        heldAudio.seconds,
        expectedProgressEpoch: heldAudio.progressEpoch,
        expectedAudioPath: existingAudioPath,
      );
    } else if (audioVerified == null) {
      await verifyEntryAudioAndRestore();
    }
  }

  /// Returns whether the sync verified the attached recording, or `null` when
  /// the sync did not run because the book was busy aligning.
  Future<bool?> _restoreBackupSync(
    StoredBook book,
    File sync, {
    required String title,
    required BackupFingerprint fingerprint,
    required BackupBookState state,
    required DateTime backupCreatedAt,
    required PlacesChoice choice,
    LibraryRestoreReport? report,
    bool installedAudio = false,
  }) async {
    // An older `book-<id>` entry is deleted only when this restore attached
    // the audio and this backup's sync settled (section 8).
    Future<void> settled() async {
      if (installedAudio) await _forgetWaitingForAudio(book);
    }

    Future<void> wait(String? reason) async {
      try {
        await _putWaitingForAudio(
          book: book,
          title: title,
          fingerprint: fingerprint,
          state: state,
          backupCreatedAt: backupCreatedAt,
          choice: choice,
          sync: sync,
          reason: reason,
        );
        report?.waitingForAudio++;
      } on PendingEntryUnreadable {
        report?.notes.add(BackupSkip(title, PendingEntryUnreadable.reason));
      }
    }

    final audioPath = book.audioPath;
    if (audioPath == null || !await File(audioPath).exists()) {
      await wait(null);
      return false;
    }
    if (isAudioBusy(book.id)) {
      report?.notes.add(
        BackupSkip(title, 'its read-along data was not restored while it syncs'),
      );
      return null;
    }
    return await _withAudioOperation(book, (current) async {
      final result = await _applyLibrarySync(current, sync);
      switch (result.kind) {
        case LibrarySyncRestoreKind.applied:
          await settled();
        case LibrarySyncRestoreKind.keptLocal:
          await settled();
          report?.notes.add(BackupSkip(title, "kept this device's sync"));
        case LibrarySyncRestoreKind.waiting:
          await wait(result.message);
        case LibrarySyncRestoreKind.failed:
          await settled();
          report?.notes.add(BackupSkip(title, result.message ?? ''));
      }
      return result.audioVerified;
    });
  }

  /// The book's sync is settled here: an older entry waiting for its audio
  /// would only offer stale data later.
  Future<void> _forgetWaitingForAudio(StoredBook book) async {
    try {
      await (await _pendingBackupStore()).forget('book-${book.id}');
    } catch (_) {}
  }

  /// S1/S3 for a book whose audio is here, inside its audio operation:
  /// publishes and links the backup's alignment unless one is here.
  Future<LibrarySyncRestore> _applyLibrarySync(StoredBook book, File sync) async {
    final local = book.alignmentPath;
    final hasAlignment = local != null && await File(local).exists();
    final result = await alignment.restoreLibrarySync(
      book,
      sync,
      keepLocalAlignment: hasAlignment,
      attachedDurationSeconds: await _probeDurationSeconds(book),
    );
    final path = result.alignmentPath;
    if (result.kind == LibrarySyncRestoreKind.applied && path != null) {
      await _updateBook(
        book,
        (latest) => latest.alignmentPath == path
            ? latest
            : latest.copyWith(alignmentPath: path),
        alignmentChanged: true,
        skipSaveIfIdentical: true,
      );
    }
    return result;
  }

  /// P1, P2 "use the backup's", and newer-wins on an imported book: the place
  /// is stored with the backup's own `updatedAt`, not now, converted as
  /// `SyncBackupPlace` does, replacing or dropping the saved audio position.
  /// When [holdAudioSeconds] is true, any resolved audio position is withheld
  /// (saved as null) and returned for the caller to restore once the local
  /// recording is verified.
  Future<({double seconds, int progressEpoch})?> _commitLibraryBackupPlace(
    StoredBook book,
    PlaceDecision decision, {
    double? backupDurationSeconds,
    bool holdAudioSeconds = false,
  }) async {
    final progress = decision.progress!;
    final attachedDurationSeconds = progress.audioSeconds == null
        ? null
        : await _probeDurationSeconds(book);
    final resolved = SyncBackupPlace.resolve(
      bookId: book.id,
      segments: book.segments,
      progress: SyncBackupProgress(
        wordIndex: decision.wordIndex!,
        audioSeconds: progress.audioSeconds,
        percent: progress.percent,
        updatedAt: progress.updatedAt,
      ),
      matchesBook: true,
      attachedDurationSeconds: attachedDurationSeconds,
      backupDurationSeconds: backupDurationSeconds,
    );
    if (resolved == null) return null;
    final storedAudioSeconds = holdAudioSeconds ? null : resolved.audioSeconds;
    var wrote = false;
    await _updateBook(
      book,
      (latest) {
        wrote = true;
        return latest.copyWith(
          currentSegmentIndex: resolved.segmentIndex,
          currentPageInChapter: 0,
          currentWordIndex: resolved.wordInSegment,
          currentGlobalWordIndex: resolved.word,
          totalWordCount: resolved.totalWords,
          currentAudioSeconds: storedAudioSeconds,
          clearCurrentAudioSeconds: storedAudioSeconds == null,
          progressUpdatedAt: truncateToUtcMillis(progress.updatedAt),
        );
      },
      onCommitted: () {
        if (!wrote) return;
        _bumpProgressEpoch(book.id);
        _bumpAudioProgressEpoch(book.id);
      },
    );
    if (!wrote || !holdAudioSeconds || resolved.audioSeconds == null) {
      return null;
    }
    return (
      seconds: resolved.audioSeconds!,
      progressEpoch: progressEpochFor(book.id),
    );
  }

  /// Restores a held backup audio position once the local audio file has been
  /// verified as the same recording, unless the book's place or audio moved on.
  Future<void> _restoreVerifiedAudioSeconds(
    StoredBook book,
    double seconds, {
    required int expectedProgressEpoch,
    required String expectedAudioPath,
  }) async {
    var wrote = false;
    await _updateBook(
      book,
      (latest) {
        if (latest.currentAudioSeconds != null ||
            latest.audioPath != expectedAudioPath ||
            progressEpochFor(latest.id) != expectedProgressEpoch) {
          return latest;
        }
        wrote = true;
        return latest.copyWith(currentAudioSeconds: seconds);
      },
      skipSaveIfIdentical: true,
      onCommitted: () {
        if (!wrote) return;
        _bumpAudioProgressEpoch(book.id);
      },
    );
  }

  /// Section 8, on every ebook import: applies every waiting entry for this
  /// book (either hash), oldest backup first, and says so.
  Future<StoredBook> _applyPendingBackupAfterImport(
    StoredBook book, {
    bool notify = true,
  }) async {
    try {
      final store = await _pendingBackupStore();
      final all = await store.list();
      if (all.isEmpty) return book;
      final waiting = [
        for (final record in all)
          if (record.entry.stage == PendingStage.waitingForEbook) record,
      ];
      final words = bookWordListSha256(book.segments);
      final ebook = await _storedEbookFile(book);
      final fileSha = ebook == null
          ? null
          : await _hashFileInIsolate(ebook.path);
      // The stored copy's hash, and (Calibre) the picked file's.
      final localHashes = {?fileSha, ?(await _storedEbookSourceSha(book))};
      bool sameFile(BackupFingerprint f) =>
          localHashes.contains(f.ebookFileSha256) ||
          localHashes.contains(f.ebookSourceSha256);
      bool sameBook(BackupFingerprint f) =>
          f.wordListSha256 == words || sameFile(f);
      // A sync left waiting for a book that was removed follows this copy
      // of the same text (section 8).
      for (final record in all) {
        final id = record.entry.bookId;
        if (record.entry.stage != PendingStage.waitingForAudio ||
            id == null ||
            id == book.id ||
            bookById(id) != null ||
            !sameBook(record.entry.fingerprint)) {
          continue;
        }
        try {
          await store.move(record, record.entry.copyWith(bookId: book.id));
        } catch (error) {
          debugPrint('library backup: waiting sync not moved: $error');
        }
      }
      final hits = [
        for (final record in waiting)
          if (sameBook(record.entry.fingerprint)) record,
      ];
      if (hits.isEmpty) return book;
      for (final record in hits) {
        final same = record.entry.fingerprint.wordListSha256 == words;
        final current = latestBook(book);
        try {
          await AnnotationStore.mergeBackupIntoBookOnDisk(
            storage: storage,
            book: current,
            incoming: record.state.annotations,
            sameBook: same,
          );
        } on FormatException catch (error) {
          debugPrint('library backup: notes not merged: ${error.message}');
        }
        final decision = decidePlace(
          sameWordList: same,
          incoming: record.state.place,
          local: latestBook(book),
          choice: record.entry.placesChoice,
        );
        if (decision.writes) {
          await _commitLibraryBackupPlace(latestBook(book), decision);
        }
        final pendingCover = record.coverFile;
        if (pendingCover != null && await pendingCover.exists()) {
          await _installCoverIfMissing(latestBook(book), pendingCover);
        }
        final sync = record.syncFile;
        if (sync != null && same) {
          await store.move(
            record,
            record.entry.copyWith(
              stage: PendingStage.waitingForAudio,
              bookId: book.id,
              clearReason: true,
            ),
          );
        } else {
          await store.forget(record.entry.folderName);
        }
      }
      final restored = latestBook(book);
      if (notify && !_backupNotices.isClosed) {
        _backupNotices.add('Restored from your library backup: ${restored.title}');
      }
      return restored;
    } catch (error, stack) {
      debugPrint('library backup: waiting entry not applied: $error\n$stack');
      return latestBook(book);
    }
  }

  /// Section 8, on every audio attach (inside its operation): applies the
  /// book's waiting sync data when it verifies against the new audio.
  Future<StoredBook> _applyPendingBackupAfterAttach(StoredBook book) async {
    try {
      final store = await _pendingBackupStore();
      final record = await store.read('book-${book.id}');
      final sync = record?.syncFile;
      if (record == null || sync == null) return book;
      final result = await _applyLibrarySync(latestBook(book), sync);
      // Applied, kept local, or never usable for this text (a damaged sync,
      // no transcript to fix it): the entry is done. Audio that does not
      // verify leaves it waiting.
      if (result.kind == LibrarySyncRestoreKind.applied ||
          result.kind == LibrarySyncRestoreKind.keptLocal ||
          result.kind == LibrarySyncRestoreKind.failed) {
        await store.forget(record.entry.folderName);
      }
      return latestBook(book);
    } catch (error, stack) {
      debugPrint('library backup: waiting sync not applied: $error\n$stack');
      return latestBook(book);
    }
  }
}
