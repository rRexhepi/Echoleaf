import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_settings.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/backup_zip_writer.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';

import 'backup_test_support.dart';

// Review item 10: rules no test exercised (the Dart side).

const _fixtureOneSegments = [
  TextSegment(id: 'chapter-1', title: 'Part 1', text: 'Call me Ishmael.'),
  TextSegment(id: 'appendix-\u{1F33F}', title: 'Part 2', text: 'Café déjà vu.'),
];

/// The data-only fixture rewritten: [dropSync] leaves the sync file out
/// while the manifest still says hasSync; [audioSha] replaces the manifest's
/// audio digest.
Future<File> _variant(File out, {bool dropSync = false, String? audioSha}) async {
  final source = await BackupZipReader.open(fixtureFile('data-only.echoleaf-backup'));
  final writer = await BackupZipWriter.create(out);
  for (final entry in source.entries) {
    if (dropSync && entry.name.endsWith('sync.inkecho-sync.json')) continue;
    var bytes = await BackupZipReader.readBytes(source, entry, limit: 1 << 26);
    if (entry.name == 'manifest.json' && audioSha != null) {
      final manifest = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      ((manifest['books'] as List).first as Map)['audio']['sha256'] = audioSha;
      bytes = utf8.encode(jsonEncode(manifest));
    }
    await writer.addBytes(entry.name, bytes);
  }
  await writer.finish();
  return out;
}

void main() {
  late Directory temp;
  late LibraryStore store;
  setUp(() async {
    temp = Directory.systemTemp.createTempSync('backup_rules_');
    store = backupTestStore(temp);
    await store.storage.save(
      StoredBook(
        id: 'local1',
        title: 'Fixture',
        author: 'Test Author',
        segments: _fixtureOneSegments,
        addedAt: DateTime.utc(2026, 12, 1),
      ),
    );
    await store.load();
  });
  tearDown(() {
    store.dispose();
    temp.deleteSync(recursive: true);
  });

  Future<LibraryRestoreReport> restore(File archive) async => store.restoreLibraryBackup(
    await store.previewLibraryRestore(archive),
    placesChoice: PlacesChoice.keepMine,
  );

  test('hasSync with the sync file missing: the book restores, its sync is reported', () async {
    final report = await restore(
      await _variant(File('${temp.path}/a.echoleaf-backup'), dropSync: true),
    );
    expect(report.restored, 1);
    expect(
      report.notes.map((n) => '${n.title}: ${n.reason}'),
      contains('Fixture: its read-along data is missing from the backup'),
    );
    expect(
      (await AnnotationStore.readForBookStrict(store.storage, 'local1')).length,
      4,
    );
    expect(await store.pendingBackupEntries(), hasLength(1), reason: 'only Fixture Two');
  });

  test('hasSync with manifest audio unlike the sync file: sync skipped, the rest restores', () async {
    final report = await restore(
      await _variant(File('${temp.path}/b.echoleaf-backup'), audioSha: 'f' * 64),
    );
    expect(report.restored, 1);
    expect(
      report.notes.map((n) => '${n.title}: ${n.reason}'),
      contains('Fixture: its read-along data does not match its audio'),
    );
    expect(store.bookById('local1')!.currentGlobalWordIndex, 2);
    expect(report.waitingForAudio, 0);
  });

  test('an own-family platform key with a value this build cannot use is kept', () {
    final plan = planSettingsRestore(
      settings: {
        'platform': {
          'flutter': {
            'inkandecho.pageTurnMode': 'spiral',
            'inkandecho.swipeToFlipEnabled': true,
          },
        },
      },
      prefs: const {},
      kept: KeptSettings(),
    );
    expect(plan.writes, {'inkandecho.swipeToFlipEnabled': true});
    expect(plan.kept.platform['flutter'], {'inkandecho.pageTurnMode': 'spiral'});
    final export = buildSettingsExport(prefs: plan.writes, kept: plan.kept);
    expect(
      (export['platform'] as Map)['flutter'],
      {'inkandecho.pageTurnMode': 'spiral', 'inkandecho.swipeToFlipEnabled': true},
    );
  });
}
