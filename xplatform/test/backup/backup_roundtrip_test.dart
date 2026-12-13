import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_worker.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/backup_zip_writer.dart';
import 'package:ink_and_echo/backup/pending_backup_store.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/settings/backup_restore_page.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/whisper/transcription_model.dart';
import 'package:ink_and_echo/whisper/whisper_config.dart';

import 'backup_test_support.dart';

const _model = 'sherpa-onnx-whisper-base.en-int8';

class _Library {
  _Library(this.root, this.store, this.epub, this.audio);

  final Directory root;
  final LibraryStore store;
  final File epub;
  final File audio;
}

Uint8List _wav(int seconds) {
  final n = seconds * 8000;
  final header = BytesBuilder()
    ..add(ascii.encode('RIFF'))
    ..add(_u32(36 + n))
    ..add(ascii.encode('WAVEfmt '))
    ..add(_u32(16))
    ..add([1, 0, 1, 0])
    ..add(_u32(8000))
    ..add(_u32(8000))
    ..add([1, 0, 8, 0])
    ..add(ascii.encode('data'))
    ..add(_u32(n))
    ..add(List<int>.filled(n, 0x80));
  return header.takeBytes();
}

List<int> _u32(int v) => [v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF];

/// A library with one imported EPUB, a highlight edited once, a saved
/// place, attached audio and a sync.
Future<_Library> _seededLibrary(Directory root) async {
  final store = backupTestStore(root);
  await store.load();
  final epub = File('${root.path}/source/round.epub')
    ..createSync(recursive: true)
    ..writeAsBytesSync(
      tinyEpub('Round Trip Book', const [
        ('chapter-1', 'The quick brown fox jumps over the lazy dog.'),
        ('chapter-2', 'Pack my box with five dozen liquor jugs.'),
      ]),
    );
  final audio = File('${root.path}/source/round.wav')..writeAsBytesSync(_wav(2));
  var book = (await store.importBook(epub, originalFileName: 'round.epub'))!;
  final notes = AnnotationStore(storage: store.storage, book: book);
  await notes.load();
  await notes.add(
    Annotation(
      id: 'rt-highlight',
      segmentId: book.segments.first.id,
      paragraphIndex: 0,
      kind: AnnotationKind.highlight,
      quote: 'quick brown',
      quoteStart: 4,
      quoteEnd: 15,
      createdAt: DateTime.utc(2026, 12, 10),
    ),
  );
  await notes.updateColor('rt-highlight', HighlightColor.rose);
  notes.dispose();
  await store.updateProgress(
    book,
    globalWordIndex: 5,
    segmentIndex: 0,
    wordIndex: 5,
    pageInChapter: 1,
  );
  expect(store.bookById(book.id)!.progressUpdatedAt, isNotNull);
  book = await store.attachAudio(book, audio, originalFileName: 'round.wav');
  final sync = File('${root.path}/source/round.inkecho-sync.json');
  await _syncFor(book, audio).writeToFile(sync);
  await store.importSyncBackup(book, sync);
  expect(store.bookById(book.id)!.alignmentPath, isNotNull);
  return _Library(root, store, epub, audio);
}

SyncBackup _syncFor(StoredBook book, File audio) {
  final words = [
    for (final s in book.segments) ...tokenizeWords(s.text),
  ];
  return SyncBackup(
    createdAt: DateTime.utc(2026, 12, 11),
    app: (platform: 'linux', version: '0.9.0'),
    audio: (
      sha256: sha256.convert(audio.readAsBytesSync()).toString(),
      durationSeconds: 2,
      originalFileName: 'round.wav',
    ),
    transcript: AudioTranscript(
      modelIdentifier: _model,
      words: [
        for (var i = 0; i < words.length; i++)
          AudioWord(text: words[i], startSeconds: i * 0.1, endSeconds: i * 0.1 + 0.08, confidence: 1),
      ],
    ),
    alignment: AlignmentMap(
      words: [
        WordAnchor(
          segmentId: book.segments.first.id,
          wordIndex: 2,
          startSeconds: 0.2,
          endSeconds: 0.28,
          confidence: 1,
        ),
      ],
      sentences: const [],
      createdAt: DateTime.utc(2026, 12, 11),
      modelIdentifier: _model,
    ).toJson(),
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

  setUp(() => temp = Directory.systemTemp.createTempSync('backup_roundtrip_'));
  tearDown(() {
    for (final s in stores) {
      s.dispose();
    }
    stores.clear();
    temp.deleteSync(recursive: true);
  });

  LibraryStore fresh(String name) {
    final store = backupTestStore(Directory('${temp.path}/$name')..createSync());
    stores.add(store);
    return store;
  }

  test('data-only round trip: waiting entry, applied on import, then on audio attach', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final out = File('${temp.path}/out/Echoleaf Library 2026-12-12.echoleaf-backup')
      ..parent.createSync();
    final result = await a.store.writeLibraryBackup(
      out,
      withFiles: false,
      appVersion: '0.9.0',
      platform: 'linux',
      settings: const {
        'settingsVersion': 1,
        'values': {'reader.margins': 'wide'},
        'platform': <String, Object?>{},
      },
    );
    expect(result.books, 1);
    expect(result.notes, isEmpty);
    expect(out.existsSync(), isTrue);
    expect(out.parent.listSync().length, 1, reason: 'no staging file left');

    final copy = Platform.environment['ECHOLEAF_ROUNDTRIP_OUT'];
    if (copy != null) out.copySync(copy);

    // What the archive holds.
    final dir = await BackupZipReader.open(out);
    final manifest = BackupManifest.parse(
      await BackupZipReader.readBytes(dir, dir.find('manifest.json')!, limit: 1 << 22),
    );
    expect(manifest.contents, 'data');
    expect(manifest.settingsIncluded, isTrue);
    expect(manifest.platform, 'linux');
    final entry = manifest.books.single;
    expect(entry.hasSync, isTrue);
    expect(entry.audio!.sha256, sha256.convert(a.audio.readAsBytesSync()).toString());
    expect(entry.ebookFile, isNull);
    final state = BackupBookState.parse(
      await BackupZipReader.readBytes(dir, dir.find(entry.statePath)!, limit: 1 << 24),
    );
    expect(state.annotations.items.single.updatedAt, isNotNull);
    expect(state.annotations.items.single.color, HighlightColor.rose);
    expect(state.place!.wordIndex, 5);
    expect(dir.find('settings.json'), isNotNull);

    // Another library without the book: it waits for its files.
    final b = fresh('b');
    await b.load();
    final preview = await b.previewLibraryRestore(out);
    expect(preview.needFiles, 1);
    final report = await b.restoreLibraryBackup(preview, placesChoice: PlacesChoice.keepMine);
    expect(report.waiting, 1);
    expect((await b.pendingBackupEntries()).single.stage, PendingStage.waitingForEbook);

    // Importing the book applies it and says so.
    final notices = <String>[];
    final sub = b.backupNotices.listen(notices.add);
    final imported = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(notices, ['Restored from your library backup: Round Trip Book']);
    expect(imported.currentGlobalWordIndex, 5);
    final notes = await AnnotationStore.readForBookStrict(b.storage, imported.id);
    expect(notes.single.color, HighlightColor.rose);
    final waiting = await b.pendingBackupEntries();
    expect(waiting.single.stage, PendingStage.waitingForAudio);
    expect(waiting.single.bookId, imported.id);

    // Attaching the matching audio applies the sync and clears the entry.
    final attached = await b.attachAudio(imported, a.audio, originalFileName: 'round.wav');
    expect(attached.alignmentPath, isNotNull);
    expect(File(attached.alignmentPath!).existsSync(), isTrue);
    expect(await b.pendingBackupEntries(), isEmpty);
    expect(
      await TranscriptCache.hasEntryInDirectory(
        Directory('${temp.path}/b/transcript_cache'),
        sha256.convert(a.audio.readAsBytesSync()).toString(),
        _model,
      ),
      isTrue,
    );
  });

  test('remove a book, restore, re-import: the data comes back', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final out = File('${temp.path}/b.echoleaf-backup');
    await a.store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0');
    await a.store.delete(a.store.books.single);
    await a.store.restoreLibraryBackup(
      await a.store.previewLibraryRestore(out),
      placesChoice: PlacesChoice.keepMine,
    );
    final again = (await a.store.importBook(a.epub, originalFileName: 'round.epub'))!;
    expect(
      (await AnnotationStore.readForBookStrict(a.store.storage, again.id)).length,
      1,
    );
    expect(again.currentGlobalWordIndex, 5);
  });

  test('with-files round trip: the book, audio and sync arrive whole', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final estimate = await a.store.estimateLibraryBackup(withFiles: true);
    expect(estimate.filesBytes, greaterThan(a.audio.lengthSync()));
    final out = File('${temp.path}/files.echoleaf-backup');
    await a.store.writeLibraryBackup(out, withFiles: true, appVersion: '0.9.0');
    final c = fresh('c');
    await c.load();
    final preview = await c.previewLibraryRestore(out);
    expect(preview.manifest.withFiles, isTrue);
    expect(preview.needFiles, 0);
    final report = await c.restoreLibraryBackup(preview, placesChoice: PlacesChoice.keepMine);
    expect(report.restored, 1, reason: '${report.skipped} ${report.notes}');
    final book = c.books.single;
    expect(book.title, 'Round Trip Book');
    expect(book.currentGlobalWordIndex, 5);
    expect(sha256.convert(File(book.audioPath!).readAsBytesSync()), sha256.convert(a.audio.readAsBytesSync()));
    expect(book.alignmentPath, isNotNull);
    expect(await c.pendingBackupEntries(), isEmpty);
    // A second restore duplicates nothing.
    await c.restoreLibraryBackup(
      await c.previewLibraryRestore(out),
      placesChoice: PlacesChoice.useBackup,
    );
    expect(c.books.length, 1);
    expect((await AnnotationStore.readForBookStrict(c.storage, book.id)).length, 1);
  });

  test('cancel leaves no file, before and during the write', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    // A larger audio so the write is still running when Cancel lands.
    final big = File('${temp.path}/big.wav')..writeAsBytesSync(_wav(4000));
    await a.store.attachAudio(a.store.books.single, big, originalFileName: 'big.wav');
    final outDir = Directory('${temp.path}/dest')..createSync();
    final out = File('${outDir.path}/x.echoleaf-backup');

    final early = LibraryBackupCancel()..cancel();
    await expectLater(
      a.store.writeLibraryBackup(out, withFiles: true, appVersion: '0.9.0', cancel: early),
      throwsA(isA<BackupCancelled>()),
    );
    expect(outDir.listSync(), isEmpty);

    final during = LibraryBackupCancel();
    await expectLater(
      a.store.writeLibraryBackup(
        out,
        withFiles: true,
        appVersion: '0.9.0',
        cancel: during,
        onProgress: (p) {
          if (p.total > 0 && p.done > 0) during.cancel();
        },
      ),
      throwsA(isA<BackupCancelled>()),
    );
    expect(outDir.listSync(), isEmpty);
    // The books are not held after a cancel.
    expect(a.store.isAudioBusy(a.store.books.single.id), isFalse);
  });

  test('a failed write leaves no file and says so', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final out = File('${temp.path}/missing-folder/x.echoleaf-backup');
    await expectLater(
      a.store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0'),
      throwsA(
        isA<LibraryBackupFailure>().having(
          (e) => e.message,
          'message',
          'The backup could not be saved.',
        ),
      ),
    );
    expect(out.existsSync(), isFalse);
    expect(Directory('${temp.path}/missing-folder').existsSync(), isFalse);
  });

  test('waiting entries from two backups merge without deleting', () async {
    final root = Directory('${temp.path}/p')..createSync();
    final pending = PendingBackupStore(root);
    final first = BackupBookState.parse(
      utf8.encode(
        jsonEncode({
          'stateVersion': 1,
          'annotations': [
            {
              'id': 'n1',
              'kind': 'note',
              'color': 'amber',
              'note': 'old',
              'quote': 'q',
              'segmentId': 's',
              'paragraphIndex': 0,
              'quoteStart': null,
              'quoteEnd': null,
              'createdAt': '2026-12-01T10:00:00.000Z',
            },
          ],
          'place': {'wordIndex': 3, 'percent': 3, 'updatedAt': '2026-12-01T10:00:00.000Z'},
        }),
      ),
    );
    final second = BackupBookState.parse(
      utf8.encode(
        jsonEncode({
          'stateVersion': 1,
          'annotations': [
            {
              'id': 'n1',
              'kind': 'note',
              'color': 'amber',
              'note': 'new',
              'quote': 'q',
              'segmentId': 's',
              'paragraphIndex': 0,
              'createdAt': '2026-12-01T10:00:00.000Z',
              'updatedAt': '2026-12-05T10:00:00.000Z',
            },
            {
              'id': 'n2',
              'kind': 'highlight',
              'color': 'sage',
              'quote': 'r',
              'segmentId': 's',
              'paragraphIndex': 1,
              'createdAt': '2026-12-02T10:00:00.000Z',
            },
          ],
          'place': {'wordIndex': 9, 'percent': 9, 'updatedAt': '2026-12-06T10:00:00.000Z'},
        }),
      ),
    );
    PendingBackupEntry entry(DateTime created) => PendingBackupEntry(
      receivedAt: DateTime.utc(2026, 12, 12),
      backupCreatedAt: created,
      stage: PendingStage.waitingForEbook,
      title: 'Book',
      fingerprint: BackupFingerprint(wordListSha256: 'a' * 64),
      placesChoice: PlacesChoice.keepMine,
    );
    await pending.put(entry: entry(DateTime.utc(2026, 12, 2)), state: first, syncBytes: utf8.encode('{"sync":1}'));
    await pending.put(entry: entry(DateTime.utc(2026, 12, 7)), state: second, syncBytes: utf8.encode('{"sync":2}'));
    final record = (await pending.list()).single;
    expect(record.state.annotations.items.map((a) => a.id), ['n1', 'n2']);
    expect(record.state.annotations.items.first.note, 'new');
    expect(record.state.place!.wordIndex, 9);
    expect(record.syncFile!.readAsStringSync(), '{"sync":1}', reason: 'the existing sync file stays');
    expect(record.entry.backupCreatedAt, DateTime.utc(2026, 12, 7));
    expect(root.listSync().length, 1, reason: 'no staging folder left');
  });

  test('finding 7: a with-files restore that brings the audio clears the waiting entry', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final dataOnly = File('${temp.path}/d.echoleaf-backup');
    final withFiles = File('${temp.path}/f.echoleaf-backup');
    await a.store.writeLibraryBackup(dataOnly, withFiles: false, appVersion: '0.9.0');
    await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');

    final b = fresh('b');
    await b.load();
    final book = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    await b.restoreLibraryBackup(
      await b.previewLibraryRestore(dataOnly),
      placesChoice: PlacesChoice.keepMine,
    );
    expect((await b.pendingBackupEntries()).single.bookId, book.id);
    final report = await b.restoreLibraryBackup(
      await b.previewLibraryRestore(withFiles),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.restored, 1, reason: '${report.notes}');
    expect(b.bookById(book.id)!.audioPath, isNotNull);
    expect(b.bookById(book.id)!.alignmentPath, isNotNull);
    expect(await b.pendingBackupEntries(), isEmpty);
    // This backup's own sync is the one applied, not the older waiting one
    // (recheck finding 2): nothing reads as "kept this device's sync".
    expect(
      report.notes.map((n) => n.reason),
      isNot(contains("kept this device's sync")),
    );
  });

  // Section 8: this backup's own sync counts as brought even when it is
  // unusable, so the older waiting one is dropped, never applied ahead of it.
  for (final fault in ['missing', 'mismatched', 'unreadable']) {
    test('an import that brings audio and a $fault sync drops the older waiting sync', () async {
      final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
      stores.add(a.store);
      final dataOnly = File('${temp.path}/d.echoleaf-backup');
      final withFiles = File('${temp.path}/f.echoleaf-backup');
      await a.store.writeLibraryBackup(dataOnly, withFiles: false, appVersion: '0.9.0');
      await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');
      // The same archive with its sync file left out, or the manifest's audio
      // digest changed (the manifest still says hasSync).
      final broken = File('${temp.path}/broken.echoleaf-backup');
      final source = await BackupZipReader.open(withFiles);
      final writer = await BackupZipWriter.create(broken);
      for (final entry in source.entries) {
        final isSync = entry.name.endsWith('sync.inkecho-sync.json');
        if (fault == 'missing' && isSync) continue;
        var bytes = await BackupZipReader.readBytes(source, entry, limit: 1 << 26);
        if (fault == 'unreadable' && isSync) {
          bytes = utf8.encode('{ damaged');
        }
        if (fault == 'mismatched' && entry.name == 'manifest.json') {
          final manifest = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
          ((manifest['books'] as List).first as Map)['audio']['sha256'] = 'f' * 64;
          bytes = utf8.encode(jsonEncode(manifest));
        }
        await writer.addBytes(
          entry.name,
          bytes,
          deflate: !entry.name.startsWith('files/'),
        );
      }
      await writer.finish();

      final b = fresh('b');
      await b.load();
      await b.restoreLibraryBackup(
        await b.previewLibraryRestore(dataOnly),
        placesChoice: PlacesChoice.keepMine,
      );
      expect((await b.pendingBackupEntries()).single.stage, PendingStage.waitingForEbook);
      final report = await b.restoreLibraryBackup(
        await b.previewLibraryRestore(broken),
        placesChoice: PlacesChoice.keepMine,
      );
      expect(report.restored, 1, reason: '${report.notes}');
      expect(
        report.notes.map((n) => n.reason),
        contains(fault == 'missing'
            ? 'its read-along data is missing from the backup'
            : 'its read-along data does not match its audio'),
      );
      final book = b.books.single;
      expect(book.audioPath, isNotNull);
      expect(book.alignmentPath, isNull, reason: 'the older sync is not applied');
      expect(await b.pendingBackupEntries(), isEmpty);
    });
  }

  test('finding 6: a damaged audio entry is said in the summary', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final withFiles = File('${temp.path}/f.echoleaf-backup');
    await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');
    // Flip one byte of the stored audio data: its CRC no longer matches.
    final dir = await BackupZipReader.open(withFiles);
    final audio = dir.entries.firstWhere((e) => e.name.contains('/audio.'));
    final bytes = withFiles.readAsBytesSync();
    final at = audio.localHeaderOffset + 30 + audio.name.length + 100;
    bytes[at] ^= 0xFF;
    withFiles.writeAsBytesSync(bytes);
    final c = fresh('c');
    await c.load();
    final report = await c.restoreLibraryBackup(
      await c.previewLibraryRestore(withFiles),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.restored, 1);
    expect(
      report.notes.map((n) => n.reason),
      contains('its audio in the backup is damaged'),
    );
    expect(c.books.single.audioPath, isNull);
    expect(report.waitingForAudio, 1);
    expect(
      (await c.pendingBackupEntries()).single.placesChoice,
      PlacesChoice.keepMine,
      reason: 'importing the book does not change what the person chose',
    );
  });

  test('finding 12: extracted ebooks go right after import, crash leftovers are swept', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final second = File('${temp.path}/second.epub')
      ..writeAsBytesSync(
        tinyEpub('Second Book', const [('chapter-1', 'Sphinx of black quartz judge my vow.')]),
      );
    await a.store.importBook(second, originalFileName: 'second.epub');
    final withFiles = File('${temp.path}/f.echoleaf-backup');
    await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');

    final c = fresh('c');
    await c.load();
    final base = Directory('${temp.path}/c');
    final pending = Directory('${base.path}/PendingBackup')..createSync();
    final leftovers = [
      Directory('${base.path}/.restore-crashed')..createSync(),
      Directory('${pending.path}/.staging-crashed')..createSync(),
      Directory('${pending.path}/.old-123')..createSync(),
    ];
    final ebooksDuringRestore = <int>[];
    await c.restoreLibraryBackup(
      await c.previewLibraryRestore(withFiles),
      placesChoice: PlacesChoice.keepMine,
      onProgress: (p) {
        ebooksDuringRestore.add(
          base
              .listSync(recursive: true)
              .where((e) => e.path.contains('/.restore-') && e.path.endsWith('.epub'))
              .length,
        );
      },
    );
    expect(c.books.length, 2);
    expect(ebooksDuringRestore, everyElement(0));
    for (final dir in leftovers) {
      expect(dir.existsSync(), isFalse, reason: dir.path);
    }
  });

  test('finding 15: backup temp files go to the app temp folder (path_provider)', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final cache = Directory('${temp.path}/appcache')..createSync();
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getTemporaryDirectory') return cache.path;
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null),
    );
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final seen = <String>{};
    await a.store.writeLibraryBackup(
      File('${temp.path}/t.echoleaf-backup'),
      withFiles: false,
      appVersion: '0.9.0',
      onProgress: (_) {
        for (final e in cache.listSync()) {
          seen.add(e.uri.pathSegments.where((s) => s.isNotEmpty).last);
        }
      },
    );
    expect(seen.any((name) => name.startsWith('echoleaf-backup-')), isTrue);
    expect(cache.listSync(), isEmpty, reason: 'cleaned up after the backup');
  });

  test('final 5a: a sync waiting for a removed book follows its re-import', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final dataOnly = File('${temp.path}/d.echoleaf-backup');
    await a.store.writeLibraryBackup(dataOnly, withFiles: false, appVersion: '0.9.0');
    final b = fresh('b');
    await b.load();
    final first = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    await b.restoreLibraryBackup(
      await b.previewLibraryRestore(dataOnly),
      placesChoice: PlacesChoice.keepMine,
    );
    expect((await b.pendingBackupEntries()).single.bookId, first.id);
    await b.delete(b.bookById(first.id)!);
    final second = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    expect((await b.pendingBackupEntries()).single.bookId, second.id);
    final attached = await b.attachAudio(second, a.audio, originalFileName: 'round.wav');
    expect(attached.alignmentPath, isNotNull);
    expect(await b.pendingBackupEntries(), isEmpty);
  });

  test('final 5b: a waiting sync that can never be read is forgotten on attach', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final b = fresh('b');
    await b.load();
    final book = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    await PendingBackupStore(Directory('${temp.path}/b/PendingBackup')).put(
      entry: PendingBackupEntry(
        receivedAt: DateTime.utc(2026, 12, 12),
        backupCreatedAt: DateTime.utc(2026, 12, 12),
        stage: PendingStage.waitingForAudio,
        bookId: book.id,
        title: book.title,
        fingerprint: BackupFingerprint(wordListSha256: bookWordListSha256(book.segments)),
        placesChoice: PlacesChoice.keepMine,
      ),
      state: const BackupBookState(annotations: SharedAnnotationList([])),
      syncBytes: utf8.encode('{"format": 1, "damaged": true}'),
    );
    await b.attachAudio(book, a.audio, originalFileName: 'round.wav');
    expect(await b.pendingBackupEntries(), isEmpty);
  });

  test('final 16: a partial file left by a crash is swept before the next write', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final dest = Directory('${temp.path}/dest')..createSync();
    final crashed = File('${dest.path}/.Echoleaf Library 2026-12-01.echoleaf-backup.partial-123')
      ..writeAsStringSync('half');
    final unrelated = File('${dest.path}/.hidden-notes.txt')..writeAsStringSync('mine');
    await a.store.writeLibraryBackup(
      File('${dest.path}/Echoleaf Library 2026-12-12.echoleaf-backup'),
      withFiles: false,
      appVersion: '0.9.0',
    );
    expect(crashed.existsSync(), isFalse);
    expect(unrelated.existsSync(), isTrue);
  });

  test('section 13: an oversized cover is left out with its reason, the book is backed up', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final book = a.store.books.single;
    final cover = File('${temp.path}/a/Books/${book.id}/cover')
      ..writeAsBytesSync(List<int>.filled(BackupFormat.maxCoverBytes + 1, 0));
    await a.store.storage.save(
      StoredBook(
        id: book.id,
        title: book.title,
        author: book.author,
        segments: book.segments,
        coverPath: cover.path,
        audioPath: book.audioPath,
        audioOriginalFileName: book.audioOriginalFileName,
        alignmentPath: book.alignmentPath,
        addedAt: book.addedAt,
        currentGlobalWordIndex: book.currentGlobalWordIndex,
        progressUpdatedAt: book.progressUpdatedAt,
      ),
    );
    await a.store.load();
    final out = File('${temp.path}/c.echoleaf-backup');
    final result = await a.store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0');
    expect(result.books, 1);
    expect(backupSummaryLines(result), [
      'Backed up 1 book.',
      'Round Trip Book: too large to include',
    ]);
    final dir = await BackupZipReader.open(out);
    expect(dir.entries.any((e) => e.name.contains('cover')), isFalse);
    expect(dir.entries.any((e) => e.name.endsWith('state.json')), isTrue);
  });

  test('item 1: a restore that installs the audio and whose own sync fails for good drops the older waiting entry', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final dataOnly = File('${temp.path}/d.echoleaf-backup');
    final withFiles = File('${temp.path}/f.echoleaf-backup');
    await a.store.writeLibraryBackup(dataOnly, withFiles: false, appVersion: '0.9.0');
    await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');
    // B's own sync can never apply: its alignment is out of range and it
    // carries no transcript to rebuild from.
    final broken = await rewriteArchive(
      withFiles,
      File('${temp.path}/broken.echoleaf-backup'),
      (name, bytes) {
        if (!name.endsWith('sync.inkecho-sync.json')) return bytes;
        final sync = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
        sync.remove('transcript');
        for (final w in (sync['alignment'] as Map)['words'] as List) {
          (w as Map)['wordIndex'] = 99999;
        }
        return utf8.encode(jsonEncode(sync));
      },
    );
    final b = fresh('b');
    await b.load();
    final book = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    await b.restoreLibraryBackup(
      await b.previewLibraryRestore(dataOnly),
      placesChoice: PlacesChoice.keepMine,
    );
    expect((await b.pendingBackupEntries()).single.bookId, book.id);
    final report = await b.restoreLibraryBackup(
      await b.previewLibraryRestore(broken),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(b.bookById(book.id)!.audioPath, isNotNull, reason: '${report.notes}');
    expect(await b.pendingBackupEntries(), isEmpty);
  });

  test('item 11: a restore that installs no audio leaves an older waiting entry alone', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final dataOnly = File('${temp.path}/d.echoleaf-backup');
    await a.store.writeLibraryBackup(dataOnly, withFiles: false, appVersion: '0.9.0');
    final b = fresh('b');
    await b.load();
    var book = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    book = await b.attachAudio(book, a.audio, originalFileName: 'round.wav');
    // An older entry waiting for another recording of this book.
    await PendingBackupStore(Directory('${temp.path}/b/PendingBackup')).put(
      entry: PendingBackupEntry(
        receivedAt: DateTime.utc(2026, 12, 1),
        backupCreatedAt: DateTime.utc(2026, 12, 1),
        stage: PendingStage.waitingForAudio,
        bookId: book.id,
        title: book.title,
        fingerprint: BackupFingerprint(wordListSha256: bookWordListSha256(book.segments)),
        placesChoice: PlacesChoice.keepMine,
      ),
      state: const BackupBookState(annotations: SharedAnnotationList([])),
      syncBytes: utf8.encode('{"older": true}'),
    );
    await b.restoreLibraryBackup(
      await b.previewLibraryRestore(dataOnly),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(b.bookById(book.id)!.alignmentPath, isNotNull, reason: 'this backup applies');
    expect((await b.pendingBackupEntries()).single.bookId, book.id);
  });

  test('item 4: a book whose state.json is over its limit is left out, the rest is written', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final second = File('${temp.path}/second.epub')
      ..writeAsBytesSync(tinyEpub('Huge Notes', const [('chapter-1', 'One long note here.')]));
    final huge = (await a.store.importBook(second, originalFileName: 'second.epub'))!;
    final notes = await AnnotationStore.annotationsFileFor(a.store.storage, huge.id);
    notes.writeAsStringSync(
      jsonEncode([
        Annotation(
          id: 'huge',
          segmentId: huge.segments.first.id,
          paragraphIndex: 0,
          kind: AnnotationKind.note,
          note: 'x' * (BackupFormat.maxStateBytes + 1),
          quote: 'One long note here.',
          createdAt: DateTime.utc(2026, 12, 1),
        ).toJson(),
      ]),
    );
    final out = File('${temp.path}/h.echoleaf-backup');
    final result = await a.store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0');
    expect(backupSummaryLines(result), [
      'Backed up 1 book.',
      'Huge Notes: too large to include',
    ]);
    final dir = await BackupZipReader.open(out);
    final manifest = BackupManifest.parse(
      await BackupZipReader.readBytes(dir, dir.find('manifest.json')!, limit: 1 << 22),
    );
    expect(manifest.books.map((b) => b.title), ['Round Trip Book']);
  });

  test('item 5: a book whose ebook is over 1 GiB is written without any files', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final book = a.store.books.single;
    // A sparse stand-in: only its size matters to the writer's rule.
    final ebook = File('${temp.path}/a/Books/${book.id}/book.epub');
    final raf = ebook.openSync(mode: FileMode.write)..truncateSync(BackupFormat.maxEbookBytes + 1);
    raf.closeSync();
    final out = File('${temp.path}/big.echoleaf-backup');
    final result = await a.store.writeLibraryBackup(out, withFiles: true, appVersion: '0.9.0');
    expect(backupSummaryLines(result), [
      'Backed up 1 book.',
      'Round Trip Book: too large to include',
    ]);
    final dir = await BackupZipReader.open(out);
    expect(dir.entries.where((e) => e.name.startsWith('files/')), isEmpty);
    final manifest = BackupManifest.parse(
      await BackupZipReader.readBytes(dir, dir.find('manifest.json')!, limit: 1 << 22),
    );
    expect(manifest.books.single.ebookFile, isNull);
    expect(manifest.books.single.audioFiles, isEmpty);
    expect(manifest.books.single.audio!.sha256, isNotEmpty);
  });

  test('with-files restore does not trigger pending import hook mid-restore', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final sourceBook = a.store.books.single;
    expect(sourceBook.currentGlobalWordIndex, 5);
    final withFiles = File('${temp.path}/with_files.echoleaf-backup');
    await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');

    final b = fresh('b');
    await b.load();
    // An older waiting entry for the same book with a different place.
    await PendingBackupStore(Directory('${temp.path}/b/PendingBackup')).put(
      entry: PendingBackupEntry(
        receivedAt: DateTime.utc(2026, 12, 1),
        backupCreatedAt: DateTime.utc(2026, 12, 1),
        stage: PendingStage.waitingForEbook,
        title: sourceBook.title,
        fingerprint: BackupFingerprint(
          wordListSha256: bookWordListSha256(sourceBook.segments),
        ),
        placesChoice: PlacesChoice.useBackup,
      ),
      state: BackupBookState(
        annotations: const SharedAnnotationList([]),
        place: SyncBackupProgress(
          wordIndex: 11,
          audioSeconds: null,
          percent: 65,
          updatedAt: DateTime.utc(2026, 12, 1),
        ),
      ),
    );

    final notices = <String>[];
    final sub = b.backupNotices.listen(notices.add);
    final preview = await b.previewLibraryRestore(withFiles);
    expect(preview.placesDiffer, isFalse);
    final report = await b.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.keepMine,
    );
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();

    expect(report.restored, 1);
    expect(notices, isEmpty, reason: 'restore must not emit a pending-import notice');
    expect(
      b.books.single.currentGlobalWordIndex,
      5,
      reason: 'restored backup place must not be overwritten by older waiting entry',
    );
  });

  test('with-files restore applies an older waiting entry, the backup place still wins', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final sourceBook = a.store.books.single;
    final withFiles = File('${temp.path}/with_files.echoleaf-backup');
    await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');

    final b = fresh('b');
    await b.load();
    final pending = PendingBackupStore(Directory('${temp.path}/b/PendingBackup'));
    await pending.put(
      entry: PendingBackupEntry(
        receivedAt: DateTime.utc(2026, 12, 1),
        backupCreatedAt: DateTime.utc(2026, 12, 1),
        stage: PendingStage.waitingForEbook,
        title: sourceBook.title,
        fingerprint: BackupFingerprint(
          wordListSha256: bookWordListSha256(sourceBook.segments),
        ),
        placesChoice: PlacesChoice.useBackup,
      ),
      state: BackupBookState(
        annotations: SharedAnnotationList([
          SharedAnnotation(
            id: 'stale-note',
            kind: AnnotationKind.highlight,
            color: HighlightColor.amber,
            note: null,
            quote: 'lazy dog',
            segmentId: sourceBook.segments.first.id,
            paragraphIndex: 0,
            quoteStart: 35,
            quoteEnd: 43,
            createdAt: DateTime.utc(2026, 12, 1),
          ),
        ]),
        place: SyncBackupProgress(
          wordIndex: 11,
          audioSeconds: null,
          percent: 65,
          updatedAt: DateTime.utc(2026, 12, 1),
        ),
      ),
    );

    final notices = <String>[];
    final sub = b.backupNotices.listen(notices.add);
    final report = await b.restoreLibraryBackup(
      await b.previewLibraryRestore(withFiles),
      placesChoice: PlacesChoice.keepMine,
    );
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();

    expect(report.restored, 1, reason: '${report.notes}');
    final restored = b.books.single;
    expect(restored.currentGlobalWordIndex, 5, reason: "the backup's place wins");
    final ids = (await AnnotationStore.readForBookStrict(b.storage, restored.id))
        .map((n) => n.id)
        .toSet();
    expect(ids, containsAll(['rt-highlight', 'stale-note']));
    expect(await b.pendingBackupEntries(), isEmpty, reason: 'the stranded entry is settled');
    expect(notices, isEmpty);
  });

  test('pending entry cover is applied when importing a book without a cover', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final bookA = a.store.books.single;
    final dirA = await a.store.storage.bookDir(bookA.id);
    final coverBytes = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4,
    ]);
    final coverFileA = File('${dirA.path}/cover')..writeAsBytesSync(coverBytes);
    await a.store.storage.save(
      StoredBook(
        id: bookA.id,
        title: bookA.title,
        author: bookA.author,
        segments: bookA.segments,
        coverPath: coverFileA.path,
        audioPath: bookA.audioPath,
        audioOriginalFileName: bookA.audioOriginalFileName,
        alignmentPath: bookA.alignmentPath,
        addedAt: bookA.addedAt,
        currentSegmentIndex: bookA.currentSegmentIndex,
        currentPageInChapter: bookA.currentPageInChapter,
        currentWordIndex: bookA.currentWordIndex,
        currentGlobalWordIndex: bookA.currentGlobalWordIndex,
        totalWordCount: bookA.totalWordCount,
        totalPageCount: bookA.totalPageCount,
        currentAudioSeconds: bookA.currentAudioSeconds,
        lastPlayedAt: bookA.lastPlayedAt,
        lastOpenedAt: bookA.lastOpenedAt,
        progressUpdatedAt: bookA.progressUpdatedAt,
      ),
    );
    await a.store.load();

    final out = File('${temp.path}/cover_pending.echoleaf-backup');
    await a.store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0');

    final b = fresh('b');
    await b.load();
    final report = await b.restoreLibraryBackup(
      await b.previewLibraryRestore(out),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.waiting, 1);

    final imported = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    expect(imported.coverPath, isNotNull);
    expect(File(imported.coverPath!).existsSync(), isTrue);
    expect(File(imported.coverPath!).readAsBytesSync(), coverBytes);
  });

  test('matched book without a cover gets the cover from the backup, existing cover stays', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final bookA = a.store.books.single;
    final dirA = await a.store.storage.bookDir(bookA.id);
    final backupCover = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 9, 8, 7, 6,
    ]);
    final coverFileA = File('${dirA.path}/cover')..writeAsBytesSync(backupCover);
    await a.store.storage.save(
      StoredBook(
        id: bookA.id,
        title: bookA.title,
        author: bookA.author,
        segments: bookA.segments,
        coverPath: coverFileA.path,
        audioPath: bookA.audioPath,
        audioOriginalFileName: bookA.audioOriginalFileName,
        alignmentPath: bookA.alignmentPath,
        addedAt: bookA.addedAt,
        currentSegmentIndex: bookA.currentSegmentIndex,
        currentPageInChapter: bookA.currentPageInChapter,
        currentWordIndex: bookA.currentWordIndex,
        currentGlobalWordIndex: bookA.currentGlobalWordIndex,
        totalWordCount: bookA.totalWordCount,
        totalPageCount: bookA.totalPageCount,
        currentAudioSeconds: bookA.currentAudioSeconds,
        lastPlayedAt: bookA.lastPlayedAt,
        lastOpenedAt: bookA.lastOpenedAt,
        progressUpdatedAt: bookA.progressUpdatedAt,
      ),
    );
    await a.store.load();

    final out = File('${temp.path}/cover_match.echoleaf-backup');
    await a.store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0');

    // Library b has the same book with no cover.
    final b = fresh('b');
    await b.load();
    final localB = (await b.importBook(a.epub, originalFileName: 'round.epub'))!;
    expect(localB.coverPath, isNull);
    await b.restoreLibraryBackup(
      await b.previewLibraryRestore(out),
      placesChoice: PlacesChoice.keepMine,
    );
    final afterB = b.bookById(localB.id)!;
    expect(afterB.coverPath, isNotNull);
    expect(File(afterB.coverPath!).existsSync(), isTrue);
    expect(File(afterB.coverPath!).readAsBytesSync(), backupCover);

    // Library c already has its own cover: restoring keeps the local cover.
    final c = fresh('c');
    await c.load();
    final localC = (await c.importBook(a.epub, originalFileName: 'round.epub'))!;
    final dirC = await c.storage.bookDir(localC.id);
    final localCover = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3]);
    final coverFileC = File('${dirC.path}/cover')..writeAsBytesSync(localCover);
    await c.storage.save(
      StoredBook(
        id: localC.id,
        title: localC.title,
        author: localC.author,
        segments: localC.segments,
        coverPath: coverFileC.path,
        addedAt: localC.addedAt,
      ),
    );
    await c.load();
    await c.restoreLibraryBackup(
      await c.previewLibraryRestore(out),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(File(c.bookById(localC.id)!.coverPath!).readAsBytesSync(), localCover);
  });

  test('backup keeps the read guard when an alignment finishes mid-backup', () async {
    final root = Directory('${temp.path}/align_guard')..createSync();
    final storage = LibraryStorage(root: Directory('${root.path}/Books'));
    final alignGate = Completer<void>();
    final probe2Started = Completer<void>();
    final probe2Release = Completer<void>();
    var gateBook2Probe = false;
    final store = LibraryStore(
      alignment: _ControlledAlignmentService(
        storage: storage,
        transcriptCache: TranscriptCache(
          directory: Directory('${root.path}/transcript_cache'),
        ),
        alignGate: alignGate,
      ),
      audioProbe: (file, {fileName}) async {
        if (gateBook2Probe && fileName == 'second.wav') {
          if (!probe2Started.isCompleted) probe2Started.complete();
          await probe2Release.future;
        }
        return const AudioProbeResult.playable(durationSeconds: 1.0);
      },
      ffprobeDuration: (_) async => null,
      playerDuration: (_) async => null,
      isAndroidOverride: false,
    );
    stores.add(store);
    await store.load();

    final epub1 = File('${root.path}/b1.epub')
      ..writeAsBytesSync(tinyEpub('Book One', const [('c1', 'Alpha beta gamma.')]));
    final epub2 = File('${root.path}/b2.epub')
      ..writeAsBytesSync(tinyEpub('Book Two', const [('c1', 'Delta epsilon zeta.')]));
    final audio1 = File('${root.path}/first.wav')..writeAsBytesSync(_wav(1));
    final audio2 = File('${root.path}/second.wav')..writeAsBytesSync(_wav(1));

    var book2 = (await store.importBook(epub2, originalFileName: 'b2.epub'))!;
    book2 = await store.attachAudio(book2, audio2, originalFileName: 'second.wav');
    var book1 = (await store.importBook(epub1, originalFileName: 'b1.epub'))!;
    book1 = await store.attachAudio(book1, audio1, originalFileName: 'first.wav');
    // store.books is newest-first: [book1, book2].
    expect(store.books.first.id, book1.id);

    final job = store.startAlignment(book1);
    expect(store.isAligning(book1.id), isTrue);

    gateBook2Probe = true;
    final out = File('${temp.path}/guarded.echoleaf-backup');
    final backupFuture = store.writeLibraryBackup(
      out,
      withFiles: true,
      appVersion: '0.9.0',
    );
    await probe2Started.future;

    // Book 1 has already been leased/prepared; now let its alignment finish
    // while the backup is still running.
    alignGate.complete();
    await job.done;
    await Future<void>.delayed(Duration.zero);
    expect(store.isAligning(book1.id), isFalse);

    // The backup's read guard on book 1 must still be held until the backup ends.
    expect(
      store.isAudioBusy(book1.id),
      isTrue,
      reason: 'read guard must survive alignment finishing during backup',
    );
    await expectLater(
      store.delete(book1),
      throwsA(isA<FormatException>()),
    );

    probe2Release.complete();
    final result = await backupFuture;
    expect(result.books, 2);
    expect(store.isAudioBusy(book1.id), isFalse);
  });

  test('a size estimate beside a delete does not recreate the deleted folder', () async {
    for (var round = 0; round < 8; round++) {
      final a = await _seededLibrary(
        Directory('${temp.path}/est$round')..createSync(),
      );
      stores.add(a.store);
      final book = a.store.books.single;
      final dir = Directory('${temp.path}/est$round/Books/${book.id}');
      expect(dir.existsSync(), isTrue);
      final estimate = a.store.estimateLibraryBackup(withFiles: true);
      for (var i = 0; i < round; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      await a.store.delete(book);
      await estimate;
      expect(dir.existsSync(), isFalse, reason: 'round $round');
    }
  });

  test('a restore preview does not recreate a book folder that is gone', () async {
    final a = await _seededLibrary(Directory('${temp.path}/prev')..createSync());
    stores.add(a.store);
    final out = File('${temp.path}/prev_out/p.echoleaf-backup')
      ..parent.createSync();
    await a.store.writeLibraryBackup(
      out,
      withFiles: false,
      appVersion: '0.9.0',
      platform: 'linux',
    );
    final book = a.store.books.single;
    final dir = Directory('${temp.path}/prev/Books/${book.id}');
    dir.deleteSync(recursive: true);
    await a.store.previewLibraryRestore(out);
    expect(dir.existsSync(), isFalse);
  });

  test('deleting a book before the backup leases it does not recreate its folder', () async {
    final root = Directory('${temp.path}/delete_race')..createSync();
    final storage = LibraryStorage(root: Directory('${root.path}/Books'));
    final probe1Started = Completer<void>();
    final probe1Release = Completer<void>();
    var gateBook1Probe = false;
    final store = LibraryStore(
      alignment: AlignmentService(
        storage: storage,
        transcriptCache: TranscriptCache(
          directory: Directory('${root.path}/transcript_cache'),
        ),
        transcriberFactory: () => throw StateError('Whisper must not be opened'),
      ),
      audioProbe: (file, {fileName}) async {
        if (gateBook1Probe && fileName == 'first.wav') {
          if (!probe1Started.isCompleted) probe1Started.complete();
          await probe1Release.future;
        }
        return const AudioProbeResult.playable(durationSeconds: 1.0);
      },
      ffprobeDuration: (_) async => null,
      playerDuration: (_) async => null,
      isAndroidOverride: false,
    );
    stores.add(store);
    await store.load();

    final epub1 = File('${root.path}/b1.epub')
      ..writeAsBytesSync(tinyEpub('Book One', const [('c1', 'Alpha beta gamma.')]));
    final epub2 = File('${root.path}/b2.epub')
      ..writeAsBytesSync(tinyEpub('Book Two', const [('c1', 'Delta epsilon zeta.')]));
    final audio1 = File('${root.path}/first.wav')..writeAsBytesSync(_wav(1));

    final book2 = (await store.importBook(epub2, originalFileName: 'b2.epub'))!;
    var book1 = (await store.importBook(epub1, originalFileName: 'b1.epub'))!;
    book1 = await store.attachAudio(book1, audio1, originalFileName: 'first.wav');
    // store.books is [book1, book2].
    expect(store.books.map((b) => b.id).toList(), [book1.id, book2.id]);

    final book2Dir = Directory('${root.path}/Books/${book2.id}');
    expect(book2Dir.existsSync(), isTrue);

    gateBook1Probe = true;
    final out = File('${temp.path}/delete_race.echoleaf-backup');
    final backupFuture = store.writeLibraryBackup(
      out,
      withFiles: false,
      appVersion: '0.9.0',
    );
    await probe1Started.future;

    // Delete book 2 while the backup is still preparing book 1.
    await store.delete(book2);
    expect(book2Dir.existsSync(), isFalse);

    probe1Release.complete();
    final result = await backupFuture;
    expect(
      book2Dir.existsSync(),
      isFalse,
      reason: 'backup must not recreate a deleted book folder',
    );
    expect(result.books, 1);
  });

  test('unreadable annotations.json is reported in backup summary instead of silently dropped', () async {
    final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
    stores.add(a.store);
    final book = a.store.books.single;
    final annFile = await AnnotationStore.annotationsFileFor(a.store.storage, book.id);
    annFile.writeAsStringSync('{corrupt json');

    final out = File('${temp.path}/corrupt_notes.echoleaf-backup');
    final result = await a.store.writeLibraryBackup(
      out,
      withFiles: false,
      appVersion: '0.9.0',
    );
    expect(result.books, 1);
    expect(
      backupSummaryLines(result),
      ['Backed up 1 book.', 'Round Trip Book: its notes could not be read'],
    );
  });
  // D4: a waiting entry newer than the archive keeps its place, and on the
  // same word the newer of the two gives the audio position.
  for (final tie in [false, true]) {
    test('a with-files import ${tie ? 'takes the newer archive audio position on the same word' : 'keeps a newer waiting place'}', () async {
      final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
      stores.add(a.store);
      await a.store.updateProgress(
        a.store.books.single,
        globalWordIndex: 5,
        segmentIndex: 0,
        wordIndex: 5,
        audioSeconds: 0.5,
      );
      final source = a.store.books.single;
      final withFiles = File('${temp.path}/f.echoleaf-backup');
      await a.store.writeLibraryBackup(withFiles, withFiles: true, appVersion: '0.9.0');

      final b = fresh('b');
      await b.load();
      final when = tie ? DateTime.utc(2026, 1, 1) : DateTime.utc(2030, 1, 1);
      await PendingBackupStore(Directory('${temp.path}/b/PendingBackup')).put(
        entry: PendingBackupEntry(
          receivedAt: when,
          backupCreatedAt: when,
          stage: PendingStage.waitingForEbook,
          title: source.title,
          fingerprint: BackupFingerprint(
            wordListSha256: bookWordListSha256(source.segments),
          ),
          placesChoice: PlacesChoice.keepMine,
        ),
        state: BackupBookState(
          annotations: const SharedAnnotationList([]),
          place: SyncBackupProgress(
            wordIndex: tie ? 5 : 11,
            audioSeconds: null,
            percent: 40,
            updatedAt: when,
          ),
        ),
      );
      await b.restoreLibraryBackup(
        await b.previewLibraryRestore(withFiles),
        placesChoice: PlacesChoice.keepMine,
      );
      final restored = b.books.single;
      if (tie) {
        expect(restored.currentAudioSeconds, 0.5);
        expect(restored.progressUpdatedAt!.isAfter(when), isTrue);
      } else {
        expect(restored.currentGlobalWordIndex, 11);
        expect(restored.progressUpdatedAt, when);
      }
    });
  }

  // D3: the cover of a waiting entry, read while the book is deleted or when
  // it is too large.
  for (final oversized in [false, true]) {
    test('a waiting cover ${oversized ? 'over the limit is never read' : 'does not recreate a deleted book folder'}', () async {
      final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
      stores.add(a.store);
      final source = a.store.books.single;
      final b = fresh('b');
      await b.load();
      final pending = PendingBackupStore(Directory('${temp.path}/b/PendingBackup'));
      await pending.put(
        entry: PendingBackupEntry(
          receivedAt: DateTime.utc(2026, 12, 1),
          backupCreatedAt: DateTime.utc(2026, 12, 1),
          stage: PendingStage.waitingForEbook,
          title: source.title,
          fingerprint: BackupFingerprint(
            wordListSha256: bookWordListSha256(source.segments),
          ),
          placesChoice: PlacesChoice.keepMine,
        ),
        state: const BackupBookState(annotations: SharedAnnotationList([])),
      );
      final png = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4];
      final folder = (await pending.list()).single.folder;
      final cover = File('${folder.path}/cover.png')..writeAsBytesSync(png);
      if (oversized) {
        cover.openSync(mode: FileMode.append)
          ..truncateSync(BackupFormat.maxCoverBytes + 1)
          ..closeSync();
      }
      var reads = 0;
      String? deletedId;
      final imported = await IOOverrides.runZoned(
        () => b.importBook(a.epub, originalFileName: 'round.epub'),
        createFile: (path) {
          final real = Zone.root.run(() => File(path));
          if (!path.endsWith('${Platform.pathSeparator}cover.png') &&
              !path.endsWith('/cover.png')) {
            return real;
          }
          return _HookedFile(real, () async {
            reads++;
            if (oversized) return;
            deletedId = b.books.single.id;
            await b.delete(b.books.single);
          });
        },
      );
      expect(imported, isNotNull);
      if (oversized) {
        expect(reads, 0);
        expect(b.books.single.coverPath, isNull);
      } else {
        expect(reads, 1);
        expect(Directory('${temp.path}/b/Books/$deletedId').existsSync(), isFalse);
      }
    });
  }

  // D7: each extracted cover goes once it is used, not at the restore's end.
  for (final matched in [true, false]) {
    test('a staged cover is deleted once its ${matched ? 'book has it' : 'waiting entry holds it'}', () async {
      final a = await _seededLibrary(Directory('${temp.path}/a')..createSync());
      stores.add(a.store);
      final second = File('${temp.path}/a/source/second.epub')
        ..writeAsBytesSync(
          tinyEpub('Second Book', const [('one', 'Another short text here.')]),
        );
      await a.store.importBook(second, originalFileName: 'second.epub');
      for (final book in [...a.store.books]) {
        final dir = await a.store.storage.bookDir(book.id);
        final cover = File('${dir.path}/cover')
          ..writeAsBytesSync([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1]);
        await a.store.storage.save(book.copyWith(coverPath: cover.path));
      }
      await a.store.load();
      final out = File('${temp.path}/c.echoleaf-backup');
      await a.store.writeLibraryBackup(out, withFiles: false, appVersion: '0.9.0');

      final b = fresh('b');
      await b.load();
      if (matched) {
        await b.importBook(a.epub, originalFileName: 'round.epub');
        await b.importBook(second, originalFileName: 'second.epub');
      }
      List<String>? leftWhenSecondStarted;
      await b.restoreLibraryBackup(
        await b.previewLibraryRestore(out),
        placesChoice: PlacesChoice.keepMine,
        onProgress: (step) {
          if (step.done != 1) return;
          leftWhenSecondStarted = [
            for (final dir in Directory('${temp.path}/b').listSync())
              if (dir is Directory && dir.path.contains('.restore-'))
                for (final file in dir.listSync())
                  if (file.path.endsWith('.cover')) file.path,
          ];
        },
      );
      if (matched) {
        expect(b.books.map((book) => book.coverPath), everyElement(isNotNull));
      }
      expect(leftWhenSecondStarted, isEmpty);
    });
  }
}

class _ControlledAlignmentService extends AlignmentService {
  _ControlledAlignmentService({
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

class _HookedFile implements File {
  _HookedFile(this.inner, this.onRead);

  final File inner;
  final Future<void> Function() onRead;

  @override
  String get path => inner.path;

  @override
  Uri get uri => inner.uri;

  @override
  Future<bool> exists() => inner.exists();

  @override
  Future<int> length() => inner.length();

  @override
  Future<Uint8List> readAsBytes() async {
    final bytes = await inner.readAsBytes();
    await onRead();
    return bytes;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
