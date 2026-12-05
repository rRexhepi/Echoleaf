import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../alignment/alignment_service.dart';
import '../alignment/alignment_types.dart';
import '../alignment/transcription_task_handler.dart';
import '../import/ebook_importer.dart';
import '../import/mobi_importer.dart';
import '../import/pdf_importer.dart';
import '../persistence/library_storage.dart';
import '../whisper/ffmpeg_runner.dart';
import '../whisper/transcription_model.dart';

/// In-flight alignment for a single book. [stream] is a broadcast, so
/// late subscribers should read [lastStage] for the current snapshot
/// and listen for events from there.
class AlignmentJob extends ChangeNotifier {
  AlignmentJob(this.bookId, {this.model = TranscriptionModel.standard});
  final String bookId;
  final TranscriptionModel model;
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
  final Future<void> Function(
    StoredBook book,
    AlignmentJob job,
    TranscriptionTaskRequest request,
  )?
  _androidForegroundRunner;
  Future<void>? _androidForegroundQueue;
  bool _loaded = false;
  bool _importing = false;
  String? _lastError;
  TranscriptionModel _transcriptionModel;

  LibraryStore({
    LibraryStorage? storage,
    AlignmentService? alignment,
    TranscriptionModel transcriptionModel = TranscriptionModel.standard,
    @visibleForTesting
    Future<void> Function(
      StoredBook book,
      AlignmentJob job,
      TranscriptionTaskRequest request,
    )?
    androidForegroundRunner,
  }) : storage = storage ?? alignment?.storage ?? LibraryStorage(),
       _alignment = alignment,
       _transcriptionModel = transcriptionModel,
       _androidForegroundRunner = androidForegroundRunner;

  List<StoredBook> get books => List.unmodifiable(_books);
  bool get isImporting => _importing;
  bool get isLoaded => _loaded;
  String? get lastError => _lastError;
  TranscriptionModel get transcriptionModel => _transcriptionModel;

  void setTranscriptionModel(TranscriptionModel model) {
    if (_transcriptionModel == model) return;
    _transcriptionModel = model;
    notifyListeners();
  }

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
    if (Platform.isWindows) {
      return 'Download from https://calibre-ebook.com/download_windows';
    }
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
      final proc = await Process.run(_ebookConvertBin, [
        source.path,
        tmpEpub.path,
      ]);
      if (proc.exitCode != 0 || !tmpEpub.existsSync()) {
        _lastError =
            '$label conversion failed (exit ${proc.exitCode}). '
                    '${proc.stderr}'
                .trim();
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
    try {
      await audio.copy(incoming.path);
      await incoming.rename(dest.path);
    } finally {
      if (await incoming.exists()) await incoming.delete();
    }
    _clearStaleAudioArtifacts(dir, except: dest.uri.pathSegments.last);
    return _updateBook(
      current,
      (latest) => _withReplacedAudio(
        latest,
        audioPath: dest.path,
        originalFileName: originalFileName ?? sourceName,
      ),
    );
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
        'All parts must share one format — the stitch is a lossless stream copy.',
      );
    }

    final dir = await storage.bookDir(book.id);
    final incoming = File('${dir.path}/audiobook.incoming.$ext');
    if (incoming.existsSync()) incoming.deleteSync();

    final chapters = <Map<String, Object>>[];
    var cursor = 0.0;
    for (final part in ordered) {
      final stem = _fileStem(part.path);
      final title = await FfmpegRunner.instance.probeFormatTag(
        part.path,
        'title',
      );
      chapters.add({
        'title': (title == null || title.isEmpty) ? stem : title,
        'startSeconds': cursor,
      });
      cursor += await FfmpegRunner.instance.probeDurationSeconds(part.path);
    }

    final result = await FfmpegRunner.instance.concatAudio(
      inputPaths: [for (final f in ordered) f.path],
      outputPath: incoming.path,
    );
    if (!result.ok) {
      try {
        incoming.deleteSync();
      } catch (_) {}
      throw FormatException('Stitch failed: ${result.output}');
    }

    _clearStaleAudioArtifacts(dir, except: incoming.uri.pathSegments.last);
    final dest = File('${dir.path}/audiobook.$ext');
    incoming.renameSync(dest.path);
    await File(
      '${dir.path}/chapters.json',
    ).writeAsString(jsonEncode({'chapters': chapters}));

    return _updateBook(
      book,
      (latest) => _withReplacedAudio(latest, audioPath: dest.path),
    );
  }

  /// The parts in playback order: by track-number tag when every part
  /// carries a distinct one, otherwise natural filename sort
  /// (zero-padding-proof). Mirrors `ImportService.resolvedPartOrder`.
  Future<List<File>> orderedAudioParts(List<File> parts) async {
    if (parts.length <= 1) return parts;
    final tracks = <String, int>{};
    for (final part in parts) {
      final raw = await FfmpegRunner.instance.probeFormatTag(
        part.path,
        'track',
      );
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
      sorted.sort(
        (a, b) =>
            _naturalCompare(a.uri.pathSegments.last, b.uri.pathSegments.last),
      );
    }
    return sorted;
  }

  /// Drops every prior `audiobook.*` file (the new pick may have a different
  /// extension), the alignment JSON it was computed against, and any
  /// chapters.json from a previous multi-part attach. Without this, swapping
  /// in a different audiobook would leave a stale alignment.json that the
  /// next reader open would happily reload — wrong word timestamps,
  /// paragraphs jumping to the wrong audio position. [except] shields the
  /// just-stitched incoming temp.
  void _clearStaleAudioArtifacts(Directory dir, {String? except}) {
    for (final entity in dir.listSync()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (name == except) continue;
      if (name == 'audiobook' ||
          name.startsWith('audiobook.') ||
          name == 'alignment.json' ||
          name == 'chapters.json') {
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
  importSyncBackup(StoredBook book, File source) =>
      _withAudioOperation(book, (current) async {
        final restored = await alignment.importSyncBackup(current, source);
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
  ///
  /// [model] overrides [transcriptionModel] for this job only without
  /// changing the global setting. The chosen model is snapshotted
  /// synchronously before any async work begins.
  AlignmentJob startAlignment(StoredBook book, {TranscriptionModel? model}) {
    final existing = _alignmentJobs[book.id];
    if (existing != null && !existing.isCompleted) return existing;
    if (_audioOperations.containsKey(book.id)) {
      throw const FormatException(
        'An audio sync operation is already in progress.',
      );
    }
    final chosenModel = model ?? _transcriptionModel;
    final job = AlignmentJob(book.id, model: chosenModel);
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
      if (Platform.isAndroid || _androidForegroundRunner != null) {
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
    await for (final stage in alignment.alignBook(book, model: job.model)) {
      job._emit(stage);
    }
  }

  /// Serializes Android foreground service ownership so only one alignment job
  /// writes [kTranscriptionRequestTaskKey], runs service 5552, and stops it at
  /// a time. Desktop runs inline and never enters this queue.
  Future<void> _withAndroidForegroundServiceSlot(
    Future<void> Function() action,
  ) async {
    final previous = _androidForegroundQueue;
    final slot = Completer<void>();
    _androidForegroundQueue = slot.future;
    try {
      if (previous != null) {
        await previous;
      }
      await action();
    } finally {
      if (identical(_androidForegroundQueue, slot.future)) {
        _androidForegroundQueue = null;
      }
      slot.complete();
    }
  }

  Future<void> _runAlignmentViaForegroundService(
    StoredBook book,
    AlignmentJob job,
  ) async {
    var fallbackInline = false;
    await _withAndroidForegroundServiceSlot(() async {
      final request = TranscriptionTaskRequest(
        bookId: book.id,
        model: job.model,
      );
      final customRunner = _androidForegroundRunner;
      if (customRunner != null) {
        try {
          await customRunner(book, job, request);
        } catch (e, st) {
          debugPrint(
            'foreground service path threw, falling back inline: $e\n$st',
          );
          fallbackInline = true;
        }
        return;
      }

      final completer = Completer<void>();
      void callback(Object data) {
        if (data is! String) return;
        final msg = jsonDecode(data) as Map<String, dynamic>;
        if (msg['bookId'] != book.id) return;
        switch (msg['event']) {
          case 'stage':
            final fraction = msg['fraction'];
            job._emit(
              AlignStage(
                msg['label'] as String,
                fraction: fraction is num ? fraction.toDouble() : null,
              ),
            );
          case 'done':
            if (!completer.isCompleted) completer.complete();
          case 'error':
            if (!completer.isCompleted) {
              completer.completeError(StateError(msg['message'] as String));
            }
        }
      }

      var serviceActive = false;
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
            // fall back inline using the snapshotted job.model.
            fallbackInline = true;
            return;
          }
        }
        // MethodChannel args don't reach TaskHandler.onStart; round-trip
        // bookId + model as one atomic request under a single key.
        await FlutterForegroundTask.saveData(
          key: kTranscriptionRequestTaskKey,
          value: request.encode(),
        );
        serviceActive = true;
        final result = await FlutterForegroundTask.startService(
          serviceId: 5552,
          notificationTitle: 'Aligning audiobook',
          notificationText: 'Preparing ${book.title}',
          callback: startTranscriptionTaskHandler,
        );
        if (result is ServiceRequestFailure) {
          debugPrint('foreground service start failed: ${result.error}');
          fallbackInline = true;
          return;
        }
        await completer.future;
      } catch (e, st) {
        debugPrint(
          'foreground service path threw, falling back inline: $e\n$st',
        );
        fallbackInline = true;
      } finally {
        FlutterForegroundTask.removeTaskDataCallback(callback);
        if (serviceActive && await FlutterForegroundTask.isRunningService) {
          await FlutterForegroundTask.stopService();
        }
      }
    });
    if (fallbackInline) {
      await _runAlignmentInline(book, job);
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

  Future<T> _queueBookWrite<T>(
    String bookId,
    Future<T> Function() action,
  ) async {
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
        String? coverPath = current.coverPath;
        if (imported.coverImageData != null) {
          final c = File('${dir.path}/cover');
          await c.writeAsBytes(imported.coverImageData!);
          coverPath = c.path;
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
            alignmentPath: latest.alignmentPath,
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
