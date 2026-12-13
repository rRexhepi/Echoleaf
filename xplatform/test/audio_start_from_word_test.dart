import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

import 'backup/backup_test_support.dart';
import 'support/fake_reader_player.dart';

const _model = 'sherpa-onnx-whisper-base.en-int8';

Uint8List _wav(int seconds) {
  final n = seconds * 8000;
  List<int> u32(int v) => [
    v & 0xFF,
    (v >> 8) & 0xFF,
    (v >> 16) & 0xFF,
    (v >> 24) & 0xFF,
  ];
  final header = BytesBuilder()
    ..add(ascii.encode('RIFF'))
    ..add(u32(36 + n))
    ..add(ascii.encode('WAVEfmt '))
    ..add(u32(16))
    ..add([1, 0, 1, 0])
    ..add(u32(8000))
    ..add(u32(8000))
    ..add([1, 0, 8, 0])
    ..add(ascii.encode('data'))
    ..add(u32(n))
    ..add(List<int>.filled(n, 0x80));
  return header.takeBytes();
}

/// Builds a deterministic AlignmentMap where word `i` starts at `(i + 1) * 0.10`s.
AlignmentMap _alignmentFor(StoredBook book) {
  final words = [for (final s in book.segments) ...tokenizeWords(s.text)];
  final transcript = [
    for (var i = 0; i < words.length; i++)
      AudioWord(
        text: words[i],
        startSeconds: (i + 1) * 0.10,
        endSeconds: (i + 1) * 0.10 + 0.08,
        confidence: 1,
      ),
  ];
  return const Aligner().align(
    audio: transcript,
    segments: book.segments,
    transcriptModelIdentifier: _model,
  );
}

SyncBackup _syncFor(StoredBook book, File audio) {
  final words = [for (final s in book.segments) ...tokenizeWords(s.text)];
  final transcript = [
    for (var i = 0; i < words.length; i++)
      AudioWord(
        text: words[i],
        startSeconds: (i + 1) * 0.10,
        endSeconds: (i + 1) * 0.10 + 0.08,
        confidence: 1,
      ),
  ];
  return SyncBackup(
    createdAt: DateTime.utc(2026, 12, 11),
    app: (platform: 'linux', version: '0.9.0'),
    audio: (
      sha256: sha256.convert(audio.readAsBytesSync()).toString(),
      durationSeconds: 3,
      originalFileName: 'round.wav',
    ),
    transcript: AudioTranscript(modelIdentifier: _model, words: transcript),
    alignment: _alignmentFor(book).toJson(),
    book: (
      title: book.title,
      author: book.author,
      wordListSha256: bookWordListSha256(book.segments),
    ),
  );
}

void main() {
  late Directory temp;
  final stores = <LibraryStore>[];

  LibraryStore fresh(String name) {
    final dir = Directory('${temp.path}/$name')..createSync(recursive: true);
    final store = backupTestStore(dir);
    stores.add(store);
    return store;
  }

  File writeEpub(String name) => File('${temp.path}/$name.epub')
    ..writeAsBytesSync(
      tinyEpub('Word Start Book', const [
        // 9 words (global indices 0..8)
        ('chapter-1', 'The quick brown fox jumps over the lazy dog.'),
        // 8 words (global indices 9..16); word 2 in chapter-2 is global index 11 ('quickly')
        ('chapter-2', 'Packed boxes quickly with five dozen liquor jugs.'),
      ]),
    );

  File writeAudio(String name) =>
      File('${temp.path}/$name.wav')..writeAsBytesSync(_wav(3));

  Future<StoredBook> seedBook(
    LibraryStore store, {
    required File epub,
    required File audio,
    required bool withAlignment,
    int segmentIndex = 1,
    int wordIndex = 2,
    int globalWordIndex = 11,
    double? audioSeconds,
  }) async {
    var book = (await store.importBook(epub, originalFileName: 'book.epub'))!;
    book = await store.attachAudio(book, audio, originalFileName: 'book.wav');
    String? alignmentPath;
    if (withAlignment) {
      final dir = await store.storage.bookDir(book.id);
      final file = File('${dir.path}/alignment.json');
      await file.writeAsString(jsonEncode(_alignmentFor(book).toJson()));
      alignmentPath = file.path;
    }
    final saved = book.copyWith(
      alignmentPath: alignmentPath,
      currentSegmentIndex: segmentIndex,
      currentPageInChapter: 0,
      currentWordIndex: wordIndex,
      currentGlobalWordIndex: globalWordIndex,
      totalWordCount: 17,
      currentAudioSeconds: audioSeconds,
      clearCurrentAudioSeconds: audioSeconds == null,
      progressUpdatedAt: DateTime.utc(2026, 12, 11),
    );
    await store.storage.save(saved);
    await store.load();
    return store.bookById(book.id)!;
  }

  AudioCoordinator makeCoordinator(LibraryStore store, FakeReaderPlayer player) {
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
    return coordinator;
  }

  Future<void> waitForPosition(
    FakeReaderPlayer player,
    int expectedMs, {
    WidgetTester? tester,
  }) async {
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (player.position.inMilliseconds != expectedMs &&
        DateTime.now().isBefore(deadline)) {
      if (tester != null) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
  }

  setUp(() {
    temp = Directory.systemTemp.createTempSync('audio_start_word_');
  });

  tearDown(() {
    for (final s in stores) {
      s.dispose();
    }
    stores.clear();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('AudioCoordinator starts at saved word aligned time when currentAudioSeconds is null', () async {
    final store = fresh('coord_word');
    await store.load();
    final book = await seedBook(
      store,
      epub: writeEpub('c1'),
      audio: writeAudio('c1'),
      withAlignment: true,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: null,
    );
    // Global index 11 has startSeconds = (11 + 1) * 0.10 = 1.20s.
    final expectedTime = AlignmentService.seekTimeForParagraph(
      (await store.loadAlignment(book))!,
      segments: book.segments,
      segmentId: book.segments[1].id,
      wordIndex: 2,
    )!;
    expect(expectedTime, closeTo(1.20, 0.001));

    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(store, player);

    final ok = await coordinator.presentBook(book);
    expect(ok, isTrue);
    expect(player.position.inMilliseconds, (expectedTime * 1000).round());
    // Loading paused must not prematurely persist currentAudioSeconds.
    expect(store.bookById(book.id)!.currentAudioSeconds, isNull);

    await coordinator.play();
    expect(player.isPlaying, isTrue);
    expect(player.position.inMilliseconds, (expectedTime * 1000).round());
    final afterPlay = store.bookById(book.id)!;
    expect(afterPlay.currentSegmentIndex, 1);
    expect(afterPlay.currentWordIndex, 2);
    expect(afterPlay.currentGlobalWordIndex, 11);
    expect(afterPlay.currentAudioSeconds, closeTo(expectedTime, 0.01));
  });

  test('AudioCoordinator keeps 0:00 for saved 0.0, book start, or missing alignment', () async {
    final epub = writeEpub('guards');
    final audio = writeAudio('guards');

    // Explicit saved 0.0 must stay at 0:00 even when text is at word 11.
    final storeZero = fresh('guard_zero');
    await storeZero.load();
    final bookZero = await seedBook(
      storeZero,
      epub: epub,
      audio: audio,
      withAlignment: true,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: 0.0,
    );
    final playerZero = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordZero = makeCoordinator(storeZero, playerZero);
    await coordZero.presentBook(bookZero);
    expect(playerZero.position, Duration.zero);

    // Book at start (word 0) with null audioSeconds stays at 0:00.
    final storeStart = fresh('guard_start');
    await storeStart.load();
    final bookStart = await seedBook(
      storeStart,
      epub: epub,
      audio: audio,
      withAlignment: true,
      segmentIndex: 0,
      wordIndex: 0,
      globalWordIndex: 0,
      audioSeconds: null,
    );
    final playerStart = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordStart = makeCoordinator(storeStart, playerStart);
    await coordStart.presentBook(bookStart);
    expect(playerStart.position, Duration.zero);

    // No alignment map stays at 0:00.
    final storeNoMap = fresh('guard_nomap');
    await storeNoMap.load();
    final bookNoMap = await seedBook(
      storeNoMap,
      epub: epub,
      audio: audio,
      withAlignment: false,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: null,
    );
    final playerNoMap = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordNoMap = makeCoordinator(storeNoMap, playerNoMap);
    await coordNoMap.presentBook(bookNoMap);
    expect(playerNoMap.position, Duration.zero);
  });

  test('map arriving after audio in AudioCoordinator seeks loaded book and next play starts from word', () async {
    final epub = writeEpub('late_map');
    final audio = writeAudio('late_map');
    final store = fresh('late_map');
    await store.load();
    final book = await seedBook(
      store,
      epub: epub,
      audio: audio,
      withAlignment: false,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: null,
    );

    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(store, player);
    await coordinator.presentBook(book);
    expect(player.position, Duration.zero);
    expect(store.bookById(book.id)!.currentAudioSeconds, isNull);

    // Sync arrives after audio was already loaded (as when alignment finishes
    // or a waiting sync applies).
    final syncFile = File('${temp.path}/late.inkecho-sync.json');
    await _syncFor(book, audio).writeToFile(syncFile);
    await store.importSyncBackup(
      store.bookById(book.id)!,
      syncFile,
      decidePlace: (_) async => BackupPlaceDecision.keep,
    );
    await waitForPosition(player, 1200);

    expect(player.position.inMilliseconds, 1200);
    await coordinator.play();
    expect(player.isPlaying, isTrue);
    expect(player.position.inMilliseconds, 1200);
  });

  test('waiting sync applied on audio attach starts next load from saved word', () async {
    final placeAt = DateTime.utc(2026, 12, 11, 12);
    final epub = writeEpub('wait_sync');
    final audio = writeAudio('wait_sync');

    final src = fresh('src_wait_sync');
    await src.load();
    var srcBook = (await src.importBook(epub, originalFileName: 'book.epub'))!;
    await src.updateProgress(
      srcBook,
      segmentIndex: 1,
      pageInChapter: 0,
      wordIndex: 2,
      globalWordIndex: 11,
      now: placeAt,
    );
    srcBook = await src.attachAudio(srcBook, audio, originalFileName: 'book.wav');
    final syncFile = File('${temp.path}/wait_sync.inkecho-sync.json');
    await _syncFor(srcBook, audio).writeToFile(syncFile);
    await src.importSyncBackup(srcBook, syncFile);

    final backup = File('${temp.path}/wait_sync.echoleaf-backup');
    await src.writeLibraryBackup(backup, withFiles: false, appVersion: '0.9.0');

    final dst = fresh('dst_wait_sync');
    await dst.load();
    final report = await dst.restoreLibraryBackup(
      await dst.previewLibraryRestore(backup),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.waiting, 1);

    // Import ebook (applies place word 11 with audioSeconds: null, queues sync
    // as waitingForAudio), then attach audio (applies waiting sync).
    var local = (await dst.importBook(epub, originalFileName: 'book.epub'))!;
    expect(local.currentGlobalWordIndex, 11);
    expect(local.currentAudioSeconds, isNull);
    expect(local.alignmentPath, isNull);

    local = await dst.attachAudio(local, audio, originalFileName: 'book.wav');
    expect(local.alignmentPath, isNotNull);
    expect(local.currentAudioSeconds, isNull);

    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(dst, player);
    await coordinator.presentBook(local);
    expect(player.position.inMilliseconds, 1200);
  });

  test('loaded AudioCoordinator seeks to restored word time when library restore drops audioSeconds on aligned book', () async {
    final epub = writeEpub('restore_aligned');
    final audio = writeAudio('restore_aligned');
    final store = fresh('restore_aligned');
    await store.load();
    final book = await seedBook(
      store,
      epub: epub,
      audio: audio,
      withAlignment: true,
      segmentIndex: 0,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.30,
    );

    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(store, player);
    await coordinator.switchToBook(book, autoPlay: true);
    expect(player.isPlaying, isTrue);
    expect(player.position.inMilliseconds, 300);

    final archive = await writeTestArchive(
      File('${temp.path}/restore_aligned.echoleaf-backup'),
      books: [
        TestArchiveBook(
          key: 'book-1',
          title: book.title,
          author: book.author,
          wordListSha256: bookWordListSha256(book.segments),
          state: BackupBookState(
            annotations: const SharedAnnotationList([]),
            place: SyncBackupProgress(
              wordIndex: 11,
              audioSeconds: null,
              percent: 64,
              updatedAt: DateTime.utc(2026, 12, 12),
            ),
          ),
        ),
      ],
    );

    await store.restoreLibraryBackup(
      await store.previewLibraryRestore(archive),
      placesChoice: PlacesChoice.useBackup,
    );
    await waitForPosition(player, 1200);

    expect(player.isPlaying, isFalse);
    expect(player.position.inMilliseconds, 1200);
    expect(store.bookById(book.id)!.currentGlobalWordIndex, 11);
    expect(store.bookById(book.id)!.currentAudioSeconds, isNull);
  });

  testWidgets('desktop ReaderScreen starts audio from saved word, follow stays on chapter, first save keeps text place', (tester) async {
    final store = fresh('reader_desktop');
    final book = (await tester.runAsync(() async {
      await store.load();
      return seedBook(
        store,
        epub: writeEpub('rd'),
        audio: writeAudio('rd'),
        withAlignment: true,
        segmentIndex: 1,
        wordIndex: 2,
        globalWordIndex: 11,
        audioSeconds: null,
      );
    }))!;
    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    addTearDown(player.dispose);

    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: ReaderScreen(
          book: book,
          store: store,
          player: player,
          pageTurnMode: PageTurnMode.none,
          readAlongMode: ReadAlongMode.word,
          openImmersive: true,
        ),
      ),
    );
    await tester.pump();
    await waitForPosition(player, 1200, tester: tester);

    expect(player.position.inMilliseconds, 1200);

    // Start playback with read-along follow active: must not pull page to ch 0.
    await tester.runAsync(() => player.play());
    player.tick(const Duration(milliseconds: 1200));
    await tester.pump();

    // Unmount ReaderScreen to trigger the first progress save after load.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });

    final saved = store.bookById(book.id)!;
    expect(saved.currentSegmentIndex, 1);
    expect(saved.currentWordIndex, 2);
    expect(saved.currentGlobalWordIndex, 11);
    expect(saved.currentAudioSeconds, closeTo(1.20, 0.01));
  });

  testWidgets('mobile ReaderScreen with AudioCoordinator starts audio from saved word and first save keeps text place', (tester) async {
    final store = fresh('reader_mobile');
    final book = (await tester.runAsync(() async {
      await store.load();
      return seedBook(
        store,
        epub: writeEpub('rm'),
        audio: writeAudio('rm'),
        withAlignment: true,
        segmentIndex: 1,
        wordIndex: 2,
        globalWordIndex: 11,
        audioSeconds: null,
      );
    }))!;
    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(store, player);

    await tester.binding.setSurfaceSize(const Size(412, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: ReaderScreen(
          book: book,
          store: store,
          audioCoordinator: coordinator,
          pageTurnMode: PageTurnMode.none,
          readAlongMode: ReadAlongMode.word,
          openImmersive: true,
        ),
      ),
    );
    await tester.pump();
    await waitForPosition(player, 1200, tester: tester);

    expect(player.position.inMilliseconds, 1200);

    await tester.runAsync(() => coordinator.play());
    player.tick(const Duration(milliseconds: 1200));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });

    final saved = store.bookById(book.id)!;
    expect(saved.currentSegmentIndex, 1);
    expect(saved.currentWordIndex, 2);
    expect(saved.currentGlobalWordIndex, 11);
    expect(saved.currentAudioSeconds, closeTo(1.20, 0.01));
  });

  testWidgets('desktop ReaderScreen seeks to saved word when alignment arrives after audio load', (tester) async {
    final epub = writeEpub('rd_late');
    final audio = writeAudio('rd_late');
    final store = fresh('reader_desktop_late');
    final book = (await tester.runAsync(() async {
      await store.load();
      return seedBook(
        store,
        epub: epub,
        audio: audio,
        withAlignment: false,
        segmentIndex: 1,
        wordIndex: 2,
        globalWordIndex: 11,
        audioSeconds: null,
      );
    }))!;
    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    addTearDown(player.dispose);

    await tester.binding.setSurfaceSize(const Size(800, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: ReaderScreen(
          book: book,
          store: store,
          player: player,
          pageTurnMode: PageTurnMode.none,
          readAlongMode: ReadAlongMode.word,
          openImmersive: true,
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();
    expect(player.position, Duration.zero);

    await tester.runAsync(() async {
      final syncFile = File('${temp.path}/rd_late.inkecho-sync.json');
      await _syncFor(book, audio).writeToFile(syncFile);
      await store.importSyncBackup(
        store.bookById(book.id)!,
        syncFile,
        decidePlace: (_) async => BackupPlaceDecision.keep,
      );
    });
    await tester.pump();
    await waitForPosition(player, 1200, tester: tester);

    expect(player.position.inMilliseconds, 1200);
  });

  test('unaligned middle chapter between two timed chapters starts at 0:00, not interpolated mid-audio', () async {
    final epub = File('${temp.path}/three_ch.epub')
      ..writeAsBytesSync(
        tinyEpub('Three Chapter Book', const [
          ('chapter-1', 'Alpha beta gamma delta epsilon.'),
          ('chapter-2', 'Unaligned middle chapter words here.'),
          ('chapter-3', 'Omega sigma theta kappa lambda.'),
        ]),
      );
    final audio = writeAudio('three_ch');
    final store = fresh('three_ch');
    await store.load();
    var book = (await store.importBook(epub, originalFileName: 'three.epub'))!;
    book = await store.attachAudio(book, audio, originalFileName: 'three.wav');
    // Anchors in chapter-1 and chapter-3 ONLY; chapter-2 has no anchors.
    final map = AlignmentMap(
      words: [
        WordAnchor(segmentId: book.segments[0].id, wordIndex: 0, startSeconds: 0.10, endSeconds: 0.18, audioIndex: 0, confidence: 1),
        WordAnchor(segmentId: book.segments[0].id, wordIndex: 4, startSeconds: 0.50, endSeconds: 0.58, audioIndex: 1, confidence: 1),
        WordAnchor(segmentId: book.segments[2].id, wordIndex: 0, startSeconds: 2.00, endSeconds: 2.08, audioIndex: 2, confidence: 1),
        WordAnchor(segmentId: book.segments[2].id, wordIndex: 4, startSeconds: 2.40, endSeconds: 2.48, audioIndex: 3, confidence: 1),
      ],
      sentences: const [],
      audioWordStarts: const [0.10, 0.50, 2.00, 2.40],
      createdAt: DateTime.utc(2026, 12, 11),
      modelIdentifier: _model,
    );
    final dir = await store.storage.bookDir(book.id);
    final alignFile = File('${dir.path}/alignment.json')
      ..writeAsStringSync(jsonEncode(map.toJson()));
    final saved = book.copyWith(
      alignmentPath: alignFile.path,
      currentSegmentIndex: 1,
      currentWordIndex: 2,
      currentGlobalWordIndex: 7,
      totalWordCount: 15,
      clearCurrentAudioSeconds: true,
      progressUpdatedAt: DateTime.utc(2026, 12, 11),
    );
    await store.storage.save(saved);
    await store.load();
    final loaded = store.bookById(book.id)!;

    // seekTimeForParagraph itself keeps its cross-chapter interpolation for
    // other callers, while initialAudioSecondsForWord stays same-chapter only.
    expect(
      AlignmentService.seekTimeForParagraph(
        map,
        segments: loaded.segments,
        segmentId: loaded.segments[1].id,
        wordIndex: 2,
      ),
      isNotNull,
    );
    expect(AlignmentService.initialAudioSecondsForWord(loaded, map), isNull);

    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(store, player);
    await coordinator.presentBook(loaded);
    expect(player.position, Duration.zero);
  });

  test('same-chapter nearest earlier anchor is used, but words before first anchor or past partial frontier return 0:00', () async {
    final epub = writeEpub('same_ch_partial');
    final audio = writeAudio('same_ch_partial');
    final store = fresh('same_ch_partial');
    await store.load();
    var book = (await store.importBook(epub, originalFileName: 'p.epub'))!;
    book = await store.attachAudio(book, audio, originalFileName: 'p.wav');

    // Partial map: anchors in chapter-1 (words 0, 8) and chapter-2 (words 2, 5).
    // Frontier stops at chapter-2 word 5 (global index 14).
    final partialMap = AlignmentMap(
      words: [
        WordAnchor(segmentId: book.segments[0].id, wordIndex: 0, startSeconds: 0.10, endSeconds: 0.18, audioIndex: 0, confidence: 1),
        WordAnchor(segmentId: book.segments[0].id, wordIndex: 8, startSeconds: 0.90, endSeconds: 0.98, audioIndex: 1, confidence: 1),
        WordAnchor(segmentId: book.segments[1].id, wordIndex: 2, startSeconds: 1.20, endSeconds: 1.28, audioIndex: 2, confidence: 1),
        WordAnchor(segmentId: book.segments[1].id, wordIndex: 5, startSeconds: 1.50, endSeconds: 1.58, audioIndex: 3, confidence: 1),
      ],
      sentences: const [],
      audioWordStarts: const [0.10, 0.90, 1.20, 1.50],
      createdAt: DateTime.utc(2026, 12, 11),
      modelIdentifier: _model,
    );

    // 1. Word 4 in chapter-2 (between word 2 and word 5, covered by map):
    //    must pick nearest earlier aligned word in the same chapter (word 2 -> 1.20s).
    final covered = book.copyWith(
      currentSegmentIndex: 1,
      currentWordIndex: 4,
      currentGlobalWordIndex: 13,
      clearCurrentAudioSeconds: true,
    );
    expect(
      AlignmentService.initialAudioSecondsForWord(covered, partialMap),
      closeTo(1.20, 0.001),
    );

    // 2. Word 1 in chapter-2 (before first anchor in chapter-2):
    //    no earlier anchor in the same chapter -> null (0:00), must not use chapter-1.
    final beforeFirstInCh = book.copyWith(
      currentSegmentIndex: 1,
      currentWordIndex: 1,
      currentGlobalWordIndex: 10,
      clearCurrentAudioSeconds: true,
    );
    expect(
      AlignmentService.initialAudioSecondsForWord(beforeFirstInCh, partialMap),
      isNull,
    );

    // 3. Word 7 in chapter-2 (global 16, past partial map frontier global 14):
    //    must not clamp to frontier word 5 (1.50s) -> null (0:00).
    final pastFrontier = book.copyWith(
      currentSegmentIndex: 1,
      currentWordIndex: 7,
      currentGlobalWordIndex: 16,
      clearCurrentAudioSeconds: true,
    );
    expect(
      AlignmentService.initialAudioSecondsForWord(pastFrontier, partialMap),
      isNull,
    );
  });

  test('two text-only library restores on a loaded aligned book re-seek the playhead to each new word', () async {
    final epub = writeEpub('two_text_restores');
    final audio = writeAudio('two_text_restores');
    final store = fresh('two_text_restores');
    await store.load();
    final book = await seedBook(
      store,
      epub: epub,
      audio: audio,
      withAlignment: true,
      segmentIndex: 0,
      wordIndex: 4, // 'jumps' -> global 4 -> 0.50s
      globalWordIndex: 4,
      audioSeconds: null,
    );

    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(store, player);
    await coordinator.presentBook(book);
    expect(player.position.inMilliseconds, 500);
    expect(store.bookById(book.id)!.currentAudioSeconds, isNull);

    Future<File> textOnlyBackup(String name, int wordIndex, DateTime at) =>
        writeTestArchive(
          File('${temp.path}/$name.echoleaf-backup'),
          books: [
            TestArchiveBook(
              key: 'book-1',
              title: book.title,
              author: book.author,
              wordListSha256: bookWordListSha256(book.segments),
              state: BackupBookState(
                annotations: const SharedAnnotationList([]),
                place: SyncBackupProgress(
                  wordIndex: wordIndex,
                  audioSeconds: null,
                  percent: 50,
                  updatedAt: at,
                ),
              ),
            ),
          ],
        );

    // First text-only restore: word 9 (ch2 word 0 'Packed' -> 1.00s).
    final firstArchive = await textOnlyBackup(
      'first_text_only',
      9,
      DateTime.utc(2026, 12, 12, 1),
    );
    await store.restoreLibraryBackup(
      await store.previewLibraryRestore(firstArchive),
      placesChoice: PlacesChoice.useBackup,
    );
    await waitForPosition(player, 1000);
    expect(player.position.inMilliseconds, 1000);
    expect(store.bookById(book.id)!.currentAudioSeconds, isNull);

    // Second text-only restore: word 14 (ch2 word 5 'dozen' -> 1.50s).
    final secondArchive = await textOnlyBackup(
      'second_text_only',
      14,
      DateTime.utc(2026, 12, 12, 2),
    );
    await store.restoreLibraryBackup(
      await store.previewLibraryRestore(secondArchive),
      placesChoice: PlacesChoice.useBackup,
    );
    await waitForPosition(player, 1500);
    expect(player.position.inMilliseconds, 1500);
    expect(store.bookById(book.id)!.currentAudioSeconds, isNull);

    // Play must start at the second restored word (1.50s) and save 1.50s.
    await coordinator.play();
    expect(player.isPlaying, isTrue);
    expect(player.position.inMilliseconds, 1500);
    expect(store.bookById(book.id)!.currentGlobalWordIndex, 14);
    expect(store.bookById(book.id)!.currentAudioSeconds, closeTo(1.50, 0.01));
  });

  test('explicit seek to 0:00 before first Play records 0.0 and is not re-seeked to the word', () async {
    final epub = writeEpub('explicit_zero');
    final audio = writeAudio('explicit_zero');

    // A. Alignment already present: load seeks to word (1.20s), user seeks to 0:00,
    //    then Play must start at 0:00 (not jump back to 1.20s).
    final storeA = fresh('explicit_zero_a');
    await storeA.load();
    final bookA = await seedBook(
      storeA,
      epub: epub,
      audio: audio,
      withAlignment: true,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: null,
    );
    final playerA = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordA = makeCoordinator(storeA, playerA);
    await coordA.presentBook(bookA);
    expect(playerA.position.inMilliseconds, 1200);

    await coordA.seekSeconds(0.0);
    expect(playerA.position, Duration.zero);
    expect(storeA.bookById(bookA.id)!.currentAudioSeconds, 0.0);

    await coordA.play();
    expect(playerA.isPlaying, isTrue);
    expect(playerA.position, Duration.zero);

    // B. Alignment arrives AFTER explicit seek to 0:00 before first Play:
    //    must stay at 0:00 when alignment arrives and when Play is pressed.
    final storeB = fresh('explicit_zero_b');
    await storeB.load();
    final bookB = await seedBook(
      storeB,
      epub: epub,
      audio: audio,
      withAlignment: false,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: null,
    );
    final playerB = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordB = makeCoordinator(storeB, playerB);
    await coordB.presentBook(bookB);
    expect(playerB.position, Duration.zero);

    await coordB.seekSeconds(0.0);
    expect(storeB.bookById(bookB.id)!.currentAudioSeconds, 0.0);

    final syncFile = File('${temp.path}/explicit_zero_b.inkecho-sync.json');
    await _syncFor(bookB, audio).writeToFile(syncFile);
    await storeB.importSyncBackup(
      storeB.bookById(bookB.id)!,
      syncFile,
      decidePlace: (_) async => BackupPlaceDecision.keep,
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(playerB.position, Duration.zero);

    await coordB.play();
    expect(playerB.isPlaying, isTrue);
    expect(playerB.position, Duration.zero);

    // C. Skip back to 0:00 before first Play also records 0.0.
    final storeC = fresh('explicit_zero_c');
    await storeC.load();
    final bookC = await seedBook(
      storeC,
      epub: epub,
      audio: audio,
      withAlignment: true,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: null,
    );
    final playerC = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordC = makeCoordinator(storeC, playerC);
    await coordC.presentBook(bookC);
    expect(playerC.position.inMilliseconds, 1200);

    await coordC.skip(const Duration(milliseconds: -1200));
    expect(playerC.position, Duration.zero);
    expect(storeC.bookById(bookC.id)!.currentAudioSeconds, 0.0);

    await coordC.play();
    expect(playerC.isPlaying, isTrue);
    expect(playerC.position, Duration.zero);
  });

  test('in-flight seekSeconds on book A finishing after switch to untouched book B does not record 0.0 on B', () async {
    final epubA = writeEpub('owner_a');
    final audioA = writeAudio('owner_a');
    final epubB = writeEpub('owner_b');
    final audioB = writeAudio('owner_b');

    final store = fresh('seek_owner');
    await store.load();
    final bookA = await seedBook(
      store,
      epub: epubA,
      audio: audioA,
      withAlignment: false,
      segmentIndex: 0,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.50,
    );
    final bookB = await seedBook(
      store,
      epub: epubB,
      audio: audioB,
      withAlignment: false,
      segmentIndex: 1,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: null,
    );

    final player = _GateablePlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(store, player);
    await coordinator.switchToBook(bookA, autoPlay: false);
    expect(coordinator.loadedBookId, bookA.id);

    // Pause book A's seekSeconds(0.0) in flight, then switch to untouched book B.
    final gate = Completer<void>();
    player.nextSeekGate = gate;
    final seekA = coordinator.seekSeconds(0.0);
    await Future<void>.delayed(Duration.zero);

    await coordinator.switchToBook(bookB, autoPlay: false);
    expect(coordinator.loadedBookId, bookB.id);
    expect(player.position, Duration.zero);
    expect(store.bookById(bookB.id)!.currentAudioSeconds, isNull);

    // Release book A's stale seek: must NOT persist 0.0 onto book B.
    gate.complete();
    await seekA;
    expect(store.bookById(bookB.id)!.currentAudioSeconds, isNull);

    // When book B's alignment arrives later, it still positions to word 11 (1.20s).
    final syncFile = File('${temp.path}/owner_b.inkecho-sync.json');
    await _syncFor(bookB, audioB).writeToFile(syncFile);
    await store.importSyncBackup(
      store.bookById(bookB.id)!,
      syncFile,
      decidePlace: (_) async => BackupPlaceDecision.keep,
    );
    await waitForPosition(player, 1200);
    expect(player.position.inMilliseconds, 1200);
  });

  test('lifecycle flush after provisional word seek does not persist it or block verified backup audioSeconds', () async {
    final epub = writeEpub('prov_flush');
    final audio = writeAudio('prov_flush');

    // Source library with matching recording and place word 11, audioSeconds 0.85.
    final src = fresh('src_prov_flush');
    await src.load();
    var srcBook = (await src.importBook(epub, originalFileName: 'book.epub'))!;
    srcBook = await src.attachAudio(srcBook, audio, originalFileName: 'a.wav');
    await src.updateProgress(
      srcBook,
      segmentIndex: 1,
      pageInChapter: 0,
      wordIndex: 2,
      globalWordIndex: 11,
      audioSeconds: 0.85,
      now: DateTime.utc(2026, 12, 12),
    );
    final backup = File('${temp.path}/prov_flush.echoleaf-backup');
    await src.writeLibraryBackup(backup, withFiles: false, appVersion: '0.9.0');

    // Local library holds verification on a gate once _commitLibraryBackupPlace
    // has dropped currentAudioSeconds to null, so the coordinator finishes its
    // provisional word seek and advances its audio epoch BEFORE we flush.
    final dstDir = Directory('${temp.path}/dst_prov_flush')..createSync();
    final dstStorage = LibraryStorage(root: Directory('${dstDir.path}/Books'));
    final verifyEntered = Completer<void>();
    final verifyGate = Completer<void>();
    var holdVerify = false;
    late final LibraryStore dst;
    dst = LibraryStore(
      alignment: AlignmentService(
        storage: dstStorage,
        transcriptCache: TranscriptCache(
          directory: Directory('${dstDir.path}/transcript_cache'),
        ),
        transcriberFactory: () => throw StateError('Whisper must not be opened'),
      ),
      audioProbe: (_, {fileName}) async {
        if (holdVerify &&
            dst.books.isNotEmpty &&
            dst.books.single.currentAudioSeconds == null &&
            !verifyEntered.isCompleted) {
          verifyEntered.complete();
          await verifyGate.future;
        }
        return const AudioProbeResult.playable(durationSeconds: 1.0);
      },
      ffprobeDuration: (_) async => null,
      playerDuration: (_) async => null,
      isAndroidOverride: false,
    );
    stores.add(dst);
    await dst.load();

    // Start from a non-provisional saved audio position (0.40s).
    final local = await seedBook(
      dst,
      epub: epub,
      audio: audio,
      withAlignment: true,
      segmentIndex: 0,
      wordIndex: 4,
      globalWordIndex: 4,
      audioSeconds: 0.40,
    );
    final player = FakeReaderPlayer(duration: const Duration(seconds: 3));
    final coordinator = makeCoordinator(dst, player);
    await coordinator.presentBook(local);
    expect(player.position.inMilliseconds, 400);
    expect(dst.bookById(local.id)!.currentAudioSeconds, closeTo(0.40, 0.001));

    final preview = await dst.previewLibraryRestore(backup);
    holdVerify = true;
    final restoreFuture = dst.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.useBackup,
    );

    try {
      await verifyEntered.future;
      // Wait for the coordinator's provisional word seek AND audio epoch advance
      // to settle completely before flushing.
      await waitForPosition(player, 1200);
      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (coordinator.isRestoringPositionFor(local.id) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(coordinator.isRestoringPositionFor(local.id), isFalse);
      expect(player.position.inMilliseconds, 1200);
      expect(dst.bookById(local.id)!.currentAudioSeconds, isNull);

      // Simulate _flushOnLifecycle after the epoch has already settled: only the
      // provisional-word-seek guard stops 1.20 from being saved over null.
      await coordinator.persistLoadedBookPosition(
        touchLastPlayedAt: player.isPlaying,
        onlyIfChanged: true,
      );
      await coordinator.flushPendingPersistence();
      expect(dst.bookById(local.id)!.currentAudioSeconds, isNull);
    } finally {
      if (!verifyGate.isCompleted) verifyGate.complete();
    }

    await restoreFuture;
    await waitForPosition(player, 850);
    await coordinator.flushPendingPersistence();

    expect(dst.bookById(local.id)!.currentGlobalWordIndex, 11);
    expect(dst.bookById(local.id)!.currentAudioSeconds, closeTo(0.85, 0.001));
    expect(player.position.inMilliseconds, 850);
  });
}

class _GateablePlayer extends FakeReaderPlayer {
  _GateablePlayer({super.duration});

  Completer<void>? nextSeekGate;

  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {
    setPosition(Duration.zero);
    await super.loadFile(path, bookId: bookId, title: title, author: author);
  }

  @override
  Future<void> seekSeconds(double seconds) async {
    final gate = nextSeekGate;
    if (gate != null) {
      nextSeekGate = null;
      await gate.future;
    }
    await super.seekSeconds(seconds);
  }
}
