import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/library/audiobook_offer.dart';
import 'package:ink_and_echo/library/library_screen.dart';
import 'package:ink_and_echo/library/library_widgets.dart';
import 'package:ink_and_echo/main.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/settings/settings_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/update/update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_file_picker.dart';
import 'support/silent_player.dart';
import 'support/temp_dir.dart';

const _segments = [
  TextSegment(id: 'ch-1', title: 'One', text: 'Call me Ishmael. Some years ago.'),
];

class _Harness {
  final Directory temp;
  final LibraryStore store;
  final AudioCoordinator coordinator;
  final FakeFilePicker picker;
  _Harness(this.temp, this.store, this.coordinator, this.picker);
}

Future<_Harness> _harness(
  WidgetTester tester, {
  List<StoredBook> books = const [],
}) async {
  final temp = Directory.systemTemp.createTempSync('c40_library_');
  final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
  for (final book in books) {
    await tester.runAsync(() => storage.save(book));
  }
  final store = LibraryStore(storage: storage);
  await tester.runAsync(store.load);
  final coordinator = AudioCoordinator(
    store: store,
    player: SilentStubPlayer(),
    chapterLoader: AudiobookChapterLoader(
      storage: storage,
      readEmbedded: (_) async => const [],
    ),
    progressPersistInterval: const Duration(minutes: 5),
    fileExists: (_) => false,
  );
  final picker = FakeFilePicker();
  FilePicker.platform = picker;
  addTearDown(() async {
    coordinator.dispose();
    store.dispose();
    await deleteTempDirBestEffort(temp);
  });
  return _Harness(temp, store, coordinator, picker);
}

Widget _library(_Harness h) => MaterialApp(
  theme: buildTheme(Brightness.light),
  home: LibraryScreen(
    store: h.store,
    audioCoordinator: h.coordinator,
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

StoredBook _book(String id, {String? audioPath}) => StoredBook(
  id: id,
  title: 'Book $id',
  author: 'Author',
  segments: _segments,
  audioPath: audioPath,
  addedAt: DateTime.utc(2026, 12, 1),
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _rightClick(WidgetTester tester, Finder target) async {
  final gesture = await tester.startGesture(
    tester.getCenter(target),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await gesture.up();
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('C7 library half', () {
    testWidgets('an ebook imported alone opens the reader as just imported', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(tester);
      h.picker.next = FilePickerResult([
        PlatformFile(
          name: 'front_matter_sample.epub',
          path: File('test/fixtures/front_matter_sample.epub').absolute.path,
          size: 0,
        ),
      ]);
      await tester.pumpWidget(_library(h));
      await tester.pump();
      await tester.tap(find.text('Import book'));
      for (var i = 0; i < 30 && find.byType(ReaderScreen).evaluate().isEmpty; i++) {
        await _settle(tester);
      }
      final reader = tester.widget<ReaderScreen>(find.byType(ReaderScreen));
      expect(reader.justImportedWithoutAudio, isTrue);
      expect(reader.openAudioPickerOnStart, isFalse);
      expect(reader.onOpenSettings, isNotNull);
    });

    testWidgets('opening a library book is not an import', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(tester, books: [_book('a')]);
      await tester.pumpWidget(_library(h));
      await tester.pump();
      await tester.tap(find.text('Book a').last);
      await _settle(tester);
      final reader = tester.widget<ReaderScreen>(find.byType(ReaderScreen));
      expect(reader.justImportedWithoutAudio, isFalse);
      expect(reader.openAudioPickerOnStart, isFalse);

      // C11: the reader's Settings opens the app's Settings.
      reader.onOpenSettings!();
      await _settle(tester);
      expect(find.byType(SettingsScreen), findsOneWidget);
    });

    testWidgets('Add Audiobook… shows only without audio and opens the reader picker', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(
        tester,
        books: [_book('a'), _book('b', audioPath: '/nowhere/audiobook.m4b')],
      );
      await tester.pumpWidget(_library(h));
      await tester.pump();

      await _rightClick(tester, find.text('Book b').last);
      expect(find.text('Remove from library'), findsOneWidget);
      expect(find.text('Add Audiobook…'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      await _rightClick(tester, find.text('Book a').last);
      final menuTexts = [
        for (final e in find
            .descendant(of: find.byType(PopupMenuItem<Object>, skipOffstage: false), matching: find.byType(Text))
            .evaluate())
          (e.widget as Text).data,
      ];
      expect(find.text('Add Audiobook…'), findsOneWidget);
      expect(menuTexts.isEmpty || menuTexts.first == 'Add Audiobook…', isTrue);
      await tester.tap(find.text('Add Audiobook…'));
      await _settle(tester);
      final reader = tester.widget<ReaderScreen>(find.byType(ReaderScreen));
      expect(reader.book.id, 'a');
      expect(reader.openAudioPickerOnStart, isTrue);
      expect(reader.justImportedWithoutAudio, isFalse);
      expect(h.picker.pickedExtensions, hasLength(1));
      expect(h.picker.pickedExtensions.single, contains('m4b'));
    });

    testWidgets('desktop cards show a ⋯ button that opens the card menu', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(tester, books: [_book('a')]);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(_library(h));
      await tester.pump();
      final button = find.descendant(
        of: find.byType(BookTile),
        matching: find.byKey(const ValueKey<String>('app_context_menu_button')),
      );
      expect(button, findsOneWidget);
      expect(find.bySemanticsLabel('Actions for Book a'), findsOneWidget);
      semantics.dispose();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('Add Audiobook…'), findsOneWidget);
      expect(find.text('Remove from library'), findsOneWidget);
      expect(find.byType(ReaderScreen), findsNothing);
    });

    testWidgets('removing a book forgets its after-import question', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({
        audiobookOfferedPrefKey('a'): true,
        audiobookOfferedPrefKey('b'): true,
      });
      final h = await _harness(tester, books: [_book('a'), _book('b')]);
      await tester.pumpWidget(_library(h));
      await tester.pump();
      await _rightClick(tester, find.text('Book a').last);
      await tester.tap(find.text('Remove from library'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Remove').last);
      await _settle(tester);
      expect(h.store.books.map((b) => b.id), ['b']);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.containsKey(audiobookOfferedPrefKey('a')), isFalse);
      expect(prefs.getBool(audiobookOfferedPrefKey('b')), isTrue);
    });
  });

  testWidgets('C7/C11: the last-book restore is not an import and opens Settings', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'inkandecho.hasCompletedOnboarding': true,
      'inkandecho.lastOpenedBookID': 'a',
    });
    final h = await _harness(tester, books: [_book('a')]);
    final updates = UpdateController(
      schedulePeriodicChecks: false,
      loadAppVersion: () async => null,
    );
    addTearDown(updates.dispose);
    await tester.pumpWidget(
      InkAndEchoApp(
        store: h.store,
        audioCoordinator: h.coordinator,
        updateController: updates,
      ),
    );
    for (var i = 0; i < 20 && find.byType(ReaderScreen).evaluate().isEmpty; i++) {
      await _settle(tester);
    }
    final reader = tester.widget<ReaderScreen>(find.byType(ReaderScreen));
    expect(reader.book.id, 'a');
    expect(reader.justImportedWithoutAudio, isFalse);
    reader.onOpenSettings!();
    await _settle(tester);
    expect(find.byType(SettingsScreen), findsOneWidget);
  });
}
