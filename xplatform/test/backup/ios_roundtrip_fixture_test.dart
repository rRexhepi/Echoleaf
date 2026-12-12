import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/backup/backup_format.dart';
import 'package:ink_and_echo/backup/backup_settings.dart';
import 'package:ink_and_echo/backup/backup_settings_store.dart';
import 'package:ink_and_echo/backup/backup_zip_reader.dart';
import 'package:ink_and_echo/backup/pending_backup_store.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backup_test_support.dart';

// Restores the archive the Swift app wrote (ios-roundtrip.echoleaf-backup,
// cherry-picked from b41) and checks exactly what
// expected-ios-roundtrip.json says.

const _archive = 'ios-roundtrip.echoleaf-backup';
final _demoEpub = File('../App/DemoBook/demo-book.epub');
final _demoAudio = File('../App/DemoBook/demo-book.m4b');

String _sha(List<int> bytes) => sha256.convert(bytes).toString();

void main() {
  final want = fixtureJson('expected-ios-roundtrip.json');
  final wantBook = (want['books'] as List).single as Map<String, dynamic>;
  late Directory temp;
  late LibraryStore store;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('ios_roundtrip_');
    store = backupTestStore(temp);
    await store.load();
  });
  tearDown(() {
    store.dispose();
    temp.deleteSync(recursive: true);
  });

  /// The restored book's notes, place and waiting sync.
  Future<void> expectRestoredData(StoredBook book) async {
    expect(book.title, wantBook['title']);
    expect(book.author, wantBook['author']);
    expect(bookWordListSha256(book.segments), wantBook['wordListSha256']);
    final stored = File('${temp.path}/Books/${book.id}/book.epub');
    expect(_sha(stored.readAsBytesSync()), wantBook['ebookFileSha256']);

    final notes = await AnnotationStore.readForBookStrict(store.storage, book.id);
    expect(notes.length, wantBook['annotations']);
    expect(
      (notes.map((n) => n.kind.name).toList()..sort()),
      wantBook['annotationKinds'],
    );
    final edited = notes.singleWhere((n) => n.kind == AnnotationKind.note);
    final wantEdited = wantBook['editedNote'] as Map<String, dynamic>;
    expect(edited.note, wantEdited['note']);
    expect(edited.updatedAt, parseBackupDate(wantEdited['updatedAt']));
    expect(
      notes.singleWhere((n) => n.kind == AnnotationKind.bookmark).updatedAt,
      isNull,
      reason: 'absent updatedAt stays unknown',
    );

    final place = wantBook['place'] as Map<String, dynamic>;
    expect(book.currentGlobalWordIndex, place['wordIndex']);
    expect(book.progressUpdatedAt, parseBackupDate(place['updatedAt']));

    // The audio is not here: the sync waits for it.
    final waiting = await PendingBackupStore(
      Directory('${temp.path}/PendingBackup'),
    ).read('book-${book.id}');
    expect(waiting, isNotNull);
    expect(waiting!.entry.stage, PendingStage.waitingForAudio);
    expect(_sha(waiting.syncFile!.readAsBytesSync()), wantBook['syncFileSha256']);
  }

  test('the manifest, state and sync file read as expected', () async {
    final preview = await store.previewLibraryRestore(fixtureFile(_archive));
    expect(preview.manifest.platform, want['platform']);
    expect(preview.manifest.contents, want['contents']);
    expect(preview.manifest.settingsIncluded, want['settingsIncluded']);
    expect(preview.manifest.skipped, isEmpty);
    final entry = preview.books.single.entry;
    expect(entry.title, wantBook['title']);
    expect(entry.fingerprint.wordListSha256, wantBook['wordListSha256']);
    expect(entry.fingerprint.ebookFileSha256, wantBook['ebookFileSha256']);
    expect(entry.audio!.sha256, wantBook['audioSha256']);
    expect(entry.hasSync, wantBook['hasSync']);
    expect(preview.books.single.state!.annotations.malformedCount, 0);
    final sync = await BackupZipReader.readBytes(
      preview.directory,
      preview.directory.find(entry.syncPath)!,
      limit: BackupFormat.maxSyncBytes,
    );
    expect(_sha(sync), wantBook['syncFileSha256']);
    // The demo files are the ones the backup names.
    expect(_sha(_demoEpub.readAsBytesSync()), wantBook['ebookFileSha256']);
    expect(_sha(_demoAudio.readAsBytesSync()), wantBook['audioSha256']);
  });

  test('a fresh library: waits for the ebook, the import applies it, the audio attach brings the sync', () async {
    final preview = await store.previewLibraryRestore(fixtureFile(_archive));
    expect(preview.needFiles, 1);
    final report = await store.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.waiting, 1);
    expect(report.skipped, isEmpty);

    final notices = <String>[];
    final sub = store.backupNotices.listen(notices.add);
    final book = (await store.importBook(_demoEpub, originalFileName: 'demo-book.epub'))!;
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(notices, ['Restored from your library backup: ${wantBook['title']}']);
    await expectRestoredData(store.bookById(book.id)!);

    final attached = await store.attachAudio(
      store.bookById(book.id)!,
      _demoAudio,
      originalFileName: 'demo-book.m4b',
    );
    expect(attached.alignmentPath, isNotNull, reason: 'the Swift alignment applies');
    expect(await store.pendingBackupEntries(), isEmpty);
  });

  test('the book already here: it matches by its fingerprints and merges', () async {
    final book = (await store.importBook(_demoEpub, originalFileName: 'demo-book.epub'))!;
    final preview = await store.previewLibraryRestore(fixtureFile(_archive));
    expect(preview.alreadyHere, 1);
    expect(preview.books.single.match!.localId, book.id);
    expect(preview.books.single.match!.sameWordList, isTrue);
    final report = await store.restoreLibraryBackup(
      preview,
      placesChoice: PlacesChoice.keepMine,
    );
    expect(report.restored, 1);
    expect(report.waitingForAudio, 1);
    await expectRestoredData(store.bookById(book.id)!);
  });

  test('settings: every key applies on Flutter, nothing kept', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final preview = await store.previewLibraryRestore(fixtureFile(_archive));
    final settings = await store.readBackupSettings(preview);
    final plan = await restoreBackupSettings(prefs, settings);
    final values = want['settings'] as Map<String, dynamic>;
    expect(plan.appliedKeys.toSet(), values.keys.toSet());
    expect(plan.keptKeys, isEmpty);
    expect(prefs.getString('inkandecho.defaultHighlightColor'), values['annotations.defaultColor']);
    expect(prefs.getString(kReaderCustomColorsPref), values['reader.customColors']);
    expect(prefs.getString(kReaderFontPref), values['reader.font']);
    final kept = KeptSettings.parse(prefs.getString(BackupSettingsKeys.keptSettings));
    expect(kept.isEmpty, isTrue);
    final colors = CustomReaderThemeColors.tryParse(values['reader.customColors'] as String)!;
    final parses = want['customColorsParsesAs'] as Map<String, dynamic>;
    expect(CustomReaderThemeColors.formatRgbHex(colors.page), parses['page']);
    expect(CustomReaderThemeColors.formatRgbHex(colors.text), parses['text']);
    expect(CustomReaderThemeColors.formatRgbHex(colors.accent!), parses['accent']);
    expect(colors.bookmarkTip.name, parses['bookmarkTip']);
    expect(colors.bookmarkColor, isNull, reason: 'accent');
    expect(colors.bookmarkFinish.name, parses['bookmarkFinish']);
    expect(activeReaderSettings.value.font, ReaderFont.atkinson);
  });
}
