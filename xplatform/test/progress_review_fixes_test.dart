import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/persistence/reading_progress.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';
import 'package:ink_and_echo/whisper/whisper_transcriber.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'reader_test_support.dart';
import 'support/temp_dir.dart';

final _appleProgressFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress.inkecho-sync.json',
);

final _androidProgressFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress-android.inkecho-sync.json',
);

const _fixtureSegments = [
  TextSegment(id: 'chapter-1', text: 'Call me Ishmael.'),
  TextSegment(id: 'appendix-🌿', text: 'Café\u2009déjà\u00a0vu.'),
];

class _StubAudioPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = true;
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration? _duration = const Duration(minutes: 5);
  String? _currentPath;
  final List<double> seekCalls = [];
  Completer<void>? pauseSeekGate;
  Completer<void>? pauseLoadGate;
  bool failNextLoad = false;

  @override
  bool get isReady => _ready;

  @override
  bool get isPlaying => _playing;

  @override
  ja.ProcessingState get processingState =>
      _ready ? ja.ProcessingState.ready : ja.ProcessingState.idle;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => _duration ?? Duration.zero;

  @override
  Duration? get duration => _duration;

  set durationValue(Duration? d) => _duration = d;

  @override
  double get rate => 1.0;

  @override
  String? get currentPath => _currentPath;

  @override
  Duration? get sleepRemaining => null;

  @override
  bool get hasSleepTimer => false;

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => const Stream.empty();

  @override
  Future<void> initSession() async {}

  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {
    final gate = pauseLoadGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    if (failNextLoad) {
      failNextLoad = false;
      _ready = false;
      return;
    }
    _currentPath = path;
    _ready = true;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (_ready && path != null && path == _currentPath) ? _duration : null;

  @override
  Future<void> play() async {
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _ready = false;
    _currentPath = null;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seekSeconds(double seconds) async {
    final gate = pauseSeekGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    seekCalls.add(seconds);
    _position = Duration(milliseconds: (seconds * 1000).round());
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) async {
    _position += delta;
    notifyListeners();
  }

  @override
  Future<void> setRate(double rate) async {}

  @override
  void setSleepTimer(Duration? duration) {}

  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _BlockingTranscriber extends WhisperTranscriber {
  _BlockingTranscriber()
    : super(
        poolSpawner: ({
          required int count,
          required String encoderPath,
          required String decoderPath,
          required String tokensPath,
          required int numThreadsPerWorker,
          required bool useNNAPI,
          bool preferCpuProvider = false,
          WhisperSessionOptions sessionOptions = WhisperSessionOptions.defaults,
          List<String> providerConfigDirs = const [],
        }) => throw UnimplementedError(),
      );

  final Completer<void> started = Completer<void>();
  final Completer<void> finish = Completer<void>();

  @override
  Stream<TranscribeProgress> downloadModel({
    TranscriptionModel model = TranscriptionModel.standard,
  }) async* {
    yield const TranscribeProgress('Model ready', fraction: 1.0);
  }

  @override
  Stream<TranscribeProgress> transcribeChunked(
    File audio, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    int chunkSeconds = 28,
    int overlapSeconds = 2,
  }) async* {
    if (!started.isCompleted) started.complete();
    yield const TranscribeProgress('Transcribing…', fraction: 0.2);
    await finish.future;
    yield const TranscribeProgress(
      'Done',
      fraction: 1.0,
      words: [
        AudioWord(text: 'Call', startSeconds: 0.2, endSeconds: 0.4, confidence: 1),
        AudioWord(text: 'me', startSeconds: 0.4, endSeconds: 0.6, confidence: 1),
        AudioWord(
          text: 'Ishmael.',
          startSeconds: 0.6,
          endSeconds: 1.0,
          confidence: 1,
        ),
        AudioWord(text: 'Café', startSeconds: 1.5, endSeconds: 1.8, confidence: 1),
        AudioWord(text: 'déjà', startSeconds: 1.8, endSeconds: 2.2, confidence: 1),
        AudioWord(text: 'vu.', startSeconds: 2.2, endSeconds: 2.6, confidence: 1),
      ],
    );
  }
}

class _GateableStorage extends LibraryStorage {
  bool Function(StoredBook book)? shouldGate;
  Completer<void>? saveEntered;
  Completer<void>? saveRelease;
  bool failNextSave = false;

  _GateableStorage({super.root});

  @override
  Future<void> save(StoredBook book) async {
    if (failNextSave) {
      failNextSave = false;
      throw const FileSystemException('Simulated disk full');
    }
    if (shouldGate != null && shouldGate!(book)) {
      shouldGate = null;
      saveEntered?.complete();
      if (saveRelease != null) {
        await saveRelease!.future;
      }
    }
    return super.save(book);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadReaderTestFonts();
  });

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
  });

  group('Finding 1: saves while aligning and _updateBook progress race', () {
    testWidgets(
      'reader and audio coordinator still save places while alignment is running (including legacy book without currentWordIndex)',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_f1_align_'),
        );
        addTearDown(() => deleteTempDirBestEffort(temp!));

        final storage = LibraryStorage(root: Directory('${temp!.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final transcriber = (await tester.runAsync(
          () async => _BlockingTranscriber(),
        ))!;
        addTearDown(() {
          if (!transcriber.finish.isCompleted) transcriber.finish.complete();
        });
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () => transcriber,
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final multiParagraph = List.generate(
          20,
          (p) => List.generate(30, (i) => 'para${p}word$i').join(' '),
        ).join('\n\n');
        final dir = await tester.runAsync(() => storage.bookDir('legacy'));
        final audioFile = await tester.runAsync(
          () => File('${dir!.path}/audiobook.m4b').writeAsString('audio-bytes'),
        );
        final legacyBook = StoredBook(
          id: 'legacy',
          title: 'Legacy Novel',
          author: 'Author',
          segments: [
            TextSegment(id: 'ch-1', title: 'Chapter 1', text: multiParagraph),
            TextSegment(id: 'ch-2', title: 'Chapter 2', text: multiParagraph),
          ],
          audioPath: audioFile!.path,
          addedAt: DateTime.utc(2026, 12, 1),
          currentSegmentIndex: 0,
          currentPageInChapter: 1,
          // Legacy pre-word-anchor book: currentWordIndex is null!
          currentWordIndex: null,
        );
        await tester.runAsync(() async {
          await storage.save(legacyBook);
          await store.load();
        });

        final player = _StubAudioPlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (_) async => const [],
          ),
          progressPersistInterval: const Duration(minutes: 5),
          fileExists: (_) => true,
        );
        addTearDown(coordinator.dispose);

        // Start a long-running alignment job so store.isAudioBusy('legacy') is true.
        late final AlignmentJob job;
        await tester.runAsync(() async {
          final liveStage = Completer<void>();
          job = store.startAlignment(store.latestBook(legacyBook));
          void onStage() {
            if (job.lastStage.label == 'Transcribing…' &&
                !liveStage.isCompleted) {
              liveStage.complete();
            }
          }

          job.addListener(onStage);
          onStage();
          await liveStage.future.timeout(const Duration(seconds: 5));
          job.removeListener(onStage);
        });
        expect(store.isAligning('legacy'), isTrue);
        expect(store.isAudioBusy('legacy'), isTrue);

        await tester.binding.setSurfaceSize(const Size(412, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store,
              book: store.latestBook(legacyBook),
              audioCoordinator: coordinator,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        // Advance audio playback while alignment is running and persist via coordinator.
        await tester.runAsync(() async {
          await coordinator.play();
          await player.seekSeconds(42.5);
          await coordinator.persistLoadedBookPosition(touchLastPlayedAt: true);
        });

        // Close reader while alignment is still running.
        await tester.pumpWidget(const SizedBox.shrink());
        for (var i = 0; i < 6; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
        }
        await tester.pump();

        // Legacy book must NOT have been reset to word 0, and audio 42.5s must be saved!
        final duringAlign = store.bookById('legacy')!;
        expect(duringAlign.currentWordIndex, isNotNull);
        expect(duringAlign.currentWordIndex, greaterThan(0));
        expect(duringAlign.currentAudioSeconds, closeTo(42.5, 0.01));

        final onDiskDuring = await tester.runAsync(() => storage.find('legacy'));
        expect(onDiskDuring!.currentWordIndex, greaterThan(0));
        expect(onDiskDuring.currentAudioSeconds, closeTo(42.5, 0.01));

        // Let alignment finish and ensure neither place nor alignmentPath is lost.
        await tester.runAsync(() async {
          transcriber.finish.complete();
          await job.done.timeout(const Duration(seconds: 5));
        });
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();

        final afterAlign = await tester.runAsync(() => storage.find('legacy'));
        expect(afterAlign!.alignmentPath, isNotNull);
        expect(afterAlign.currentWordIndex, greaterThan(0));
        expect(afterAlign.currentAudioSeconds, closeTo(42.5, 0.01));
      },
    );

    test(
      'progress tick during _updateBook disk await preserves both newer progress and alignmentPath in memory and on disk',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_f1_race_');
        addTearDown(() => deleteTempDirBestEffort(temp));

        final storage = _GateableStorage(root: Directory('${temp.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final transcriber = _BlockingTranscriber();
        addTearDown(() {
          if (!transcriber.finish.isCompleted) transcriber.finish.complete();
        });
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () => transcriber,
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final dir = await storage.bookDir('race');
        final audioFile = await File(
          '${dir.path}/audiobook.m4b',
        ).writeAsString('audio-bytes');
        final book = StoredBook(
          id: 'race',
          title: 'Race Book',
          author: 'Author',
          segments: _fixtureSegments,
          audioPath: audioFile.path,
          addedAt: DateTime.utc(2026, 12, 1),
          currentSegmentIndex: 0,
          currentWordIndex: 0,
        );
        await storage.save(book);
        await store.load();

        // Pause _updateBook right when alignment completion saves alignmentPath.
        final saveEntered = Completer<void>();
        final saveRelease = Completer<void>();
        storage.saveEntered = saveEntered;
        storage.saveRelease = saveRelease;
        storage.shouldGate = (b) => b.alignmentPath != null;

        final job = store.startAlignment(store.latestBook(book));
        await transcriber.started.future;
        transcriber.finish.complete();

        // Wait until _updateBook is inside `await storage.save(updated)`.
        await saveEntered.future;

        // Fire a progress tick right in the gap while _updateBook is awaiting disk!
        final tickFuture = store.updateProgress(
          store.latestBook(book),
          segmentIndex: 1,
          pageInChapter: 0,
          wordIndex: 2,
          audioSeconds: 2.5,
          now: DateTime.utc(2026, 12, 7, 15, 0),
        );

        // Release _updateBook's disk save and wait for everything to settle.
        saveRelease.complete();
        await Future.wait([job.done, tickFuture]);
        await store.flushPendingWrites();

        // Memory MUST have BOTH alignmentPath AND the newer progress!
        final inMem = store.bookById('race')!;
        expect(inMem.alignmentPath, isNotNull);
        expect(inMem.currentSegmentIndex, 1);
        expect(inMem.currentWordIndex, 2);
        expect(inMem.currentAudioSeconds, closeTo(2.5, 0.01));

        // Disk MUST ALSO have BOTH alignmentPath AND the newer progress!
        final onDisk = (await storage.find('race'))!;
        expect(onDisk.alignmentPath, isNotNull);
        expect(onDisk.currentSegmentIndex, 1);
        expect(onDisk.currentWordIndex, 2);
        expect(onDisk.currentAudioSeconds, closeTo(2.5, 0.01));
      },
    );
  });

  group('Finding 2: repagination must not advance progressUpdatedAt', () {
    test(
      'changing pageInChapter for the same segment and word does not bump progressUpdatedAt, while textless books still track page changes',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_f2_');
        addTearDown(() => deleteTempDirBestEffort(temp));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final store = LibraryStore(storage: storage);
        addTearDown(store.dispose);

        final importedAt = DateTime.utc(2026, 12, 7, 13, 15, 0, 123);
        final book = StoredBook(
          id: 'repag',
          title: 'Repagination',
          author: 'Author',
          segments: _fixtureSegments,
          addedAt: DateTime.utc(2026, 12, 1),
          currentSegmentIndex: 1,
          currentPageInChapter: 0,
          currentWordIndex: 1,
          currentGlobalWordIndex: 4,
          totalWordCount: 6,
          progressUpdatedAt: importedAt,
        );
        final textless = StoredBook(
          id: 'pdf',
          title: 'Scanned PDF',
          author: 'Author',
          segments: const [],
          addedAt: DateTime.utc(2026, 12, 1),
          currentSegmentIndex: 0,
          currentPageInChapter: 1,
          totalWordCount: 0,
          totalPageCount: 10,
          progressUpdatedAt: importedAt,
        );
        await storage.save(book);
        await storage.save(textless);
        await store.load();

        // Simulate repagination after import or window/font resize: pageInChapter 0 -> 4, same segment+word.
        await store.updateProgress(
          store.latestBook(book),
          segmentIndex: 1,
          pageInChapter: 4,
          wordIndex: 1,
          now: DateTime.utc(2026, 12, 7, 18, 0),
        );
        final afterRepag = store.latestBook(book);
        expect(afterRepag.currentPageInChapter, 4);
        expect(afterRepag.progressUpdatedAt, importedAt);

        // Textless book (no word anchor): turning page 1 -> 2 DOES advance progressUpdatedAt.
        final pdfTurnAt = DateTime.utc(2026, 12, 7, 18, 5);
        await store.updateProgress(
          store.latestBook(textless),
          segmentIndex: 0,
          pageInChapter: 2,
          now: pdfTurnAt,
        );
        expect(store.latestBook(textless).progressUpdatedAt, pdfTurnAt);
      },
    );
  });

  group('Finding 3: text-only backup preserves local audio place', () {
    test(
      'importing newer backup with audioSeconds null leaves local audioSeconds and player untouched',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_f3_');
        addTearDown(() => deleteTempDirBestEffort(temp));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final dir = await storage.bookDir('b');
        final audioFile = await File(
          '${dir.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final book = StoredBook(
          id: 'b',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          audioPath: audioFile.path,
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 0,
          currentWordIndex: 0,
          currentGlobalWordIndex: 0,
          totalWordCount: 6,
          currentAudioSeconds: 2.5,
          progressUpdatedAt: DateTime.utc(2026, 12, 7, 12, 0),
        );
        await storage.save(book);
        await store.load();

        final player = _StubAudioPlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (_) async => const [],
          ),
          progressPersistInterval: const Duration(minutes: 5),
          fileExists: (_) => true,
        );
        addTearDown(coordinator.dispose);

        await coordinator.switchToBook(store.latestBook(book), autoPlay: false);
        expect(player.position.inMilliseconds, 2500);
        player.seekCalls.clear();

        // Apple progress fixture has audioSeconds: null, wordIndex: 2, updatedAt: 13:15:00.123Z (newer than 12:00).
        // The place is taken (as a reader at the start would) to check that a
        // backup without an audio place leaves the playhead alone.
        final restored = await store.importSyncBackup(
          store.latestBook(book),
          _appleProgressFixture,
          decidePlace: (_) async => BackupPlaceDecision.take,
        );
        expect(restored.placeCommit, BackupPlaceCommit.committed);
        expect(restored.book.currentGlobalWordIndex, 2);
        // Local audio place MUST remain 2.5s, NOT wiped to null!
        expect(restored.book.currentAudioSeconds, closeTo(2.5, 0.01));
        expect(player.position.inMilliseconds, 2500);
        expect(player.seekCalls, isEmpty);
      },
    );
  });

  group('Finding 4: pre-update books without progressUpdatedAt', () {
    test(
      'falls back to lastPlayedAt else book.json mtime persisted once, never lastOpenedAt or now',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_f4_');
        addTearDown(() => deleteTempDirBestEffort(temp));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
        );
        var now = DateTime.utc(2026, 12, 10, 12, 0);
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
          clock: () => now,
        );
        addTearDown(store.dispose);

        // Book 1: pre-update book with lastPlayedAt AFTER fixture (13:15:01.456Z), no progressUpdatedAt.
        final dir1 = await storage.bookDir('played');
        final audio1 = await File(
          '${dir1.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final playedAt = DateTime.utc(2026, 12, 8, 10, 0, 0);
        final legacyPlayed = StoredBook(
          id: 'played',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          audioPath: audio1.path,
          addedAt: DateTime.utc(2026, 11, 1),
          currentSegmentIndex: 1,
          currentWordIndex: 2,
          currentAudioSeconds: 3.0,
          lastPlayedAt: playedAt,
          lastOpenedAt: DateTime.utc(2026, 12, 10, 9, 0),
          progressUpdatedAt: null,
        );
        await storage.save(legacyPlayed);
        // Set book.json mtime earlier than lastPlayedAt so lastPlayedAt wins.
        await File(
          '${dir1.path}/book.json',
        ).setLastModified(DateTime.utc(2026, 12, 5, 10, 0, 0));

        // Book 1b (L1): lastPlayedAt is older (Nov 15) while text was read more recently
        // (book.json mtime Dec 8 15:00) -> later of the two (mtime) must win!
        final dir1b = await storage.bookDir('played-older');
        final audio1b = await File(
          '${dir1b.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final olderPlayedAt = DateTime.utc(2026, 11, 15, 10, 0, 0);
        final newerMtime = DateTime.utc(2026, 12, 8, 15, 0, 0);
        final legacyPlayedOlder = StoredBook(
          id: 'played-older',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          audioPath: audio1b.path,
          addedAt: DateTime.utc(2026, 11, 1),
          currentSegmentIndex: 1,
          currentWordIndex: 2,
          currentAudioSeconds: 1.5,
          lastPlayedAt: olderPlayedAt,
          progressUpdatedAt: null,
        );
        await storage.save(legacyPlayedOlder);
        await File('${dir1b.path}/book.json').setLastModified(newerMtime);

        // Book 2: pre-update book with NO lastPlayedAt and NO progressUpdatedAt,
        // whose book.json mtime is Dec 7 14:00 (newer than Apple 13:15, older than Dec 9).
        final dir2 = await storage.bookDir('mtime');
        final audio2 = await File(
          '${dir2.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final legacyMtime = StoredBook(
          id: 'mtime',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          audioPath: audio2.path,
          addedAt: DateTime.utc(2026, 11, 1),
          currentSegmentIndex: 1,
          currentWordIndex: 2,
          lastOpenedAt: DateTime.utc(2026, 12, 10, 9, 0),
          progressUpdatedAt: null,
        );
        await storage.save(legacyMtime);
        final mtimeStamp = DateTime.utc(2026, 12, 7, 14, 0, 0);
        await File('${dir2.path}/book.json').setLastModified(mtimeStamp);

        // Load once: migrates and persists progressUpdatedAt before anything rewrites book.json.
        await store.load();

        final loadedPlayed = store.bookById('played')!;
        expect(loadedPlayed.progressUpdatedAt, playedAt);

        final loadedPlayedOlder = store.bookById('played-older')!;
        expect(loadedPlayedOlder.progressUpdatedAt, newerMtime);

        final loadedMtime = store.bookById('mtime')!;
        expect(loadedMtime.progressUpdatedAt, mtimeStamp);

        // Persisted to disk so even touching book.json later never changes the migrated stamp!
        final rawMtimeJson =
            jsonDecode(await File('${dir2.path}/book.json').readAsString())
                as Map<String, dynamic>;
        expect(rawMtimeJson['progressUpdatedAt'], '2026-12-07T14:00:00.000Z');

        // Reopening on Dec 10 must NOT overwrite progressUpdatedAt with lastOpenedAt or now.
        await store.markBookOpened(loadedMtime, openedAt: now);
        expect(store.bookById('mtime')!.progressUpdatedAt, mtimeStamp);

        // Older backup (Dec 7 13:15:01.456Z < Dec 7 14:00:00Z) must NOT move book backwards!
        final olderImport = await store.importSyncBackup(
          store.bookById('mtime')!,
          _androidProgressFixture,
        );
        // Brief 40 C9: no reader and not at the start keeps this place.
        expect(olderImport.decision, BackupPlaceDecision.keep);
        expect(olderImport.book.currentSegmentIndex, 1);
        expect(olderImport.book.currentWordIndex, 2);

        // Export of legacy book uses the migrated mtime stamp (Dec 7 14:00), NOT lastOpenedAt (Dec 10) or now!
        final exported = File('${temp.path}/legacy-export.inkecho-sync.json');
        await store.exportSyncBackup(
          olderImport.book,
          exported,
          appVersion: '0.2.4',
          durationSeconds: 3.5,
        );
        final decoded = await SyncBackup.read(exported);
        expect(decoded.progress!.updatedAt, mtimeStamp);

        // Also verify in-memory book with only lastOpenedAt and no progressUpdatedAt/lastPlayedAt
        // never fabricates lastOpenedAt or now in buildSyncBackupProgress.
        final openedOnly = StoredBook(
          id: 'opened-only',
          title: 'Fixture',
          author: 'Author',
          segments: _fixtureSegments,
          addedAt: DateTime.utc(2026, 11, 1),
          currentSegmentIndex: 1,
          currentWordIndex: 1,
          lastOpenedAt: DateTime.utc(2026, 12, 10, 9, 0),
          progressUpdatedAt: null,
        );
        expect(
          AlignmentService.buildSyncBackupProgress(
            openedOnly,
            clock: () => now,
          ),
          isNull,
        );
      },
    );
  });

  group('Finding 5: reader closed mid-import still re-seeks player without clobber', () {
    test(
      'AudioCoordinator re-seeks on epoch change even without ReaderScreen and drops stale pre-seek saves',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_f5_');
        addTearDown(() => deleteTempDirBestEffort(temp));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final dir = await storage.bookDir('mid');
        final audioFile = await File(
          '${dir.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final book = StoredBook(
          id: 'mid',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          audioPath: audioFile.path,
          addedAt: DateTime.utc(2026),
          currentAudioSeconds: 0.5,
          progressUpdatedAt: DateTime.utc(2026, 12, 7, 10, 0),
        );
        await storage.save(book);
        await store.load();

        final player = _StubAudioPlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (_) async => const [],
          ),
          progressPersistInterval: const Duration(minutes: 5),
          fileExists: (_) => true,
        );
        addTearDown(coordinator.dispose);

        // Load book in coordinator and advance player to 1.0s (reader is NOT mounted!).
        await coordinator.switchToBook(store.latestBook(book), autoPlay: true);
        await player.seekSeconds(1.0);
        expect(player.position.inMilliseconds, 1000);

        // Hold the coordinator's restored seek open so we can fire a stale tick while player is still at 1.0s!
        final seekGate = Completer<void>();
        player.pauseSeekGate = seekGate;

        // Import Android progress fixture (restores audioSeconds: 2.25s) with NO ReaderScreen mounted.
        final restored = await store.importSyncBackup(
          store.latestBook(book),
          _androidProgressFixture,
          decidePlace: (_) async => BackupPlaceDecision.take,
        );
        expect(restored.placeCommit, BackupPlaceCommit.committed);

        // While the player is still sitting at 1.0s (seek not yet finished), a timer/hide persist fires!
        await coordinator.persistLoadedBookPosition(touchLastPlayedAt: true);

        // Release the seek gate and let coordinator finish seeking to 2.25s.
        seekGate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        await store.flushPendingWrites();

        // Player MUST have been re-sought to 2.25s and disk MUST STILL hold 2.25s (NOT 1.0s!).
        expect(player.position.inMilliseconds, 2250);
        final onDisk = (await storage.find('mid'))!;
        expect(onDisk.currentAudioSeconds, closeTo(2.25, 0.01));
        // Stamped with the restore's own time (brief 40 C9, section 6.3).
        expect(
          onDisk.progressUpdatedAt!.isAfter(DateTime.utc(2026, 12, 7, 13, 16)),
          isTrue,
        );
      },
    );
  });

  group('Finding 6: zero-word export, duration clamping, end-of-book wordIndex', () {
    test('omits progress when book has no words', () {
      final emptyBook = StoredBook(
        id: 'empty',
        title: 'Scanned PDF',
        author: 'Author',
        segments: const [],
        addedAt: DateTime.utc(2026),
        currentPageInChapter: 3,
        totalWordCount: 0,
        totalPageCount: 10,
        progressUpdatedAt: DateTime.utc(2026, 12, 7, 12, 0),
      );
      expect(AlignmentService.buildSyncBackupProgress(emptyBook), isNull);
    });

    test('wordIndex == total lands after last word matching Apple', () {
      const segments = [
        TextSegment(id: 'ch1', text: 'Call me Ishmael.'),
        TextSegment(id: 'ch2', text: 'Café\u2009déjà\u00a0vu.'),
      ];
      final total = countBookWords(segments);
      expect(total, 6);
      final pos = segmentPositionForGlobalWord(segments, total);
      expect(pos, (segmentIndex: 1, wordIndex: 3));
      expect(
        globalWordIndexFor(
          segments,
          segmentIndex: pos.segmentIndex,
          wordIndex: pos.wordIndex,
        ),
        total,
      );
      expect(
        computeReadingPercent(globalWordIndex: total, totalWordCount: total),
        100,
      );
    });

    test('clamps imported audioSeconds to audiobook duration', () async {
      final temp = await Directory.systemTemp.createTemp('echoleaf_f6_clamp_');
      addTearDown(() => deleteTempDirBestEffort(temp));

      final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      final cache = TranscriptCache(
        directory: Directory('${temp.path}/transcript_cache'),
      );
      final alignment = AlignmentService(
        storage: storage,
        transcriptCache: cache,
        transcriberFactory: () => throw StateError('Whisper must not be opened'),
      );
      final store = LibraryStore(
        alignment: alignment,
        audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
      );
      addTearDown(store.dispose);

      final dir = await storage.bookDir('clamp');
      final audioFile = await File(
        '${dir.path}/audiobook.m4b',
      ).writeAsString('fixture audio');
      final book = StoredBook(
        id: 'clamp',
        title: 'Fixture',
        author: 'Test Author',
        segments: _fixtureSegments,
        audioPath: audioFile.path,
        addedAt: DateTime.utc(2026),
      );
      await storage.save(book);
      await store.load();

      final data =
          jsonDecode(_androidProgressFixture.readAsStringSync())
              as Map<String, dynamic>;
      (data['progress'] as Map<String, dynamic>)['audioSeconds'] = 999.0;
      final overFile = await File(
        '${temp.path}/over-duration.inkecho-sync.json',
      ).writeAsString(jsonEncode(data));

      final restored = await store.importSyncBackup(
        store.latestBook(book),
        overFile,
        attachedDurationSeconds: 3.5,
      );
      expect(restored.book.currentAudioSeconds, closeTo(3.5, 0.001));
    });

    testWidgets(
      'failed final progress write after reader closes is caught and shown as a snackbar',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_f6_fail_'),
        );
        addTearDown(() => deleteTempDirBestEffort(temp!));

        final storage = _GateableStorage(root: Directory('${temp!.path}/Books'));
        final store = LibraryStore(storage: storage);
        addTearDown(store.dispose);

        final book = StoredBook(
          id: 'fail-close',
          title: 'Fixture',
          author: 'Author',
          segments: _fixtureSegments,
          addedAt: DateTime.utc(2026),
        );
        await tester.runAsync(() async {
          await storage.save(book);
          await store.load();
        });

        await tester.binding.setSurfaceSize(const Size(412, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final navKey = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            theme: buildTheme(Brightness.light),
            home: const Scaffold(body: Center(child: Text('Library'))),
          ),
        );
        await tester.pump();

        unawaited(
          navKey.currentState!.push(
            MaterialPageRoute<void>(
              builder: (_) => ReaderScreen(
                store: store,
                book: store.latestBook(book),
                pageTurnMode: PageTurnMode.none,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Fail the next disk write and close the reader route.
        storage.failNextSave = true;
        navKey.currentState!.pop();
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(
          find.textContaining('Could not save reading progress.'),
          findsOneWidget,
        );
      },
    );

    test('sync backup restore notices match Apple exact strings and multiline format', () {
      expect(
        formatSyncBackupRestoreNotice(transcriptCacheFailed: false),
        'Sync backup restored.',
      );
      expect(
        formatSyncBackupRestoreNotice(transcriptCacheFailed: true),
        'Sync restored. The transcript could not be cached.',
      );
      expect(
        formatSyncBackupRestoreNotice(
          transcriptCacheFailed: false,
          takeLine: 'Restored your place: Chapter One, 15%.',
        ),
        'Sync backup restored.\nRestored your place: Chapter One, 15%.',
      );
      expect(
        formatSyncBackupRestoreNotice(
          transcriptCacheFailed: true,
          progressError: 'Disk full',
          takeLine: 'Restored your place: 42%.',
        ),
        'Sync restored. Reading progress could not be saved. Disk full',
      );
    });
  });

  group('Re-review follow-ups (N1, L2, L3)', () {
    test(
      'N1: _applyRestoredAudioEpoch does not throw LateInitializationError or stick when import commits during a failing switch',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_n1_');
        addTearDown(() => deleteTempDirBestEffort(temp));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final dirA = await storage.bookDir('a');
        final audioA = await File(
          '${dirA.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final dirB = await storage.bookDir('b');
        final audioB = await File(
          '${dirB.path}/audiobook.m4b',
        ).writeAsString('other audio');
        final bookA = StoredBook(
          id: 'a',
          title: 'Book A',
          author: 'Author',
          segments: _fixtureSegments,
          audioPath: audioA.path,
          addedAt: DateTime.utc(2026),
          currentAudioSeconds: 0.5,
          progressUpdatedAt: DateTime.utc(2026, 12, 7, 10, 0),
        );
        final bookB = StoredBook(
          id: 'b',
          title: 'Book B',
          author: 'Author',
          segments: _fixtureSegments,
          audioPath: audioB.path,
          addedAt: DateTime.utc(2026),
        );
        await storage.save(bookA);
        await storage.save(bookB);
        await store.load();

        final player = _StubAudioPlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (_) async => const [],
          ),
          progressPersistInterval: const Duration(minutes: 5),
          fileExists: (_) => true,
        );
        addTearDown(coordinator.dispose);

        await coordinator.switchToBook(store.latestBook(bookA), autoPlay: false);
        expect(coordinator.loadedBookId, 'a');

        // Start switching to Book B and pause loadFile so _isSwitching is true.
        final loadGate = Completer<void>();
        player.pauseLoadGate = loadGate;
        player.failNextLoad = true;
        final switchFuture = coordinator.switchToBook(
          store.latestBook(bookB),
          autoPlay: false,
        );
        expect(coordinator.isSwitching, isTrue);

        // Import for Book A commits while _isSwitching is true!
        // Previously this threw LateInitializationError and stuck _pendingRestoredAudioSeek.
        await store.importSyncBackup(
          store.latestBook(bookA),
          _androidProgressFixture,
          decidePlace: (_) async => BackupPlaceDecision.take,
        );

        // Fail the switch to B and restore readiness on A, then syncRestoredPosition must still work!
        loadGate.complete();
        expect(await switchFuture, isFalse);
        await player.loadFile(audioA.path);
        await coordinator.syncRestoredPosition(store.latestBook(bookA));
        expect(player.position.inMilliseconds, 2250);
        expect(coordinator.isRestoringPositionFor('a'), isFalse);
      },
    );

    test(
      'L2: import committing during switchToBook loadFile still triggers post-switch re-seek to restored position',
      () async {
        final temp = await Directory.systemTemp.createTemp('echoleaf_l2_');
        addTearDown(() => deleteTempDirBestEffort(temp));

        final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final dir = await storage.bookDir('l2');
        final audio = await File(
          '${dir.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final book = StoredBook(
          id: 'l2',
          title: 'Fixture',
          author: 'Author',
          segments: _fixtureSegments,
          audioPath: audio.path,
          addedAt: DateTime.utc(2026),
          currentAudioSeconds: 0.4,
          progressUpdatedAt: DateTime.utc(2026, 12, 7, 10, 0),
        );
        await storage.save(book);
        await store.load();

        final player = _StubAudioPlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (_) async => const [],
          ),
          progressPersistInterval: const Duration(minutes: 5),
          fileExists: (_) => true,
        );
        addTearDown(coordinator.dispose);

        final loadGate = Completer<void>();
        player.pauseLoadGate = loadGate;
        final switchFuture = coordinator.switchToBook(
          store.latestBook(book),
          autoPlay: false,
        );

        // Import commits while switchToBook is awaiting loadFile!
        await store.importSyncBackup(
          store.latestBook(book),
          _androidProgressFixture,
          decidePlace: (_) async => BackupPlaceDecision.take,
        );

        loadGate.complete();
        expect(await switchFuture, isTrue);

        // Because epochForLoad was captured before loadFile, post-switch check re-seeks to 2.25s!
        expect(player.position.inMilliseconds, 2250);
        expect(coordinator.isRestoringPositionFor('l2'), isFalse);
      },
    );

    testWidgets(
      'L3: reader tick while coordinator restored seek is still in flight does not overwrite restored audioSeconds',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_l3_'),
        );
        addTearDown(() => deleteTempDirBestEffort(temp!));

        final storage = LibraryStorage(root: Directory('${temp!.path}/Books'));
        final cache = TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        );
        final alignment = AlignmentService(
          storage: storage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
        );
        final store = LibraryStore(
          alignment: alignment,
          audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        );
        addTearDown(store.dispose);

        final dir = await tester.runAsync(() => storage.bookDir('l3'));
        final audio = await tester.runAsync(
          () => File('${dir!.path}/audiobook.m4b').writeAsString('fixture audio'),
        );
        final book = StoredBook(
          id: 'l3',
          title: 'Fixture',
          author: 'Author',
          segments: _fixtureSegments,
          audioPath: audio!.path,
          addedAt: DateTime.utc(2026),
          currentAudioSeconds: 0.5,
          progressUpdatedAt: DateTime.utc(2026, 12, 7, 10, 0),
        );
        await tester.runAsync(() async {
          await storage.save(book);
          await store.load();
        });

        final player = _StubAudioPlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: storage,
            readEmbedded: (_) async => const [],
          ),
          progressPersistInterval: const Duration(minutes: 5),
          fileExists: (_) => true,
        );
        addTearDown(coordinator.dispose);

        await tester.binding.setSurfaceSize(const Size(412, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store,
              book: store.latestBook(book),
              audioCoordinator: coordinator,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        // Hold the coordinator's restored seek open while import commits!
        final seekGate = Completer<void>();
        player.pauseSeekGate = seekGate;
        await tester.runAsync(
          () => store.importSyncBackup(
            store.latestBook(book),
            _androidProgressFixture,
            decidePlace: (_) async => BackupPlaceDecision.take,
          ),
        );
        await tester.pump();
        // The restore stamps its own time (brief 40 C9, section 6.3).
        final restoredStamp = store.latestBook(book).progressUpdatedAt;

        // Advance FakeAsync by 2s so ReaderScreen's periodic _persistProgress fires mid-seek!
        expect(coordinator.isRestoringPositionFor('l3'), isTrue);
        await tester.pump(const Duration(seconds: 2));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        // Restored audio 2.25s and its timestamp must NOT have been overwritten by 0.5s!
        expect(store.latestBook(book).currentAudioSeconds, closeTo(2.25, 0.01));
        expect(store.latestBook(book).progressUpdatedAt, restoredStamp);

        seekGate.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
        expect(player.position.inMilliseconds, 2250);
      },
    );
  });
}
