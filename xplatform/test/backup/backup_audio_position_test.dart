import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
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
import 'package:ink_and_echo/backup/pending_backup_store.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';

import '../support/fake_reader_player.dart';
import 'backup_test_support.dart';

const _model = 'sherpa-onnx-whisper-base.en-int8';

Uint8List _wav(int seconds) {
  final n = seconds * 8000;
  List<int> u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];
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

SyncBackup _syncFor(StoredBook book, File audio) {
  final words = [for (final s in book.segments) ...tokenizeWords(s.text)];
  final transcript = [
    for (var i = 0; i < words.length; i++)
      AudioWord(
        text: words[i],
        startSeconds: i * 0.05,
        endSeconds: i * 0.05 + 0.04,
        confidence: 1,
      ),
  ];
  return SyncBackup(
    createdAt: DateTime.utc(2026, 12, 11),
    app: (platform: 'linux', version: '0.9.0'),
    audio: (
      sha256: sha256.convert(audio.readAsBytesSync()).toString(),
      durationSeconds: 1,
      originalFileName: 'round.wav',
    ),
    transcript: AudioTranscript(modelIdentifier: _model, words: transcript),
    alignment: const Aligner()
        .align(
          audio: transcript,
          segments: book.segments,
          transcriptModelIdentifier: _model,
        )
        .toJson(),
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

  LibraryStore fresh(String name, {DateTime Function()? clock}) {
    final dir = Directory('${temp.path}/$name')..createSync(recursive: true);
    final store = backupTestStore(dir, clock: clock);
    stores.add(store);
    return store;
  }

  File writeEpub(String name) => File('${temp.path}/$name.epub')
    ..writeAsBytesSync(
      tinyEpub('Audio Position Book', const [
        ('chapter-1', 'The quick brown fox jumps over the lazy dog.'),
        ('chapter-2', 'Pack my box with five dozen liquor jugs.'),
      ]),
    );

  File writeAudio(String name) =>
      File('${temp.path}/$name.wav')..writeAsBytesSync(_wav(1));

  setUp(() {
    temp = Directory.systemTemp.createTempSync('backup_audio_pos_');
  });

  tearDown(() {
    for (final s in stores) {
      s.dispose();
    }
    stores.clear();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('useBackup drops saved audioSeconds when backup place has none, keepMine preserves it', () async {
    final epub = writeEpub('p2');
    final audio = writeAudio('p2');
    final store = fresh('lib');
    await store.load();
    var book = (await store.importBook(epub, originalFileName: 'p2.epub'))!;
    book = await store.attachAudio(book, audio, originalFileName: 'p2.wav');
    await store.updateProgress(
      book,
      segmentIndex: 0,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.75,
      now: DateTime.utc(2026, 12, 10),
    );
    expect(store.bookById(book.id)!.currentAudioSeconds, 0.75);

    final archive = await writeTestArchive(
      File('${temp.path}/no_audio_place.echoleaf-backup'),
      books: [
        TestArchiveBook(
          key: 'book-1',
          title: book.title,
          author: book.author,
          wordListSha256: bookWordListSha256(book.segments),
          state: BackupBookState(
            annotations: const SharedAnnotationList([]),
            place: SyncBackupProgress(
              wordIndex: 8,
              audioSeconds: null,
              percent: 47,
              updatedAt: DateTime.utc(2026, 12, 11),
            ),
          ),
        ),
      ],
    );

    final previewKeep = await store.previewLibraryRestore(archive);
    expect(previewKeep.placesDiffer, isTrue);
    await store.restoreLibraryBackup(previewKeep, placesChoice: PlacesChoice.keepMine);
    expect(store.bookById(book.id)!.currentGlobalWordIndex, 2);
    expect(store.bookById(book.id)!.currentAudioSeconds, 0.75);

    final previewUse = await store.previewLibraryRestore(archive);
    await store.restoreLibraryBackup(previewUse, placesChoice: PlacesChoice.useBackup);
    final updated = store.bookById(book.id)!;
    expect(updated.currentGlobalWordIndex, 8);
    expect(updated.currentAudioSeconds, isNull);

    // Reload from disk to confirm null was persisted, not just held in memory.
    final reloaded = fresh('lib');
    await reloaded.load();
    expect(reloaded.bookById(book.id)!.currentGlobalWordIndex, 8);
    expect(reloaded.bookById(book.id)!.currentAudioSeconds, isNull);
  });

  test('P1 no-local-place with saved 0.0 audioSeconds drops audioSeconds when backup place has none', () async {
    final epub = writeEpub('p1');
    final audio = writeAudio('p1');
    final store = fresh('lib_p1');
    await store.load();
    var book = (await store.importBook(epub, originalFileName: 'p1.epub'))!;
    book = await store.attachAudio(book, audio, originalFileName: 'p1.wav');
    // Save explicit 0.0 at word 0, page 0 (still "no local place" under P1).
    await store.storage.save(
      book.copyWith(
        currentSegmentIndex: 0,
        currentPageInChapter: 0,
        currentWordIndex: 0,
        currentGlobalWordIndex: 0,
        currentAudioSeconds: 0.0,
        progressUpdatedAt: DateTime.utc(2026, 12, 10),
      ),
    );
    await store.load();
    expect(store.bookById(book.id)!.currentAudioSeconds, 0.0);

    final archive = await writeTestArchive(
      File('${temp.path}/p1_no_audio.echoleaf-backup'),
      books: [
        TestArchiveBook(
          key: 'book-1',
          title: book.title,
          author: book.author,
          wordListSha256: bookWordListSha256(book.segments),
          state: BackupBookState(
            annotations: const SharedAnnotationList([]),
            place: SyncBackupProgress(
              wordIndex: 8,
              audioSeconds: null,
              percent: 47,
              updatedAt: DateTime.utc(2026, 12, 11),
            ),
          ),
        ),
      ],
    );

    final preview = await store.previewLibraryRestore(archive);
    expect(preview.placesDiffer, isFalse);
    await store.restoreLibraryBackup(preview, placesChoice: PlacesChoice.keepMine);
    final updated = store.bookById(book.id)!;
    expect(updated.currentGlobalWordIndex, 8);
    expect(updated.currentAudioSeconds, isNull);
  });

  for (final mode in const ['differentWord', 'sameWordNewer', 'sameWordTie']) {
    test('with-files import drops waiting audioSeconds when archive place has none ($mode)', () async {
      final archivePlaceAt = DateTime.utc(2026, 12, 11, 12);
      final epub = writeEpub('wait_$mode');
      final audio = writeAudio('wait_$mode');
      final src = fresh('src_$mode', clock: () => archivePlaceAt);
      await src.load();
      var srcBook = (await src.importBook(epub, originalFileName: 'round.epub'))!;
      await src.updateProgress(
        srcBook,
        segmentIndex: 0,
        pageInChapter: 1,
        wordIndex: 8,
        globalWordIndex: 8,
        now: archivePlaceAt,
      );
      expect(src.bookById(srcBook.id)!.progressUpdatedAt, archivePlaceAt);
      srcBook = await src.attachAudio(srcBook, audio, originalFileName: 'round.wav');
      final syncFile = File('${temp.path}/sync_$mode.inkecho-sync.json');
      await _syncFor(srcBook, audio).writeToFile(syncFile);
      await src.importSyncBackup(srcBook, syncFile);
      expect(src.bookById(srcBook.id)!.currentAudioSeconds, isNull);

      final withFiles = File('${temp.path}/with_files_$mode.echoleaf-backup');
      await src.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');

      final dst = fresh('dst_$mode');
      await dst.load();
      final waitAt = mode == 'sameWordTie'
          ? archivePlaceAt
          : archivePlaceAt.subtract(const Duration(hours: 1));
      final waitWord = mode == 'differentWord' ? 5 : 8;
      await PendingBackupStore(Directory('${temp.path}/dst_$mode/PendingBackup')).put(
        entry: PendingBackupEntry(
          receivedAt: waitAt,
          backupCreatedAt: waitAt,
          stage: PendingStage.waitingForEbook,
          title: srcBook.title,
          fingerprint: BackupFingerprint(
            wordListSha256: bookWordListSha256(srcBook.segments),
          ),
          placesChoice: PlacesChoice.useBackup,
        ),
        state: BackupBookState(
          annotations: const SharedAnnotationList([]),
          place: SyncBackupProgress(
            wordIndex: waitWord,
            audioSeconds: 0.75,
            percent: 30,
            updatedAt: waitAt,
          ),
        ),
      );

      final report = await dst.restoreLibraryBackup(
        await dst.previewLibraryRestore(withFiles),
        placesChoice: PlacesChoice.keepMine,
      );
      expect(report.restored, 1);
      final restored = dst.books.single;
      expect(restored.audioPath, isNotNull);
      expect(restored.alignmentPath, isNotNull);
      expect(restored.currentGlobalWordIndex, 8);
      expect(restored.progressUpdatedAt, archivePlaceAt);
      expect(restored.currentAudioSeconds, isNull);

      final reloaded = fresh('dst_$mode');
      await reloaded.load();
      expect(reloaded.books.single.currentAudioSeconds, isNull);
    });
  }

  test('B5 matched book without audio drops stale audioSeconds when with-files backup takes place without audio', () async {
    final placeAt = DateTime.utc(2026, 12, 11, 12);
    final epub = writeEpub('b5');
    final audio = writeAudio('b5');
    final src = fresh('src_b5', clock: () => placeAt);
    await src.load();
    var srcBook = (await src.importBook(epub, originalFileName: 'round.epub'))!;
    await src.updateProgress(
      srcBook,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 8,
      globalWordIndex: 8,
      now: placeAt,
    );
    expect(src.bookById(srcBook.id)!.progressUpdatedAt, placeAt);
    srcBook = await src.attachAudio(srcBook, audio, originalFileName: 'round.wav');
    final syncFile = File('${temp.path}/sync_b5.inkecho-sync.json');
    await _syncFor(srcBook, audio).writeToFile(syncFile);
    await src.importSyncBackup(srcBook, syncFile);

    final withFiles = File('${temp.path}/with_files_b5.echoleaf-backup');
    await src.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');

    final dst = fresh('dst_b5');
    await dst.load();
    final local = (await dst.importBook(epub, originalFileName: 'round.epub'))!;
    await dst.updateProgress(
      local,
      segmentIndex: 0,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.75,
      now: DateTime.utc(2026, 12, 10),
    );
    expect(dst.bookById(local.id)!.audioPath, isNull);
    expect(dst.bookById(local.id)!.currentAudioSeconds, 0.75);

    await dst.restoreLibraryBackup(
      await dst.previewLibraryRestore(withFiles),
      placesChoice: PlacesChoice.useBackup,
    );
    final after = dst.bookById(local.id)!;
    expect(after.audioPath, isNotNull);
    expect(after.alignmentPath, isNotNull);
    expect(after.currentGlobalWordIndex, 8);
    expect(after.currentAudioSeconds, isNull);
  });

  test('attached audio duration clamps backup audioSeconds on library restore', () async {
    final epub = writeEpub('clamp');
    final audio = writeAudio('clamp');
    // backupTestStore probes attached audio duration as 1.0s.
    final store = fresh('lib_clamp');
    await store.load();
    var book = (await store.importBook(epub, originalFileName: 'clamp.epub'))!;
    book = await store.attachAudio(book, audio, originalFileName: 'clamp.wav');
    await store.updateProgress(
      book,
      segmentIndex: 0,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.5,
      now: DateTime.utc(2026, 12, 10),
    );

    final archive = await writeTestArchive(
      File('${temp.path}/clamp.echoleaf-backup'),
      books: [
        TestArchiveBook(
          key: 'book-1',
          title: book.title,
          author: book.author,
          wordListSha256: bookWordListSha256(book.segments),
          state: BackupBookState(
            annotations: const SharedAnnotationList([]),
            place: SyncBackupProgress(
              wordIndex: 8,
              audioSeconds: 5.0,
              percent: 47,
              updatedAt: DateTime.utc(2026, 12, 11),
            ),
          ),
        ),
      ],
    );

    await store.restoreLibraryBackup(
      await store.previewLibraryRestore(archive),
      placesChoice: PlacesChoice.useBackup,
    );
    expect(store.bookById(book.id)!.currentGlobalWordIndex, 8);
    expect(store.bookById(book.id)!.currentAudioSeconds, 1.0);
  });

  test('loaded AudioCoordinator pauses and resets playhead when library restore drops audioSeconds', () async {
    final epub = writeEpub('coord');
    final audio = writeAudio('coord');
    final store = fresh('lib_coord');
    await store.load();
    var book = (await store.importBook(epub, originalFileName: 'coord.epub'))!;
    book = await store.attachAudio(book, audio, originalFileName: 'coord.wav');
    await store.updateProgress(
      book,
      segmentIndex: 0,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.75,
      now: DateTime.utc(2026, 12, 10),
    );

    final player = FakeReaderPlayer(duration: const Duration(seconds: 2));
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

    await coordinator.switchToBook(store.bookById(book.id)!, autoPlay: true);
    expect(player.isPlaying, isTrue);
    expect(player.position, const Duration(milliseconds: 750));

    final archive = await writeTestArchive(
      File('${temp.path}/coord_no_audio.echoleaf-backup'),
      books: [
        TestArchiveBook(
          key: 'book-1',
          title: book.title,
          author: book.author,
          wordListSha256: bookWordListSha256(book.segments),
          state: BackupBookState(
            annotations: const SharedAnnotationList([]),
            place: SyncBackupProgress(
              wordIndex: 8,
              audioSeconds: null,
              percent: 47,
              updatedAt: DateTime.utc(2026, 12, 11),
            ),
          ),
        ),
      ],
    );

    await store.restoreLibraryBackup(
      await store.previewLibraryRestore(archive),
      placesChoice: PlacesChoice.useBackup,
    );
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    await coordinator.persistLoadedBookPosition(onlyIfChanged: true);
    await coordinator.flushPendingPersistence();

    expect(player.isPlaying, isFalse);
    expect(player.position, Duration.zero);
    expect(store.bookById(book.id)!.currentGlobalWordIndex, 8);
    expect(store.bookById(book.id)!.currentAudioSeconds, isNull);
  });

  test('restore onto local recording B drops backup audioSeconds from recording A when sync rejects A', () async {
    final epub = writeEpub('rec_mismatch_sync');
    final audioA = writeAudio('rec_a_sync');
    // Different audio bytes (2s wav) -> different sha256 (recording B).
    final audioB = File('${temp.path}/rec_b_sync.wav')
      ..writeAsBytesSync(_wav(2));

    final src = fresh('src_rec_sync');
    await src.load();
    var srcBook = (await src.importBook(epub, originalFileName: 'book.epub'))!;
    srcBook = await src.attachAudio(srcBook, audioA, originalFileName: 'a.wav');
    final syncFile = File('${temp.path}/rec_a.inkecho-sync.json');
    await _syncFor(srcBook, audioA).writeToFile(syncFile);
    await src.importSyncBackup(srcBook, syncFile);
    await src.updateProgress(
      src.bookById(srcBook.id)!,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 8,
      globalWordIndex: 8,
      audioSeconds: 0.65,
      now: DateTime.utc(2026, 12, 11),
    );
    final backup = File('${temp.path}/rec_a_sync.echoleaf-backup');
    await src.writeLibraryBackup(backup, withFiles: false, appVersion: '0.9.0');

    // Device B has the same ebook with recording B and an earlier place.
    final dst = fresh('dst_rec_sync');
    await dst.load();
    var local = (await dst.importBook(epub, originalFileName: 'book.epub'))!;
    local = await dst.attachAudio(local, audioB, originalFileName: 'b.wav');
    await dst.updateProgress(
      local,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.25,
      now: DateTime.utc(2026, 12, 10),
    );

    final report = await dst.restoreLibraryBackup(
      await dst.previewLibraryRestore(backup),
      placesChoice: PlacesChoice.useBackup,
    );
    expect(report.waitingForAudio, 1);
    final after = dst.bookById(local.id)!;
    expect(after.currentGlobalWordIndex, 8);
    expect(after.currentAudioSeconds, isNull);

    // Matching recording A with sync verifies and adopts 0.65.
    final dstA = fresh('dst_rec_sync_match');
    await dstA.load();
    var localA = (await dstA.importBook(epub, originalFileName: 'book.epub'))!;
    localA = await dstA.attachAudio(localA, audioA, originalFileName: 'a.wav');
    await dstA.updateProgress(
      localA,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.25,
      now: DateTime.utc(2026, 12, 10),
    );
    final reportA = await dstA.restoreLibraryBackup(
      await dstA.previewLibraryRestore(backup),
      placesChoice: PlacesChoice.useBackup,
    );
    expect(reportA.waitingForAudio, 0);
    expect(dstA.bookById(localA.id)!.alignmentPath, isNotNull);
    expect(dstA.bookById(localA.id)!.currentGlobalWordIndex, 8);
    expect(dstA.bookById(localA.id)!.currentAudioSeconds, closeTo(0.65, 0.001));
  });

  test('restore onto local recording B drops backup audioSeconds from recording A even without sync, and accepts matching recording A', () async {
    final epub = writeEpub('rec_mismatch_nosync');
    final audioA = writeAudio('rec_a_nosync');
    final audioB = File('${temp.path}/rec_b_nosync.wav')
      ..writeAsBytesSync(_wav(2));

    // Source library has recording A with NO sync (hasSync: false), audioSeconds: 0.65.
    final src = fresh('src_rec_nosync');
    await src.load();
    var srcBook = (await src.importBook(epub, originalFileName: 'book.epub'))!;
    srcBook = await src.attachAudio(srcBook, audioA, originalFileName: 'a.wav');
    await src.updateProgress(
      srcBook,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 8,
      globalWordIndex: 8,
      audioSeconds: 0.65,
      now: DateTime.utc(2026, 12, 11),
    );
    final backup = File('${temp.path}/rec_a_nosync.echoleaf-backup');
    await src.writeLibraryBackup(backup, withFiles: false, appVersion: '0.9.0');

    // Device B has recording B -> audioSeconds must be dropped.
    final dstB = fresh('dst_rec_b_nosync');
    await dstB.load();
    var localB = (await dstB.importBook(epub, originalFileName: 'book.epub'))!;
    localB = await dstB.attachAudio(localB, audioB, originalFileName: 'b.wav');
    await dstB.updateProgress(
      localB,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.25,
      now: DateTime.utc(2026, 12, 10),
    );
    await dstB.restoreLibraryBackup(
      await dstB.previewLibraryRestore(backup),
      placesChoice: PlacesChoice.useBackup,
    );
    expect(dstB.bookById(localB.id)!.currentGlobalWordIndex, 8);
    expect(dstB.bookById(localB.id)!.currentAudioSeconds, isNull);

    // Device A2 has the matching recording A -> audioSeconds IS adopted.
    final dstA = fresh('dst_rec_a_nosync');
    await dstA.load();
    var localA = (await dstA.importBook(epub, originalFileName: 'book.epub'))!;
    localA = await dstA.attachAudio(localA, audioA, originalFileName: 'a.wav');
    await dstA.updateProgress(
      localA,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.25,
      now: DateTime.utc(2026, 12, 10),
    );
    await dstA.restoreLibraryBackup(
      await dstA.previewLibraryRestore(backup),
      placesChoice: PlacesChoice.useBackup,
    );
    expect(dstA.bookById(localA.id)!.currentGlobalWordIndex, 8);
    expect(dstA.bookById(localA.id)!.currentAudioSeconds, closeTo(0.65, 0.001));
  });

  test('restore while matched book is busy aligning still verifies manifest audio and restores audioSeconds', () async {
    final epub = writeEpub('busy_align');
    final audioA = writeAudio('busy_align_a');

    final src = fresh('src_busy_align');
    await src.load();
    var srcBook = (await src.importBook(epub, originalFileName: 'book.epub'))!;
    srcBook = await src.attachAudio(srcBook, audioA, originalFileName: 'a.wav');
    final syncFile = File('${temp.path}/busy_a.inkecho-sync.json');
    await _syncFor(srcBook, audioA).writeToFile(syncFile);
    await src.importSyncBackup(srcBook, syncFile);
    await src.updateProgress(
      src.bookById(srcBook.id)!,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 8,
      globalWordIndex: 8,
      audioSeconds: 0.65,
      now: DateTime.utc(2026, 12, 11),
    );
    final backup = File('${temp.path}/busy_a.echoleaf-backup');
    await src.writeLibraryBackup(backup, withFiles: false, appVersion: '0.9.0');

    final dstDir = Directory('${temp.path}/dst_busy_align')..createSync();
    final storage = LibraryStorage(root: Directory('${dstDir.path}/Books'));
    final alignGate = Completer<void>();
    final dst = LibraryStore(
      alignment: _BusyAlignmentService(
        storage: storage,
        transcriptCache: TranscriptCache(
          directory: Directory('${dstDir.path}/transcript_cache'),
        ),
        alignGate: alignGate,
      ),
      audioProbe: (_, {fileName}) async =>
          const AudioProbeResult.playable(durationSeconds: 1.0),
      ffprobeDuration: (_) async => null,
      playerDuration: (_) async => null,
      isAndroidOverride: false,
    );
    stores.add(dst);
    await dst.load();

    var local = (await dst.importBook(epub, originalFileName: 'book.epub'))!;
    local = await dst.attachAudio(local, audioA, originalFileName: 'a.wav');
    await dst.updateProgress(
      local,
      segmentIndex: 0,
      pageInChapter: 1,
      wordIndex: 2,
      globalWordIndex: 2,
      audioSeconds: 0.25,
      now: DateTime.utc(2026, 12, 10),
    );

    final job = dst.startAlignment(dst.bookById(local.id)!);
    expect(dst.isAudioBusy(local.id), isTrue);

    try {
      final report = await dst.restoreLibraryBackup(
        await dst.previewLibraryRestore(backup),
        placesChoice: PlacesChoice.useBackup,
      );
      expect(
        report.notes.any(
          (n) => n.reason == 'its read-along data was not restored while it syncs',
        ),
        isTrue,
      );
      final after = dst.bookById(local.id)!;
      expect(after.currentGlobalWordIndex, 8);
      expect(after.currentAudioSeconds, closeTo(0.65, 0.001));
    } finally {
      if (!alignGate.isCompleted) alignGate.complete();
      await job.done.catchError((_) {});
    }
  });
}

class _BusyAlignmentService extends AlignmentService {
  _BusyAlignmentService({
    required super.storage,
    required super.transcriptCache,
    required this.alignGate,
  }) : super(
         transcriberFactory: () => throw StateError('Whisper must not be opened'),
       );

  final Completer<void> alignGate;

  @override
  Stream<AlignStage> alignBook(
    StoredBook book, {
    TranscriptionModel model = TranscriptionModel.standard,
    TranscriptionPerformance? performance,
    void Function()? onAlignmentCommitted,
  }) async* {
    yield const AlignStage('Aligning…');
    await alignGate.future;
    final dir = await storage.bookDir(book.id);
    await File('${dir.path}/alignment.json').writeAsString(
      jsonEncode(
        AlignmentMap(
          words: const [],
          sentences: const [],
          createdAt: DateTime.utc(2026, 12, 12),
          modelIdentifier: _model,
        ).toJson(),
      ),
    );
    onAlignmentCommitted?.call();
  }
}
