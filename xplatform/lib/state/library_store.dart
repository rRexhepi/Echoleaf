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
import '../formats/audio_format_probe.dart';
import '../formats/supported_formats.dart';
import '../import/ebook_importer.dart';
import '../import/mobi_importer.dart';
import '../import/pdf_importer.dart';
import '../persistence/json_file.dart';
import '../persistence/library_storage.dart';
import '../whisper/alignment_choice.dart';
import '../whisper/ffmpeg_runner.dart';
import '../whisper/transcription_model.dart';
import '../whisper/whisper_config.dart';

/// In-flight alignment for a single book. [stream] is a broadcast, so
/// late subscribers should read [lastStage] for the current snapshot
/// and listen for events from there.
class AlignmentJob extends ChangeNotifier {
  AlignmentJob(
    this.bookId, {
    this.model = TranscriptionModel.standard,
    this.performance = TranscriptionPerformance.balanced,
  });
  final String bookId;
  final TranscriptionModel model;
  final TranscriptionPerformance performance;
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

/// Thin seam over [FlutterForegroundTask] so Android foreground lifecycle
/// (setup failure fallback, started-service errors, process disappearance,
/// and slot serialization) can be tested against the production path.
@visibleForTesting
abstract class AndroidForegroundTaskClient {
  void init();
  Future<NotificationPermission> checkNotificationPermission();
  Future<NotificationPermission> requestNotificationPermission();
  Future<bool> saveData({required String key, required Object value});
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required String notificationTitle,
    required String notificationText,
    required Function callback,
  });
  Future<bool> isRunningService();
  Future<void> stopService();
  void addTaskDataCallback(Function(Object) callback);
  void removeTaskDataCallback(Function(Object) callback);
}

class _FlutterForegroundTaskClient implements AndroidForegroundTaskClient {
  @override
  void init() {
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
  }

  @override
  Future<NotificationPermission> checkNotificationPermission() =>
      FlutterForegroundTask.checkNotificationPermission();

  @override
  Future<NotificationPermission> requestNotificationPermission() =>
      FlutterForegroundTask.requestNotificationPermission();

  @override
  Future<bool> saveData({required String key, required Object value}) =>
      FlutterForegroundTask.saveData(key: key, value: value);

  @override
  Future<ServiceRequestResult> startService({
    required int serviceId,
    required String notificationTitle,
    required String notificationText,
    required Function callback,
  }) => FlutterForegroundTask.startService(
    serviceId: serviceId,
    notificationTitle: notificationTitle,
    notificationText: notificationText,
    callback: callback,
  );

  @override
  Future<bool> isRunningService() => FlutterForegroundTask.isRunningService;

  @override
  Future<void> stopService() async {
    await FlutterForegroundTask.stopService();
  }

  @override
  void addTaskDataCallback(Function(Object) callback) =>
      FlutterForegroundTask.addTaskDataCallback(callback);

  @override
  void removeTaskDataCallback(Function(Object) callback) =>
      FlutterForegroundTask.removeTaskDataCallback(callback);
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
  final AndroidForegroundTaskClient? _foregroundTaskClient;
  final Duration _androidServicePollInterval;
  final AudioProbeCallback _audioProbe;
  final bool? _isAndroidOverride;
  final String? _ebookConvertBinOverride;
  final Future<FfmpegResult> Function({
    required List<String> inputPaths,
    required String outputPath,
  })? _concatAudioOverride;
  final void Function(Directory dir)? _onPostCommitCleanup;
  Future<void>? _androidForegroundQueue;
  Future<void>? _loadFuture;
  bool _loaded = false;
  bool _disposed = false;
  bool _importing = false;
  int _catalogRevision = 0;
  int _alignmentRevision = 0;
  String? _lastError;
  AlignmentChoice _alignmentChoice;

  LibraryStore({
    LibraryStorage? storage,
    AlignmentService? alignment,
    AlignmentChoice? alignmentChoice,
    TranscriptionModel? transcriptionModel,
    @visibleForTesting AndroidForegroundTaskClient? foregroundTaskClient,
    @visibleForTesting
    Duration androidServicePollInterval = const Duration(seconds: 2),
    @visibleForTesting AudioProbeCallback? audioProbe,
    @visibleForTesting bool? isAndroidOverride,
    @visibleForTesting String? ebookConvertBinOverride,
    @visibleForTesting
    Future<FfmpegResult> Function({
      required List<String> inputPaths,
      required String outputPath,
    })? concatAudioOverride,
    @visibleForTesting void Function(Directory dir)? onPostCommitCleanup,
  }) : storage = storage ?? alignment?.storage ?? LibraryStorage(),
       _alignment = alignment,
       _alignmentChoice =
           alignmentChoice ??
           (transcriptionModel == TranscriptionModel.fast
               ? AlignmentChoice.fast
               : AlignmentChoice.normal),
       _foregroundTaskClient = foregroundTaskClient,
       _androidServicePollInterval = androidServicePollInterval,
       _audioProbe = audioProbe ?? probeAudioFile,
       _isAndroidOverride = isAndroidOverride,
       _ebookConvertBinOverride = ebookConvertBinOverride,
       _concatAudioOverride = concatAudioOverride,
       _onPostCommitCleanup = onPostCommitCleanup;

  bool get _isAndroid => _isAndroidOverride ?? Platform.isAndroid;

  List<StoredBook> get books => List.unmodifiable(_books);
  bool get isImporting => _importing;
  bool get isLoaded => _loaded;
  int get catalogRevision => _catalogRevision;
  int get alignmentRevision => _alignmentRevision;
  String? get lastError => _lastError;
  AlignmentChoice get alignmentChoice => _alignmentChoice;
  TranscriptionModel get transcriptionModel => _alignmentChoice.model;
  TranscriptionPerformance get transcriptionPerformance =>
      _alignmentChoice.performance;

  void setAlignmentChoice(AlignmentChoice choice) {
    if (_alignmentChoice == choice) return;
    _alignmentChoice = choice;
    notifyListeners();
  }

  void setTranscriptionModel(TranscriptionModel model) {
    setAlignmentChoice(
      AlignmentChoice.migrateFromLegacy(
        model: model,
        performance: _alignmentChoice.performance,
      ),
    );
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

  StoredBook? bookById(String id) {
    for (final book in _books) {
      if (book.id == id) return book;
    }
    return null;
  }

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

  /// Idempotent bootstrap for headless callers (such as Android Auto browse
  /// callbacks arriving before MainActivity boots) and UI callers alike.
  /// Delegates directly to [load] without overwriting `_loadFuture` so
  /// subsequent explicit [load] calls always reload from disk.
  Future<void> ensureLoaded() => _loaded ? Future<void>.value() : load();

  Future<void> load() {
    final inFlight = _loadFuture;
    if (inFlight != null) return inFlight;
    final future = _runLoad();
    _loadFuture = future;
    return future.whenComplete(() {
      if (identical(_loadFuture, future)) _loadFuture = null;
    });
  }

  Future<void> _runLoad() async {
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
    _catalogRevision++;
    _alignmentRevision++;
    if (!_disposed) notifyListeners();
  }

  String get _ebookConvertBin =>
      _ebookConvertBinOverride ??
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

  Future<StoredBook?> importViaCalibre(
    File source, {
    String? originalFileName,
  }) async {
    _importing = true;
    _lastError = null;
    notifyListeners();
    Directory? tmpDir;
    final ext = SupportedFormats.extensionOf(originalFileName ?? source.path);
    final label = ext.isEmpty ? 'Ebook' : '.${ext.toUpperCase()}';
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
        final rawStderr = '${proc.stderr}'.trim();
        if (rawStderr.isNotEmpty) {
          debugPrint('Calibre ebook-convert failed (exit ${proc.exitCode}): $rawStderr');
        }
        if (_looksLikeCalibreDrmError(
          rawStderr,
          sourcePath: source.path,
          originalFileName: originalFileName,
        )) {
          _lastError = SupportedFormats.drmEbookMessage;
        } else {
          final tail = _calibreErrorTail(rawStderr);
          _lastError = tail != null
              ? '$label conversion failed: $tail'
              : '$label conversion failed (exit ${proc.exitCode}).';
        }
        return null;
      }
      _importing = false;
      return await importEPUB(tmpEpub);
    } on ProcessException catch (e) {
      _lastError =
          '$label conversion failed: ${e.message}. '
          '$_calibreInstallHint.';
      return null;
    } on FileSystemException catch (e) {
      _lastError = 'Could not read or save $label file (${e.message}).';
      return null;
    } catch (e, st) {
      debugPrint('Calibre import error (${source.path}): $e\n$st');
      _lastError = SupportedFormats.unreadableEbookMessage;
      return null;
    } finally {
      try {
        tmpDir?.deleteSync(recursive: true);
      } catch (_) {}
      _importing = false;
      notifyListeners();
    }
  }

  static final _calibreDrmPattern = RegExp(
    r'(drmerror|'
    r'locked by drm|'
    r'drm[\s-]*locked|'
    r'drm[\s-]*protected|'
    r'protected by drm|'
    r'has drm|'
    r'cannot convert[^\n]*drm|'
    r'copy[\s-]*protected|'
    r'is encrypted|'
    r'password[\s-]*protected|'
    r'requires a password)',
    caseSensitive: false,
  );

  static bool _looksLikeCalibreDrmError(
    String stderr, {
    String? sourcePath,
    String? originalFileName,
  }) {
    var sanitized = stderr;
    final needles = <String>{
      if (sourcePath != null && sourcePath.isNotEmpty) sourcePath,
      if (sourcePath != null && sourcePath.isNotEmpty)
        sourcePath.replaceAll('\\', '/').split('/').last,
      if (originalFileName != null && originalFileName.isNotEmpty)
        originalFileName,
    }.where((s) => s.isNotEmpty).toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final needle in needles) {
      sanitized = sanitized.replaceAll(needle, '');
    }
    return _calibreDrmPattern.hasMatch(sanitized);
  }

  static String? _calibreErrorTail(String stderr) {
    final lines = stderr
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.isEmpty) return null;
    final tail = lines.last;
    return tail.length > 180 ? '${tail.substring(0, 177)}…' : tail;
  }

  Future<StoredBook?> importBook(File file, {String? originalFileName}) async {
    final ext = SupportedFormats.extensionOf(originalFileName ?? file.path);
    if (!SupportedFormats.isSupportedEbookExtension(
      ext,
      isAndroid: _isAndroid,
    )) {
      _lastError = SupportedFormats.unsupportedEbookMessage(
        ext,
        isAndroid: _isAndroid,
      );
      notifyListeners();
      return null;
    }
    if (ext == 'epub') return importEPUB(file);
    if (ext == 'mobi' || ext == 'prc' || ext == 'azw') {
      return importMOBI(file);
    }
    if (ext == 'pdf' && _isAndroid) return importPDF(file);
    return importViaCalibre(file, originalFileName: originalFileName);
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
      final ImportedBook imported;
      try {
        imported = await importer.importBook(source);
      } on ImporterError catch (e) {
        _lastError = e.message;
        return null;
      } on FileSystemException catch (e) {
        _lastError = 'Could not open this ebook file (${e.message}).';
        return null;
      } catch (e, st) {
        debugPrint('ebook parse error (${source.path}): $e\n$st');
        _lastError = SupportedFormats.unreadableEbookMessage;
        return null;
      }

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
      _catalogRevision++;
      return book;
    } on FileSystemException catch (e) {
      _lastError = 'Could not save this book to your library (${e.message}).';
      return null;
    } catch (e, st) {
      debugPrint('ebook save error (${source.path}): $e\n$st');
      _lastError = 'Could not save this book to your library.';
      return null;
    } finally {
      _importing = false;
      notifyListeners();
    }
  }

  static const _retirePrefix = '.retire-';

  Future<void> _validateAudioFile(File audio, {String? fileName}) async {
    if (!await audio.exists()) {
      throw FileSystemException('Cannot open file', audio.path);
    }
    final probe = await _audioProbe(audio, fileName: fileName);
    switch (probe.status) {
      case AudioProbeStatus.playable:
        return;
      case AudioProbeStatus.drmProtected:
        throw AudioAttachException.drmProtected(source: audio.path);
      case AudioProbeStatus.unsupportedFormat:
        final ext =
            probe.detail ??
            SupportedFormats.extensionOf(fileName ?? audio.path);
        throw AudioAttachException.unsupportedFormat(ext, source: audio.path);
      case AudioProbeStatus.unsupportedCodec:
        throw AudioAttachException.unsupportedCodec(
          isAndroid: _isAndroid,
          source: audio.path,
        );
      case AudioProbeStatus.unreadable:
        throw AudioAttachException.unreadable(source: audio.path);
    }
  }

  Future<StoredBook> attachAudio(
    StoredBook book,
    File audio, {
    String? originalFileName,
  }) => _withAudioOperation(book, (current) async {
    final dir = await storage.bookDir(current.id);
    final sourceName = audio.uri.pathSegments.last;
    final effectiveName = originalFileName ?? sourceName;
    await _validateAudioFile(audio, fileName: effectiveName);
    final ext = SupportedFormats.extensionOf(effectiveName);
    final extension = ext.isNotEmpty ? '.$ext' : '';
    final dest = File('${dir.path}/audiobook$extension');
    final incoming = File('${dir.path}/audiobook.incoming');
    try {
      await audio.copy(incoming.path);
      return await _commitStagedAudio(
        current: current,
        dir: dir,
        incomingAudio: incoming,
        destAudio: dest,
        originalFileName: effectiveName,
      );
    } finally {
      if (await incoming.exists()) {
        try {
          await incoming.delete();
        } catch (_) {}
      }
    }
  });

  /// Multi-part attach (desktop): parts are validated, ordered, stitched with
  /// ffmpeg's concat demuxer (lossless stream copy) into
  /// `audiobook.incoming.<ext>`, and only a successful stitch + manifest save
  /// discards the backed-up previous audio and sidecars — so any stitch,
  /// probe, publish, or persistence failure leaves the current audiobook,
  /// settings, chapters, and alignment untouched. Part offsets land beside the
  /// audio in `chapters.json` (parity with Swift's AudiobookChapters).
  Future<StoredBook> attachAudioParts(
    StoredBook book,
    List<File> parts,
  ) async {
    if (parts.isEmpty) {
      throw const AudioAttachException.unreadable();
    }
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
    for (final part in parts) {
      await _validateAudioFile(part);
    }

    final ordered = await orderedAudioParts(parts);

    String extOf(File f) => SupportedFormats.extensionOf(f.path);
    final ext = extOf(ordered.first);
    if (ext.isEmpty || !ordered.every((f) => extOf(f) == ext)) {
      throw const FormatException(
        'All parts must share one format — the stitch is a lossless stream copy.',
      );
    }

    final dir = await storage.bookDir(book.id);
    final incoming = File('${dir.path}/audiobook.incoming.$ext');
    final incomingChapters = File('${dir.path}/chapters.incoming.json');
    if (incoming.existsSync()) incoming.deleteSync();
    if (incomingChapters.existsSync()) incomingChapters.deleteSync();
    final dest = File('${dir.path}/audiobook.$ext');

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
      final concat = _concatAudioOverride ?? FfmpegRunner.instance.concatAudio;
      final result = await concat(
        inputPaths: partPaths,
        outputPath: incoming.path,
      );
      if (!result.ok) {
        debugPrint(
          'Multi-part audio stitch failed (code ${result.code}): ${result.output}',
        );
        if (result.code == 127) {
          throw const FormatException(
            'Multi-part audiobooks require ffmpeg. Install ffmpeg and ensure '
            'it is on PATH, or set INK_AND_ECHO_FFMPEG.',
          );
        }
        throw const FormatException(
          "Couldn't join these audio files. Multi-part stitching requires "
          'all parts to use the same audio encoding.',
        );
      }
      await _validateAudioFile(incoming, fileName: 'audiobook.$ext');

      final partsSha256 = await _hashAudioPartsInIsolate(partPaths);
      await writeJsonFileAtomically(incomingChapters, {
        'chapters': chapters,
        'partsSha256': partsSha256,
      });

      return await _commitStagedAudio(
        current: book,
        dir: dir,
        incomingAudio: incoming,
        destAudio: dest,
        incomingChapters: incomingChapters,
      );
    } finally {
      for (final temp in [incoming, incomingChapters]) {
        if (await temp.exists()) {
          try {
            await temp.delete();
          } catch (_) {}
        }
      }
    }
  }

  /// Atomically swaps staged audio (and optional multipart `chapters.json`)
  /// into [dir], saves `book.json`, and keeps the previous same-extension audio
  /// and sidecars in a same-directory `.retire-*` backup until manifest
  /// persistence succeeds. Rolls back all installed files and restores the
  /// backup if staging or persistence fails.
  Future<StoredBook> _commitStagedAudio({
    required StoredBook current,
    required Directory dir,
    required File incomingAudio,
    required File destAudio,
    File? incomingChapters,
    String? originalFileName,
  }) async {
    Directory? retired;
    var installedAudio = false;
    var installedChapters = false;
    final chaptersDest = File('${dir.path}/chapters.json');
    final StoredBook updated;
    try {
      retired = await _retireForAudioCommit(dir, destAudio: destAudio);
      await incomingAudio.rename(destAudio.path);
      installedAudio = true;
      if (incomingChapters != null) {
        await incomingChapters.rename(chaptersDest.path);
        installedChapters = true;
      }
      updated = await _updateBook(
        current,
        (latest) => _withReplacedAudio(
          latest,
          audioPath: destAudio.path,
          originalFileName: originalFileName,
        ),
        alignmentChanged: true,
      );
    } catch (_) {
      if (installedChapters &&
          FileSystemEntity.typeSync(chaptersDest.path, followLinks: false) ==
              FileSystemEntityType.file) {
        try {
          await chaptersDest.delete();
        } catch (_) {}
      }
      if (installedAudio &&
          FileSystemEntity.typeSync(destAudio.path, followLinks: false) ==
              FileSystemEntityType.file) {
        try {
          await destAudio.delete();
        } catch (_) {}
      }
      await _restoreRetiredSidecars(dir, retired);
      retired = null;
      rethrow;
    }

    // Commit boundary crossed: book.json now points at the new audio/chapters.
    // Post-commit cleanup is best-effort and must never trigger rollback or
    // fail the already-committed attach.
    try {
      await _discardRetiredSidecars(retired);
      retired = null;
      _onPostCommitCleanup?.call(dir);
      _clearStaleAudioFiles(dir, except: destAudio.uri.pathSegments.last);
      _clearStaleRetiredDirs(dir, active: retired);
    } catch (e) {
      debugPrint('post-commit audio cleanup failed for ${dir.path}: $e');
    }
    return updated;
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

  /// Moves `chapters.json`, `alignment.json`, and any existing same-extension
  /// file at [destAudio] out of [dir] into a temporary same-directory backup
  /// before swapping new audio/chapters in and saving `book.json`. Throws
  /// without modifying the book if any file cannot be moved.
  Future<Directory?> _retireForAudioCommit(
    Directory dir, {
    required File destAudio,
  }) async {
    final destName = destAudio.uri.pathSegments.last;
    final candidates = <String>['chapters.json', 'alignment.json', destName];
    final existing = <String>[
      for (final name in candidates)
        if (FileSystemEntity.typeSync('${dir.path}/$name', followLinks: false) ==
            FileSystemEntityType.file)
          name,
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
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final entity in entries) {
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
    final List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final entity in entries) {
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
    currentWordIndex: book.currentWordIndex,
    currentAudioSeconds: book.currentAudioSeconds,
    lastPlayedAt: book.lastPlayedAt,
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
    final StoredBook updated;
    if (current.alignmentPath == restored.path) {
      updated = latestBook(current);
      _catalogRevision++;
      _alignmentRevision++;
      if (!_disposed) notifyListeners();
    } else {
      updated = await _updateBook(
        current,
        (latest) => latest.copyWith(alignmentPath: restored.path),
        alignmentChanged: true,
      );
    }
    return (
      book: updated,
      map: restored.map,
      transcriptCacheFailed: restored.transcriptCacheFailed,
    );
  });

  /// Returns the existing job for [book] if one is in flight, otherwise
  /// starts a new one. Detached from the caller — survives UI disposal.
  ///
  /// [choice], [model], and [performance] override [alignmentChoice] for this
  /// job only without changing the global setting. Both model and performance
  /// are snapshotted synchronously before any async work begins.
  AlignmentJob startAlignment(
    StoredBook book, {
    AlignmentChoice? choice,
    TranscriptionModel? model,
    TranscriptionPerformance? performance,
  }) {
    final existing = _alignmentJobs[book.id];
    if (existing != null && !existing.isCompleted) return existing;
    if (_audioOperations.containsKey(book.id)) {
      throw const FormatException(
        'An audio sync operation is already in progress.',
      );
    }
    final effectiveChoice = choice ?? _alignmentChoice;
    final chosenModel = model ?? effectiveChoice.model;
    final chosenPerformance = performance ?? effectiveChoice.performance;
    final job = AlignmentJob(
      book.id,
      model: chosenModel,
      performance: chosenPerformance,
    );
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
      if (Platform.isAndroid || _foregroundTaskClient != null) {
        await _runAlignmentViaForegroundService(book, job);
      } else {
        await _runAlignmentInline(book, job);
      }
      final dir = await storage.bookDir(book.id);
      await _updateBook(
        book,
        (latest) =>
            latest.copyWith(alignmentPath: '${dir.path}/alignment.json'),
        alignmentChanged: true,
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
    await for (final stage in alignment.alignBook(
      book,
      model: job.model,
      performance: job.performance,
    )) {
      job._emit(stage);
    }
  }

  /// Serializes Android alignment ownership so only one job writes
  /// [kTranscriptionRequestTaskKey], runs service 5552 (or its inline fallback
  /// after cleanup), and stops the service at a time. Desktop runs inline and
  /// never enters this queue.
  Future<void> _withAndroidForegroundServiceSlot(
    AlignmentJob job,
    Future<void> Function() action,
  ) async {
    final previous = _androidForegroundQueue;
    final slot = Completer<void>();
    _androidForegroundQueue = slot.future;
    try {
      if (previous != null) {
        job._emit(const AlignStage('Waiting for another alignment…'));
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
  ) => _withAndroidForegroundServiceSlot(job, () async {
    final fallbackInline = await _runAndroidForegroundAttempt(book, job);
    if (fallbackInline) {
      await _runAlignmentInline(book, job);
    }
  });

  /// Runs a single Android foreground service attempt while the caller holds
  /// the foreground slot. Returns `true` ONLY when setup or service startup
  /// failed before the service ran (allowing an inline fallback with
  /// [job.model] and [job.performance]). Errors reported by a started service
  /// or unexpected service disappearance are thrown so they surface once
  /// without re-running inline.
  Future<bool> _runAndroidForegroundAttempt(
    StoredBook book,
    AlignmentJob job,
  ) async {
    final client = _foregroundTaskClient ?? _FlutterForegroundTaskClient();
    final request = TranscriptionTaskRequest(
      bookId: book.id,
      model: job.model,
      performance: job.performance,
    );
    final completer = Completer<void>();

    void callback(Object data) {
      if (data is! String) return;
      final Object? decoded;
      try {
        decoded = jsonDecode(data);
      } catch (_) {
        return;
      }
      if (decoded is! Map<String, dynamic>) return;
      final msgBookId = decoded['bookId'];
      switch (decoded['event']) {
        case 'stage':
          if (msgBookId != book.id) return;
          final label = decoded['label'];
          if (label is! String) return;
          final fraction = decoded['fraction'];
          job._emit(
            AlignStage(
              label,
              fraction: fraction is num ? fraction.toDouble() : null,
            ),
          );
        case 'done':
          if (msgBookId != book.id) return;
          if (!completer.isCompleted) completer.complete();
        case 'error':
          // Slot ownership guarantees an error with null bookId (e.g. failure
          // before request decode or unexpected destroy) belongs to this job.
          if (msgBookId != null && msgBookId != book.id) return;
          if (!completer.isCompleted) {
            final message = decoded['message'];
            completer.completeError(
              StateError(
                message is String && message.isNotEmpty
                    ? message
                    : 'Background alignment failed.',
              ),
            );
          }
      }
    }

    var shouldEnsureStopped = false;
    Timer? watchdog;
    client.addTaskDataCallback(callback);
    try {
      // Phase 1: service setup and start. Failures here fall back inline.
      try {
        _ensureForegroundServiceInitialized(client);
        final permission = await client.checkNotificationPermission();
        if (permission != NotificationPermission.granted) {
          final granted = await client.requestNotificationPermission();
          if (granted != NotificationPermission.granted) {
            // Without notification grant the OS rejects the service silently;
            // fall back inline using the snapshotted job.model.
            unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
            return true;
          }
        }
        // MethodChannel args don't reach TaskHandler.onStart; round-trip
        // bookId + model as one atomic request under a single key. If saving
        // fails, do not start the service (that would run a stale request).
        final saved = await client.saveData(
          key: kTranscriptionRequestTaskKey,
          value: request.encode(),
        );
        if (!saved) {
          debugPrint('foreground service request saveData returned false');
          unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
          return true;
        }
        shouldEnsureStopped = true;
        final result = await client.startService(
          serviceId: 5552,
          notificationTitle: 'Aligning audiobook',
          notificationText: 'Preparing ${book.title}',
          callback: startTranscriptionTaskHandler,
        );
        if (result is ServiceRequestFailure) {
          debugPrint('foreground service start failed: ${result.error}');
          unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
          return true;
        }
      } catch (e, st) {
        debugPrint(
          'foreground service setup/start threw, falling back inline: $e\n$st',
        );
        unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
        return true;
      }

      // Phase 2: service is running. Actual alignment errors or unexpected
      // service disappearance surface once without re-running inline.
      if (!completer.isCompleted) {
        var missedPolls = 0;
        var polling = false;
        watchdog = Timer.periodic(_androidServicePollInterval, (_) async {
          if (completer.isCompleted || polling) return;
          polling = true;
          try {
            final running = await client.isRunningService();
            if (completer.isCompleted) return;
            if (running) {
              missedPolls = 0;
            } else {
              missedPolls++;
              if (missedPolls >= 2) {
                completer.completeError(
                  StateError(
                    'Background alignment service stopped unexpectedly.',
                  ),
                );
              }
            }
          } catch (e) {
            if (completer.isCompleted) return;
            missedPolls++;
            if (missedPolls >= 2) {
              completer.completeError(
                StateError('Could not verify background alignment service: $e'),
              );
            }
          } finally {
            polling = false;
          }
        });
      }

      await completer.future;
      return false;
    } finally {
      watchdog?.cancel();
      client.removeTaskDataCallback(callback);
      if (shouldEnsureStopped) {
        try {
          if (await client.isRunningService()) {
            await client.stopService();
          }
        } catch (e, st) {
          debugPrint('foreground service stop failed: $e\n$st');
        }
      }
    }
  }

  bool _foregroundInitialized = false;
  void _ensureForegroundServiceInitialized(AndroidForegroundTaskClient client) {
    if (_foregroundInitialized) return;
    client.init();
    _foregroundInitialized = true;
  }

  /// Persists only audio playhead and optional recency timestamp for [bookId]
  /// without disturbing ebook reading progress (`currentSegmentIndex`,
  /// `currentPageInChapter`, `currentWordIndex`). Safe to call from background
  /// playback while the reader is closed or displaying another book.
  Future<void> updateAudioProgress(
    String bookId, {
    required double audioSeconds,
    DateTime? lastPlayedAt,
    bool notify = false,
  }) async {
    final book = bookById(bookId);
    if (book == null) return;
    await _updateBook(
      book,
      (latest) => latest.copyWith(
        currentAudioSeconds: audioSeconds,
        lastPlayedAt: lastPlayedAt,
      ),
      notify: notify,
    );
  }

  Future<void> updateProgress(
    StoredBook book, {
    int? segmentIndex,
    int? pageInChapter,
    int? wordIndex,
    double? audioSeconds,
  }) async {
    await _updateBook(
      book,
      (latest) {
        final segmentChanged =
            segmentIndex != null && segmentIndex != latest.currentSegmentIndex;
        return latest.copyWith(
          currentSegmentIndex: segmentIndex,
          currentPageInChapter: pageInChapter,
          currentWordIndex: wordIndex,
          clearCurrentWordIndex: segmentChanged && wordIndex == null,
          currentAudioSeconds: audioSeconds,
        );
      },
      notify: false,
    );
  }

  Future<StoredBook> _updateBook(
    StoredBook book,
    StoredBook Function(StoredBook) update, {
    bool notify = true,
    bool alignmentChanged = false,
  }) => _queueBookWrite(book.id, () async {
    final index = _books.indexWhere((entry) => entry.id == book.id);
    if (index < 0) return book;
    final updated = update(_books[index]);
    await storage.save(updated);
    final currentIndex = _books.indexWhere((entry) => entry.id == book.id);
    if (currentIndex >= 0) {
      _books[currentIndex] = updated;
      if (notify) _catalogRevision++;
      if (alignmentChanged) _alignmentRevision++;
    }
    if (notify && !_disposed) notifyListeners();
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
            currentWordIndex: latest.currentWordIndex,
            currentAudioSeconds: latest.currentAudioSeconds,
            lastPlayedAt: latest.lastPlayedAt,
          ),
          alignmentChanged: true,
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
      _catalogRevision++;
      if (!_disposed) notifyListeners();
    }),
  );

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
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
