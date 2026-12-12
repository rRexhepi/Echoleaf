import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/settings/backup_restore_page.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backup_test_support.dart';

Future<void> _until(WidgetTester tester, bool Function() done) async {
  for (var i = 0; i < 2400 && !done(); i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump(const Duration(milliseconds: 25));
  }
  if (!done()) {
    final texts = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data ?? t.textSpan?.toPlainText())
        .join(' | ');
    fail('not reached; on screen: $texts');
  }
}

/// Storage whose app data folder cannot be reached (restore fails early).
class _BrokenStorage extends LibraryStorage {
  _BrokenStorage(Directory root) : super(root: root);

  @override
  Future<Directory> appDataDirectory() async =>
      throw const FileSystemException('Read-only file system', '/x');
}

void main() {
  late Directory temp;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('restore_page_review_');
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => temp.deleteSync(recursive: true));

  Widget page(
    LibraryStore store, {
    required BackupFilePicker picker,
    Future<void> Function(File? picked)? clearPicked,
    BackupSettingsRestorer? restoreSettings,
  }) => MaterialApp(
    theme: buildTheme(Brightness.light),
    home: Scaffold(
      body: SingleChildScrollView(
        child: BackupRestoreFolder(
          store: store,
          picker: picker,
          clearPickedFiles: clearPicked,
          restoreSettings: restoreSettings,
        ),
      ),
    ),
  );

  Future<File> pickFixture({
    required String dialogTitle,
    required List<String> allowedExtensions,
  }) async => fixtureFile('data-only.echoleaf-backup');

  Future<void> restore(WidgetTester tester) async {
    await tester.tap(find.text('Restore from Backup…'));
    await _until(tester, () => find.byKey(const ValueKey('restore_confirm')).evaluate().isNotEmpty);
    await tester.tap(find.byKey(const ValueKey('restore_confirm')));
  }

  testWidgets('finding 4: picked copies are cleared after a restore', (tester) async {
    final store = backupTestStore(temp);
    addTearDown(store.dispose);
    await tester.runAsync(store.load);
    var cleared = 0;
    await tester.pumpWidget(
      page(store, picker: pickFixture, clearPicked: (_) async => cleared++),
    );
    await restore(tester);
    await _until(tester, () => find.text('Restore finished').evaluate().isNotEmpty);
    await tester.tap(find.text('OK'));
    await _until(tester, () => cleared == 1);
  });

  testWidgets('finding 4: running out of space while picking says so', (tester) async {
    final store = backupTestStore(temp);
    addTearDown(store.dispose);
    await tester.runAsync(store.load);
    var cleared = 0;
    await tester.pumpWidget(
      page(
        store,
        picker: ({required dialogTitle, required allowedExtensions}) async =>
            throw const FileSystemException('copy', '/c', OSError('No space', 28)),
        clearPicked: (_) async => cleared++,
      ),
    );
    await tester.tap(find.text('Restore from Backup…'));
    await _until(tester, () => find.textContaining('not enough free space').evaluate().isNotEmpty);
    await tester.tap(find.text('OK'));
    await _until(tester, () => cleared == 1);
  });

  testWidgets('finding 5: a settings failure still shows the end summary', (tester) async {
    final store = backupTestStore(temp);
    addTearDown(store.dispose);
    await tester.runAsync(store.load);
    await tester.pumpWidget(
      page(
        store,
        picker: pickFixture,
        restoreSettings: (prefs, settings, {store}) async =>
            throw StateError('prefs write failed'),
      ),
    );
    await restore(tester);
    await _until(tester, () => find.text('Restore finished').evaluate().isNotEmpty);
    expect(find.textContaining('Settings and themes not restored: they could not be saved here.'), findsOneWidget);
    expect(find.textContaining('2 waiting for their files.'), findsOneWidget);
  });

  testWidgets('finding 5: any restore failure shows Cannot restore', (tester) async {
    final store = LibraryStore(storage: _BrokenStorage(Directory('${temp.path}/Books')));
    addTearDown(store.dispose);
    await tester.runAsync(store.load);
    await tester.pumpWidget(page(store, picker: pickFixture));
    await restore(tester);
    await _until(tester, () => find.text('Cannot restore').evaluate().isNotEmpty);
    expect(find.text('The backup could not be restored.'), findsOneWidget);
  });

  testWidgets('T1: with the switch off, settings.json is not read and the kept store stays', (tester) async {
    const kept = '{"values":{"reader.futureKnob":{"value":1}},"platform":{}}';
    SharedPreferences.setMockInitialValues({
      'inkandecho.backup.keptSettings': kept,
      'inkandecho.reader.font': 'literata',
    });
    final store = backupTestStore(temp);
    addTearDown(store.dispose);
    await tester.runAsync(store.load);
    await tester.pumpWidget(page(store, picker: pickFixture));
    await tester.tap(find.text('Restore from Backup…'));
    await _until(tester, () => find.text('Also restore settings and themes').evaluate().isNotEmpty);
    await tester.tap(find.byType(Switch));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('restore_confirm')));
    await _until(tester, () => find.text('Restore finished').evaluate().isNotEmpty);
    expect(
      find.textContaining('Settings and themes not restored: you chose to leave them out.'),
      findsOneWidget,
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('inkandecho.backup.keptSettings'), kept);
    expect(prefs.getString('inkandecho.reader.font'), 'literata');
    expect(prefs.getString('inkandecho.pageTurnMode'), isNull);
  });

  test('recheck 4: only the picked backup copy in the cache is deleted', () async {
    final cache = Directory('${temp.path}/cache/file_picker')..createSync(recursive: true);
    final picked = File('${cache.path}/My Library.echoleaf-backup')..writeAsStringSync('x');
    final audioPart = File('${cache.path}/part-1.m4b')..writeAsStringSync('y');
    final outside = File('${temp.path}/elsewhere.echoleaf-backup')..writeAsStringSync('z');
    await deletePickedBackupCopy(outside, cache: Directory('${temp.path}/cache'));
    expect(outside.existsSync(), isTrue, reason: 'not a picker copy');
    await deletePickedBackupCopy(picked, cache: Directory('${temp.path}/cache'));
    expect(picked.existsSync(), isFalse);
    expect(audioPart.existsSync(), isTrue, reason: 'another copy in use stays');
  });
}
