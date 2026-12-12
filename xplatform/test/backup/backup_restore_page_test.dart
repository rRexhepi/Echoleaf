import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/backup/backup_settings.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_file_io.dart';
import 'package:ink_and_echo/widgets/app_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'backup_test_support.dart';

/// Runs real async work (files, isolates) until [done] holds.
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

void main() {
  late Directory temp;
  late LibraryStore store;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('backup_page_');
    store = backupTestStore(temp);
    activeReaderSettings.value = const ReaderSettings();
  });
  tearDown(() {
    store.dispose();
    temp.deleteSync(recursive: true);
  });

  Widget settings({required File toRestore, required File savedTo}) => MaterialApp(
    theme: buildTheme(Brightness.light),
    home: SettingsScreen(
      currentTheme: AppThemeChoice.reading,
      onThemeChanged: (_) {},
      pageTurnMode: PageTurnMode.curl,
      defaultHighlightColor: HighlightColor.amber,
      onDefaultHighlightColorChanged: (_) {},
      swipeToFlipEnabled: true,
      onSwipeToFlipChanged: (_) {},
      readAlongMode: ReadAlongMode.sentence,
      onReadAlongModeChanged: (_) {},
      appVersion: '0.9.0',
      modelDownloadedChecker: (_) async => false,
      libraryStore: store,
      mobileFormFactorOverride: false,
      backupPicker: ({required dialogTitle, required allowedExtensions}) async {
        expect(allowedExtensions, ['echoleaf-backup']);
        return toRestore;
      },
      backupExporter: ({
        required context,
        required dialogTitle,
        required fileName,
        required mimeType,
        required allowedExtensions,
        required writeFile,
      }) async {
        expect(fileName, endsWith('.echoleaf-backup'));
        expect(fileName, startsWith('Echoleaf Library '));
        await writeFile(savedTo);
        return AppFileExportOutcome.saved;
      },
    ),
  );

  testWidgets('back up, then restore with the summary, settings and waiting books', (tester) async {
    SharedPreferences.setMockInitialValues({'inkandecho.reader.font': 'atkinson'});
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.runAsync(store.load);
    final saved = File('${temp.path}/saved.echoleaf-backup');
    await tester.pumpWidget(
      settings(toRestore: fixtureFile('data-only.echoleaf-backup'), savedTo: saved),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Backup & Restore'));
    await tester.pumpAndSettle();
    expect(find.text('Back Up Library…'), findsOneWidget);
    expect(find.text('Restore from Backup…'), findsOneWidget);
    await _until(tester, () => find.text('No backup yet.').evaluate().isNotEmpty);

    // Back Up Library…: the choice, then the end summary.
    await tester.tap(find.text('Back Up Library…'));
    await _until(tester, () => find.text('Library data (small)').evaluate().isNotEmpty);
    expect(find.text('Library data plus book and audio files'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('backup_continue')));
    await _until(tester, () => find.text('Backup saved').evaluate().isNotEmpty);
    expect(saved.existsSync(), isTrue);
    expect(find.textContaining('Backed up 0 books.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('backup_message_ok')));
    await _until(tester, () => find.textContaining('Last backup:').evaluate().isNotEmpty);
    await _until(
      tester,
      () => tester.widget<AppListTile>(find.byKey(const ValueKey('restore_library'))).onTap != null,
    );
    await tester.pumpAndSettle();

    // Restore from Backup…: the summary first.
    await tester.tap(find.text('Restore from Backup…'));
    await _until(tester, () => find.text('This backup has 2 books.').evaluate().isNotEmpty);
    expect(find.textContaining('2 need their book files'), findsOneWidget);
    expect(find.text('It includes settings and themes.'), findsOneWidget);
    expect(find.text('Also restore settings and themes'), findsOneWidget);
    expect(find.text('Keep my places here'), findsNothing, reason: 'no place differs');
    await tester.tap(find.byKey(const ValueKey('restore_confirm')));
    await _until(tester, () => find.text('Restore finished').evaluate().isNotEmpty);
    expect(find.textContaining('Restored 0 books.'), findsOneWidget);
    expect(find.textContaining('2 waiting for their files.'), findsOneWidget);
    expect(find.textContaining('Settings and themes restored.'), findsOneWidget);

    // The live settings changed, not only the store.
    expect(activeReaderSettings.value.margins, ReaderMargins.wide);
    expect(activeReaderSettings.value.theme, ReaderTheme.custom);
    expect(activeReaderSettings.value.customColors.bookmarkTip.name, 'leaf');
    expect(activePageTurnMode.value, PageTurnMode.slide);
    expect(activeDefaultHighlightColor.value, HighlightColor.sage);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getDouble('inkandecho.reader.size'), 20);
    expect(
      prefs.getString('inkandecho.reader.customColors'),
      'F4EFE6:1F1A14:B05A2A/leaf/accent/gilt/futurefield',
    );
    final kept = KeptSettings.parse(prefs.getString(BackupSettingsKeys.keptSettings));
    expect(kept.values['reader.font'], {'value': 'newYork', 'deviceValueAtRestore': 'atkinson'});

    await tester.tap(find.byKey(const ValueKey('backup_message_ok')));
    await _until(
      tester,
      () => find.text('WAITING FOR THEIR FILES: 2 BOOKS').evaluate().isNotEmpty,
    );
    expect(find.text('Fixture'), findsOneWidget);
    expect(find.text('Fixture Two'), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Forget').first);
    await _until(tester, () => find.text('Forget Fixture?').evaluate().isNotEmpty);
    await tester.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('Forget')),
    );
    await _until(
      tester,
      () => find.text('WAITING FOR THEIR FILES: 1 BOOK').evaluate().isNotEmpty,
    );
  });

  testWidgets('a refused file says why and restores nothing', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(store.load);
    await tester.pumpWidget(
      settings(
        toRestore: fixtureFile('newer-format.echoleaf-backup'),
        savedTo: File('${temp.path}/unused'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Backup & Restore'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore from Backup…'));
    await _until(tester, () => find.text('Cannot restore').evaluate().isNotEmpty);
    expect(
      find.text('This backup was made by a newer Echoleaf. Update the app to restore it.'),
      findsOneWidget,
    );
    expect(store.books, isEmpty);
  });
}
