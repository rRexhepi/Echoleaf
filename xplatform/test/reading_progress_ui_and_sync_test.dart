import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/persistence/reading_progress.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_theme.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'reader_test_support.dart';
import 'support/temp_dir.dart';

final _appleProgressFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress.inkecho-sync.json',
);

final _androidProgressFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress-android.inkecho-sync.json',
);

final _legacyFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup.inkecho-sync.json',
);

final _tokenizerFixture = File(
  '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-tokenizer.json',
);

const _fixtureSegments = [
  TextSegment(id: 'chapter-1', text: 'Call me Ishmael.'),
  TextSegment(id: 'appendix-🌿', text: 'Café\u2009déjà\u00a0vu.'),
];

const _changedSegments = [
  TextSegment(id: 'new-chapter-1', text: 'Call me Ishmael.'),
  TextSegment(id: 'appendix-🌿', text: 'Café\u2009déjà\u00a0vu.'),
];

class _StubAudioPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = true;
  bool _playing = false;
  Duration _position = Duration.zero;
  String? _currentPath;
  final List<double> seekCalls = [];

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
  Duration get bufferedPosition => const Duration(minutes: 5);

  @override
  Duration? get duration => const Duration(minutes: 5);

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
    _currentPath = path;
    _ready = true;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (_ready && path != null && path == _currentPath)
          ? const Duration(minutes: 5)
          : null;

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

class _FailingSaveStorage extends LibraryStorage {
  bool failNextSave = false;
  _FailingSaveStorage({super.root});

  @override
  Future<void> save(StoredBook book) async {
    if (failNextSave) {
      failNextSave = false;
      throw const FileSystemException('Simulated progress save failure');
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

  group('Part B: shared progress math & tokenizer', () {
    test('uses exact integer floor and avoids premature 100%', () {
      expect(
        computeReadingPercent(globalWordIndex: 0, totalWordCount: 6),
        0,
      );
      expect(
        computeReadingPercent(globalWordIndex: 2, totalWordCount: 6),
        33,
      );
      expect(
        computeReadingPercent(globalWordIndex: 4, totalWordCount: 6),
        66,
      );
      // Floating-point trap: (29 / 100.0) * 100.0 == 28.999999999999996.
      expect(
        computeReadingPercent(globalWordIndex: 29, totalWordCount: 100),
        29,
      );
      expect(
        computeReadingPercent(globalWordIndex: 57, totalWordCount: 100),
        57,
      );
      // Must not round prematurely to 100% before reaching the end.
      expect(
        computeReadingPercent(globalWordIndex: 999, totalWordCount: 1000),
        99,
      );
      expect(
        computeReadingPercent(globalWordIndex: 1000, totalWordCount: 1000),
        100,
      );
      // Clamps out-of-range values to 0..100.
      expect(
        computeReadingPercent(globalWordIndex: -10, totalWordCount: 100),
        0,
      );
      expect(
        computeReadingPercent(globalWordIndex: 1500, totalWordCount: 1000),
        100,
      );
      expect(
        computeReadingPercent(globalWordIndex: null, totalWordCount: 100),
        isNull,
      );
    });

    test('supports textless PDF page/count fallback only when known', () {
      expect(
        computeReadingPercent(
          globalWordIndex: 0,
          totalWordCount: 0,
          currentPage: 3,
          totalPages: 10,
        ),
        30,
      );
      expect(
        computeReadingPercent(
          globalWordIndex: 0,
          totalWordCount: 0,
          currentPage: 9,
          totalPages: 10,
        ),
        90,
      );
      expect(
        computeReadingPercent(
          globalWordIndex: 0,
          totalWordCount: 0,
          currentPage: 10,
          totalPages: 10,
        ),
        100,
      );
      expect(
        computeReadingPercent(
          globalWordIndex: 0,
          totalWordCount: 0,
          currentPage: 3,
          totalPages: null,
        ),
        isNull,
      );
      expect(
        computeReadingPercent(
          globalWordIndex: 0,
          totalWordCount: 0,
          currentPage: 3,
          totalPages: 0,
        ),
        isNull,
      );
    });

    test('bookWordOffsets matches shared cross-platform tokenizer fixture', () {
      final data =
          jsonDecode(_tokenizerFixture.readAsStringSync())
              as Map<String, dynamic>;
      final text = data['text'] as String;
      final expectedWords = (data['words'] as List<dynamic>).cast<String>();

      final offsets = bookWordOffsets([TextSegment(id: 'tok', text: text)]);
      expect(offsets, [0, expectedWords.length]);
      expect(tokenizeWords(text).length, offsets.last);

      // Verify segmentPositionForGlobalWord skips empty segments accurately.
      const segments = [
        TextSegment(id: 'cover', text: '   '),
        TextSegment(id: 'ch1', text: 'Call me Ishmael.'),
        TextSegment(id: 'blank', text: ''),
        TextSegment(id: 'ch2', text: 'Café\u2009déjà\u00a0vu.'),
      ];
      expect(
        segmentPositionForGlobalWord(segments, 0),
        (segmentIndex: 1, wordIndex: 0),
      );
      expect(
        segmentPositionForGlobalWord(segments, 2),
        (segmentIndex: 1, wordIndex: 2),
      );
      expect(
        segmentPositionForGlobalWord(segments, 3),
        (segmentIndex: 3, wordIndex: 0),
      );
      expect(
        segmentPositionForGlobalWord(segments, 4),
        (segmentIndex: 3, wordIndex: 1),
      );
      expect(
        segmentPositionForGlobalWord(segments, 999),
        (segmentIndex: 3, wordIndex: 3),
      );
    });
  });

  group('Part B: library Continue card and grid percent UI', () {
    Future<LibraryStore> buildStoreWithBooks(
      Directory temp,
      List<StoredBook> books,
    ) async {
      final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      for (final b in books) {
        await storage.save(b);
      }
      final store = LibraryStore(storage: storage);
      await store.load();
      return store;
    }

    Widget buildLibraryHarness(
      LibraryStore store, {
      ThemeData? theme,
      TextScaler textScaler = TextScaler.noScaling,
    }) {
      return MaterialApp(
        theme: theme ?? buildTheme(Brightness.light),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: textScaler),
          child: child!,
        ),
        home: LibraryScreen(
          store: store,
          currentTheme: AppThemeChoice.reading,
          onThemeChanged: (_) {},
          pageTurnMode: PageTurnMode.none,
          onPageTurnModeChanged: (_) {},
          defaultHighlightColor: HighlightColor.amber,
          onDefaultHighlightColorChanged: (_) {},
          swipeToFlipEnabled: true,
          onSwipeToFlipChanged: (_) {},
          readAlongMode: ReadAlongMode.sentence,
          onReadAlongModeChanged: (_) {},
          onOpenBook: (_) {},
        ),
      );
    }

    testWidgets(
      'unopened and legacy unhydrated books show no percent; opened books show percent on Continue and grid with accessibility labels',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_lib_pct_'),
        );
        addTearDown(() => deleteTempDirBestEffort(temp!));

        final books = [
          // Unopened book: no percent anywhere.
          StoredBook(
            id: 'unopened',
            title: 'Unopened Novel',
            author: 'Author U',
            segments: _fixtureSegments,
            addedAt: DateTime.utc(2026, 12, 1),
          ),
          // Legacy pre-brief-33 book without stored word counts: no pagination from library -> shows nothing.
          StoredBook(
            id: 'legacy',
            title: 'Legacy Book',
            author: 'Author L',
            segments: _fixtureSegments,
            addedAt: DateTime.utc(2026, 12, 2),
            currentSegmentIndex: 1,
            currentWordIndex: 1,
          ),
          // Opened earlier at 33%.
          StoredBook(
            id: 'earlier',
            title: 'Earlier Read',
            author: 'Author E',
            segments: _fixtureSegments,
            addedAt: DateTime.utc(2026, 12, 3),
            currentGlobalWordIndex: 2,
            totalWordCount: 6,
            lastOpenedAt: DateTime.utc(2026, 12, 7, 10, 0),
          ),
          // Most recently opened at 66% with audio.
          StoredBook(
            id: 'recent',
            title: 'Recent Audiobook',
            author: 'Author R',
            segments: _fixtureSegments,
            audioPath: '/tmp/fake.m4b',
            alignmentPath: '/tmp/fake.json',
            addedAt: DateTime.utc(2026, 12, 4),
            currentGlobalWordIndex: 4,
            totalWordCount: 6,
            lastOpenedAt: DateTime.utc(2026, 12, 7, 12, 0),
          ),
          // Textless PDF with known page count (3/10 -> 30%).
          StoredBook(
            id: 'pdf-known',
            title: 'Scanned Atlas',
            author: 'Cartographer',
            segments: const [],
            addedAt: DateTime.utc(2026, 12, 5),
            currentPageInChapter: 3,
            totalWordCount: 0,
            totalPageCount: 10,
            lastOpenedAt: DateTime.utc(2026, 12, 7, 9, 0),
          ),
        ];

        final store = await tester.runAsync(
          () => buildStoreWithBooks(temp!, books),
        );
        addTearDown(store!.dispose);

        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(buildLibraryHarness(store));
          await tester.pump();

        // Continue card shows the most recently opened book ("Recent Audiobook", 66%).
        expect(
          find.byKey(const ValueKey<String>('library_continue_card')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('library_continue_percent_recent')),
          findsOneWidget,
        );
        expect(
          tester
              .getSemantics(
                find.byKey(
                  const ValueKey<String>('library_continue_percent_recent'),
                ),
              )
              .label,
          contains('66 percent read'),
        );

        // Opened grid cards show their whole percents and accessibility labels.
        expect(
          find.byKey(const ValueKey<String>('book_tile_percent_recent')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey<String>('book_tile_percent_earlier')),
          findsOneWidget,
        );
        expect(
          tester
              .getSemantics(
                find.byKey(const ValueKey<String>('book_tile_percent_earlier')),
              )
              .label,
          contains('33 percent read'),
        );
        expect(
          find.byKey(const ValueKey<String>('book_tile_percent_pdf-known')),
          findsOneWidget,
        );
        expect(
          tester
              .getSemantics(
                find.byKey(
                  const ValueKey<String>('book_tile_percent_pdf-known'),
                ),
              )
              .label,
          contains('30 percent read'),
        );

        // Unopened and legacy unhydrated books show NO percent.
        expect(
          find.byKey(const ValueKey<String>('book_tile_percent_unopened')),
          findsNothing,
        );
        expect(
          find.byKey(const ValueKey<String>('book_tile_percent_legacy')),
          findsNothing,
        );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'Continue card and grid cards follow reading theme and stay overflow-free at 2.0x text scale',
      (tester) async {
        final temp = await tester.runAsync(
          () => Directory.systemTemp.createTemp('echoleaf_lib_scale_'),
        );
        addTearDown(() => deleteTempDirBestEffort(temp!));

        final books = [
          StoredBook(
            id: 'b1',
            title: 'A Very Long Classic Novel Title That Wraps Two Lines',
            author: 'Fyodor Dostoevsky',
            segments: _fixtureSegments,
            audioPath: '/tmp/audio.m4b',
            alignmentPath: '/tmp/align.json',
            addedAt: DateTime.utc(2026, 12, 1),
            currentGlobalWordIndex: 4,
            totalWordCount: 6,
            lastOpenedAt: DateTime.utc(2026, 12, 7, 12, 0),
          ),
          StoredBook(
            id: 'b2',
            title: 'The Selfish Giant',
            author: 'Oscar Wilde',
            segments: _fixtureSegments,
            addedAt: DateTime.utc(2026, 12, 2),
            currentGlobalWordIndex: 0,
            totalWordCount: 6,
            lastOpenedAt: DateTime.utc(2026, 12, 7, 11, 0),
          ),
        ];

        final store = await tester.runAsync(
          () => buildStoreWithBooks(temp!, books),
        );
        addTearDown(store!.dispose);

        await tester.binding.setSurfaceSize(const Size(412, 915));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final midnightPalette = resolveReaderPalette(
          ReaderTheme.midnight,
          Brightness.dark,
        );
        final midnightTheme = buildReaderThemeData(midnightPalette);

        await tester.pumpWidget(
          buildLibraryHarness(
            store,
            theme: midnightTheme,
            textScaler: const TextScaler.linear(2.0),
          ),
        );
        await tester.pump();

        expect(tester.takeException(), isNull);
        final continueCard = tester.widget<Material>(
          find.byKey(const ValueKey<String>('library_continue_card')),
        );
        expect(continueCard.color, midnightTheme.extension<InkAndEchoColors>()!.canvasCool);
        expect(find.text('66%'), findsNWidgets(2)); // Continue + grid card
        expect(find.text('0%'), findsOneWidget);
      },
    );
  });

  group('Part C: end-to-end sync backup progress, freshness, and protection', () {
    late Directory temp;
    late LibraryStorage storage;
    late Directory cacheDir;
    late TranscriptCache cache;
    late AlignmentService alignment;
    late DateTime now;
    late LibraryStore store;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('echoleaf_sync_prog_');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      cacheDir = Directory('${temp.path}/transcript_cache');
      cache = TranscriptCache(directory: cacheDir);
      alignment = AlignmentService(
        storage: storage,
        transcriptCache: cache,
        transcriberFactory: () =>
            throw StateError('Whisper must not be opened'),
      );
      now = DateTime.utc(2026, 12, 7, 13, 20, 0, 111);
      store = LibraryStore(
        alignment: alignment,
        audioProbe: (_, {fileName}) async => const AudioProbeResult.playable(),
        clock: () => now,
      );
    });

    tearDown(() async {
      store.dispose();
      await deleteTempDirBestEffort(temp);
    });

    Future<StoredBook> addBook({
      List<TextSegment> segments = _fixtureSegments,
      String audio = 'fixture audio',
    }) async {
      final dir = await storage.bookDir('book');
      final file = await File('${dir.path}/audiobook.m4b').writeAsString(audio);
      final book = StoredBook(
        id: 'book',
        title: 'Fixture',
        author: 'Test Author',
        segments: segments,
        audioPath: file.path,
        addedAt: DateTime.utc(2026),
      );
      await storage.save(book);
      await store.load();
      return book;
    }

    test(
      'freshly opened book (at word 0) accepts earlier Apple fixture, round-trips 4 keys with null audioSeconds, and is idempotent at wire precision',
      () async {
        final book = await addBook();
        // Simulate user opening the book on Device 2 to reach Import Sync Backup.
        now = DateTime.utc(2026, 12, 7, 18, 0, 0);
        await store.markBookOpened(book, openedAt: now);
        // No-change save at 0:00 (2s timer before tapping Import Sync Backup).
        await store.updateProgress(
          store.latestBook(book),
          segmentIndex: 0,
          pageInChapter: 0,
          wordIndex: 0,
          audioSeconds: 0.0,
          now: now.add(const Duration(seconds: 2)),
        );
        final opened = store.latestBook(book);
        expect(opened.displayPercent, 0);
        expect(opened.lastOpenedAt, isNotNull);
        expect(opened.progressUpdatedAt, isNull);

        // Import Apple fixture (dated 13:15:00.123Z, earlier than open time 18:00!).
        final restore = await store.importSyncBackup(
          opened,
          _appleProgressFixture,
        );
        // Brief 40 C9: the book shows its start, so the place is taken and
        // stamped with the commit time; a backup without an audio place
        // leaves the saved audio alone.
        expect(restore.decision, BackupPlaceDecision.take);
        expect(restore.placeCommit, BackupPlaceCommit.committed);
        expect(restore.book.currentSegmentIndex, 0);
        expect(restore.book.currentWordIndex, 2);
        expect(restore.book.currentGlobalWordIndex, 2);
        expect(restore.book.totalWordCount, 6);
        expect(restore.book.displayPercent, 33);
        expect(restore.book.currentAudioSeconds, opened.currentAudioSeconds);
        expect(restore.book.progressUpdatedAt, now);

        // Persisted to disk and survives reload.
        final reloaded = (await storage.find(book.id))!;
        expect(reloaded.currentGlobalWordIndex, 2);
        expect(reloaded.currentAudioSeconds, opened.currentAudioSeconds);
        expect(reloaded.displayPercent, 33);

        // Export and verify exact 4-key progress shape including explicit null audioSeconds.
        final exported = File('${temp.path}/apple-roundtrip.inkecho-sync.json');
        await store.exportSyncBackup(
          restore.book,
          exported,
          appVersion: '0.2.4',
          durationSeconds: 3.5,
        );
        final rawJson =
            jsonDecode(await exported.readAsString()) as Map<String, dynamic>;
        final progressMap = rawJson['progress'] as Map<String, dynamic>;
        expect(
          progressMap.keys.toSet(),
          {'wordIndex', 'audioSeconds', 'percent', 'updatedAt'},
        );
        expect(progressMap['wordIndex'], 2);
        expect(progressMap['percent'], 33);
        expect(progressMap['updatedAt'], '2026-12-07T18:00:00.000Z');

        // Re-importing the same backup away from the start keeps the place.
        final second = await store.importSyncBackup(
          restore.book,
          _appleProgressFixture,
        );
        expect(second.decision, BackupPlaceDecision.keep);
        expect(second.book.currentGlobalWordIndex, 2);
      },
    );

    test(
      'a backup elsewhere moves the place only by Go There, and an older one away from the start keeps it',
      () async {
        final book = await addBook();
        final appleRestore = await store.importSyncBackup(
          book,
          _appleProgressFixture,
        );
        expect(appleRestore.decision, BackupPlaceDecision.take);

        // Reopen much later and run a no-change save: must NOT bump progressUpdatedAt.
        await store.markBookOpened(
          appleRestore.book,
          openedAt: DateTime.utc(2026, 12, 8, 9, 0),
        );
        await store.updateProgress(
          store.latestBook(book),
          segmentIndex: 0,
          pageInChapter: 0,
          wordIndex: 2,
          now: DateTime.utc(2026, 12, 8, 9, 0, 2),
        );
        expect(store.latestBook(book).progressUpdatedAt, now);

        // The Android fixture's place is on another page: the reader asks,
        // and Go There applies word 4 and audio 2.25 s.
        final asked = await store.importSyncBackup(
          store.latestBook(book),
          _androidProgressFixture,
          decidePlace: (_) async => BackupPlaceDecision.ask,
        );
        expect(asked.decision, BackupPlaceDecision.ask);
        expect(asked.book.currentGlobalWordIndex, 2);
        final goThere = await store.applyBackupPlace(
          asked.book,
          asked.place!,
          syncRevision: asked.syncRevision,
        );
        expect(goThere.commit, BackupPlaceCommit.committed);
        final androidRestore = (book: goThere.book!);
        expect(androidRestore.book.currentSegmentIndex, 1);
        expect(androidRestore.book.currentWordIndex, 1);
        expect(androidRestore.book.currentGlobalWordIndex, 4);
        expect(androidRestore.book.displayPercent, 66);
        expect(androidRestore.book.currentAudioSeconds, 2.25);

        // Re-export matches Android fixture's progress values.
        final exported = File(
          '${temp.path}/android-roundtrip.inkecho-sync.json',
        );
        await store.exportSyncBackup(
          androidRestore.book,
          exported,
          appVersion: '0.2.4',
          durationSeconds: 3.5,
        );
        final decoded = await SyncBackup.read(exported);
        expect(decoded.progress!.wordIndex, 4);
        expect(decoded.progress!.audioSeconds, 2.25);
        expect(decoded.progress!.percent, 66);
        expect(decoded.progress!.updatedAt, now);

        // Importing the Apple fixture away from the start keeps this place.
        final older = await store.importSyncBackup(
          androidRestore.book,
          _appleProgressFixture,
        );
        expect(older.decision, BackupPlaceDecision.keep);
        expect(older.book.currentGlobalWordIndex, 4);
        expect(older.book.currentAudioSeconds, 2.25);
      },
    );

    test(
      'without a reader, a newer backup at an earlier place keeps this place: stamps do not decide',
      () async {
        final book = await addBook();
        await store.importSyncBackup(book, _androidProgressFixture);
        expect(store.latestBook(book).currentGlobalWordIndex, 4);

        // Build a NEWER backup (13:30:00.000Z) that sits at an EARLIER word (1) & audio (0.5s).
        final data =
            jsonDecode(_androidProgressFixture.readAsStringSync())
                as Map<String, dynamic>;
        data['progress'] = {
          'wordIndex': 1,
          'audioSeconds': 0.5,
          'percent': 16,
          'updatedAt': '2026-12-07T13:30:00.000Z',
        };
        final newerEarlierFile = await File(
          '${temp.path}/newer-earlier.inkecho-sync.json',
        ).writeAsString(jsonEncode(data));

        final restored = await store.importSyncBackup(
          store.latestBook(book),
          newerEarlierFile,
        );
        expect(restored.decision, BackupPlaceDecision.keep);
        expect(restored.book.currentGlobalWordIndex, 4);
        expect(restored.book.currentAudioSeconds, 2.25);
      },
    );

    test(
      'does not apply word position to mismatched book identity while keeping alignment rebuild branch',
      () async {
        final book = await addBook(segments: _changedSegments);
        await store.updateProgress(
          book,
          segmentIndex: 1,
          wordIndex: 2,
          audioSeconds: 3.0,
          now: DateTime.utc(2026, 12, 7, 10, 0),
        );
        final restored = await store.importSyncBackup(
          store.latestBook(book),
          _androidProgressFixture,
        );
        expect(restored.decision, BackupPlaceDecision.none);
        expect(
          restored.map.words.map((w) => w.segmentId),
          contains('new-chapter-1'),
        );
        // Local place preserved untouched.
        expect(restored.book.currentSegmentIndex, 1);
        expect(restored.book.currentWordIndex, 2);
        expect(restored.book.currentAudioSeconds, 3.0);
      },
    );

    test('old backup without progress preserves existing local progress', () async {
      final book = await addBook();
      await store.updateProgress(
        book,
        segmentIndex: 1,
        wordIndex: 1,
        audioSeconds: 2.0,
        now: DateTime.utc(2026, 12, 7, 10, 0),
      );
      final restored = await store.importSyncBackup(
        store.latestBook(book),
        _legacyFixture,
      );
      expect(restored.decision, BackupPlaceDecision.none);
      expect(restored.book.currentSegmentIndex, 1);
      expect(restored.book.currentWordIndex, 1);
      expect(restored.book.currentAudioSeconds, 2.0);
    });

    test(
      'stale reader and playhead saves carrying an older progress epoch cannot clobber an applied backup',
      () async {
        final book = await addBook();
        final staleEpoch = store.progressEpochFor(book.id);

        final restored = await store.importSyncBackup(
          book,
          _androidProgressFixture,
        );
        expect(restored.placeCommit, BackupPlaceCommit.committed);
        expect(store.progressEpochFor(book.id), greaterThan(staleEpoch));

        // Stale reader save & stale audio playhead save must both be dropped.
        await store.updateProgress(
          book,
          segmentIndex: 0,
          pageInChapter: 0,
          wordIndex: 0,
          audioSeconds: 0.2,
          now: DateTime.utc(2026, 12, 7, 19, 0),
          expectedProgressEpoch: staleEpoch,
        );
        await store.updateAudioProgress(
          book.id,
          audioSeconds: 0.2,
          now: DateTime.utc(2026, 12, 7, 19, 0),
          expectedProgressEpoch: staleEpoch,
        );

        final current = store.latestBook(book);
        expect(current.currentSegmentIndex, 1);
        expect(current.currentWordIndex, 1);
        expect(current.currentGlobalWordIndex, 4);
        expect(current.currentAudioSeconds, 2.25);
        // Stamped with the restore's own time (brief 40 C9, section 6.3).
        expect(current.progressUpdatedAt, now);
      },
    );

    test(
      'progress save failure during importSyncBackup surfaces error and rolls back newly written alignment.json',
      () async {
        final failingStorage = _FailingSaveStorage(
          root: Directory('${temp.path}/FailingBooks'),
        );
        final failingAlignment = AlignmentService(
          storage: failingStorage,
          transcriptCache: cache,
          transcriberFactory: () =>
              throw StateError('Whisper must not be opened'),
        );
        final failingStore = LibraryStore(
          alignment: failingAlignment,
          audioProbe: (_, {fileName}) async =>
              const AudioProbeResult.playable(),
        );
        addTearDown(failingStore.dispose);

        final dir = await failingStorage.bookDir('fail-book');
        final audioFile = await File(
          '${dir.path}/audiobook.m4b',
        ).writeAsString('fixture audio');
        final book = StoredBook(
          id: 'fail-book',
          title: 'Fixture',
          author: 'Test Author',
          segments: _fixtureSegments,
          audioPath: audioFile.path,
          addedAt: DateTime.utc(2026),
        );
        await failingStorage.save(book);
        await failingStore.load();

        failingStorage.failNextSave = true;
        await expectLater(
          failingStore.importSyncBackup(book, _androidProgressFixture),
          throwsA(isA<FileSystemException>()),
        );
        // No orphaned alignment.json left behind and in-memory book unchanged.
        expect(await File('${dir.path}/alignment.json').exists(), isFalse);
        expect(failingStore.latestBook(book).alignmentPath, isNull);
        expect(failingStore.latestBook(book).currentGlobalWordIndex, isNull);
      },
    );

    testWidgets(
      'live scrolling ReaderScreen + AudioCoordinator applies external backup restore without stale playhead clobber',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(430, 860));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        activeReaderSettings.value = const ReaderSettings(scroll: true);

        final book = await tester.runAsync(() => addBook());
        final player = _StubAudioPlayer();
        final coordinator = AudioCoordinator(
          store: store,
          player: player,
          chapterLoader: AudiobookChapterLoader(
            storage: store.storage,
            readEmbedded: (_) async => const [],
          ),
          progressPersistInterval: const Duration(minutes: 5),
          fileExists: (_) => true,
        );
        addTearDown(coordinator.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store,
              book: store.latestBook(book!),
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

        // Simulate playing at 1.0s before backup restore arrives.
        await tester.runAsync(() async {
          await coordinator.play();
          await player.seekSeconds(1.0);
        });
        await tester.pump();

        // Import Android progress backup (segment 1, word 1, audio 2.25s).
        final restored = await tester.runAsync(
          () => store.importSyncBackup(
            store.latestBook(book),
            _androidProgressFixture,
            decidePlace: (_) async => BackupPlaceDecision.take,
          ),
        );
        expect(restored!.placeCommit, BackupPlaceCommit.committed);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();

        // Close ReaderScreen: dispose() must NOT clobber the restored word or audio!
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 80)),
        );
        await tester.pump();

        final onDisk = await tester.runAsync(() => storage.find(book.id));
        expect(onDisk!.currentSegmentIndex, 1);
        expect(onDisk.currentWordIndex, 1);
        expect(onDisk.currentGlobalWordIndex, 4);
        expect(onDisk.currentAudioSeconds, closeTo(2.25, 0.01));
        expect(player.position.inMilliseconds, 2250);
      },
    );
  });
}
