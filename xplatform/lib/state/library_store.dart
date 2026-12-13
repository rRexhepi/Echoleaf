import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:path_provider/path_provider.dart' show getTemporaryDirectory;

import '../alignment/alignment_service.dart';
import '../alignment/alignment_types.dart';
import '../alignment/sync_backup.dart';
import '../alignment/transcript_cache.dart';
import '../alignment/transcription_task_handler.dart';
import '../annotations/annotation_exchange.dart';
import '../annotations/annotation_store.dart';
import '../audio/audio_duration.dart';
import '../backup/backup_cover.dart';
import '../backup/backup_errors.dart';
import '../backup/backup_format.dart';
import '../backup/backup_merge.dart';
import '../backup/backup_worker.dart';
import '../backup/backup_zip_reader.dart';
import '../backup/backup_zip_writer.dart';
import '../backup/free_space.dart';
import '../backup/pending_backup_store.dart';
import '../formats/audio_format_probe.dart';
import '../formats/supported_formats.dart';
import '../import/ebook_importer.dart';
import '../import/mobi_importer.dart';
import '../import/pdf_importer.dart';
import '../persistence/json_file.dart';
import '../persistence/library_storage.dart';
import '../persistence/reading_progress.dart';
import '../reader/reader_settings.dart';
import '../whisper/alignment_choice.dart';
import '../whisper/ffmpeg_runner.dart';
import '../whisper/transcription_model.dart';
import '../whisper/whisper_config.dart';
import 'backup_place.dart';

export 'backup_place.dart';

part 'library_store_backup.dart';

/// Terminal outcome categories for an alignment job.
enum AlignmentOutcomeKind { completed, completedEmpty, failed, cancelled }

/// Formats the user-visible notice for a completed sync backup restore using
/// the exact shared Apple/Flutter strings. Lines never replace each other.
///
/// Brief 40 C9: after the sync line comes [takeLine] when the backup's place
/// was taken, or instead of the sync line the place-failure line when the
/// place commit failed ([progressError]); then the annotation line.
String formatSyncBackupRestoreNotice({
  required bool transcriptCacheFailed,
  String? alignmentError,
  String? progressError,
  String? takeLine,
  AnnotationImportSummary? annotationSummary,
  String? annotationError,
  String? annotationNotice,
}) {
  final lines = <String>[];
  if (alignmentError != null && alignmentError.isNotEmpty) {
    lines.add('Could not import sync backup. $alignmentError');
    if (annotationError != null && annotationError.isNotEmpty) {
      lines.add('Highlights and notes could not be saved. $annotationError');
    } else if (annotationSummary != null) {
      lines.add(annotationSummary.message);
    } else if (annotationNotice != null && annotationNotice.isNotEmpty) {
      lines.add(annotationNotice);
    }
    return lines.join('\n');
  }

  if (progressError != null && progressError.isNotEmpty) {
    lines.add(syncPlaceFailureLine(progressError));
  } else {
    lines.add(
      transcriptCacheFailed
          ? 'Sync restored. The transcript could not be cached.'
          : 'Sync backup restored.',
    );
    if (takeLine != null) lines.add(takeLine);
  }
  if (annotationError != null && annotationError.isNotEmpty) {
    lines.add('Highlights and notes could not be saved. $annotationError');
  } else if (annotationSummary != null) {
    lines.add(annotationSummary.message);
  } else if (annotationNotice != null && annotationNotice.isNotEmpty) {
    lines.add(annotationNotice);
  }
  return lines.join('\n');
}

/// The place-failure line, also shown alone when Go There fails.
String syncPlaceFailureLine(String error) =>
    'Sync restored. Reading progress could not be saved. $error';

/// Decides the backup's place with the reader's live geometry (brief 40 C9,
/// section 4), or returns null when no reader shows the book any more, so
/// the preflight snapshot decides (section 4.3).
typedef BackupPlaceDecider =
    Future<BackupPlaceDecision?> Function(SyncBackupPlace place);

/// The result of [LibraryStore.importSyncBackup].
class SyncBackupImport {
  const SyncBackupImport({
    required this.book,
    required this.map,
    required this.transcriptCacheFailed,
    required this.syncRevision,
    required this.place,
    required this.decision,
    required this.placeCommit,
    this.progressError,
    this.annotationSummary,
    this.annotationError,
  });

  final StoredBook book;
  final AlignmentMap map;
  final bool transcriptCacheFailed;

  /// The sync revision the import's own sync commit produced (section 6.1).
  final int syncRevision;

  /// The backup's place, or null when it is unusable (NONE).
  final SyncBackupPlace? place;
  final BackupPlaceDecision decision;
  final BackupPlaceCommit placeCommit;
  final String? progressError;
  final AnnotationImportSummary? annotationSummary;
  final String? annotationError;

  /// The audio place written by a committed TAKE, if any.
  double? get restoredAudioSeconds =>
      placeCommit == BackupPlaceCommit.committed ? place?.audioSeconds : null;

  String get notice => formatSyncBackupRestoreNotice(
    transcriptCacheFailed: transcriptCacheFailed,
    progressError: placeCommit == BackupPlaceCommit.failed
        ? progressError
        : null,
    takeLine: placeCommit == BackupPlaceCommit.committed && place != null
        ? backupTakeLine(place!)
        : null,
    annotationSummary: annotationSummary,
    annotationError: annotationError,
  );
}

/// Route-independent terminal result emitted by [LibraryStore.alignmentOutcomes]
/// when an alignment job finishes, fails, or is cancelled.
@immutable
class AlignmentOutcome {
  final int id;
  final String bookId;
  final String bookTitle;
  final AlignmentOutcomeKind kind;
  final int wordAnchorCount;
  final String? errorMessage;
  final TranscriptionModel model;
  final TranscriptionPerformance performance;

  const AlignmentOutcome({
    required this.id,
    required this.bookId,
    required this.bookTitle,
    required this.kind,
    this.wordAnchorCount = 0,
    this.errorMessage,
    required this.model,
    required this.performance,
  });
}

class _AlignmentCancelled implements Exception {
  const _AlignmentCancelled();
}

class _ForegroundAlignmentError implements Exception {
  final Object error;
  final bool serviceNotifiedTerminal;
  const _ForegroundAlignmentError(
    this.error, {
    this.serviceNotifiedTerminal = false,
  });
}

/// In-flight alignment for a single book. [stream] is a broadcast, so
/// late subscribers should read [lastStage] for the current snapshot
/// and listen for events from there.
class AlignmentJob extends ChangeNotifier {
  AlignmentJob(
    this.bookId, {
    this.bookTitle = '',
    this.model = TranscriptionModel.standard,
    this.performance = TranscriptionPerformance.balanced,
  });
  final String bookId;
  final String bookTitle;
  final TranscriptionModel model;
  final TranscriptionPerformance performance;
  final _controller = StreamController<AlignStage>.broadcast();
  final _cancelRequested = Completer<void>();
  final _settled = Completer<void>();
  AlignStage _lastStage = const AlignStage('Preparing…');
  bool _completed = false;
  bool _cancelling = false;
  bool _cancelled = false;
  Object? _error;

  Stream<AlignStage> get stream => _controller.stream;
  AlignStage get lastStage => _lastStage;
  bool get isCompleted => _completed;
  bool get isCancelling => _cancelling && !_completed;
  bool get isCancelled => _cancelled;
  Object? get error => _error;
  bool get failed => _error != null;
  Future<void> get cancelSignal => _cancelRequested.future;
  Future<void> get done => _settled.future;

  void _emit(AlignStage stage) {
    if (_completed) return;
    _lastStage = stage;
    if (!_controller.isClosed) _controller.add(stage);
    notifyListeners();
  }

  void _requestCancel() {
    if (_completed || _cancelling) return;
    _cancelling = true;
    _lastStage = AlignStage('Cancelling…', fraction: _lastStage.fraction);
    if (!_controller.isClosed) _controller.add(_lastStage);
    if (!_cancelRequested.isCompleted) {
      _cancelRequested.complete();
    }
    notifyListeners();
  }

  void _complete() {
    if (_completed) return;
    _completed = true;
    _cancelling = false;
    if (!_controller.isClosed) _controller.close();
    if (!_settled.isCompleted) _settled.complete();
    notifyListeners();
  }

  void _markCancelled() {
    if (_completed) return;
    _cancelled = true;
    _cancelling = false;
    _completed = true;
    if (!_controller.isClosed) _controller.close();
    if (!_settled.isCompleted) _settled.complete();
    notifyListeners();
  }

  void _fail(Object err) {
    if (_completed) return;
    _error = err;
    _cancelling = false;
    _completed = true;
    if (!_controller.isClosed) {
      _controller.addError(err);
      _controller.close();
    }
    if (!_settled.isCompleted) _settled.complete();
    notifyListeners();
  }

  @override
  void dispose() {
    if (!_controller.isClosed) _controller.close();
    if (!_settled.isCompleted) _settled.complete();
    super.dispose();
  }
}

/// Thin seam over [FlutterForegroundTask] so Android foreground lifecycle
/// (setup failure fallback, started-service errors, process disappearance,
/// cooperative cancellation, terminal notifications, and slot serialization)
/// can be tested against the production path.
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
  void sendDataToTask(Object data);
  Future<bool> showTerminalNotification({
    required String title,
    required String body,
    required String bookId,
    int? accentColor,
  });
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
    notificationButtons: const [
      NotificationButton(
        id: kAlignmentCancelNotificationButtonId,
        text: 'Cancel',
      ),
    ],
    callback: callback,
  );

  @override
  Future<bool> isRunningService() => FlutterForegroundTask.isRunningService;

  @override
  Future<void> stopService() async {
    await FlutterForegroundTask.stopService();
  }

  @override
  void sendDataToTask(Object data) =>
      FlutterForegroundTask.sendDataToTask(data);

  @override
  Future<bool> showTerminalNotification({
    required String title,
    required String body,
    required String bookId,
    int? accentColor,
  }) => showAndroidAlignmentTerminalNotification(
    title: title,
    body: body,
    bookId: bookId,
    accentColor: accentColor,
  );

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
  final Map<String, Future<void>> _alignmentCleanups = {};
  final StreamController<AlignmentOutcome> _alignmentOutcomesController =
      StreamController<AlignmentOutcome>.broadcast();
  AlignmentOutcome? _lastAlignmentOutcome;
  int _nextOutcomeId = 1;
  final Map<String, Completer<void>> _audioOperations = {};
  final Map<String, Future<void>> _bookWrites = {};
  final Map<String, int> _progressEpochs = {};
  final Map<String, int> _audioProgressEpochs = {};
  final DateTime Function() _clock;
  bool _pendingPostFrameNotify = false;
  final AndroidForegroundTaskClient? _foregroundTaskClient;
  final Duration _androidServicePollInterval;
  final AudioProbeCallback _audioProbe;
  final AudioDurationReader _ffprobeDuration;
  final AudioDurationReader _playerDuration;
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
  final StreamController<String> _backupNotices =
      StreamController<String>.broadcast();

  /// "Restored from your library backup: <title>" whenever an import picks
  /// up a waiting library backup entry (brief 41).
  Stream<String> get backupNotices => _backupNotices.stream;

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
    @visibleForTesting DateTime Function()? clock,
    @visibleForTesting AudioDurationReader? ffprobeDuration,
    @visibleForTesting AudioDurationReader? playerDuration,
  }) : _ffprobeDuration = ffprobeDuration ?? _defaultFfprobeDuration,
       _playerDuration = playerDuration ?? readDurationWithPlayer,
       storage = storage ?? alignment?.storage ?? LibraryStorage(),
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
       _onPostCommitCleanup = onPostCommitCleanup,
       _clock = clock ?? DateTime.now;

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

  Stream<AlignmentOutcome> get alignmentOutcomes =>
      _alignmentOutcomesController.stream;
  AlignmentOutcome? get lastAlignmentOutcome => _lastAlignmentOutcome;

  AlignmentJob? alignmentJobFor(String bookId) => _alignmentJobs[bookId];

  bool isAligning(String bookId) {
    final j = _alignmentJobs[bookId];
    return j != null && !j.isCompleted;
  }

  bool isAudioBusy(String bookId) =>
      _audioOperations.containsKey(bookId) ||
      isAligning(bookId) ||
      _alignmentCleanups.containsKey(bookId);

  Future<void>? pendingAudioOperation(String bookId) =>
      _audioOperations[bookId]?.future;

  /// Monotonic per-book progress epoch incremented whenever an authoritative
  /// external place (such as a newer sync backup) is applied. Stale reader or
  /// audio-coordinator saves carrying an older epoch are dropped.
  int progressEpochFor(String bookId) => _progressEpochs[bookId] ?? 0;

  /// Per-book counter that changes whenever the book's sync or audio files
  /// may have changed: every write that links or clears the alignment
  /// (alignment jobs, re-align, sync import, audio attach and replace,
  /// re-import) and removal (brief 40 C9, section 6.1). A pending Go There
  /// applies only while it is unchanged.
  int syncRevisionFor(String bookId) => _syncRevisions[bookId] ?? 0;

  final Map<String, int> _syncRevisions = {};

  void _bumpSyncRevision(String bookId) {
    _syncRevisions[bookId] = (_syncRevisions[bookId] ?? 0) + 1;
  }

  void _bumpProgressEpoch(String bookId) {
    _progressEpochs[bookId] = (_progressEpochs[bookId] ?? 0) + 1;
  }

  /// Monotonic per-book epoch incremented only when an authoritative external
  /// restore updates the audiobook playhead (`audioSeconds != null`). Used by
  /// [AudioCoordinator] so text-only restores never disturb playback while
  /// audio restores always re-seek and reject stale pre-seek playhead saves.
  int audioProgressEpochFor(String bookId) => _audioProgressEpochs[bookId] ?? 0;

  void _bumpAudioProgressEpoch(String bookId) {
    _audioProgressEpochs[bookId] = (_audioProgressEpochs[bookId] ?? 0) + 1;
  }

  /// Waits for all in-flight serialized per-book disk writes to finish
  /// (including any writes queued while waiting).
  Future<void> flushPendingWrites() async {
    while (_bookWrites.isNotEmpty) {
      final pending = List<Future<void>>.of(_bookWrites.values);
      await Future.wait(pending);
    }
  }

  /// Notifies listeners immediately unless Flutter is mid-build/finalizeTree
  /// (for example during `ReaderScreen.initState` or `dispose`), in which case
  /// the notification is coalesced into the next post-frame callback.
  void _notifyListenersSafely() {
    if (_disposed) return;
    try {
      final binding = SchedulerBinding.instance;
      if (binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
        if (_pendingPostFrameNotify) return;
        _pendingPostFrameNotify = true;
        binding.addPostFrameCallback((_) {
          _pendingPostFrameNotify = false;
          if (!_disposed) notifyListeners();
        });
        return;
      }
    } catch (_) {
      // Headless unit tests without WidgetsBinding notify synchronously.
    }
    notifyListeners();
  }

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
  }) => _importViaCalibre(
    source,
    originalFileName: originalFileName,
    applyPendingBackup: true,
  );

  Future<StoredBook?> _importViaCalibre(
    File source, {
    String? originalFileName,
    required bool applyPendingBackup,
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
      // Library backups match an Apple copy of this file by the file the
      // person picked, not by the converted EPUB (FORMAT.md section 4).
      String? sourceSha;
      try {
        sourceSha = await _hashFileInIsolate(source.path);
      } catch (_) {}
      return await _runImport(
        tmpEpub,
        'book.epub',
        const EPUBImporter(),
        sourceSha256: sourceSha,
        applyPendingBackup: applyPendingBackup,
      );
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

  Future<StoredBook?> importBook(File file, {String? originalFileName}) =>
      _importBook(
        file,
        originalFileName: originalFileName,
        applyPendingBackup: true,
      );

  Future<StoredBook?> _importBook(
    File file, {
    String? originalFileName,
    required bool applyPendingBackup,
  }) async {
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
    if (ext == 'epub') {
      return _runImport(
        file,
        'book.epub',
        const EPUBImporter(),
        applyPendingBackup: applyPendingBackup,
      );
    }
    if (ext == 'mobi' || ext == 'prc' || ext == 'azw') {
      return _runImport(
        file,
        'book.mobi',
        const MOBIImporter(),
        applyPendingBackup: applyPendingBackup,
      );
    }
    if (ext == 'pdf' && _isAndroid) {
      return _runImport(
        file,
        'book.pdf',
        const PDFImporter(),
        applyPendingBackup: applyPendingBackup,
      );
    }
    return _importViaCalibre(
      file,
      originalFileName: originalFileName,
      applyPendingBackup: applyPendingBackup,
    );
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
    EBookImporter importer, {
    String? sourceSha256,
    bool applyPendingBackup = true,
  }) async {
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
      if (sourceSha256 != null) {
        await File('${dir.path}/$ebookSourceSidecar').writeAsString(sourceSha256);
      }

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
      // A library backup may hold this book's notes, place and sync.
      if (!applyPendingBackup) return book;
      return await _applyPendingBackupAfterImport(book);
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
      final attached = await _commitStagedAudio(
        current: current,
        dir: dir,
        incomingAudio: incoming,
        destAudio: dest,
        originalFileName: effectiveName,
      );
      return await _applyPendingBackupAfterAttach(attached);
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
      (current) async => _applyPendingBackupAfterAttach(
        await _attachAudioParts(current, parts),
      ),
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
    File? incomingAudioSource,
    String? originalFileName,
  }) async {
    Directory? retired;
    var installedAudio = false;
    var installedChapters = false;
    var installedAudioSource = false;
    final chaptersDest = File('${dir.path}/chapters.json');
    final audioSourceDest = File('${dir.path}/audio-source.json');
    final StoredBook updated;
    try {
      retired = await _retireForAudioCommit(dir, destAudio: destAudio);
      await incomingAudio.rename(destAudio.path);
      installedAudio = true;
      if (incomingChapters != null) {
        await incomingChapters.rename(chaptersDest.path);
        installedChapters = true;
      }
      if (incomingAudioSource != null) {
        await incomingAudioSource.rename(audioSourceDest.path);
        installedAudioSource = true;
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
      if (installedAudioSource &&
          FileSystemEntity.typeSync(audioSourceDest.path, followLinks: false) ==
              FileSystemEntityType.file) {
        try {
          await audioSourceDest.delete();
        } catch (_) {}
      }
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
    final candidates = <String>[
      'chapters.json',
      'alignment.json',
      'audio-source.json',
      destName,
    ];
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
    currentGlobalWordIndex: book.currentGlobalWordIndex,
    totalWordCount: book.totalWordCount,
    totalPageCount: book.totalPageCount,
    currentAudioSeconds: book.currentAudioSeconds,
    lastPlayedAt: book.lastPlayedAt,
    lastOpenedAt: book.lastOpenedAt,
    progressUpdatedAt: book.progressUpdatedAt,
  );

  /// The attached audiobook's length in seconds for a sync backup exported
  /// from the library, where no player has loaded the audio (brief 40 C10).
  /// Tries the attach probe, ffprobe (not shipped on Windows or Linux) and
  /// the bundled player; when none can read it, returns 0, the sync backup
  /// format's "unknown". Throws a [FormatException] only when the audio file
  /// or the sync is missing.
  Future<double> audioDurationSecondsForExport(StoredBook book) async {
    final current = latestBook(book);
    final path = current.audioPath;
    if (path == null) {
      throw const FormatException('This book has no audiobook attached.');
    }
    final file = File(path);
    if (!await file.exists()) {
      throw const FormatException(
        'The audiobook file is missing from this book’s folder.',
      );
    }
    double? usable(double? seconds) =>
        seconds != null && seconds.isFinite && seconds > 0 ? seconds : null;
    Future<double?> attempt(Future<double?> Function() read) async {
      try {
        return usable(await read());
      } catch (_) {
        return null;
      }
    }

    final fromProbe = await attempt(() async {
      final probe = await _audioProbe(
        file,
        fileName: current.audioOriginalFileName,
      );
      return probe.status == AudioProbeStatus.playable
          ? probe.durationSeconds
          : null;
    });
    if (fromProbe != null) return fromProbe;
    final fromFfprobe = await attempt(() => _ffprobeDuration(path));
    if (fromFfprobe != null) return fromFfprobe;
    final fromPlayer = await attempt(() => _playerDuration(path));
    if (fromPlayer != null) return fromPlayer;
    // Nothing could measure it: write the format's "unknown" (0). Both
    // importers match the audio by its sha256 and skip the duration check
    // for 0, while a last-word end can be short enough to be refused.
    final alignmentPath = current.alignmentPath;
    if (alignmentPath == null || !await File(alignmentPath).exists()) {
      throw const FormatException('Sync this book before exporting a backup.');
    }
    return 0;
  }

  static Future<double?> _defaultFfprobeDuration(String path) async =>
      FfmpegRunner.instance.probeDurationSeconds(path);

  Future<AlignmentMap?> loadAlignment(StoredBook book) =>
      storage.loadAlignment(book);

  Future<void> exportSyncBackup(
    StoredBook book,
    File destination, {
    required String appVersion,
    required double durationSeconds,
    AnnotationStore? annotationStore,
    bool allowUnknownDuration = false,
  }) => _withAudioOperation(book, (current) async {
    final pendingWrite = _bookWrites[current.id];
    if (pendingWrite != null) await pendingWrite;
    final fresh = latestBook(current);
    final progress = AlignmentService.buildSyncBackupProgress(
      fresh,
      clock: _clock,
    );
    await AnnotationStore.flushQueueFor(storage, fresh.id);
    final sourceItems = await AnnotationStore.readForBookBestEffort(
      storage,
      fresh.id,
    );
    final annotations = SharedAnnotationFile.exportItems(
      sourceItems,
      fresh.segments,
    );
    await alignment.exportSyncBackup(
      fresh,
      destination,
      appVersion: appVersion,
      durationSeconds: durationSeconds,
      progress: progress,
      includeBookProgress: false,
      annotations: annotations,
      allowUnknownDuration: allowUnknownDuration,
    );
  });

  /// Imports a sync backup and decides its reading place by brief 40 C9
  /// (`restore-place.md`): the sync is published and linked first without
  /// any place, the annotations merge, then [decidePlace] measures the reader
  /// as it is on screen. A TAKE commits inside this same operation. Without
  /// a reader ([decidePlace] null or answering null), [startSnapshot] (or the
  /// saved place as the import found it) decides: TAKE only when it was the
  /// start and nothing was saved since, otherwise KEEP.
  Future<SyncBackupImport> importSyncBackup(
    StoredBook book,
    File source, {
    double? attachedDurationSeconds,
    AnnotationStore? annotationStore,
    BackupPlaceDecider? decidePlace,
    BackupPlaceSnapshot? startSnapshot,
    int? expectedProgressEpoch,
  }) => _withAudioOperation(book, (current) async {
    Future<({AnnotationImportSummary? summary, String? error})>
    mergeAnnotations(
      StoredBook targetBook,
      SharedAnnotationList incoming, {
      required bool sameBook,
    }) async {
      try {
        final summary = await AnnotationStore.mergeIntoBookOnDisk(
          storage: storage,
          book: targetBook,
          incoming: incoming,
          sameBook: sameBook,
        );
        return (summary: summary, error: null);
      } on FormatException catch (error) {
        return (summary: null, error: error.message);
      } catch (error) {
        return (summary: null, error: '$error');
      }
    }

    final snapshot =
        startSnapshot ??
        BackupPlaceSnapshot.of(current, isStart: _savedPlaceIsStart(current));
    final hadAlignment = current.alignmentPath != null;
    final restored = await alignment.importSyncBackup(
      current,
      source,
      attachedDurationSeconds: attachedDurationSeconds,
    );

    if (restored.alignmentError != null) {
      AnnotationImportSummary? annotationSummary;
      String? annotationError;
      if (restored.annotations != null) {
        final merged = await mergeAnnotations(
          current,
          restored.annotations!,
          sameBook: restored.matchesBook,
        );
        annotationSummary = merged.summary;
        annotationError = merged.error;
      }
      throw SyncBackupPartialImportException(
        alignmentError: restored.alignmentError!,
        annotationSummary: annotationSummary,
        annotationError: annotationError,
      );
    }

    // Step 2, the sync commit: link the published map, no reading place.
    final restoredPath = restored.path!;
    final restoredMap = restored.map!;
    var syncRevision = syncRevisionFor(current.id);
    StoredBook synced;
    try {
      synced = await _updateBook(
        current,
        (latest) => latest.alignmentPath == restoredPath
            ? latest
            : latest.copyWith(alignmentPath: restoredPath),
        alignmentChanged: true,
        skipSaveIfIdentical: true,
        // Read in the same step as the bump, never after an await.
        onCommitted: () => syncRevision = syncRevisionFor(current.id),
      );
    } catch (error) {
      if (!hadAlignment) {
        try {
          final f = File(restoredPath);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
      if (restored.annotations == null) rethrow;
      // A failed link must not stop the annotation merge.
      final merged = await mergeAnnotations(
        current,
        restored.annotations!,
        sameBook: restored.matchesBook,
      );
      throw SyncBackupPartialImportException(
        alignmentError: '$error',
        annotationSummary: merged.summary,
        annotationError: merged.error,
      );
    }

    // Step 3, the annotation merge.
    AnnotationImportSummary? annotationSummary;
    String? annotationError;
    if (restored.annotations != null) {
      final merged = await mergeAnnotations(
        synced,
        restored.annotations!,
        sameBook: restored.matchesBook,
      );
      annotationSummary = merged.summary;
      annotationError = merged.error;
    }

    // Steps 4 and 5, the decision and a TAKE's place commit.
    final place = SyncBackupPlace.resolve(
      bookId: current.id,
      segments: synced.segments,
      progress: restored.progress,
      matchesBook: restored.matchesBook,
      attachedDurationSeconds: attachedDurationSeconds,
      backupDurationSeconds: restored.audioDurationSeconds,
    );
    var decision = BackupPlaceDecision.none;
    var placeCommit = BackupPlaceCommit.notRun;
    String? progressError;
    var result = synced;
    if (place != null) {
      final live = decidePlace == null ? null : await decidePlace(place);
      decision =
          live ??
          (snapshot.isStart
              ? BackupPlaceDecision.take
              : BackupPlaceDecision.keep);
      if (decision == BackupPlaceDecision.take) {
        final commit = await _commitBackupPlace(
          current,
          place,
          syncRevision: syncRevision,
          expectedProgressEpoch: expectedProgressEpoch,
          stillValid: live == null ? snapshot.stillAtStartIn : null,
        );
        placeCommit = commit.commit;
        progressError = commit.error;
        result = commit.book ?? latestBook(synced);
        // A reader-gone TAKE whose saved place moved on keeps it (row 40).
        if (live == null && placeCommit == BackupPlaceCommit.stale) {
          decision = BackupPlaceDecision.keep;
        }
      }
    }

    return SyncBackupImport(
      book: result,
      map: restoredMap,
      transcriptCacheFailed: restored.transcriptCacheFailed,
      syncRevision: syncRevision,
      place: place,
      decision: decision,
      placeCommit: placeCommit,
      progressError: progressError,
      annotationSummary: annotationSummary,
      annotationError: annotationError,
    );
  });

  /// Go There (brief 40 C9, section 6): reacquires the book's audio
  /// operation, then commits [place] only when the book still exists, its
  /// sync is still the one [syncRevision] names and the reader's progress
  /// epoch still matches. Throws [FormatException] when another audio or
  /// sync operation runs.
  Future<({BackupPlaceCommit commit, StoredBook? book, String? error})>
  applyBackupPlace(
    StoredBook book,
    SyncBackupPlace place, {
    required int syncRevision,
    int? expectedProgressEpoch,
    bool Function(StoredBook latest)? stillValid,
  }) => _withAudioOperation(
    book,
    (current) => _commitBackupPlace(
      current,
      place,
      syncRevision: syncRevision,
      expectedProgressEpoch: expectedProgressEpoch,
      stillValid: stillValid,
    ),
  );

  /// The durable place commit (section 6.2): one progress-only write that
  /// saves before it is exposed, or changes nothing.
  Future<({BackupPlaceCommit commit, StoredBook? book, String? error})>
  _commitBackupPlace(
    StoredBook book,
    SyncBackupPlace place, {
    required int syncRevision,
    int? expectedProgressEpoch,
    bool Function(StoredBook latest)? stillValid,
  }) async {
    const stale = (commit: BackupPlaceCommit.stale, book: null, error: null);
    if (bookById(book.id) == null) return stale;
    final now = truncateToUtcMillis(_clock());
    // Decided once against the book this write starts from; a re-apply on
    // top of a live book that moved during the save keeps the decision.
    bool? authorized;
    var wrote = false;
    try {
      final updated = await _updateBook(
        book,
        (latest) {
          authorized ??=
              syncRevisionFor(latest.id) == syncRevision &&
              (expectedProgressEpoch == null ||
                  progressEpochFor(latest.id) == expectedProgressEpoch) &&
              (stillValid == null || stillValid(latest));
          if (authorized != true) return latest;
          wrote = true;
          return latest.copyWith(
            currentSegmentIndex: place.segmentIndex,
            currentPageInChapter: 0,
            currentWordIndex: place.wordInSegment,
            currentGlobalWordIndex: place.word,
            totalWordCount: place.totalWords,
            currentAudioSeconds: place.audioSeconds,
            progressUpdatedAt: now,
            lastOpenedAt: latest.lastOpenedAt ?? now,
          );
        },
        skipSaveIfIdentical: true,
        onCommitted: () {
          if (!wrote) return;
          _bumpProgressEpoch(book.id);
          if (place.audioSeconds != null) _bumpAudioProgressEpoch(book.id);
        },
      );
      if (!wrote || bookById(book.id) == null) return stale;
      return (commit: BackupPlaceCommit.committed, book: updated, error: null);
    } catch (error) {
      return (commit: BackupPlaceCommit.failed, book: null, error: '$error');
    }
  }

  /// Whether [book]'s saved place is its start ([savedPlaceIsStart]).
  static bool _savedPlaceIsStart(StoredBook book) => savedPlaceIsStart(book);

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
    int? notificationAccentColor,
  }) {
    final existing = _alignmentJobs[book.id];
    if (existing != null && !existing.isCompleted && !existing.isCancelling) {
      return existing;
    }
    if (_audioOperations.containsKey(book.id)) {
      throw const FormatException(
        'An audio sync operation is already in progress.',
      );
    }
    final latest = latestBook(book);
    final effectiveChoice = choice ?? _alignmentChoice;
    final chosenModel = model ?? effectiveChoice.model;
    final chosenPerformance = performance ?? effectiveChoice.performance;
    final accentColor =
        notificationAccentColor ??
        activeReaderSettings.value
            .resolvePalette(PlatformDispatcher.instance.platformBrightness)
            .accent
            .toARGB32();
    final job = AlignmentJob(
      latest.id,
      bookTitle: latest.title,
      model: chosenModel,
      performance: chosenPerformance,
    );
    _alignmentJobs[latest.id] = job;
    notifyListeners();
    // Detached: errors and cancellations are routed through job state and
    // alignmentOutcomes, not rethrown.
    // ignore: discarded_futures
    _runAlignmentJob(latest, job, notificationAccentColor: accentColor);
    return job;
  }

  /// The model [startAlignment] would use for [choice] and [model], when
  /// aligning [book] would download it first; null when no download would
  /// happen, including while a job for [book] already runs (brief 40 C8).
  Future<TranscriptionModel?> modelDownloadNeededFor(
    StoredBook book, {
    AlignmentChoice? choice,
    TranscriptionModel? model,
  }) async {
    if (isAligning(book.id)) return null;
    final chosen = model ?? (choice ?? _alignmentChoice).model;
    try {
      return await alignment.needsModelDownload(latestBook(book), chosen)
          ? chosen
          : null;
    } catch (_) {
      // A check that cannot run must not hide the size: ask.
      return chosen;
    }
  }

  /// Requests cooperative cancellation for the active alignment job on
  /// [bookId]. Resolves once the worker/service has unwound and released its
  /// slot or pool lease. If the job already published its result, that result
  /// is preserved untouched.
  Future<void> cancelAlignment(String bookId) {
    final job = _alignmentJobs[bookId];
    if (job != null && !job.isCompleted) {
      job._requestCancel();
      if (!_disposed) notifyListeners();
      return job.done;
    }
    return _alignmentCleanups[bookId] ?? Future<void>.value();
  }

  void _emitOutcome(AlignmentOutcome outcome) {
    _lastAlignmentOutcome = outcome;
    if (!_alignmentOutcomesController.isClosed) {
      _alignmentOutcomesController.add(outcome);
    }
  }

  Future<void> _runAlignmentJob(
    StoredBook book,
    AlignmentJob job, {
    int? notificationAccentColor,
  }) async {
    final previousCleanup = _alignmentCleanups[book.id];
    final cleanup = Completer<void>();
    _alignmentCleanups[book.id] = cleanup.future;
    var releaseDeferredToPrevious = false;

    final usesAndroidForeground =
        Platform.isAndroid || _foregroundTaskClient != null;
    var serviceNotifiedTerminal = false;

    try {
      if (previousCleanup != null) {
        final ready = await _raceCancelFuture(
          previousCleanup.then((_) => true),
          job.cancelSignal,
        );
        if (ready != true) {
          releaseDeferredToPrevious = true;
          unawaited(
            previousCleanup.whenComplete(() {
              if (identical(_alignmentCleanups[book.id], cleanup.future)) {
                _alignmentCleanups.remove(book.id);
              }
              if (!cleanup.isCompleted) {
                cleanup.complete();
              }
            }),
          );
          throw const _AlignmentCancelled();
        }
      }
      if (job.isCancelling) {
        throw const _AlignmentCancelled();
      }

      // Android: foreground service so the OS won't kill the isolate
      // when the app is backgrounded. Other platforms run inline.
      if (usesAndroidForeground) {
        final fg = await _runAlignmentViaForegroundService(
          book,
          job,
          notificationAccentColor: notificationAccentColor,
        );
        serviceNotifiedTerminal = fg.serviceNotifiedTerminal;
      } else {
        await _runAlignmentInline(book, job);
      }

      final dir = await storage.bookDir(book.id);
      final updated = await _updateBook(
        book,
        (latest) =>
            latest.copyWith(alignmentPath: '${dir.path}/alignment.json'),
        alignmentChanged: true,
      );
      var wordAnchorCount = 0;
      try {
        final map = await storage.loadAlignment(updated);
        wordAnchorCount = map?.words.length ?? 0;
      } catch (_) {}

      job._complete();
      final outcome = AlignmentOutcome(
        id: _nextOutcomeId++,
        bookId: updated.id,
        bookTitle: updated.title,
        kind: wordAnchorCount > 0
            ? AlignmentOutcomeKind.completed
            : AlignmentOutcomeKind.completedEmpty,
        wordAnchorCount: wordAnchorCount,
        model: job.model,
        performance: job.performance,
      );
      _emitOutcome(outcome);
      if (usesAndroidForeground && !serviceNotifiedTerminal) {
        final client = _foregroundTaskClient ?? _FlutterForegroundTaskClient();
        unawaited(
          client.showTerminalNotification(
            title: wordAnchorCount > 0
                ? 'Alignment complete'
                : 'Alignment finished',
            body: wordAnchorCount > 0
                ? '${updated.title} · $wordAnchorCount anchors synced'
                : '${updated.title} · no anchors landed',
            bookId: updated.id,
            accentColor: notificationAccentColor,
          ),
        );
      }
    } on _AlignmentCancelled {
      job._markCancelled();
      _emitOutcome(
        AlignmentOutcome(
          id: _nextOutcomeId++,
          bookId: book.id,
          bookTitle: book.title,
          kind: AlignmentOutcomeKind.cancelled,
          model: job.model,
          performance: job.performance,
        ),
      );
    } catch (e, st) {
      final Object effectiveError;
      if (e is _ForegroundAlignmentError) {
        serviceNotifiedTerminal = e.serviceNotifiedTerminal;
        effectiveError = e.error;
      } else {
        effectiveError = e;
      }
      if (job.isCancelling) {
        job._markCancelled();
        _emitOutcome(
          AlignmentOutcome(
            id: _nextOutcomeId++,
            bookId: book.id,
            bookTitle: book.title,
            kind: AlignmentOutcomeKind.cancelled,
            model: job.model,
            performance: job.performance,
          ),
        );
      } else {
        debugPrint('alignment error for ${book.id}: $effectiveError\n$st');
        job._fail(effectiveError);
        _emitOutcome(
          AlignmentOutcome(
            id: _nextOutcomeId++,
            bookId: book.id,
            bookTitle: book.title,
            kind: AlignmentOutcomeKind.failed,
            errorMessage: '$effectiveError',
            model: job.model,
            performance: job.performance,
          ),
        );
        if (usesAndroidForeground && !serviceNotifiedTerminal) {
          final client =
              _foregroundTaskClient ?? _FlutterForegroundTaskClient();
          unawaited(
            client.showTerminalNotification(
              title: 'Alignment failed',
              body: '${book.title} · $effectiveError',
              bookId: book.id,
              accentColor: notificationAccentColor,
            ),
          );
        }
      }
    } finally {
      if (!releaseDeferredToPrevious) {
        if (identical(_alignmentCleanups[book.id], cleanup.future)) {
          _alignmentCleanups.remove(book.id);
        }
        if (!cleanup.isCompleted) {
          cleanup.complete();
        }
      }
      // Drop on the next microtask so subscribers attached during the
      // final emit still see the close event.
      scheduleMicrotask(() {
        if (identical(_alignmentJobs[book.id], job)) {
          _alignmentJobs.remove(book.id);
        }
        if (!_disposed) notifyListeners();
      });
    }
  }

  static Future<T?> _raceCancelFuture<T>(
    Future<T> future,
    Future<void> cancel,
  ) {
    final completer = Completer<T?>();
    future.then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    );
    cancel.then((_) {
      if (!completer.isCompleted) completer.complete(null);
    });
    return completer.future;
  }

  Future<void> _runAlignmentInline(StoredBook book, AlignmentJob job) async {
    if (job.isCancelling) throw const _AlignmentCancelled();
    final completer = Completer<void>();
    var cancelledBySignal = false;
    var alignmentCommitted = false;
    late final StreamSubscription<AlignStage> sub;
    sub = alignment
        .alignBook(
          book,
          model: job.model,
          performance: job.performance,
          onAlignmentCommitted: () {
            alignmentCommitted = true;
          },
        )
        .listen(
          (stage) {
            if (!job.isCancelling) {
              job._emit(stage);
            }
          },
          onError: (Object error, StackTrace stackTrace) {
            if (!completer.isCompleted) {
              if (alignmentCommitted) {
                completer.complete();
              } else if (cancelledBySignal || job.isCancelling) {
                completer.completeError(const _AlignmentCancelled());
              } else {
                completer.completeError(error, stackTrace);
              }
            }
          },
          onDone: () {
            if (!completer.isCompleted) {
              if (alignmentCommitted) {
                completer.complete();
              } else if (cancelledBySignal) {
                completer.completeError(const _AlignmentCancelled());
              } else {
                completer.complete();
              }
            }
          },
          cancelOnError: true,
        );

    unawaited(
      job.cancelSignal.then((_) async {
        if (completer.isCompleted) return;
        cancelledBySignal = true;
        try {
          await sub.cancel();
        } catch (_) {}
        if (!completer.isCompleted) {
          if (alignmentCommitted) {
            completer.complete();
          } else {
            completer.completeError(const _AlignmentCancelled());
          }
        }
      }),
    );

    await completer.future;
  }

  /// Serializes Android alignment ownership so only one job writes
  /// [kTranscriptionRequestTaskKey], runs service 5552 (or its inline fallback
  /// after cleanup), and stops the service at a time. Desktop runs inline and
  /// never enters this queue.
  ///
  /// When a queued job is cancelled while waiting on [previous], it returns
  /// cancelled immediately while still chaining its slot completion onto
  /// [previous] so any job queued behind it continues to wait for the active
  /// foreground service to finish cleanly.
  Future<T> _withAndroidForegroundServiceSlot<T>(
    AlignmentJob job,
    Future<T> Function() action,
  ) async {
    final previous = _androidForegroundQueue;
    final slot = Completer<void>();
    _androidForegroundQueue = slot.future;
    var releaseDeferredToPrevious = false;
    try {
      if (previous != null) {
        if (job.isCancelling) {
          releaseDeferredToPrevious = true;
          unawaited(
            previous.whenComplete(() {
              if (identical(_androidForegroundQueue, slot.future)) {
                _androidForegroundQueue = null;
              }
              if (!slot.isCompleted) slot.complete();
            }),
          );
          throw const _AlignmentCancelled();
        }
        job._emit(const AlignStage('Waiting for another alignment…'));
        final awaited = await _raceCancelFuture(
          previous.then((_) => true),
          job.cancelSignal,
        );
        if (awaited != true || job.isCancelling) {
          releaseDeferredToPrevious = true;
          unawaited(
            previous.whenComplete(() {
              if (identical(_androidForegroundQueue, slot.future)) {
                _androidForegroundQueue = null;
              }
              if (!slot.isCompleted) slot.complete();
            }),
          );
          throw const _AlignmentCancelled();
        }
      }
      if (job.isCancelling) {
        throw const _AlignmentCancelled();
      }
      return await action();
    } finally {
      if (!releaseDeferredToPrevious) {
        if (identical(_androidForegroundQueue, slot.future)) {
          _androidForegroundQueue = null;
        }
        if (!slot.isCompleted) slot.complete();
      }
    }
  }

  Future<({bool serviceNotifiedTerminal})> _runAlignmentViaForegroundService(
    StoredBook book,
    AlignmentJob job, {
    int? notificationAccentColor,
  }) => _withAndroidForegroundServiceSlot(job, () async {
    final attempt = await _runAndroidForegroundAttempt(
      book,
      job,
      notificationAccentColor: notificationAccentColor,
    );
    if (attempt.fallbackInline) {
      if (job.isCancelling) throw const _AlignmentCancelled();
      await _runAlignmentInline(book, job);
      return (serviceNotifiedTerminal: false);
    }
    return (serviceNotifiedTerminal: attempt.serviceNotifiedTerminal);
  });

  /// Runs a single Android foreground service attempt while the caller holds
  /// the foreground slot. Returns `fallbackInline: true` ONLY when setup or
  /// service startup failed before the service ran (allowing an inline fallback
  /// with [job.model] and [job.performance]). Errors reported by a started
  /// service or unexpected service disappearance are thrown so they surface
  /// once without re-running inline.
  Future<({bool fallbackInline, bool serviceNotifiedTerminal})>
  _runAndroidForegroundAttempt(
    StoredBook book,
    AlignmentJob job, {
    int? notificationAccentColor,
  }) async {
    if (job.isCancelling) throw const _AlignmentCancelled();
    final client = _foregroundTaskClient ?? _FlutterForegroundTaskClient();
    final request = TranscriptionTaskRequest(
      bookId: book.id,
      model: job.model,
      performance: job.performance,
      accentColor: notificationAccentColor,
    );
    final completer = Completer<void>();
    var serviceNotifiedTerminal = false;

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
          if (msgBookId != book.id || job.isCancelling) return;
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
          serviceNotifiedTerminal = decoded['notified'] == true;
          if (!completer.isCompleted) completer.complete();
        case 'cancelled':
          if (msgBookId != null && msgBookId != book.id) return;
          if (!completer.isCompleted) {
            completer.completeError(const _AlignmentCancelled());
          }
        case 'error':
          // Slot ownership guarantees an error with null bookId (e.g. failure
          // before request decode or unexpected destroy) belongs to this job.
          if (msgBookId != null && msgBookId != book.id) return;
          serviceNotifiedTerminal = decoded['notified'] == true;
          if (!completer.isCompleted) {
            if (job.isCancelling) {
              completer.completeError(const _AlignmentCancelled());
            } else {
              final message = decoded['message'];
              completer.completeError(
                _ForegroundAlignmentError(
                  StateError(
                    message is String && message.isNotEmpty
                        ? message
                        : 'Background alignment failed.',
                  ),
                  serviceNotifiedTerminal: serviceNotifiedTerminal,
                ),
              );
            }
          }
      }
    }

    var shouldEnsureStopped = false;
    Timer? watchdog;
    Timer? cancelStopTimer;
    client.addTaskDataCallback(callback);
    try {
      // Phase 1: service setup and start. Failures here fall back inline.
      try {
        _ensureForegroundServiceInitialized(client);
        final permission = await client.checkNotificationPermission();
        if (job.isCancelling) {
          unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
          throw const _AlignmentCancelled();
        }
        if (permission != NotificationPermission.granted) {
          final granted = await client.requestNotificationPermission();
          if (job.isCancelling) {
            unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
            throw const _AlignmentCancelled();
          }
          if (granted != NotificationPermission.granted) {
            // Without notification grant the OS rejects the service silently;
            // fall back inline using the snapshotted job.model.
            unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
            return (fallbackInline: true, serviceNotifiedTerminal: false);
          }
        }
        // MethodChannel args don't reach TaskHandler.onStart; round-trip
        // bookId + model as one atomic request under a single key. If saving
        // fails, do not start the service (that would run a stale request).
        final saved = await client.saveData(
          key: kTranscriptionRequestTaskKey,
          value: request.encode(),
        );
        if (job.isCancelling) {
          unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
          throw const _AlignmentCancelled();
        }
        if (!saved) {
          debugPrint('foreground service request saveData returned false');
          unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
          return (fallbackInline: true, serviceNotifiedTerminal: false);
        }
        shouldEnsureStopped = true;
        final result = await client.startService(
          serviceId: 5552,
          notificationTitle: 'Aligning audiobook',
          notificationText: 'Preparing ${book.title}',
          callback: startTranscriptionTaskHandler,
        );
        if (result is ServiceRequestFailure) {
          shouldEnsureStopped = false;
          if (job.isCancelling) {
            unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
            throw const _AlignmentCancelled();
          }
          debugPrint('foreground service start failed: ${result.error}');
          unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
          return (fallbackInline: true, serviceNotifiedTerminal: false);
        }
      } on _AlignmentCancelled {
        rethrow;
      } catch (e, st) {
        if (job.isCancelling) {
          unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
          throw const _AlignmentCancelled();
        }
        debugPrint(
          'foreground service setup/start threw, falling back inline: $e\n$st',
        );
        unawaited(completer.future.then<void>((_) {}, onError: (_) {}));
        return (fallbackInline: true, serviceNotifiedTerminal: false);
      }

      // Phase 2: service is running. Actual alignment errors or unexpected
      // service disappearance surface once without re-running inline.
      void dispatchCancelToService() {
        if (completer.isCompleted) return;
        try {
          client.sendDataToTask(
            jsonEncode({'event': 'cancel', 'bookId': book.id}),
          );
        } catch (e) {
          debugPrint('foreground service cancel signal failed: $e');
        }
        final fallbackDelay = _androidServicePollInterval * 2;
        final boundedDelay = fallbackDelay < const Duration(milliseconds: 50)
            ? const Duration(milliseconds: 50)
            : (fallbackDelay > const Duration(seconds: 3)
                  ? const Duration(seconds: 3)
                  : fallbackDelay);
        cancelStopTimer ??= Timer(boundedDelay, () async {
          if (completer.isCompleted) return;
          try {
            if (await client.isRunningService()) {
              await client.stopService();
            }
          } catch (_) {}
          if (!completer.isCompleted) {
            completer.completeError(const _AlignmentCancelled());
          }
        });
      }

      if (job.isCancelling) {
        dispatchCancelToService();
      } else {
        unawaited(job.cancelSignal.then((_) => dispatchCancelToService()));
      }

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
              if (job.isCancelling) {
                completer.completeError(const _AlignmentCancelled());
                return;
              }
              missedPolls++;
              if (missedPolls >= 2) {
                completer.completeError(
                  _ForegroundAlignmentError(
                    StateError(
                      'Background alignment service stopped unexpectedly.',
                    ),
                  ),
                );
              }
            }
          } catch (e) {
            if (completer.isCompleted) return;
            if (job.isCancelling) {
              completer.completeError(const _AlignmentCancelled());
              return;
            }
            missedPolls++;
            if (missedPolls >= 2) {
              completer.completeError(
                _ForegroundAlignmentError(
                  StateError(
                    'Could not verify background alignment service: $e',
                  ),
                ),
              );
            }
          } finally {
            polling = false;
          }
        });
      }

      await completer.future;
      return (
        fallbackInline: false,
        serviceNotifiedTerminal: serviceNotifiedTerminal,
      );
    } finally {
      watchdog?.cancel();
      cancelStopTimer?.cancel();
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

  static bool _libraryCardStateChanged(StoredBook before, StoredBook after) =>
      before.lastOpenedAt != after.lastOpenedAt ||
      before.lastPlayedAt != after.lastPlayedAt ||
      before.progressUpdatedAt != after.progressUpdatedAt ||
      before.currentGlobalWordIndex != after.currentGlobalWordIndex ||
      before.totalWordCount != after.totalWordCount ||
      before.totalPageCount != after.totalPageCount ||
      before.displayPercent != after.displayPercent;

  /// Records that the user opened [book], updating [StoredBook.lastOpenedAt]
  /// and hydrating cached word-count / global-word fields for the library card
  /// without advancing [StoredBook.progressUpdatedAt] (sync-backup freshness).
  ///
  /// When [persist] is `false`, only in-memory state is updated immediately so
  /// the next `_persistProgress` write (turn, timer, hide, exit, or dispose)
  /// flushes it to disk without starting an extra disk write during `initState`.
  Future<void> markBookOpened(
    StoredBook book, {
    int? wordIndex,
    int? globalWordIndex,
    int? totalWordCount,
    int? totalPageCount,
    DateTime? openedAt,
    int? expectedProgressEpoch,
    bool persist = true,
  }) async {
    StoredBook apply(StoredBook latest) {
      final opened = (openedAt ?? _clock()).toUtc();
      final nextWord =
          wordIndex ??
          latest.currentWordIndex ??
          (latest.currentSegmentIndex == 0 && latest.currentPageInChapter == 0
              ? 0
              : null);
      final computedTotal =
          totalWordCount ??
          latest.totalWordCount ??
          countBookWords(latest.segments);
      final computedGlobal =
          globalWordIndex ??
          latest.currentGlobalWordIndex ??
          (nextWord != null
              ? globalWordIndexFor(
                  latest.segments,
                  segmentIndex: latest.currentSegmentIndex,
                  wordIndex: nextWord,
                )
              : null);
      return latest.copyWith(
        currentWordIndex: nextWord,
        currentGlobalWordIndex: computedGlobal,
        totalWordCount: computedTotal,
        totalPageCount: totalPageCount ?? latest.totalPageCount,
        lastOpenedAt: opened,
      );
    }

    if (!persist) {
      if (_audioOperations.containsKey(book.id)) return;
      if (expectedProgressEpoch != null &&
          expectedProgressEpoch != progressEpochFor(book.id)) {
        return;
      }
      final index = _books.indexWhere((entry) => entry.id == book.id);
      if (index < 0) return;
      final before = _books[index];
      final updated = apply(before);
      _books[index] = updated;
      if (_libraryCardStateChanged(before, updated)) {
        _notifyListenersSafely();
      }
      return;
    }

    await _updateProgressBook(
      book,
      expectedProgressEpoch: expectedProgressEpoch,
      apply,
      notifyMode: _ProgressNotifyMode.onLibraryChange,
    );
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
    DateTime? now,
    int? expectedProgressEpoch,
    int? expectedAudioProgressEpoch,
    bool recordZero = false,
  }) async {
    final book = bookById(bookId);
    if (book == null) return;
    await _updateProgressBook(
      book,
      expectedProgressEpoch: expectedProgressEpoch,
      expectedAudioProgressEpoch: expectedAudioProgressEpoch,
      (latest) {
        final prevAudio = latest.currentAudioSeconds;
        final audioChanged = prevAudio == null
            ? (recordZero || audioSeconds >= 0.001)
            : (audioSeconds - prevAudio).abs() >= 0.001;
        // Preserve null when audio sits untouched at 0:00 on a book that has
        // never recorded an audio position, unless the caller explicitly chose
        // 0:00 (e.g. a user seek to the start).
        final effectiveAudio =
            (!recordZero && prevAudio == null && audioSeconds < 0.001)
            ? null
            : audioSeconds;
        return latest.copyWith(
          currentAudioSeconds: effectiveAudio,
          lastPlayedAt: lastPlayedAt,
          progressUpdatedAt: audioChanged
              ? truncateToUtcMillis(now ?? _clock())
              : latest.progressUpdatedAt,
        );
      },
      notifyMode: notify
          ? _ProgressNotifyMode.alwaysCatalog
          : _ProgressNotifyMode.onLibraryChange,
    );
  }

  Future<void> updateProgress(
    StoredBook book, {
    int? segmentIndex,
    int? pageInChapter,
    int? wordIndex,
    int? globalWordIndex,
    int? totalWordCount,
    int? totalPageCount,
    double? audioSeconds,
    DateTime? lastOpenedAt,
    DateTime? now,
    int? expectedProgressEpoch,
  }) async {
    await _updateProgressBook(
      book,
      expectedProgressEpoch: expectedProgressEpoch,
      (latest) {
        final segmentChanged =
            segmentIndex != null && segmentIndex != latest.currentSegmentIndex;
        final nextSeg = segmentIndex ?? latest.currentSegmentIndex;
        final nextPage = pageInChapter ?? latest.currentPageInChapter;
        final nextWord = (segmentChanged && wordIndex == null)
            ? null
            : (wordIndex ?? latest.currentWordIndex);

        final resolvedTotalWords =
            totalWordCount ??
            latest.totalWordCount ??
            countBookWords(latest.segments);
        final nextEffectiveWord = nextWord ?? 0;
        final hasWordAnchor =
            resolvedTotalWords > 0 &&
            latest.currentWordIndex != null &&
            nextWord != null;
        final textPlaceChanged = hasWordAnchor
            ? (nextSeg != latest.currentSegmentIndex ||
                  nextWord != latest.currentWordIndex)
            : (nextSeg != latest.currentSegmentIndex ||
                  nextPage != latest.currentPageInChapter);

        final prevAudio = latest.currentAudioSeconds;
        double? nextAudio = prevAudio;
        var audioPlaceChanged = false;
        if (audioSeconds != null) {
          if (prevAudio == null) {
            if (audioSeconds >= 0.001) {
              nextAudio = audioSeconds;
              audioPlaceChanged = true;
            }
          } else if ((audioSeconds - prevAudio).abs() >= 0.001) {
            nextAudio = audioSeconds;
            audioPlaceChanged = true;
          }
        }

        final placeChanged = textPlaceChanged || audioPlaceChanged;
        final resolvedGlobalWord =
            globalWordIndex ??
            ((segmentIndex != null ||
                    wordIndex != null ||
                    latest.currentGlobalWordIndex == null)
                ? globalWordIndexFor(
                    latest.segments,
                    segmentIndex: nextSeg,
                    wordIndex: nextEffectiveWord,
                  )
                : latest.currentGlobalWordIndex);

        return latest.copyWith(
          currentSegmentIndex: nextSeg,
          currentPageInChapter: nextPage,
          currentWordIndex: nextWord,
          clearCurrentWordIndex: segmentChanged && wordIndex == null,
          currentGlobalWordIndex: resolvedGlobalWord,
          totalWordCount: resolvedTotalWords,
          totalPageCount: totalPageCount ?? latest.totalPageCount,
          currentAudioSeconds: nextAudio,
          lastOpenedAt: lastOpenedAt?.toUtc() ?? latest.lastOpenedAt,
          progressUpdatedAt: placeChanged
              ? truncateToUtcMillis(now ?? _clock())
              : latest.progressUpdatedAt,
        );
      },
      notifyMode: _ProgressNotifyMode.onLibraryChange,
    );
  }

  /// Applies a progress update immediately to in-memory [_books] when no
  /// exclusive audio/delete/reimport operation owns [book.id], so closing and
  /// immediately reopening a book or rendering the library never observes a
  /// stale place, while serializing disk persistence strictly in FIFO order
  /// through [_bookWrites].
  Future<void> _updateProgressBook(
    StoredBook book,
    StoredBook Function(StoredBook) update, {
    int? expectedProgressEpoch,
    int? expectedAudioProgressEpoch,
    required _ProgressNotifyMode notifyMode,
  }) async {
    bool epochsMatch() =>
        (expectedProgressEpoch == null ||
            expectedProgressEpoch == progressEpochFor(book.id)) &&
        (expectedAudioProgressEpoch == null ||
            expectedAudioProgressEpoch == audioProgressEpochFor(book.id));

    final canApplyOptimistically = !_audioOperations.containsKey(book.id);
    var appliedOptimistically = false;
    if (canApplyOptimistically) {
      if (!epochsMatch()) return;
      final index = _books.indexWhere((entry) => entry.id == book.id);
      if (index < 0) return;
      final before = _books[index];
      final updated = update(before);
      _books[index] = updated;
      appliedOptimistically = true;
      final shouldNotify =
          notifyMode == _ProgressNotifyMode.alwaysCatalog ||
          (notifyMode == _ProgressNotifyMode.onLibraryChange &&
              _libraryCardStateChanged(before, updated));
      if (notifyMode == _ProgressNotifyMode.alwaysCatalog) {
        _catalogRevision++;
      }
      if (shouldNotify) {
        _notifyListenersSafely();
      }
    }

    await _queueBookWrite(book.id, () async {
      if (!epochsMatch()) return;
      final index = _books.indexWhere((entry) => entry.id == book.id);
      if (index < 0) return;
      if (appliedOptimistically) {
        // Save the live `_books[index]` rather than a pre-await snapshot so
        // metadata committed concurrently by `_updateBook` (e.g. alignmentPath)
        // is never overwritten with a stale copy on disk.
        await storage.save(_books[index]);
        return;
      }
      final before = _books[index];
      final updated = update(before);
      await storage.save(updated);
      final currentIndex = _books.indexWhere((entry) => entry.id == book.id);
      if (currentIndex >= 0) {
        final live = _books[currentIndex];
        // If an exclusive audio operation ended during `storage.save(updated)`
        // and a newer optimistic progress update already mutated `_books`, keep
        // `live` rather than re-applying older values over it.
        final committed = identical(live, before) ? updated : live;
        _books[currentIndex] = committed;
        final shouldNotify =
            notifyMode == _ProgressNotifyMode.alwaysCatalog ||
            (notifyMode == _ProgressNotifyMode.onLibraryChange &&
                _libraryCardStateChanged(before, committed));
        if (notifyMode == _ProgressNotifyMode.alwaysCatalog) {
          _catalogRevision++;
        }
        if (shouldNotify) {
          _notifyListenersSafely();
        }
      }
    });
  }

  Future<StoredBook> _updateBook(
    StoredBook book,
    StoredBook Function(StoredBook) update, {
    bool notify = true,
    bool alignmentChanged = false,
    bool skipSaveIfIdentical = false,
    VoidCallback? onCommitted,
  }) => _queueBookWrite(book.id, () async {
    final index = _books.indexWhere((entry) => entry.id == book.id);
    if (index < 0) return book;
    final previous = _books[index];
    final updated = update(previous);
    if (!skipSaveIfIdentical || !identical(updated, previous)) {
      await storage.save(updated);
    }
    if (alignmentChanged) _bumpSyncRevision(book.id);
    onCommitted?.call();
    final currentIndex = _books.indexWhere((entry) => entry.id == book.id);
    var committed = updated;
    if (currentIndex >= 0) {
      final live = _books[currentIndex];
      // Preserve any optimistic progress fields written while `storage.save`
      // was awaited by re-applying this metadata update on top of `live`.
      committed = identical(live, previous) ? updated : update(live);
      _books[currentIndex] = committed;
      if (notify) _catalogRevision++;
      if (alignmentChanged) _alignmentRevision++;
    }
    if (notify && !_disposed) _notifyListenersSafely();
    return committed;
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
          (latest) {
            final hadWordMetrics =
                latest.totalWordCount != null ||
                latest.currentGlobalWordIndex != null;
            final nextSeg = imported.segments.isEmpty
                ? 0
                : latest.currentSegmentIndex.clamp(
                    0,
                    imported.segments.length - 1,
                  );
            final nextTotalWords = hadWordMetrics
                ? countBookWords(imported.segments)
                : null;
            final nextGlobalWord = hadWordMetrics
                ? globalWordIndexFor(
                    imported.segments,
                    segmentIndex: nextSeg,
                    wordIndex: latest.currentWordIndex ?? 0,
                  )
                : null;
            return StoredBook(
              id: latest.id,
              title: imported.title,
              author: imported.author,
              segments: imported.segments,
              coverPath: coverPath,
              audioPath: latest.audioPath,
              audioOriginalFileName: latest.audioOriginalFileName,
              alignmentPath: textChanged ? null : latest.alignmentPath,
              addedAt: latest.addedAt,
              currentSegmentIndex: nextSeg,
              currentPageInChapter: latest.currentPageInChapter,
              currentWordIndex: latest.currentWordIndex,
              currentGlobalWordIndex: nextGlobalWord,
              totalWordCount: nextTotalWords,
              totalPageCount: latest.totalPageCount,
              currentAudioSeconds: latest.currentAudioSeconds,
              lastPlayedAt: latest.lastPlayedAt,
              lastOpenedAt: latest.lastOpenedAt,
              progressUpdatedAt: latest.progressUpdatedAt,
            );
          },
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
      _bumpSyncRevision(current.id);
      _catalogRevision++;
      if (!_disposed) notifyListeners();
    }),
  );

  @override
  void dispose() {
    _disposed = true;
    unawaited(_alignmentOutcomesController.close());
    unawaited(_backupNotices.close());
    super.dispose();
  }
}

enum _ProgressNotifyMode { onLibraryChange, alwaysCatalog }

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
