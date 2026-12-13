import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../annotations/annotation_exchange.dart';
import '../annotations/annotation_store.dart';
import '../persistence/json_file.dart';
import '../persistence/library_storage.dart';
import '../persistence/reading_progress.dart';
import '../whisper/transcription_model.dart';
import '../whisper/whisper_config.dart';
import '../whisper/whisper_transcriber.dart';
import 'aligner.dart';
import 'alignment_types.dart';
import 'sync_backup.dart';
import 'transcript_cache.dart';

class AlignStage {
  final String label;
  final double? fraction;
  const AlignStage(this.label, {this.fraction});
}

/// Thrown when a sync backup cannot be exported or imported because the
/// attached audiobook's duration is not known yet. The reader offers Retry
/// (brief 40 C13).
class AudioDurationUnavailableException implements FormatException {
  const AudioDurationUnavailableException();

  @override
  String get message =>
      'Audiobook duration is not available yet. Try again in a moment.';

  @override
  int? get offset => null;

  @override
  dynamic get source => null;

  @override
  String toString() => message;
}

/// Thrown when a sync backup's audio matches this book, alignment could not be
/// restored because the book text edition differs, and any bundled annotations
/// were still merged (or attempted).
class SyncBackupPartialImportException implements FormatException {
  final String alignmentError;
  final AnnotationImportSummary? annotationSummary;
  final String? annotationError;

  const SyncBackupPartialImportException({
    required this.alignmentError,
    this.annotationSummary,
    this.annotationError,
  });

  @override
  String get message {
    final lines = <String>[alignmentError];
    if (annotationError != null && annotationError!.isNotEmpty) {
      lines.add('Highlights and notes could not be saved. $annotationError');
    } else if (annotationSummary != null) {
      lines.add(annotationSummary!.message);
    }
    return lines.join('\n');
  }

  @override
  int? get offset => null;

  @override
  dynamic get source => null;

  @override
  String toString() => message;
}

/// Orchestrator: download model → transcribe audio → run aligner → write
/// alignment.json next to the book. Mirrors `AlignmentService.swift`'s
/// surface from the Apple build.
/// What [AlignmentService.restoreLibrarySync] did.
class LibrarySyncRestore {
  const LibrarySyncRestore.applied(this.alignmentPath, {this.cacheWritten = false})
    : kind = LibrarySyncRestoreKind.applied,
      message = null,
      audioVerified = true;

  const LibrarySyncRestore.keptLocal({this.cacheWritten = false})
    : kind = LibrarySyncRestoreKind.keptLocal,
      alignmentPath = null,
      message = "kept this device's sync",
      audioVerified = true;

  const LibrarySyncRestore.waiting(this.message)
    : kind = LibrarySyncRestoreKind.waiting,
      alignmentPath = null,
      cacheWritten = false,
      audioVerified = false;

  const LibrarySyncRestore.failed(this.message, {this.audioVerified = false})
    : kind = LibrarySyncRestoreKind.failed,
      alignmentPath = null,
      cacheWritten = false;

  final LibrarySyncRestoreKind kind;
  final String? alignmentPath;
  final bool cacheWritten;
  final String? message;
  final bool audioVerified;
}

enum LibrarySyncRestoreKind { applied, keptLocal, waiting, failed }

class AlignmentService {
  final LibraryStorage storage;
  final Aligner aligner;
  final TranscriptCache transcriptCache;
  WhisperTranscriber? _transcriber;
  final WhisperTranscriber Function()? _transcriberFactory;
  final Future<Directory> Function()? _modelDirectoryProvider;

  AlignmentService({
    required this.storage,
    WhisperTranscriber? transcriber,
    Aligner? aligner,
    WhisperTranscriber Function()? transcriberFactory,
    this.transcriptCache = const TranscriptCache(),
    @visibleForTesting Future<Directory> Function()? modelDirectoryProvider,
  }) : aligner = aligner ?? const Aligner(),
       _transcriber = transcriber,
       _transcriberFactory = transcriberFactory,
       _modelDirectoryProvider = modelDirectoryProvider;

  /// Lazily build the transcriber so the FFmpeg + ffi plugins don't load
  /// in tests / on screens that never trigger alignment.
  WhisperTranscriber get transcriber {
    final existing = _transcriber;
    if (existing != null) return existing;
    final created = (_transcriberFactory ?? WhisperTranscriber.new)();
    _transcriber = created;
    return created;
  }

  /// Whether aligning [book] with [model] would download the model first.
  /// False when the model is on disk, when a cached transcript of this
  /// audiobook serves the alignment, or when the audio file is missing (the
  /// alignment then fails before any download). The audio is hashed only
  /// when the transcript cache holds a transcript at all (brief 40 C8).
  Future<bool> needsModelDownload(
    StoredBook book,
    TranscriptionModel model,
  ) async {
    final modelOnDisk = await WhisperTranscriber.isModelCachedOnDisk(
      model,
      applicationSupportDirectoryProvider: _modelDirectoryProvider,
    );
    if (modelOnDisk) return false;
    final audioPath = book.audioPath;
    if (audioPath == null) return false;
    final audioFile = File(audioPath);
    if (!await audioFile.exists()) return false;
    final cacheDir = await transcriptCache.resolveDirectory();
    final hasTranscripts =
        await cacheDir.exists() &&
        await cacheDir.list().any((entry) => entry.path.endsWith('.json'));
    if (!hasTranscripts) return true;
    // Hashing a whole audiobook takes seconds: keep it off the UI isolate.
    final path = audioFile.path;
    final hash = await Isolate.run(() => audioSha256(File(path)));
    final cached = await transcriptCache.read(
      hash,
      modelIdentifier: model.modelIdentifier,
    );
    return cached == null;
  }

  /// Disposes the worker pool. Next [alignBook] respawns it, picking up
  /// any [WhisperConfig.forHost] change since the previous run.
  Future<void> resetTranscriberPool() async {
    final existing = _transcriber;
    if (existing == null) return;
    await existing.resetPool();
  }

  Stream<AlignStage> alignBook(
    StoredBook book, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    void Function()? onAlignmentCommitted,
  }) {
    final cancelCompleter = Completer<void>();
    final finished = Completer<void>();
    late final StreamController<AlignStage> controller;

    void emit(AlignStage stage) {
      if (!cancelCompleter.isCompleted && !controller.isClosed) {
        controller.add(stage);
      }
    }

    Future<bool> consumeStream<T>(
      Stream<T> stream,
      void Function(T value) onData,
    ) async {
      if (cancelCompleter.isCompleted) return false;
      final done = Completer<void>();
      late final StreamSubscription<T> sub;
      sub = stream.listen(
        (value) {
          if (!cancelCompleter.isCompleted) onData(value);
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!done.isCompleted) done.completeError(error, stackTrace);
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );

      var cancelled = false;
      Future<void>? cancelDrain;
      unawaited(
        cancelCompleter.future.then((_) {
          if (done.isCompleted) return;
          cancelled = true;
          cancelDrain = sub.cancel().catchError((Object _) {});
          if (!done.isCompleted) done.complete();
        }),
      );

      try {
        await done.future;
      } finally {
        if (cancelDrain != null) {
          await cancelDrain;
        }
      }
      return !cancelled && !cancelCompleter.isCompleted;
    }

    Future<void> run() async {
      try {
        if (book.audioPath == null) {
          throw StateError('Book ${book.id} has no audio attached');
        }
        final audioFile = File(book.audioPath!);
        if (!audioFile.existsSync()) {
          throw StateError('Audio file missing on disk: ${book.audioPath}');
        }
        if (cancelCompleter.isCompleted) return;

        // Transcript cache, keyed by sha256(audio) + model. Same audiobook
        // attached to a different book record, or re-aligned after replacing
        // the EPUB, skips the multi-minute Whisper pass for that model.
        emit(const AlignStage('Hashing audio…', fraction: 0.02));
        final audioHash = await audioSha256(audioFile);
        if (cancelCompleter.isCompleted) return;

        final modelId = model.modelIdentifier;
        List<AudioWord> audioWords = const [];
        final cached = await transcriptCache.read(
          audioHash,
          modelIdentifier: modelId,
        );
        if (cancelCompleter.isCompleted) return;

        if (cached != null) {
          audioWords = cached.words;
          emit(
            AlignStage(
              'Loaded cached transcript (${audioWords.length} words).',
              fraction: 0.95,
            ),
          );
        } else {
          final downloaded = await consumeStream(
            transcriber.downloadModel(model: model),
            (p) => emit(AlignStage(p.label, fraction: p.fraction)),
          );
          if (!downloaded) return;

          // Chunked transcribe is required, not optional: whisper loads the
          // chunk's WAV into a float buffer (4 B × 16 kHz × duration), so a
          // 25-hour audiobook would need ~5.7 GB if done in one pass. JIT
          // slicing keeps the working set to one chunk (~115 MB) and emits a
          // real `i / N` fraction the UI can render.
          final transcribed = await consumeStream(
            transcriber.transcribeChunked(
              audioFile,
              model: model,
              performance: performance,
            ),
            (p) {
              if (p.words != null) {
                audioWords = p.words!;
              }
              emit(AlignStage(p.label, fraction: p.fraction));
            },
          );
          if (!transcribed) return;

          // Write best-effort. A cache write failure shouldn't fail the align.
          final transcript = AudioTranscript(
            modelIdentifier: modelId,
            words: audioWords,
          );
          if (transcript.isUsable) {
            try {
              await transcriptCache.write(audioHash, transcript);
            } catch (_) {}
          }
          if (cancelCompleter.isCompleted) return;
        }

        emit(const AlignStage('Aligning transcript to ebook…', fraction: 0.98));
        final map = aligner.align(
          audio: audioWords,
          segments: book.segments,
          transcriptModelIdentifier: cached?.modelIdentifier ?? modelId,
        );
        if (cancelCompleter.isCompleted) return;

        await storage.writeAlignment(book, map);
        onAlignmentCommitted?.call();
        emit(
          AlignStage(
            'Done — ${map.words.length} word anchors, '
            '${map.sentences.length} sentence anchors.',
            fraction: 1.0,
          ),
        );
      } catch (error, stackTrace) {
        if (!cancelCompleter.isCompleted && !controller.isClosed) {
          controller.addError(error, stackTrace);
        }
      } finally {
        if (!finished.isCompleted) {
          finished.complete();
        }
        if (!controller.isClosed) {
          unawaited(controller.close());
        }
      }
    }

    controller = StreamController<AlignStage>(
      onListen: () {
        unawaited(run());
      },
      onCancel: () {
        if (!cancelCompleter.isCompleted) {
          cancelCompleter.complete();
        }
        return finished.future;
      },
    );
    return controller.stream;
  }

  /// Builds the portable [SyncBackupProgress] payload for [book], or returns
  /// `null` when the book has no text words or no recorded reading/listening
  /// progress timestamp.
  ///
  /// Never fabricates a timestamp from `lastOpenedAt` or `DateTime.now()`.
  static SyncBackupProgress? buildSyncBackupProgress(
    StoredBook book, {
    DateTime Function()? clock,
  }) {
    final rawStamp =
        book.progressUpdatedAt ??
        (book.hasLegacyProgress ? book.lastPlayedAt : null);
    if (rawStamp == null) return null;

    final totalWords = book.totalWordCount ?? countBookWords(book.segments);
    if (totalWords <= 0) return null;

    final rawWord =
        book.currentGlobalWordIndex ??
        globalWordIndexFor(
          book.segments,
          segmentIndex: book.currentSegmentIndex,
          wordIndex: book.currentWordIndex ?? 0,
        );
    final clampedWord = rawWord.clamp(0, totalWords);
    final percent = computeReadingPercent(
      globalWordIndex: clampedWord,
      totalWordCount: totalWords,
    );
    if (percent == null) return null;

    final rawAudio = book.currentAudioSeconds;
    final audioSeconds =
        (rawAudio != null && rawAudio.isFinite && rawAudio >= 0)
        ? rawAudio
        : null;
    final updatedAt = truncateToUtcMillis(rawStamp);
    return SyncBackupProgress(
      wordIndex: clampedWord,
      audioSeconds: audioSeconds,
      percent: percent,
      updatedAt: updatedAt,
    );
  }

  Future<void> exportSyncBackup(
    StoredBook book,
    File destination, {
    required String appVersion,
    required double durationSeconds,
    SyncBackupProgress? progress,
    bool includeBookProgress = true,
    List<SharedAnnotation>? annotations,
    // Only the library export, which has no loaded player, may write 0 (the
    // format's "unknown"). The reader exports a measured duration.
    bool allowUnknownDuration = false,
  }) async {
    final unknownAllowed = allowUnknownDuration && durationSeconds == 0;
    if (!unknownAllowed &&
        (!durationSeconds.isFinite || durationSeconds <= 0)) {
      throw const AudioDurationUnavailableException();
    }
    final alignmentPath = book.alignmentPath;
    if (alignmentPath == null || !await File(alignmentPath).exists()) {
      throw const FormatException('Sync this book before exporting a backup.');
    }
    final audio = await _attachedAudio(book);
    final cacheDir = await transcriptCache.resolveDirectory();
    final effectiveProgress =
        progress ?? (includeBookProgress ? buildSyncBackupProgress(book) : null);
    final effectiveAnnotations =
        annotations ??
        SharedAnnotationFile.exportItems(
          await AnnotationStore.readForBookBestEffort(storage, book.id),
          book.segments,
        );
    await _exportSyncBackupInIsolate(
      audioPath: audio.path,
      alignmentPath: alignmentPath,
      destinationPath: destination.path,
      cacheDirPath: cacheDir.path,
      platform: Platform.operatingSystem,
      appVersion: appVersion,
      durationSeconds: durationSeconds,
      originalFileName:
          book.audioOriginalFileName ?? audio.uri.pathSegments.last,
      title: book.title,
      author: book.author,
      segments: book.segments,
      progress: effectiveProgress,
      annotations: effectiveAnnotations,
    );
  }

  static Future<void> _exportSyncBackupInIsolate({
    required String audioPath,
    required String alignmentPath,
    required String destinationPath,
    required String cacheDirPath,
    required String platform,
    required String appVersion,
    required double durationSeconds,
    required String originalFileName,
    required String title,
    required String author,
    required List<TextSegment> segments,
    required SyncBackupProgress? progress,
    required List<SharedAnnotation> annotations,
  }) => Isolate.run(() async {
    final audioFile = File(audioPath);
    final hash = await audioSha256(audioFile);
    // Audio converted from another format carries the original's digest,
    // as Swift's `SyncBackup.make` writes it (FORMAT.md section 1).
    final backupHash = await convertedOriginalDigest(audioFile, hash) ?? hash;
    final chapters = await AudioChaptersMetadata.readNextTo(audioFile);
    final Object? rawAlignment;
    try {
      rawAlignment = await readJsonFile(File(alignmentPath));
    } on FormatException {
      throw const FormatException('Stored alignment data is invalid.');
    } on StateError {
      throw const FormatException('Stored alignment data is invalid.');
    }
    if (rawAlignment is! Map<String, dynamic>) {
      throw const FormatException('Stored alignment data is invalid.');
    }
    final alignmentModel = rawAlignment['modelIdentifier'];
    final transcript = await TranscriptCache.readForExportFromDirectory(
      Directory(cacheDirPath),
      hash,
      preferredModel: alignmentModel is String ? alignmentModel : null,
    );
    final bookHash = bookWordListSha256(segments);
    await SyncBackup(
      createdAt: DateTime.now().toUtc(),
      app: (platform: platform, version: appVersion),
      audio: (
        sha256: backupHash,
        durationSeconds: durationSeconds,
        originalFileName: originalFileName,
      ),
      partsSha256: chapters.partsSha256,
      transcript: transcript,
      alignment: rawAlignment,
      book: (title: title, author: author, wordListSha256: bookHash),
      progress: progress,
      annotations: annotations.isEmpty
          ? null
          : SharedAnnotationList(annotations),
    ).writeToFile(File(destinationPath));
  });

  Future<
    ({
      AlignmentMap? map,
      String? path,
      bool transcriptCacheFailed,
      SyncBackupProgress? progress,
      bool matchesBook,
      double audioDurationSeconds,
      SharedAnnotationList? annotations,
      String? alignmentError,
    })
  >
  importSyncBackup(
    StoredBook book,
    File source, {
    double? attachedDurationSeconds,
  }) async {
    final audio = await _attachedAudio(book);
    final cacheDir = await transcriptCache.resolveDirectory();
    final bookDir = await storage.bookDir(book.id);
    return _importSyncBackupInIsolate(
      sourcePath: source.path,
      audioPath: audio.path,
      cacheDirPath: cacheDir.path,
      alignmentPath: '${bookDir.path}/alignment.json',
      segments: book.segments,
      localAligner: aligner,
      attachedDurationSeconds: attachedDurationSeconds,
    );
  }

  static Future<
    ({
      AlignmentMap? map,
      String? path,
      bool transcriptCacheFailed,
      SyncBackupProgress? progress,
      bool matchesBook,
      double audioDurationSeconds,
      SharedAnnotationList? annotations,
      String? alignmentError,
    })
  >
  _importSyncBackupInIsolate({
    required String sourcePath,
    required String audioPath,
    required String cacheDirPath,
    required String alignmentPath,
    required List<TextSegment> segments,
    required Aligner localAligner,
    required double? attachedDurationSeconds,
  }) => Isolate.run(() async {
    final backup = await SyncBackup.readFromFile(File(sourcePath));
    final audioFile = File(audioPath);
    final hash = await verifyBackupAudio(
      backup,
      audioFile,
      attachedDurationSeconds: attachedDurationSeconds,
    );

    final transcript = backup.transcript;
    final matchesBook =
        bookWordListSha256(segments) == backup.book.wordListSha256;
    final AlignmentMap map;
    final Map<String, dynamic> json;
    final saved = matchesBook ? backup.validatedAlignment(segments) : null;
    if (saved != null) {
      map = saved;
      json = backup.alignment;
    } else {
      if (transcript == null || !transcript.isUsable) {
        final message = matchesBook
            ? 'This sync backup contains invalid alignment data for this book.'
            : 'The book text differs and this sync backup has no usable transcript.';
        if (!matchesBook && backup.annotations != null) {
          return (
            map: null,
            path: null,
            transcriptCacheFailed: false,
            progress: null,
            matchesBook: false,
            audioDurationSeconds: backup.audio.durationSeconds,
            annotations: backup.annotations,
            alignmentError: message,
          );
        }
        throw FormatException(message);
      }
      final rebuilt = localAligner.align(
        audio: transcript.words,
        segments: segments,
        transcriptModelIdentifier: transcript.modelIdentifier,
      );
      if (rebuilt.words.isEmpty) {
        const message =
            'This sync backup’s transcript could not be aligned to the book text.';
        if (!matchesBook && backup.annotations != null) {
          return (
            map: null,
            path: null,
            transcriptCacheFailed: false,
            progress: null,
            matchesBook: false,
            audioDurationSeconds: backup.audio.durationSeconds,
            annotations: backup.annotations,
            alignmentError: message,
          );
        }
        throw const FormatException(message);
      }
      map = rebuilt;
      json = rebuilt.toJson();
    }

    var transcriptCacheFailed = false;
    if (transcript != null && transcript.isUsable) {
      try {
        await TranscriptCache.writeToDirectory(
          Directory(cacheDirPath),
          hash,
          transcript,
        );
      } on FileSystemException {
        transcriptCacheFailed = true;
      }
    }
    await writeJsonFileAtomically(File(alignmentPath), json);
    return (
      map: map,
      path: alignmentPath,
      transcriptCacheFailed: transcriptCacheFailed,
      progress: backup.progress,
      matchesBook: matchesBook,
      audioDurationSeconds: backup.audio.durationSeconds,
      annotations: backup.annotations,
      alignmentError: null,
    );
  });

  /// A library backup's sync data for [book] (FORMAT.md section 7, S1 to
  /// S3): checks the attached audio through [verifyBackupAudio]; with
  /// [keepLocalAlignment] the local alignment stays and only an absent
  /// transcript cache entry is written; otherwise the backup's alignment (or
  /// one rebuilt from its transcript) is published like an imported sync
  /// backup. Never throws for a backup that does not fit: it says why.
  Future<LibrarySyncRestore> restoreLibrarySync(
    StoredBook book,
    File source, {
    required bool keepLocalAlignment,
    double? attachedDurationSeconds,
  }) async {
    final path = book.audioPath;
    if (path == null || !await File(path).exists()) {
      return const LibrarySyncRestore.waiting('Attach the audiobook first.');
    }
    final cacheDir = await transcriptCache.resolveDirectory();
    final bookDir = await storage.bookDir(book.id);
    final segments = book.segments;
    final localAligner = aligner;
    final alignmentPath = '${bookDir.path}/alignment.json';
    final cachePath = cacheDir.path;
    return Isolate.run(() async {
      final SyncBackup backup;
      try {
        backup = await SyncBackup.readFromFile(source);
      } on FormatException catch (e) {
        return LibrarySyncRestore.failed(e.message);
      }
      final String hash;
      try {
        hash = await verifyBackupAudio(
          backup,
          File(path),
          attachedDurationSeconds: attachedDurationSeconds,
        );
      } on FormatException {
        return const LibrarySyncRestore.waiting(
          'waiting for the matching audio',
        );
      }
      final transcript = backup.transcript;
      Future<bool> writeCacheIfAbsent() async {
        if (transcript == null || !transcript.isUsable) return false;
        final cache = Directory(cachePath);
        if (await TranscriptCache.hasEntryInDirectory(
          cache,
          hash,
          transcript.modelIdentifier,
        )) {
          return false;
        }
        try {
          await TranscriptCache.writeToDirectory(cache, hash, transcript);
          return true;
        } on FileSystemException {
          return false;
        }
      }

      if (keepLocalAlignment) {
        return LibrarySyncRestore.keptLocal(
          cacheWritten: await writeCacheIfAbsent(),
        );
      }
      final matchesBook =
          bookWordListSha256(segments) == backup.book.wordListSha256;
      final saved = matchesBook ? backup.validatedAlignment(segments) : null;
      final Map<String, dynamic> json;
      if (saved != null) {
        json = backup.alignment;
      } else {
        if (transcript == null || !transcript.isUsable) {
          return const LibrarySyncRestore.failed(
            'its read-along data does not fit this book',
            audioVerified: true,
          );
        }
        final rebuilt = localAligner.align(
          audio: transcript.words,
          segments: segments,
          transcriptModelIdentifier: transcript.modelIdentifier,
        );
        if (rebuilt.words.isEmpty) {
          return const LibrarySyncRestore.failed(
            'its read-along data does not fit this book',
            audioVerified: true,
          );
        }
        json = rebuilt.toJson();
      }
      final cacheWritten = await writeCacheIfAbsent();
      await writeJsonFileAtomically(File(alignmentPath), json);
      return LibrarySyncRestore.applied(alignmentPath, cacheWritten: cacheWritten);
    });
  }

  /// The digest of [audioFile] after checking that [backup] belongs to it:
  /// the same digest, the converted-source sidecar's original digest (as
  /// Swift's `ConvertedAudiobookSource.originalDigest`), or the same
  /// ordered parts. Throws [FormatException] when it belongs to other audio.
  static Future<String> verifyBackupAudio(
    SyncBackup backup,
    File audioFile, {
    double? attachedDurationSeconds,
  }) => verifyRecordingDigest(
    audioFile,
    expectedSha256: backup.audio.sha256,
    backupDurationSeconds: backup.audio.durationSeconds,
    partsSha256: backup.partsSha256,
    attachedDurationSeconds: attachedDurationSeconds,
  );

  /// The digest of [audioFile] after checking that it matches the recording
  /// named by [expectedSha256] (and optional [partsSha256]): direct SHA-256,
  /// `audio-source.json` converted-source original digest, or ordered parts.
  /// Throws [FormatException] when it belongs to other audio.
  static Future<String> verifyRecordingDigest(
    File audioFile, {
    required String expectedSha256,
    required double backupDurationSeconds,
    List<String>? partsSha256,
    double? attachedDurationSeconds,
  }) async {
    final hash = await audioSha256(audioFile);
    if (hash != expectedSha256 && partsSha256 == null) {
      final original = await convertedOriginalDigest(audioFile, hash);
      if (original == expectedSha256) {
        // Both digests are bound by the sidecar. Older backups can lack a
        // measured duration; a known one must agree with a known local one.
        final known = backupDurationSeconds;
        final local = attachedDurationSeconds;
        if (known > 0 &&
            local != null &&
            local.isFinite &&
            local > 0 &&
            (local - known).abs() >= 1.0) {
          throw const FormatException(
            'This sync backup belongs to a different audiobook file.',
          );
        }
        return hash;
      }
    }
    if (hash != expectedSha256) {
      final chapters = await AudioChaptersMetadata.readNextTo(audioFile);
      final localParts = chapters.partsSha256;
      final backupParts = partsSha256;
      final backupHasKnownDuration =
          backupDurationSeconds.isFinite && backupDurationSeconds > 0;
      if (chapters.isLegacyMultipart &&
          backupParts != null &&
          backupParts.length == chapters.chapterCount &&
          backupHasKnownDuration) {
        throw const FormatException(
          'This audiobook was joined from several files before backups '
          'could recognise it. Attach the parts again, then import the '
          'backup.',
        );
      }
      final sameParts =
          localParts != null &&
          backupParts != null &&
          _sameOrderedHashes(localParts, backupParts);
      if (!sameParts) {
        throw const FormatException(
          'This sync backup belongs to a different audiobook file.',
        );
      }
      if (attachedDurationSeconds == null ||
          !attachedDurationSeconds.isFinite ||
          attachedDurationSeconds <= 0) {
        throw const AudioDurationUnavailableException();
      }
      if (!backupHasKnownDuration ||
          (attachedDurationSeconds - backupDurationSeconds).abs() >= 1.0) {
        throw const FormatException(
          'This sync backup belongs to a different audiobook file.',
        );
      }
    }
    return hash;
  }

  /// The original digest named by `audio-source.json` beside [audioFile]
  /// when its converted digest is [digest], else null.
  static Future<String?> convertedOriginalDigest(
    File audioFile,
    String digest,
  ) async {
    final sidecar = File('${audioFile.parent.path}/audio-source.json');
    try {
      if (!await sidecar.exists()) return null;
      final decoded = await readJsonFile(sidecar);
      if (decoded is! Map<String, dynamic>) return null;
      final source = decoded['sourceSHA256'];
      final converted = decoded['convertedSHA256'];
      if (converted != digest || source is! String || !isSha256(source)) {
        return null;
      }
      return source;
    } catch (_) {
      return null;
    }
  }

  static bool _sameOrderedHashes(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  Future<File> _attachedAudio(StoredBook book) async {
    final path = book.audioPath;
    if (path == null || !await File(path).exists()) {
      throw const FormatException(
        'Attach the audiobook file for this book first.',
      );
    }
    return File(path);
  }

  /// Audio time the narrator says the given paragraph word.
  ///
  /// Picks the two anchors that bracket the target in global book order, then
  /// linearly interpolates an audio-word index between them and reads the
  /// corresponding entry out of `audioWordStarts`. This works across segment
  /// boundaries — paragraphs with zero anchors of their own still resolve, as
  /// long as some anchor exists before and another after them in the book.
  /// One-sided extrapolation kicks in at the very head and tail.
  ///
  /// The old behavior (return the nearest in-segment anchor's startSeconds)
  /// often started playback several words late, because the nearest anchor
  /// sat somewhere in the middle of the paragraph rather than at its start.
  static double? seekTimeForParagraph(
    AlignmentMap map, {
    required List<TextSegment> segments,
    required String segmentId,
    int wordIndex = 0,
  }) {
    if (map.words.isEmpty) return null;

    // Build (segmentId -> [order index, cumulative word offset]) once. Word
    // counts use the same whitespace tokenization the aligner does so the
    // wordIndex on a WordAnchor lines up with this table.
    final segOrder = <String, int>{};
    final segCumStart = <String, int>{};
    var cumulative = 0;
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      segOrder[seg.id] = i;
      segCumStart[seg.id] = cumulative;
      cumulative += tokenizeWords(seg.text).length;
    }
    if (!segOrder.containsKey(segmentId)) return null;
    final targetGlobal = (segCumStart[segmentId] ?? 0) + wordIndex;

    // Sort anchors by global book position. Skip anchors whose segmentId
    // isn't in the current spine (defensive — a re-import that dropped
    // some segments shouldn't crash playback).
    int? globalOf(WordAnchor a) {
      final base = segCumStart[a.segmentId];
      if (base == null) return null;
      return base + a.wordIndex;
    }

    final ordered =
        map.words.where((a) => segOrder.containsKey(a.segmentId)).toList()
          ..sort((a, b) => globalOf(a)!.compareTo(globalOf(b)!));
    if (ordered.isEmpty) return null;

    double timeForAudioIndex(int idx) {
      if (idx < 0) return map.audioWordStarts.first;
      if (idx >= map.audioWordStarts.length) {
        return map.audioWordStarts.last;
      }
      return map.audioWordStarts[idx];
    }

    bool hasAudioIndex(WordAnchor anchor) =>
        anchor.audioIndex >= 0 &&
        anchor.audioIndex < map.audioWordStarts.length;

    double anchorTime(WordAnchor anchor) => hasAudioIndex(anchor)
        ? timeForAudioIndex(anchor.audioIndex)
        : anchor.startSeconds;

    // Find the rightmost anchor with globalIdx <= target (prev), and the
    // leftmost with globalIdx >= target (next). Linear scan — even 10k
    // anchors is microseconds per tap.
    WordAnchor? prev;
    WordAnchor? next;
    for (final a in ordered) {
      final g = globalOf(a)!;
      if (g <= targetGlobal) prev = a;
      if (g >= targetGlobal) {
        next = a;
        break;
      }
    }

    // Exact match on the prev anchor: skip the interpolation math.
    if (prev != null && globalOf(prev)! == targetGlobal) {
      return anchorTime(prev);
    }

    // Bracketed by two distinct anchors → interpolate in audio-index space.
    if (prev != null && next != null && prev != next) {
      final bookSpan = globalOf(next)! - globalOf(prev)!;
      if (bookSpan > 0) {
        final fraction = (targetGlobal - globalOf(prev)!) / bookSpan;
        if (!hasAudioIndex(prev) || !hasAudioIndex(next)) {
          return prev.startSeconds +
              fraction * (next.startSeconds - prev.startSeconds);
        }
        final audioSpan = next.audioIndex - prev.audioIndex;
        final audioIdx = (prev.audioIndex + fraction * audioSpan).round();
        return timeForAudioIndex(audioIdx);
      }
    }

    // One-sided — extrapolate from the nearest anchor + an estimated rate
    // taken from its closest neighbor in `ordered`. Falls back to the
    // anchor's own time if a rate can't be computed.
    final anchor = prev ?? next!;
    final anchorPos = ordered.indexOf(anchor);
    final neighborPos = prev != null ? anchorPos - 1 : anchorPos + 1;
    if (neighborPos >= 0 && neighborPos < ordered.length) {
      final neighbor = ordered[neighborPos];
      final bookSpan = (globalOf(anchor)! - globalOf(neighbor)!).abs();
      if (bookSpan > 0 && hasAudioIndex(anchor) && hasAudioIndex(neighbor)) {
        final audioSpan = (anchor.audioIndex - neighbor.audioIndex).abs();
        final rate = audioSpan / bookSpan;
        final delta = targetGlobal - globalOf(anchor)!;
        final audioIdx = (anchor.audioIndex + delta * rate).round();
        return timeForAudioIndex(audioIdx);
      }
    }
    return anchorTime(anchor);
  }

  /// Audio start time for a book with no saved audio position
  /// (`currentAudioSeconds == null`, not an explicit `0.0`) whose saved text
  /// place is past the start of the book. Uses the exact word's anchor or the
  /// nearest earlier aligned word in the SAME chapter, and only when [map]
  /// covers the target word (never interpolating across chapters or clamping
  /// past a partial map's aligned frontier). Returns null otherwise (0:00).
  static double? initialAudioSecondsForWord(
    StoredBook book,
    AlignmentMap map,
  ) {
    if (book.currentAudioSeconds != null) return null;
    if (book.segments.isEmpty || map.words.isEmpty) return null;
    final offsets = bookWordOffsets(book.segments);
    final total = offsets.last;
    if (total <= 0) return null;
    final globalWord =
        book.currentGlobalWordIndex ??
        globalWordIndexFor(
          book.segments,
          segmentIndex: book.currentSegmentIndex,
          wordIndex: book.currentWordIndex ?? 0,
          wordOffsets: offsets,
        );
    if (globalWord <= 0) return null;
    final pos = segmentPositionForGlobalWord(
      book.segments,
      globalWord.clamp(0, total),
      wordOffsets: offsets,
    );
    final segmentId = book.segments[pos.segmentIndex].id;
    final targetWord = pos.wordIndex;
    final targetGlobal = offsets[pos.segmentIndex] + targetWord;

    final segStarts = <String, int>{
      for (var i = 0; i < book.segments.length; i++)
        book.segments[i].id: offsets[i],
    };

    int? maxAlignedGlobal;
    WordAnchor? bestInChapter;
    for (final anchor in map.words) {
      final segStart = segStarts[anchor.segmentId];
      if (segStart == null) continue;
      final anchorGlobal = segStart + anchor.wordIndex;
      if (maxAlignedGlobal == null || anchorGlobal > maxAlignedGlobal) {
        maxAlignedGlobal = anchorGlobal;
      }
      if (anchor.segmentId == segmentId &&
          anchor.wordIndex <= targetWord &&
          (bestInChapter == null ||
              anchor.wordIndex > bestInChapter.wordIndex)) {
        bestInChapter = anchor;
      }
    }
    if (maxAlignedGlobal == null ||
        targetGlobal > maxAlignedGlobal ||
        bestInChapter == null) {
      return null;
    }

    final t =
        (bestInChapter.audioIndex >= 0 &&
            bestInChapter.audioIndex < map.audioWordStarts.length)
        ? map.audioWordStarts[bestInChapter.audioIndex]
        : bestInChapter.startSeconds;
    if (!t.isFinite || t <= 0) return null;
    return t;
  }
}
