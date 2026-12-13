import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/backup/backup_errors.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/pending_backup_store.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';

import 'backup_test_support.dart';

const _fixtureOneSegments = [
  TextSegment(id: 'chapter-1', title: 'Part 1', text: 'Call me Ishmael.'),
  TextSegment(id: 'appendix-\u{1F33F}', title: 'Part 2', text: 'Café déjà vu.'),
];

const _edgeASegments = [
  TextSegment(id: 'chapter-1', text: 'Alpha beta gamma delta.'),
];

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

void main() {
  final expected = fixtureJson('expected.json');
  late Directory temp;
  late LibraryStore store;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('backup_fixtures_');
    store = backupTestStore(temp);
  });
  tearDown(() async {
    store.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<void> seed(StoredBook book) async {
    await store.storage.save(book);
    await store.load();
  }

  group('refusals: nothing written', () {
    for (final entry in expected.entries) {
      final value = entry.value as Map<String, dynamic>;
      if (!value.containsKey('refusal')) continue;
      test(entry.key, () async {
        await store.load();
        await expectLater(
          store.previewLibraryRestore(fixtureFile(entry.key)),
          throwsA(
            isA<BackupArchiveRefused>().having(
              (e) => e.message,
              'message',
              value['refusal'],
            ),
          ),
        );
        expect(store.books, isEmpty);
        expect(Directory('${temp.path}/PendingBackup').existsSync(), isFalse);
        final books = Directory('${temp.path}/Books');
        expect(
          books.existsSync() ? books.listSync() : const <FileSystemEntity>[],
          isEmpty,
        );
      });
    }
  });

  test('data-only: the manifest, books and states as expected.json says', () async {
    final want = expected['data-only.echoleaf-backup'] as Map<String, dynamic>;
    await store.load();
    final preview = await store.previewLibraryRestore(
      fixtureFile('data-only.echoleaf-backup'),
    );
    expect(preview.manifest.platform, want['platform']);
    expect(preview.manifest.contents, want['contents']);
    expect(preview.manifest.settingsIncluded, want['settingsIncluded']);
    final books = want['books'] as List;
    expect(preview.books.length, books.length);
    for (var i = 0; i < books.length; i++) {
      final b = books[i] as Map<String, dynamic>;
      final got = preview.books[i];
      expect(got.entry.title, b['title']);
      expect(got.entry.fingerprint.wordListSha256, b['wordListSha256']);
      expect(got.state!.annotations.items.length, b['annotations']);
      expect(got.entry.hasSync, b['hasSync']);
      expect(got.state!.place!.percent, b['placePercent']);
      if (b['syncFileSha256'] != null) {
        final bytes = await BackupZipReader.readBytes(
          preview.directory,
          preview.directory.find(got.entry.syncPath)!,
          limit: BackupFormat.maxSyncBytes,
        );
        expect(_sha(bytes), b['syncFileSha256']);
      }
    }
    expect(preview.alreadyHere, 0);
    expect(preview.needFiles, 2);
    expect(preview.placesDiffer, isFalse);

    // An empty library: both books wait for their files.
    final report = await store.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.restored, 0);
    expect(report.waiting, 2);
    final pending = PendingBackupStore(Directory('${temp.path}/PendingBackup'));
    final records = await pending.list();
    expect(records.map((r) => r.entry.title), ['Fixture', 'Fixture Two']);
    final one = records.first;
    expect(one.entry.stage, PendingStage.waitingForEbook);
    expect(one.folder.path.endsWith(books[0]['wordListSha256'] as String), isTrue);
    expect(_sha(one.syncFile!.readAsBytesSync()), books[0]['syncFileSha256']);
    expect(records.last.syncFile, isNull);
    // pending.json has the sample's shape.
    final sample = fixtureJson('pending-sample.json');
    final written = jsonDecode(
      File('${records.last.folder.path}/pending.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(written.keys.toSet(), sample.keys.toSet());
    expect(written['fingerprint'], sample['fingerprint']);
    expect(written['backupCreatedAt'], sample['backupCreatedAt']);
    expect(written['stage'], sample['stage']);
    final entries = await store.pendingBackupEntries();
    expect(entries.length, 2);
    await store.forgetPendingBackup(entries.first);
    expect((await store.pendingBackupEntries()).length, 1);
  });

  test('data-only onto the same book here: notes, place, sync waits for audio (S2)', () async {
    await seed(
      StoredBook(
        id: 'local1',
        title: '  FIXTURE ',
        author: 'test author',
        segments: _fixtureOneSegments,
        addedAt: DateTime.utc(2026, 12, 1),
      ),
    );
    final preview = await store.previewLibraryRestore(
      fixtureFile('data-only.echoleaf-backup'),
    );
    expect(preview.alreadyHere, 1);
    expect(preview.needFiles, 1);
    final report = await store.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.restored, 1);
    // The book here waits for its audio; only Fixture Two waits for files.
    expect(report.waiting, 1);
    expect(report.waitingForAudio, 1);
    final notes = await AnnotationStore.readForBookStrict(store.storage, 'local1');
    expect(notes.length, 4);
    expect(notes.every((n) => n.updatedAt != null), isTrue);
    final book = store.bookById('local1')!;
    expect(book.currentGlobalWordIndex, 2);
    expect(book.progressUpdatedAt, parseBackupDate('2026-12-07T13:15:00.123Z'));
    final pending = PendingBackupStore(Directory('${temp.path}/PendingBackup'));
    final waiting = await pending.read('book-local1');
    expect(waiting, isNotNull);
    expect(waiting!.entry.stage, PendingStage.waitingForAudio);
    expect(waiting.entry.bookId, 'local1');
    expect(waiting.syncFile, isNotNull);

    // A second restore merges without duplicates.
    final again = await store.restoreLibraryBackup(
      await store.previewLibraryRestore(fixtureFile('data-only.echoleaf-backup')),
      placesChoice: PlacesChoice.useBackup,
    );
    expect(again.restored, 1);
    expect(
      (await AnnotationStore.readForBookStrict(store.storage, 'local1')).length,
      4,
    );
  });

  test('S2: audio here that does not verify waits for the matching audio', () async {
    final dir = await store.storage.bookDir('local1');
    final audio = File('${dir.path}/audiobook.m4b')..writeAsBytesSync([1, 2, 3]);
    await seed(
      StoredBook(
        id: 'local1',
        title: 'Fixture',
        author: 'Test Author',
        segments: _fixtureOneSegments,
        addedAt: DateTime.utc(2026, 12, 1),
        audioPath: audio.path,
      ),
    );
    await store.restoreLibraryBackup(
      await store.previewLibraryRestore(fixtureFile('data-only.echoleaf-backup')),
      placesChoice: PlacesChoice.keepMine,
    );
    final waiting = await PendingBackupStore(
      Directory('${temp.path}/PendingBackup'),
    ).read('book-local1');
    expect(waiting!.entry.reason, 'waiting for the matching audio');
    expect(store.bookById('local1')!.alignmentPath, isNull);
  });

  test('with-files: the book, its audio and sidecars, the cover come from the archive', () async {
    final want = (expected['with-files.echoleaf-backup']
        as Map<String, dynamic>)['books'][0] as Map<String, dynamic>;
    await store.load();
    final preview = await store.previewLibraryRestore(
      fixtureFile('with-files.echoleaf-backup'),
    );
    expect(preview.manifest.withFiles, isTrue);
    expect(preview.needFiles, 0);
    final report = await store.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.restored, 1, reason: '${report.skipped} ${report.notes}');
    final book = store.books.single;
    expect(book.title, want['title']);
    expect(book.author, 'Test Author');
    expect(bookWordListSha256(book.segments), want['wordListSha256']);
    final dir = Directory('${temp.path}/Books/${book.id}');
    expect(_sha(File('${dir.path}/book.epub').readAsBytesSync()), want['ebookFileSha256']);
    expect(_sha(File(book.audioPath!).readAsBytesSync()), want['storedAudioSha256']);
    expect(book.audioPath!.endsWith('.wav'), isTrue);
    expect(book.audioOriginalFileName, 'tiny.ogg');
    final source = jsonDecode(
      File('${dir.path}/audio-source.json').readAsStringSync(),
    );
    expect(source, want['convertedSource']);
    final cover = File(book.coverPath!).readAsBytesSync();
    expect(cover.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    expect(want['coverFormat'], 'png');
    expect(
      (await AnnotationStore.readForBookStrict(store.storage, book.id)).length,
      want['annotations'],
    );
    expect(book.displayPercent, isNotNull);
    expect(
      (book.currentGlobalWordIndex! * 100) ~/ countWords(book.segments),
      want['placePercent'],
    );
    expect(book.addedAt, parseBackupDate('2026-12-03T09:00:00.000Z'));

    // The converted-source branch: a sync file that names the original
    // digest verifies against the stored conversion.
    final words = tokenizeWords(book.segments.first.text);
    final sync = File('${temp.path}/converted.inkecho-sync.json');
    await SyncBackup(
      createdAt: DateTime.utc(2026, 12, 12),
      app: (platform: 'ios', version: '0.9.0'),
      audio: (
        sha256: want['audioSha256'] as String,
        durationSeconds: 1.0,
        originalFileName: 'tiny.ogg',
      ),
      transcript: AudioTranscript(
        modelIdentifier: 'openai_whisper-base.en',
        words: [
          for (var i = 0; i < words.length; i++)
            AudioWord(text: words[i], startSeconds: i * 0.1, endSeconds: i * 0.1 + 0.05, confidence: 1),
        ],
      ),
      alignment: AlignmentMap(
        words: [
          WordAnchor(
            segmentId: book.segments.first.id,
            wordIndex: 0,
            startSeconds: 0,
            endSeconds: 0.05,
            confidence: 1,
          ),
        ],
        sentences: const [],
        createdAt: DateTime.utc(2026, 12, 12),
        modelIdentifier: 'openai_whisper-base.en',
      ).toJson(),
      book: (
        title: book.title,
        author: book.author,
        wordListSha256: bookWordListSha256(book.segments),
      ),
    ).writeToFile(sync);
    final restored = await store.alignment.restoreLibrarySync(
      book,
      sync,
      keepLocalAlignment: false,
      attachedDurationSeconds: 1.0,
    );
    expect(restored.kind, LibrarySyncRestoreKind.applied);
    expect(
      await TranscriptCache.hasEntryInDirectory(
        Directory('${temp.path}/transcript_cache'),
        want['storedAudioSha256'] as String,
        'openai_whisper-base.en',
      ),
      isTrue,
    );
  });

  test('a second audio entry makes that book malformed, the rest restore', () async {
    BackupBookEntry parse(List<Object?> audioFiles) => BackupBookEntry.parse({
      'key': 'k1',
      'title': 'Two Parts',
      'author': 'A',
      'fingerprint': {'wordListSha256': 'a' * 64},
      'ebook': {'extension': 'epub'},
      'audio': {'sha256': 'b' * 64, 'extension': 'm4b'},
      'hasSync': false,
      'files': {'audio': audioFiles},
    });
    final one = {'path': 'files/k1/audio.m4b', 'bytes': 1, 'sha256': 'c' * 64};
    expect(parse([one]).audioFiles.length, 1);
    expect(() => parse([one, one]), throwsFormatException);
  });

  test('an empty files.audio list reads as no audio, not malformed', () {
    final entry = BackupBookEntry.parse({
      'key': 'k1',
      'title': 'No Audio Files',
      'author': 'A',
      'fingerprint': {'wordListSha256': 'a' * 64},
      'ebook': {'extension': 'epub'},
      'audio': {'sha256': 'b' * 64, 'extension': 'm4b'},
      'hasSync': false,
      'files': {'audio': <Object?>[]},
    });
    expect(entry.audioFiles, isEmpty);
  });

  test('edge cases: unknown keys ignored, a damaged note skipped, a missing state skipped', () async {
    final want = expected['edge-cases.echoleaf-backup'] as Map<String, dynamic>;
    await seed(
      StoredBook(
        id: 'edgea',
        title: 'Edge A',
        author: 'Test Author',
        segments: _edgeASegments,
        addedAt: DateTime.utc(2026, 12, 1),
      ),
    );
    final preview = await store.previewLibraryRestore(
      fixtureFile('edge-cases.echoleaf-backup'),
    );
    final report = await store.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.keepMine,
    );
    final a = (want['books'] as List)[0] as Map<String, dynamic>;
    final b = (want['books'] as List)[1] as Map<String, dynamic>;
    expect(a['result'], 'restored');
    expect(report.restored, 1);
    expect(
      (await AnnotationStore.readForBookStrict(store.storage, 'edgea')).length,
      a['annotationsRestored'],
    );
    expect(report.notesNotRestored, a['annotationsSkipped']);
    expect(b['result'], 'skipped: state.json missing');
    expect(report.skipped.single.title, 'Edge B');
    expect(report.skipped.single.reason, contains('missing'));
  });
}

int countWords(List<TextSegment> segments) =>
    segments.fold(0, (sum, s) => sum + tokenizeWords(s.text).length);
