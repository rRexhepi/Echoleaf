import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../alignment/alignment_service.dart';
import '../alignment/alignment_types.dart';
import '../alignment/sync_backup.dart';
import '../alignment/transcript_cache.dart';
import '../alignment/transcription_task_handler.dart';
import '../import/ebook_importer.dart';
import '../import/mobi_importer.dart';
import '../import/pdf_importer.dart';
import '../persistence/json_file.dart';
import '../persistence/library_storage.dart';
import '../whisper/ffmpeg_runner.dart';

/// In-flight alignment for a single book. [stream] is a broadcast, so
/// late subscribers should read [lastStage] for the current snapshot
/// and listen for events from there.
class AlignmentJob extends ChangeNotifier {
  AlignmentJob(this.bookId);
  final String bookId;
  final _controller = StreamController<AlignStage>.broadcast();
  AlignStage _lastStage = const AlignStage('Preparing…');
  bool _completed = false;
  Object? _error;

  Stream<AlignStage> get stream => _controller.stream;
  AlignStage get lastStage => _lastStage;
  bool get isCompleted => _completed;
  Object? get error => _error;
  bool get failed => _error != null;

  void _emit(AlignStage stage) {
    _lastStage = stage;
    if (!_controller.isClosed) _controller.add(stage);
    notifyListeners();
  }

  void _complete() {
    _completed = true;
    if (!_controller.isClosed) _controller.close();
    notifyListeners();
  }

  void _fail(Object err) {
    _error = err;
    _completed = true;
    if (!_controller.isClosed) {
      _controller.addError(err);
      _controller.close();
    }
    notifyListeners();
  }

  @override
  void dispose() {
    if (!_controller.isClosed) _controller.close();
    super.dispose();
  }
}

class LibraryStore extends ChangeNotifier {
  final LibraryStorage storage;
  final AlignmentService? _alignment;
  late final AlignmentService alignment =
      _alignment ?? AlignmentService(storage: storage);
  final List<StoredBook> _books = [];
  final Map<String, AlignmentJob> _alignmentJobs = {};
  final Map<String, Completer<void>> _audioOperations = {};
  final Map<String, Future<void>> _bookWrites = {};
  bool _loaded = false;
  bool _importing = false;
  String? _lastError;

  LibraryStore({LibraryStorage? storage, AlignmentService? alignment})
    : storage = storage ?? alignment?.storage ?? LibraryStorage(),
      _alignment = alignment;

  List<StoredBook> get books => List.unmodifiable(_books);
  bool get isImporting => _importing;
  bool get isLoaded => _loaded;
  String? get lastError => _lastError;

  AlignmentJob? alignmentJobFor(String bookId) => _alignmentJobs[bookId];

  bool isAligning(String bookId) {
    final j = _alignmentJobs[bookId];
    return j != null && !j.isCompleted;
  }

  bool isAudioBusy(String bookId) =>
      _audioOperations.containsKey(bookId) || isAligning(bookId);

  Future<void>? pendingAudioOperation(String bookId) =>
      _audioOperations[bookId]?.future;

  StoredBook latestBook(StoredBook fallback) => _books.firstWhere(
    (book) => book.id == fallback.id,
    orElse: () => fallback,
  );

  Future<T> _withAudioOperation<T>(
    StoredBook book,
    Future<T> Function(StoredBook) operation,
  ) async {
    if (isAudioBusy(book.id)) {
      throw const FormatException(
        'An audio sync operation is already in progress.',
      );
    }
    final settled = Completer<void>();
    _audioOperations[book.id] = settled;
    try {
      return await operation(latestBook(book));
    } finally {
      _audioOperations.remove(book.id);
      settled.complete();
    }
  }

  Future<void> load() async {
    try {
      final all = await storage.loadAll();
      _books
        ..clear()
        ..addAll(all);
    } catch (e) {
      // Path provider can be unavailable in widget tests; degrade gracefully
      // to an empty in-memory library rather than crashing the UI.
      _lastError = 'Failed to load library: $e';
    }
    _loaded = true;
    notifyListeners();
  }

  String get _ebookConvertBin =>
      Platform.environment['INK_AND_ECHO_EBOOK_CONVERT'] ??
      (Platform.isWindows ? 'ebook-convert.exe' : 'ebook-convert');

  Future<bool> _isCalibreAvailable() async {
    try {
      final r = await Process.run(_ebookConvertBin, ['--version']);
      return r.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  static String get _calibreInstallHint {
    if (Platform.isLinux) return 'Install with: sudo apt install calibre';
    if (Platform.isWindows) return 'Download from https://calibre-ebook.com/download_windows';
    if (Platform.isMacOS) return 'Install with: brew install calibre';
    return 'Download from https://calibre-ebook.com/download';
  }

  Future<StoredBook?> importViaCalibre(File source) async {
    _importing = true;
    _lastError = null;
    notifyListeners();
    Directory? tmpDir;
    final label = source.path.split('.').last.toUpperCase();
    try {
      if (!await _isCalibreAvailable()) {
        _lastError =
            '$label import requires Calibre. '
            '$_calibreInstallHint, then retry. '
            '(Or set INK_AND_ECHO_EBOOK_CONVERT to the binary path.)';
        return null;
      }
      tmpDir = await Directory.systemTemp.createTemp('palimp_calibre_');
      final tmpEpub = File('${tmpDir.path}/converted.epub');
      final proc = await Process.run(
          _ebookConvertBin, [source.path, tmpEpub.path]);
      if (proc.exitCode != 0 || !tmpEpub.existsSync()) {
        _lastError =
            '$label conversion failed (exit ${proc.exitCode}). '
            '${proc.stderr}'.trim();
        return null;
      }
      _importing = false;
      return await importEPUB(tmpEpub);
    } on ProcessException catch (e) {
      _lastError =
          '$label conversion failed: ${e.message}. '
          '$_calibreInstallHint.';
      return null;
    } catch (e) {
      _lastError = '$label conversion failed: $e';
      return null;
    } finally {
      try {
        tmpDir?.deleteSync(recursive: true);
      } catch (_) {}
      _importing = false;
      notifyListeners();
    }
  }

  Future<StoredBook?> importBook(File file) {
    final lower = file.path.toLowerCase();
    if (lower.endsWith('.epub')) return importEPUB(file);
    if (lower.endsWith('.mobi') ||
        lower.endsWith('.prc') ||
        lower.endsWith('.azw')) {
      return importMOBI(file);
    }
    if (lower.endsWith('.pdf') && Platform.isAndroid) return importPDF(file);
    return importViaCalibre(file);
  }

  Future<StoredBook?> importEPUB(File file) =>
      _runImport(file, 'book.epub', const EPUBImporter());

  Future<StoredBook?> importMOBI(File file) =>
      _runImport(file, 'book.mobi', const MOBIImporter());

  // Android only; desktop goes through importViaCalibre for better fidelity.
  Future<StoredBook?> importPDF(File file) =>
      _runImport(file, 'book.pdf', const PDFImporter());

  Future<StoredBook?> _runImport(
    File source,
    String storedFilename,
    EBookImporter importer,
  ) async {
    _importing = true;
    _lastError = null;
    notifyListeners();
    try {
      final imported = await importer.importBook(source);
      final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
      final dir = await storage.bookDir(id);
      final dest = File('${dir.path}/$storedFilename');
      await source.copy(dest.path);

      String? coverPath;
      if (imported.coverImageData != null) {
        final c = File('${dir.path}/cover');
        await c.writeAsBytes(imported.coverImageData!);
        coverPath = c.path;
      }

      final book = StoredBook(
        id: id,
        title: imported.title,
        author: imported.author,
        segments: imported.segments,
        coverPath: coverPath,
        addedAt: DateTime.now().toUtc(),
      );
      await storage.save(book);
      _books.insert(0, book);
      return book;
    } catch (e) {
      _lastError = e.toString();
      return null;
    } finally {
      _importing = false;
      notifyListeners();
    }
  }

  static const _retirePrefix = '.retire-';

  Future<StoredBook> attachAudio(
    StoredBook book,
    File audio, {
    String? originalFileName,
  }) => _withAudioOperation(book, (current) async {
    final dir = await storage.bookDir(current.id);
    final sourceName = audio.uri.pathSegments.last;
    final dot = sourceName.lastIndexOf('.');
    final extension = dot > 0 ? sourceName.substring(dot) : '';
    final dest = File('${dir.path}/audiobook$extension');
    final incoming = File('${dir.path}/audiobook.incoming');
    Directory? retired;
    try {
      await audio.copy(incoming.path);
      retired = await _retireAudioSidecars(dir);
      try {
        await incoming.rename(dest.path);
      } catch (_) {
        await _restoreRetiredSidecars(dir, retired);
        retired = null;
        rethrow;
      }
      await _discardRetiredSidecars(retired);
      retired = null;
    } finally {
      if (await incoming.exists()) {
        try {
          await incoming.delete();
        } catch (_) {}
      }
      await _discardRetiredSidecars(retired);
    }
    final updated = await _updateBook(
      current,
      (latest) => _withReplacedAudio(
        latest,
        audioPath: dest.path,
        originalFileName: originalFileName ?? sourceName,
      ),
    );
    _clearStaleAudioFiles(dir, except: dest.uri.pathSegments.last);
    _clearStaleRetiredDirs(dir, active: retired);
    return updated;
  });

  /// Multi-part attach (desktop): parts are ordered, stitched with ffmpeg's
  /// concat demuxer (lossless stream copy) into `audiobook.incoming.<ext>`,
  /// and only a successful stitch retires the old audio — same
  /// temp-then-retire dance as the Swift app, so a failed stitch leaves the
  /// current audiobook and its alignment untouched. Part offsets land beside
  /// the audio in `chapters.json` (parity with Swift's AudiobookChapters).
  Future<StoredBook> attachAudioParts(StoredBook book, List<File> parts) {
    if (parts.length == 1) return attachAudio(book, parts.single);
    return _withAudioOperation(
      book,
      (current) => _attachAudioParts(current, parts),
    );
  }

  Future<StoredBook> _attachAudioParts(
    StoredBook book,
    List<File> parts,
  ) async {
    final ordered = await orderedAudioParts(parts);

    String extOf(File f) => f.path.split('.').last.toLowerCase();
    final ext = extOf(ordered.first);
    if (!ordered.every((f) => extOf(f) == ext)) {
      throw const FormatException(
          'All parts must share one format — the stitch is a lossless stream copy.');
    }

    final dir = await storage.bookDir(book.id);
    final incoming = File('${dir.path}/audiobook.incoming.$ext');
    final incomingChapters = File('${dir.path}/chapters.incoming.json');
    if (incoming.existsSync()) incoming.deleteSync();
    if (incomingChapters.existsSync()) incomingChapters.deleteSync();
    final dest = File('${dir.path}/audiobook.$ext');
    Directory? retired;

    try {
      final chapters = <Map<String, Object>>[];
      var cursor = 0.0;
      for (final part in ordered) {
        final stem = _fileStem(part.path);
        final title =
            await FfmpegRunner.instance.probeFormatTag(part.path, 'title');
        chapters.add({
          'title': (title == null || title.isEmpty) ? stem : title,
          'startSeconds': cursor,
        });
        cursor += await FfmpegRunner.instance.probeDurationSeconds(part.path);
      }

      final partPaths = [for (final f in ordered) f.path];
      final result = await FfmpegRunner.instance.concatAudio(
        inputPaths: partPaths,
        outputPath: incoming.path,
      );
      if (!result.ok) {
        throw FormatException('Stitch failed: ${result.output}');
      }

      final partsSha256 = await _hashAudioPartsInIsolate(partPaths);
      await writeJsonFileAtomically(incomingChapters, {
        'chapters': chapters,
        'partsSha256': partsSha256,
      });

      retired = await _retireAudioSidecars(dir);
      try {
        await incoming.rename(dest.path);
      } catch (_) {
        await _restoreRetiredSidecars(dir, retired);
        retired = null;
        rethrow;
      }
      await _discardRetiredSidecars(retired);
      retired = null;

      final updated = await _updateBook(
        book,
        (latest) => _withReplacedAudio(latest, audioPath: dest.path),
      );
      _clearStaleAudioFiles(dir, except: dest.uri.pathSegments.last);
      _clearStaleRetiredDirs(dir, active: retired);
      await incomingChapters.rename('${dir.path}/chapters.json');
      return updated;
    } finally {
      for (final temp in [incoming, incomingChapters]) {
        if (await temp.exists()) {
          try {
            await temp.delete();
          } catch (_) {}
        }
      }
      await _discardRetiredSidecars(retired);
    }
  }

  /// The parts in playback order: by track-number tag when every part
  /// carries a distinct one, otherwise natural filename sort
  /// (zero-padding-proof). Mirrors `ImportService.resolvedPartOrder`.
  Future<List<File>> orderedAudioParts(List<File> parts) async {
    if (parts.length <= 1) return parts;
    final tracks = <String, int>{};
    for (final part in parts) {
      final raw =
          await FfmpegRunner.instance.probeFormatTag(part.path, 'track');
      if (raw == null) continue;
      // Track tags are routinely "3/12".
      final match = RegExp(r'^\d+').firstMatch(raw.trim());
      if (match != null) tracks[part.path] = int.parse(match.group(0)!);
    }
    final sorted = [...parts];
    if (tracks.length == parts.length &&
        tracks.values.toSet().length == parts.length) {
      sorted.sort((a, b) => tracks[a.path]!.compareTo(tracks[b.path]!));
    } else {
      sorted.sort((a, b) => _naturalCompare(
          a.uri.pathSegments.last, b.uri.pathSegments.last));
    }
    return sorted;
  }

  /// Moves `chapters.json` and `alignment.json` out of [dir] into a temporary
  /// staging directory before swapping a newly attached audiobook into place,
  /// so a crash or failed cleanup can never pair new audio with old part
  /// hashes or stale alignment timings. Throws without modifying the audio if
  /// either sidecar cannot be moved.
  Future<Directory?> _retireAudioSidecars(Directory dir) async {
    const names = ['chapters.json', 'alignment.json'];
    final existing = [
      for (final name in names)
        if (await File('${dir.path}/$name').exists()) name,
    ];
    if (existing.isEmpty) return null;
    final backup = await dir.createTemp(_retirePrefix);
    try {
      for (final name in existing) {
        await File('${dir.path}/$name').rename('${backup.path}/$name');
      }
      return backup;
    } catch (_) {
      await _restoreRetiredSidecars(dir, backup);
      rethrow;
    }
  }

  Future<void> _restoreRetiredSidecars(Directory dir, Directory? backup) async {
    if (backup == null || !await backup.exists()) return;
    var allRestored = true;
    for (final entity in backup.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      try {
        await entity.rename('${dir.path}/$name');
      } catch (_) {
        allRestored = false;
      }
    }
    if (allRestored) {
      await _discardRetiredSidecars(backup);
    }
  }

  Future<void> _discardRetiredSidecars(Directory? backup) async {
    if (backup == null || !await backup.exists()) return;
    try {
      await backup.delete(recursive: true);
    } catch (_) {}
  }

  /// Removes stale `.retire-*` real directories left by interrupted or
  /// partially rolled-back attachments, skipping symlinks and [active].
  void _clearStaleRetiredDirs(Directory dir, {Directory? active}) {
    final activePath = active?.path;
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! Directory) continue;
      if (activePath != null && entity.path == activePath) continue;
      if (FileSystemEntity.typeSync(entity.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      final segments = entity.uri.pathSegments.where((s) => s.isNotEmpty);
      if (segments.isEmpty) continue;
      if (!segments.last.startsWith(_retirePrefix)) continue;
      try {
        entity.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  /// Drops every prior `audiobook.*` file other than [except] when the new
  /// attachment uses a different extension.
  void _clearStaleAudioFiles(Directory dir, {required String except}) {
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (name == except) continue;
      if (name == 'audiobook' || name.startsWith('audiobook.')) {
        try {
          entity.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// `copyWith` can't set `alignmentPath` back to null (its `?? this.x`
  /// keeps the old value when you pass null), so we build directly.
  StoredBook _withReplacedAudio(
    StoredBook book, {
    required String audioPath,
    String? originalFileName,
  }) => StoredBook(
    id: book.id,
    title: book.title,
    author: book.author,
    segments: book.segments,
    coverPath: book.coverPath,
    audioPath: audioPath,
    audioOriginalFileName: originalFileName,
    alignmentPath: null,
    addedAt: book.addedAt,
    currentSegmentIndex: book.currentSegmentIndex,
    currentPageInChapter: book.currentPageInChapter,
    currentAudioSeconds: book.currentAudioSeconds,
  );

  Future<AlignmentMap?> loadAlignment(StoredBook book) =>
      storage.loadAlignment(book);

  Future<void> exportSyncBackup(
    StoredBook book,
    File destination, {
    required String appVersion,
    required double durationSeconds,
  }) => _withAudioOperation(
    book,
    (current) => alignment.exportSyncBackup(
      current,
      destination,
      appVersion: appVersion,
      durationSeconds: durationSeconds,
    ),
  );

  Future<({StoredBook book, AlignmentMap map, bool transcriptCacheFailed})>
  importSyncBackup(
    StoredBook book,
    File source, {
    double? attachedDurationSeconds,
  }) => _withAudioOperation(book, (current) async {
    final restored = await alignment.importSyncBackup(
      current,
      source,
      attachedDurationSeconds: attachedDurationSeconds,
    );
    final updated = current.alignmentPath == restored.path
        ? latestBook(current)
        : await _updateBook(
            current,
            (latest) => latest.copyWith(alignmentPath: restored.path),
          );
    return (
      book: updated,
      map: restored.map,
      transcriptCacheFailed: restored.transcriptCacheFailed,
    );
  });

  /// Returns the existing job for [book] if one is in flight, otherwise
  /// starts a new one. Detached from the caller — survives UI disposal.
  AlignmentJob startAlignment(StoredBook book) {
    final existing = _alignmentJobs[book.id];
    if (existing != null && !existing.isCompleted) return existing;
    if (_audioOperations.containsKey(book.id)) {
      throw const FormatException(
        'An audio sync operation is already in progress.',
      );
    }
    final job = AlignmentJob(book.id);
    _alignmentJobs[book.id] = job;
    notifyListeners();
    // Detached: errors are routed through job._fail, not rethrown.
    // ignore: discarded_futures
    _runAlignmentJob(latestBook(book), job);
    return job;
  }

  Future<void> _runAlignmentJob(StoredBook book, AlignmentJob job) async {
    try {
      // Android: foreground service so the OS won't kill the isolate
      // when the app is backgrounded. Other platforms run inline.
      if (Platform.isAndroid) {
        await _runAlignmentViaForegroundService(book, job);
      } else {
        await _runAlignmentInline(book, job);
      }
      final dir = await storage.bookDir(book.id);
      await _updateBook(
        book,
        (latest) =>
            latest.copyWith(alignmentPath: '${dir.path}/alignment.json'),
      );
      job._complete();
    } catch (e, st) {
      debugPrint('alignment error for ${book.id}: $e\n$st');
      job._fail(e);
    } finally {
      // Drop on the next microtask so subscribers attached during the
      // final emit still see the close event.
      scheduleMicrotask(() {
        if (identical(_alignmentJobs[book.id], job)) {
          _alignmentJobs.remove(book.id);
        }
        notifyListeners();
      });
    }
  }

  Future<void> _runAlignmentInline(StoredBook book, AlignmentJob job) async {
    await for (final stage in alignment.alignBook(book)) {
      job._emit(stage);
    }
  }

  Future<void> _runAlignmentViaForegroundService(
    StoredBook book,
    AlignmentJob job,
  ) async {
    final completer = Completer<void>();
    void callback(Object data) {
      if (data is! String) return;
      final msg = jsonDecode(data) as Map<String, dynamic>;
      if (msg['bookId'] != book.id) return;
      switch (msg['event']) {
        case 'stage':
          final fraction = msg['fraction'];
          job._emit(AlignStage(
            msg['label'] as String,
            fraction: fraction is num ? fraction.toDouble() : null,
          ));
        case 'done':
          if (!completer.isCompleted) completer.complete();
        case 'error':
          if (!completer.isCompleted) {
            completer.completeError(StateError(msg['message'] as String));
          }
      }
    }

    FlutterForegroundTask.addTaskDataCallback(callback);
    try {
      await _ensureForegroundServiceInitialized();
      final permission =
          await FlutterForegroundTask.checkNotificationPermission();
      if (permission != NotificationPermission.granted) {
        final granted =
            await FlutterForegroundTask.requestNotificationPermission();
        if (granted != NotificationPermission.granted) {
          // Without notification grant the OS rejects the service silently;
          // fall back to inline so the user still gets their transcript.
          await _runAlignmentInline(book, job);
          return;
        }
      }
      // MethodChannel args don't reach TaskHandler.onStart; round-trip
      // the book id via the plugin's prefs store instead.
      await FlutterForegroundTask.saveData(key: 'bookId', value: book.id);
      final result = await FlutterForegroundTask.startService(
        serviceId: 5552,
        notificationTitle: 'Aligning audiobook',
        notificationText: 'Preparing ${book.title}',
        callback: startTranscriptionTaskHandler,
      );
      if (result is ServiceRequestFailure) {
        debugPrint('foreground service start failed: ${result.error}');
        await _runAlignmentInline(book, job);
        return;
      }
      await completer.future;
    } catch (e, st) {
      debugPrint('foreground service path threw, falling back inline: $e\n$st');
      await _runAlignmentInline(book, job);
    } finally {
      FlutterForegroundTask.removeTaskDataCallback(callback);
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
    }
  }

  bool _foregroundInitialized = false;
  Future<void> _ensureForegroundServiceInitialized() async {
    if (_foregroundInitialized) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'com.rexhep.inkandecho.transcription',
        channelName: 'Audiobook transcription',
        channelDescription:
            'Progress for the audiobook alignment running in background.',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        allowWakeLock: true,
        allowWifiLock: false,
      ),
    );
    _foregroundInitialized = true;
  }

  Future<void> updateProgress(
    StoredBook book, {
    int? segmentIndex,
    int? pageInChapter,
    double? audioSeconds,
  }) async {
    await _updateBook(
      book,
      (latest) => latest.copyWith(
        currentSegmentIndex: segmentIndex,
        currentPageInChapter: pageInChapter,
        currentAudioSeconds: audioSeconds,
      ),
      notify: false,
    );
  }

  Future<StoredBook> _updateBook(
    StoredBook book,
    StoredBook Function(StoredBook) update, {
    bool notify = true,
  }) => _queueBookWrite(book.id, () async {
    final index = _books.indexWhere((entry) => entry.id == book.id);
    if (index < 0) return book;
    final updated = update(_books[index]);
    await storage.save(updated);
    final currentIndex = _books.indexWhere((entry) => entry.id == book.id);
    if (currentIndex >= 0) _books[currentIndex] = updated;
    if (notify) notifyListeners();
    return updated;
  });

  Future<T> _queueBookWrite<T>(String bookId, Future<T> Function() action) async {
    final previous = _bookWrites[bookId];
    final write = () async {
      await previous;
      return action();
    }();
    final tail = write.then<void>((_) {}, onError: (Object _) {});
    _bookWrites[bookId] = tail;
    try {
      return await write;
    } finally {
      if (identical(_bookWrites[bookId], tail)) _bookWrites.remove(bookId);
    }
  }

  Future<String> bookDirPath(StoredBook book) async {
    final dir = await storage.bookDir(book.id);
    return dir.path;
  }

  Future<StoredBook?> reimportBook(StoredBook book) async {
    _importing = true;
    _lastError = null;
    notifyListeners();
    try {
      return await _withAudioOperation(book, (current) async {
        final dir = await storage.bookDir(current.id);
        final epubFile = File('${dir.path}/book.epub');
        if (!epubFile.existsSync()) {
          _lastError =
              'Stored EPUB not found. The book may have been imported '
              'from a different format.';
          return null;
        }
        final imported = await const EPUBImporter().importBook(epubFile);
        final textChanged = await _segmentsHashChanged(
          current.segments,
          imported.segments,
        );
        String? coverPath = current.coverPath;
        if (imported.coverImageData != null) {
          final c = File('${dir.path}/cover');
          await c.writeAsBytes(imported.coverImageData!);
          coverPath = c.path;
        }
        if (textChanged) {
          final alignmentFile = File('${dir.path}/alignment.json');
          if (await alignmentFile.exists()) {
            await alignmentFile.delete();
          }
          final storedAlignmentPath = current.alignmentPath;
          if (storedAlignmentPath != null &&
              storedAlignmentPath != alignmentFile.path) {
            final storedFile = File(storedAlignmentPath);
            if (await storedFile.exists()) {
              await storedFile.delete();
            }
          }
        }
        return _updateBook(
          current,
          (latest) => StoredBook(
            id: latest.id,
            title: imported.title,
            author: imported.author,
            segments: imported.segments,
            coverPath: coverPath,
            audioPath: latest.audioPath,
            audioOriginalFileName: latest.audioOriginalFileName,
            alignmentPath: textChanged ? null : latest.alignmentPath,
            addedAt: latest.addedAt,
            currentSegmentIndex: latest.currentSegmentIndex,
            currentPageInChapter: latest.currentPageInChapter,
            currentAudioSeconds: latest.currentAudioSeconds,
          ),
        );
      });
    } catch (e) {
      _lastError = 'Re-import failed: $e';
      return null;
    } finally {
      _importing = false;
      notifyListeners();
    }
  }

  Future<void> delete(StoredBook book) => _withAudioOperation(
    book,
    (current) => _queueBookWrite(current.id, () async {
      await storage.delete(current.id);
      _books.removeWhere((entry) => entry.id == current.id);
      notifyListeners();
    }),
  );
}

Future<List<String>> _hashAudioPartsInIsolate(List<String> partPaths) =>
    Isolate.run(() async {
      return [for (final path in partPaths) await audioSha256(File(path))];
    });

Future<bool> _segmentsHashChanged(
  List<TextSegment> oldSegments,
  List<TextSegment> newSegments,
) => Isolate.run(
  () => bookWordListSha256(oldSegments) != bookWordListSha256(newSegments),
);

String _fileStem(String path) {
  final name = Uri.file(path).pathSegments.last;
  final dot = name.lastIndexOf('.');
  return dot <= 0 ? name : name.substring(0, dot);
}

/// Finder-style compare: digit runs compare numerically, so
/// "part 2" < "part 10" without zero-padding.
int _naturalCompare(String a, String b) {
  final re = RegExp(r'\d+|\D+');
  final aRuns = re.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList();
  final bRuns = re.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
  for (var i = 0; i < aRuns.length && i < bRuns.length; i++) {
    final aNum = int.tryParse(aRuns[i]);
    final bNum = int.tryParse(bRuns[i]);
    final c = (aNum != null && bNum != null)
        ? aNum.compareTo(bNum)
        : aRuns[i].compareTo(bRuns[i]);
    if (c != 0) return c;
  }
  return aRuns.length.compareTo(bRuns.length);
}
