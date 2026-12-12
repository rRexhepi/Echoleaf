import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/backup/backup_errors.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/backup_zip_writer.dart';
import 'package:ink_and_echo/backup/pending_backup_store.dart';
import 'package:ink_and_echo/annotations/annotation_exchange.dart';
import 'package:ink_and_echo/state/library_store.dart';

import 'backup_test_support.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_settings.dart';
import 'package:ink_and_echo/backup/backup_merge.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';

final _segments = [
  for (var i = 0; i < 8; i++)
    TextSegment(id: 'c$i', text: List.generate(20, (w) => 'w$i$w').join(' ')),
];

StoredBook _book({
  int segment = 0,
  int page = 0,
  int? word,
  int? global,
  double? audio,
  DateTime? stamp,
}) => StoredBook(
  id: 'b',
  title: 'T',
  author: 'A',
  segments: _segments,
  addedAt: DateTime.utc(2026),
  currentSegmentIndex: segment,
  currentPageInChapter: page,
  currentWordIndex: word,
  currentGlobalWordIndex: global,
  currentAudioSeconds: audio,
  progressUpdatedAt: stamp,
);

final _incoming = SyncBackupProgress(
  wordIndex: 40,
  audioSeconds: null,
  percent: 25,
  updatedAt: DateTime.utc(2026, 12, 3),
);

/// A with-files archive whose one book's ebook entry is [ebook] (Deflate
/// when [deflate]), declared in the manifest with [declaredBytes].
Future<File> _filesArchive(
  File file, {
  required List<int> ebook,
  bool deflate = false,
  int? declaredBytes,
}) async {
  final writer = await BackupZipWriter.create(file);
  await writer.addBytes(
    'library/k1/state.json',
    utf8.encode(jsonEncode({'stateVersion': 1, 'annotations': []})),
  );
  await writer.addBytes('files/k1/book.epub', ebook, deflate: deflate);
  final manifest = {
    'format': 'echoleaf-library-backup',
    'formatVersion': 1,
    'createdAt': '2026-12-12T10:00:00.000Z',
    'app': {'platform': 'linux', 'version': '0.9.0'},
    'contents': 'data+files',
    'settingsIncluded': false,
    'sizes': {'dataBytes': 0, 'filesBytes': 0},
    'books': [
      {
        'key': 'k1',
        'title': 'Bomb',
        'author': 'A',
        'fingerprint': {'wordListSha256': 'a' * 64},
        'ebook': {'extension': 'epub'},
        'hasSync': false,
        'files': {
          'ebook': {
            'path': 'files/k1/book.epub',
            'bytes': declaredBytes ?? ebook.length,
            'sha256': sha256.convert(ebook).toString(),
          },
        },
      },
    ],
  };
  await writer.addBytes('manifest.json', utf8.encode(jsonEncode(manifest)));
  await writer.finish();
  return file;
}

void main() {
  late Directory temp;
  setUp(() => temp = Directory.systemTemp.createTempSync('review_fixes_'));
  tearDown(() => temp.deleteSync(recursive: true));

  group('finding 2: media entries are Stored, sized and never overlap', () {
    test('a Deflate files/* entry refuses the archive', () async {
      final store = backupTestStore(temp);
      addTearDown(store.dispose);
      await store.load();
      final zip = await _filesArchive(
        File('${temp.path}/d.echoleaf-backup'),
        ebook: List<int>.filled(100000, 0),
        deflate: true,
      );
      await expectLater(
        store.previewLibraryRestore(zip),
        throwsA(isA<BackupArchiveRefused>()),
      );
    });

    test('item 2: a files/* size unlike the manifest refuses the whole archive', () async {
      final store = backupTestStore(temp);
      addTearDown(store.dispose);
      await store.load();
      final zip = await _filesArchive(
        File('${temp.path}/s.echoleaf-backup'),
        ebook: List<int>.filled(5000, 7),
        declaredBytes: 10,
      );
      await expectLater(
        store.previewLibraryRestore(zip),
        throwsA(isA<BackupArchiveRefused>()),
      );
      expect(store.books, isEmpty);
    });

    test('two entries sharing data refuse the archive', () async {
      final zip = File('${temp.path}/o.zip');
      final writer = await BackupZipWriter.create(zip);
      await writer.addBytes('manifest.json', utf8.encode('{}'));
      await writer.addBytes('files/a/book.epub', List<int>.filled(64, 1), deflate: false);
      await writer.addBytes('files/b/book.epub', List<int>.filled(64, 1), deflate: false);
      await writer.finish();
      final bytes = Uint8List.fromList(zip.readAsBytesSync());
      // Point the third central record at the second entry's local header.
      final data = ByteData.sublistView(bytes);
      final records = <int>[];
      for (var i = 0; i + 4 <= bytes.length; i++) {
        if (data.getUint32(i, Endian.little) == 0x02014b50) records.add(i);
      }
      final second = data.getUint32(records[1] + 42, Endian.little);
      data.setUint32(records[2] + 42, second, Endian.little);
      zip.writeAsBytesSync(bytes);
      await expectLater(
        BackupZipReader.open(zip),
        throwsA(isA<BackupArchiveRefused>()),
      );
    });
  });

  group('finding 1: a place without a global index is still a place', () {
    test('chapter 7 page 3, no global index, legacy stamp: P2, kept', () {
      final book = _book(segment: 7, page: 3, stamp: DateTime.utc(2026, 12, 1));
      expect(hasNoLocalPlace(book), isFalse);
      final d = decidePlace(
        sameWordList: true,
        incoming: _incoming,
        local: book,
        choice: PlacesChoice.keepMine,
      );
      expect(d.outcome, PlaceOutcome.keptMine);
      expect(d.differs, isTrue);
    });

    test('segment start but on page 2 is not the start', () {
      final book = _book(segment: 0, page: 2, stamp: DateTime.utc(2026, 12, 1));
      expect(hasNoLocalPlace(book), isFalse);
    });

    test('segment and word without a global index resolve through the fallback', () {
      final book = _book(segment: 2, word: 5, stamp: DateTime.utc(2026, 12, 1));
      expect(hasNoLocalPlace(book), isFalse);
    });

    test('the real start still counts as no place', () {
      expect(hasNoLocalPlace(_book()), isTrue);
      expect(hasNoLocalPlace(_book(global: 0, stamp: DateTime.utc(2026))), isTrue);
      expect(hasNoLocalPlace(_book(global: 0, audio: 3, stamp: DateTime.utc(2026))), isFalse);
    });
  });

  group('finding 3: kept values compare effective device values', () {
    test('a new device that later saves every reader key keeps the kept font', () {
      final plan = planSettingsRestore(
        settings: {
          'values': {'reader.font': 'newYork', 'reader.lineSpacing': 1.33},
        },
        prefs: const {},
        kept: KeptSettings(),
      );
      // The person changes only the text size; saveReaderSettings writes
      // every reader key, font and line spacing included, at their values.
      final after = {
        ...plan.writes,
        'inkandecho.reader.size': 22.0,
        'inkandecho.reader.font': 'literata',
        'inkandecho.reader.lineSpacing': 1.5,
      };
      final export = buildSettingsExport(prefs: after, kept: plan.kept);
      final values = export['values'] as Map;
      expect(values['reader.font'], 'newYork');
      expect(values['reader.lineSpacing'], 1.33);

      final changed = buildSettingsExport(
        prefs: {...after, 'inkandecho.reader.font': 'atkinson'},
        kept: plan.kept,
      );
      expect((changed['values'] as Map)['reader.font'], 'atkinson');
    });
  });

  test('finding 14: waiting entries from one backup list in a fixed order', () async {
    final store = PendingBackupStore(Directory('${temp.path}/PendingBackup'));
    for (final (title, hash) in [('Zed', '0' * 64), ('Mid', '9' * 64), ('Alpha', 'f' * 64)]) {
      await store.put(
        entry: PendingBackupEntry(
          receivedAt: DateTime.utc(2026, 12, 12),
          backupCreatedAt: DateTime.utc(2026, 12, 12, 10),
          stage: PendingStage.waitingForEbook,
          title: title,
          fingerprint: BackupFingerprint(wordListSha256: hash),
          placesChoice: PlacesChoice.keepMine,
        ),
        state: const BackupBookState(annotations: SharedAnnotationList([])),
      );
    }
    expect((await store.list()).map((r) => r.entry.title), ['Alpha', 'Mid', 'Zed']);
  });

  test('recheck 3: a crash mid-swap leaves the only copy in .old-*, the sweep puts it back', () async {
    final root = Directory('${temp.path}/PendingBackup');
    final store = PendingBackupStore(root);
    PendingBackupEntry entry(String title, String hash) => PendingBackupEntry(
      receivedAt: DateTime.utc(2026, 12, 12),
      backupCreatedAt: DateTime.utc(2026, 12, 12, 10),
      stage: PendingStage.waitingForEbook,
      title: title,
      fingerprint: BackupFingerprint(wordListSha256: hash),
      placesChoice: PlacesChoice.keepMine,
    );
    const state = BackupBookState(annotations: SharedAnnotationList([]));
    await store.put(entry: entry('Only Copy', 'a' * 64), state: state);
    await store.put(entry: entry('Both Copies', 'b' * 64), state: state);
    // Crash after `target.rename(old)` and before the staging rename.
    Directory('${root.path}/${'a' * 64}').renameSync('${root.path}/.old-1');
    // A finished swap whose old copy was not deleted yet.
    Directory('${root.path}/${'b' * 64}')
        .listSync()
        .whereType<File>()
        .forEach((f) {
          final old = Directory('${root.path}/.old-2')..createSync(recursive: true);
          f.copySync('${old.path}/${f.uri.pathSegments.last}');
        });
    await store.sweepLeftovers();
    expect(
      (await store.list()).map((r) => r.entry.title),
      ['Both Copies', 'Only Copy'],
    );
    expect(Directory('${root.path}/.old-1').existsSync(), isFalse);
    expect(Directory('${root.path}/.old-2').existsSync(), isFalse);
  });

  group('recheck 5: legacy keys decide the effective theme and alignment choice', () {
    test('reader.theme follows the legacy app theme', () {
      expect(deviceEffectiveValue({'inkandecho.theme': 'dark'}, 'reader.theme'), 'dark');
      expect(deviceEffectiveValue({'inkandecho.theme': 'system'}, 'reader.theme'), 'system');
      expect(deviceEffectiveValue(const {}, 'reader.theme'), 'paper');
      expect(
        deviceEffectiveValue({
          'inkandecho.theme': 'dark',
          'inkandecho.reader.theme': 'sage',
        }, 'reader.theme'),
        'sage',
      );
    });

    test('alignment.choice follows the legacy model and performance keys', () {
      expect(
        deviceEffectiveValue({
          'inkandecho.transcriptionModel': 'fast',
          'inkandecho.transcriptionPerformance': 'light',
        }, 'alignment.choice'),
        'lightFast',
      );
      expect(deviceEffectiveValue(const {}, 'alignment.choice'), 'normal');
    });

    test('a kept future theme survives the sheet writing the legacy-derived theme', () {
      final prefs = <String, Object?>{'inkandecho.theme': 'dark'};
      final plan = planSettingsRestore(
        settings: {
          'values': {'reader.theme': 'futureTheme'},
        },
        prefs: prefs,
        kept: KeptSettings(),
      );
      expect(plan.kept.values['reader.theme']!['deviceValueAtRestore'], 'dark');
      final export = buildSettingsExport(
        prefs: {...prefs, 'inkandecho.reader.theme': 'dark'},
        kept: plan.kept,
      );
      expect((export['values'] as Map)['reader.theme'], 'futureTheme');
    });
  });

  test('final 13: a second backup keeps the existing file hash and takes the newer places choice', () async {
    final store = PendingBackupStore(Directory('${temp.path}/PendingBackup'));
    const state = BackupBookState(annotations: SharedAnnotationList([]));
    PendingBackupEntry entry(DateTime created, String? file, PlacesChoice choice) =>
        PendingBackupEntry(
          receivedAt: DateTime.utc(2026, 12, 12),
          backupCreatedAt: created,
          stage: PendingStage.waitingForEbook,
          title: 'Book',
          fingerprint: BackupFingerprint(wordListSha256: 'a' * 64, ebookFileSha256: file),
          placesChoice: choice,
        );
    await store.put(
      entry: entry(DateTime.utc(2026, 12, 5), 'e' * 64, PlacesChoice.useBackup),
      state: state,
    );
    // An older backup arrives later: its choice must not win.
    await store.put(
      entry: entry(DateTime.utc(2026, 12, 1), 'f' * 64, PlacesChoice.keepMine),
      state: state,
    );
    var merged = (await store.list()).single.entry;
    expect(merged.fingerprint.ebookFileSha256, 'e' * 64);
    expect(merged.placesChoice, PlacesChoice.useBackup);
    expect(merged.backupCreatedAt, DateTime.utc(2026, 12, 5));
    // A newer one: its choice wins, the existing file hash stays.
    await store.put(
      entry: entry(DateTime.utc(2026, 12, 9), 'f' * 64, PlacesChoice.keepMine),
      state: state,
    );
    merged = (await store.list()).single.entry;
    expect(merged.fingerprint.ebookFileSha256, 'e' * 64);
    expect(merged.placesChoice, PlacesChoice.keepMine);
    expect(merged.backupCreatedAt, DateTime.utc(2026, 12, 9));
  });

  test('final 7: a waiting folder it cannot read is never replaced', () async {
    final root = Directory('${temp.path}/PendingBackup');
    final hash = 'bc1dce8dad34af1c2461dc3f70ac596d3fb701cb521c4184ed794f0dc7300d3c';
    final folder = Directory('${root.path}/$hash')..createSync(recursive: true);
    final future = File('${folder.path}/pending.json')
      ..writeAsStringSync('{"pendingVersion":2,"stage":"waitingForSomethingNew"}');
    File('${folder.path}/sync.inkecho-sync.json').writeAsStringSync('{"keep":true}');
    final store = backupTestStore(temp);
    addTearDown(store.dispose);
    await store.load();
    final report = await store.restoreLibraryBackup(
      await store.previewLibraryRestore(fixtureFile('data-only.echoleaf-backup')),
      placesChoice: PlacesChoice.keepMine,
    );
    expect(
      report.skipped.map((s) => '${s.title}: ${s.reason}'),
      contains('Fixture: waiting entry from a newer version kept'),
    );
    expect(future.readAsStringSync(), contains('waitingForSomethingNew'));
    expect(File('${folder.path}/sync.inkecho-sync.json').readAsStringSync(), '{"keep":true}');
    expect(report.waiting, 1, reason: 'Fixture Two still waits');
  });

  test('item 6: on an equal backup date the incoming places choice wins', () async {
    final store = PendingBackupStore(Directory('${temp.path}/PendingBackup'));
    const state = BackupBookState(annotations: SharedAnnotationList([]));
    PendingBackupEntry entry(PlacesChoice choice) => PendingBackupEntry(
      receivedAt: DateTime.utc(2026, 12, 12),
      backupCreatedAt: DateTime.utc(2026, 12, 12, 10),
      stage: PendingStage.waitingForEbook,
      title: 'Same File Twice',
      fingerprint: BackupFingerprint(wordListSha256: 'c' * 64),
      placesChoice: choice,
    );
    await store.put(entry: entry(PlacesChoice.keepMine), state: state);
    await store.put(entry: entry(PlacesChoice.useBackup), state: state);
    expect((await store.list()).single.entry.placesChoice, PlacesChoice.useBackup);
  });
}
