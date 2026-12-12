import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/transcript_cache.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_duration.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/library/audiobook_offer.dart';
import 'package:ink_and_echo/library/book_removal_backup.dart';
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
import 'package:ink_and_echo/widgets/app_dialog.dart';
import 'package:ink_and_echo/widgets/app_file_io.dart';
import 'package:share_plus/share_plus.dart' show ShareResultStatus;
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

/// A store whose [busyBookId] has a running alignment.
class _BusyStore extends LibraryStore {
  _BusyStore({required super.storage, required this.busyBookId});
  final String busyBookId;
  final AlignmentJob job = AlignmentJob('busy');

  @override
  AlignmentJob? alignmentJobFor(String bookId) =>
      bookId == busyBookId ? job : null;
}

Future<double?> _noDuration(String _) async => null;

Future<_Harness> _harness(
  WidgetTester tester, {
  List<StoredBook> books = const [],
  bool withSyncService = false,
  double probedSeconds = 3.5,
  AudioDurationReader ffprobe = _noDuration,
  AudioDurationReader player = _noDuration,
  String? busyBookId,
}) async {
  final temp = Directory.systemTemp.createTempSync('c40_library_');
  final storage = LibraryStorage(root: Directory('${temp.path}/Books'));
  for (final book in books) {
    await tester.runAsync(() => storage.save(book));
  }
  final store = withSyncService
      ? LibraryStore(
          alignment: AlignmentService(
            storage: storage,
            transcriptCache: TranscriptCache(
              directory: Directory('${temp.path}/transcript_cache'),
            ),
            transcriberFactory: () =>
                throw StateError('Whisper must not be opened'),
          ),
          audioProbe: (_, {fileName}) async =>
              AudioProbeResult.playable(durationSeconds: probedSeconds),
          ffprobeDuration: ffprobe,
          playerDuration: player,
        )
      : busyBookId != null
      ? _BusyStore(storage: storage, busyBookId: busyBookId)
      : LibraryStore(storage: storage);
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

Widget _library(_Harness h, {AppFileExporter? exporter}) => MaterialApp(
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
    exportFileOverride: exporter,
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

    testWidgets(
      'desktop card ⋯ button exposes SemanticsAction.tap and activates via assistive tech',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(1100, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final h = await _harness(tester, books: [_book('a')]);
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(_library(h));
          await tester.pump();
          final node = tester.getSemantics(
            find.bySemanticsLabel('Actions for Book a'),
          );
          expect(
            node.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
            reason: 'assistive tech needs SemanticsAction.tap on the ⋯ button',
          );
          tester.semantics.tap(
            find.semantics.byLabel('Actions for Book a'),
          );
          await tester.pumpAndSettle();
          expect(find.text('Add Audiobook…'), findsOneWidget);
          expect(find.text('Remove from library'), findsOneWidget);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets('Add Audiobook… is hidden while an alignment is running', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(
        tester,
        books: [_book('a'), _book('b')],
        busyBookId: 'a',
      );
      // The running job's badge spins, so pump frames instead of settling.
      Future<void> frames() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      Future<void> rightClick(String title) async {
        final gesture = await tester.startGesture(
          tester.getCenter(find.text(title).last),
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryMouseButton,
        );
        await gesture.up();
        await frames();
      }

      await tester.pumpWidget(_library(h));
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('library_alignment_badge_a')),
        findsOneWidget,
      );
      await rightClick('Book a');
      expect(find.text('Remove from library'), findsOneWidget);
      expect(find.text('Add Audiobook…'), findsNothing);
      await tester.tapAt(const Offset(5, 5));
      await frames();
      await rightClick('Book b');
      expect(find.text('Add Audiobook…'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await frames();
      await tester.pumpWidget(const SizedBox.shrink());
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


  group('C10 export before removing', () {
    final appleFixture = File(
      '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress.inkecho-sync.json',
    );
    const fixtureSegments = [
      TextSegment(id: 'chapter-1', text: 'Call me Ishmael.'),
      TextSegment(id: 'appendix-🌿', text: 'Café déjà vu.'),
    ];

    Future<StoredBook> syncedBook(_Harness h, String id) async {
      final dir = await h.store.storage.bookDir(id);
      final audio = await File('${dir.path}/audiobook.m4b')
          .writeAsString('fixture audio');
      final book = StoredBook(
        id: id,
        title: 'Book $id',
        author: 'Author',
        segments: fixtureSegments,
        audioPath: audio.path,
        addedAt: DateTime.utc(2026, 12, 1),
      );
      await h.store.storage.save(book);
      await h.store.load();
      final restored = await h.store.importSyncBackup(
        h.store.latestBook(book),
        appleFixture,
      );
      expect(restored.book.alignmentPath, isNotNull);
      return restored.book;
    }

    Future<void> addNote(
      _Harness h,
      StoredBook book, {
      String segmentId = 'ch-1',
    }) async {
      final annotations = AnnotationStore(storage: h.store.storage, book: book);
      await annotations.load();
      await annotations.add(
        Annotation(
          id: 'n1',
          segmentId: segmentId,
          paragraphIndex: 0,
          kind: AnnotationKind.note,
          note: 'Remember this',
          quote: 'Call me Ishmael.',
          createdAt: DateTime.utc(2026, 12, 2),
        ),
      );
      await annotations.flushPendingWrites();
    }

    Future<void> openRemove(WidgetTester tester, String title) async {
      await _rightClick(tester, find.text(title).last);
      await tester.tap(find.text('Remove from library'));
      for (var i = 0; i < 10 && find.byType(AlertDialog).evaluate().isEmpty; i++) {
        await _settle(tester);
      }
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
    }

    final alternate = find.byKey(const ValueKey<String>('app_confirm_alternate'));

    testWidgets('no sync and no annotations: Remove and Cancel only', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(tester, books: [_book('a')]);
      await tester.pumpWidget(_library(h));
      await tester.pump();
      await openRemove(tester, 'Book a');
      expect(alternate, findsNothing);
      expect(find.text('Export Backup First'), findsNothing);
      expect(find.text('Export Annotations First'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Remove').last);
      await _settle(tester);
      expect(h.store.books, isEmpty);
    });

    testWidgets('annotations without a sync: Export Annotations First, then ask again', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(tester, books: [_book('a')]);
      await tester.runAsync(() => addNote(h, h.store.books.single));
      final saved = File('${h.temp.path}/notes-export.json');
      h.picker.saveTo = saved.path;
      await tester.pumpWidget(_library(h));
      await tester.pump();

      await openRemove(tester, 'Book a');
      expect(find.text('Export Backup First'), findsNothing);
      expect(find.text('Export Annotations First'), findsOneWidget);
      await tester.tap(alternate);
      for (var i = 0; i < 20 && !saved.existsSync(); i++) {
        await _settle(tester);
      }
      await tester.pumpAndSettle();
      final json = jsonDecode(saved.readAsStringSync()) as Map<String, dynamic>;
      expect(jsonEncode(json), contains('Remember this'));

      // Asked again, without the extra button.
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Remove “Book a” from your library?'), findsOneWidget);
      expect(find.text('Export saved.'), findsOneWidget);
      expect(alternate, findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Remove').last);
      await _settle(tester);
      expect(h.store.books, isEmpty);
    });

    testWidgets(
      'missing alignment or audio file on disk falls back to annotations or none',
      (tester) async {
        final h = await _harness(tester, withSyncService: true);
        final bookWithNote = (await tester.runAsync(() => syncedBook(h, 'a')))!;
        await tester.runAsync(
          () => addNote(h, bookWithNote, segmentId: 'chapter-1'),
        );
        final bookWithoutNote = (await tester.runAsync(() => syncedBook(h, 'b')))!;

        // Delete alignment.json for 'a' (still has a note -> annotations).
        await tester.runAsync(
          () => File(bookWithNote.alignmentPath!).delete(),
        );
        expect(
          await tester.runAsync(() => removalBackupFor(h.store, bookWithNote)),
          RemovalBackup.annotations,
        );

        // Delete audiobook for 'b' (no annotations -> null).
        await tester.runAsync(
          () => File(bookWithoutNote.audioPath!).delete(),
        );
        expect(
          await tester.runAsync(
            () => removalBackupFor(h.store, bookWithoutNote),
          ),
          isNull,
        );
      },
    );

    testWidgets('a synced book offers Export Backup First; the export imports back', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(tester, withSyncService: true);
      final book = (await tester.runAsync(() => syncedBook(h, 'a')))!;
      await tester.runAsync(() => addNote(h, book, segmentId: 'chapter-1'));
      final saved = File('${h.temp.path}/backup-export.inkecho-sync.json');
      h.picker.saveTo = saved.path;
      await tester.pumpWidget(_library(h));
      await tester.pump();

      await openRemove(tester, 'Book a');
      expect(find.text('Export Annotations First'), findsNothing);
      expect(find.text('Export Backup First'), findsOneWidget);
      await tester.tap(alternate);
      for (var i = 0; i < 40 && find.text('Export saved.').evaluate().isEmpty; i++) {
        await _settle(tester);
      }
      await tester.pumpAndSettle();
      expect(saved.existsSync(), isTrue);
      final json = jsonDecode(saved.readAsStringSync()) as Map<String, dynamic>;
      expect((json['audio'] as Map<String, dynamic>)['durationSeconds'], 3.5);

      // Asked again; Cancel keeps the book.
      expect(find.text('Remove “Book a” from your library?'), findsOneWidget);
      expect(find.text('Export saved.'), findsOneWidget);
      expect(alternate, findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();
      expect(h.store.books.map((b) => b.id), ['a']);

      // Round trip: the existing import takes the library export into a
      // fresh copy of the same book and audio.
      final restored = (await tester.runAsync(() async {
        final dir = await h.store.storage.bookDir('b');
        final audio = await File('${dir.path}/audiobook.m4b')
            .writeAsString('fixture audio');
        final copy = StoredBook(
          id: 'b',
          title: 'Book b',
          author: 'Author',
          segments: fixtureSegments,
          audioPath: audio.path,
          addedAt: DateTime.utc(2026, 12, 3),
        );
        await h.store.storage.save(copy);
        await h.store.load();
        return h.store.importSyncBackup(
          h.store.latestBook(copy),
          saved,
          attachedDurationSeconds: 3.5,
        );
      }))!;
      expect(restored.map.words, isNotEmpty);
      expect(restored.book.alignmentPath, isNotNull);
      expect(restored.annotationSummary, isNotNull);
      final carried = (await tester.runAsync(
        () => AnnotationStore.readForBookBestEffort(h.store.storage, 'b'),
      ))!;
      expect(carried.map((a) => a.note), contains('Remember this'));
    });

    testWidgets('when nothing can read the duration the export writes 0 and imports back', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final h = await _harness(tester, withSyncService: true, probedSeconds: 0);
      await tester.runAsync(() => syncedBook(h, 'a'));
      final saved = File('${h.temp.path}/backup.inkecho-sync.json');
      h.picker.saveTo = saved.path;
      await tester.pumpWidget(_library(h));
      await tester.pump();
      await openRemove(tester, 'Book a');
      await tester.tap(alternate);
      for (var i = 0; i < 40 && find.text('Export saved.').evaluate().isEmpty; i++) {
        await _settle(tester);
      }
      expect(find.text('Export saved.'), findsOneWidget);
      final json = jsonDecode(saved.readAsStringSync()) as Map<String, dynamic>;
      expect((json['audio'] as Map<String, dynamic>)['durationSeconds'], 0);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
      await tester.pumpAndSettle();

      // The same audio file in a fresh copy accepts it, even with a measured
      // duration on this side.
      final restored = (await tester.runAsync(() async {
        final dir = await h.store.storage.bookDir('b');
        final audio = await File('${dir.path}/audiobook.m4b')
            .writeAsString('fixture audio');
        final copy = StoredBook(
          id: 'b',
          title: 'Book b',
          author: 'Author',
          segments: fixtureSegments,
          audioPath: audio.path,
          addedAt: DateTime.utc(2026, 12, 3),
        );
        await h.store.storage.save(copy);
        await h.store.load();
        return h.store.importSyncBackup(
          h.store.latestBook(copy),
          saved,
          attachedDurationSeconds: 3.5,
        );
      }))!;
      expect(restored.map.words, isNotEmpty);
      expect(restored.book.alignmentPath, isNotNull);
    });

    testWidgets('the reader export still refuses an unknown duration', (
      tester,
    ) async {
      final h = await _harness(tester, withSyncService: true);
      final book = (await tester.runAsync(() => syncedBook(h, 'a')))!;
      final out = File('${h.temp.path}/reader.inkecho-sync.json');
      final error = await tester.runAsync(() async {
        try {
          // What the reader calls: no allowUnknownDuration.
          await h.store.exportSyncBackup(
            book,
            out,
            appVersion: '0.2.5',
            durationSeconds: 0,
          );
          return null;
        } on FormatException catch (e) {
          return e;
        }
      });
      expect(error?.message, contains('Audiobook duration is not available'));
      expect(out.existsSync(), isFalse);
    });

    AppFileExporter shareSheet(AppFileExportOutcome outcome, List<String> titles) =>
        ({
          required context,
          required dialogTitle,
          required fileName,
          required mimeType,
          required allowedExtensions,
          required writeFile,
        }) async {
          titles.add(dialogTitle);
          return outcome;
        };

    for (final (outcome, message) in const [
      (AppFileExportOutcome.shared, 'Export saved.'),
      (
        AppFileExportOutcome.sharedUnconfirmed,
        'Make sure the export was saved before you remove the book.',
      ),
      (AppFileExportOutcome.cancelled, null),
    ]) {
      testWidgets('a share sheet that reports ${outcome.name} ${message == null ? 'keeps the book without asking again' : 'asks again with "$message"'}', (
        tester,
      ) async {
        await tester.binding.setSurfaceSize(const Size(1100, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final h = await _harness(tester, books: [_book('a')]);
        await tester.runAsync(() => addNote(h, h.store.books.single));
        final titles = <String>[];
        await tester.pumpWidget(
          _library(h, exporter: shareSheet(outcome, titles)),
        );
        await tester.pump();
        await openRemove(tester, 'Book a');
        await tester.tap(alternate);
        await _settle(tester);
        await tester.pumpAndSettle();
        expect(titles, ['Export annotations']);
        if (message == null) {
          expect(find.byType(AlertDialog), findsNothing);
          expect(find.byType(SnackBar), findsNothing);
        } else {
          expect(find.text('Remove “Book a” from your library?'), findsOneWidget);
          expect(find.text(message), findsOneWidget);
          if (outcome == AppFileExportOutcome.sharedUnconfirmed) {
            expect(find.text('Export saved.'), findsNothing);
          }
          expect(alternate, findsNothing);
          await tester.tap(find.widgetWithText(TextButton, 'Remove').last);
          await _settle(tester);
        }
        expect(h.store.books.map((b) => b.id), message == null ? ['a'] : isEmpty);
      });
    }

    test('share results map to export outcomes', () {
      expect(
        exportOutcomeForShare(ShareResultStatus.success),
        AppFileExportOutcome.shared,
      );
      expect(
        exportOutcomeForShare(ShareResultStatus.dismissed),
        AppFileExportOutcome.cancelled,
      );
      expect(
        exportOutcomeForShare(ShareResultStatus.unavailable),
        AppFileExportOutcome.sharedUnconfirmed,
      );
    });
  });

  group('C10 audiobook duration for a library export', () {
    final appleFixture = File(
      '../InkAndEchoCore/Tests/InkAndEchoCoreTests/Resources/sync-backup-progress.inkecho-sync.json',
    );
    const fixtureSegments = [
      TextSegment(id: 'chapter-1', text: 'Call me Ishmael.'),
      TextSegment(id: 'appendix-🌿', text: 'Café déjà vu.'),
    ];
    late Directory temp;
    late LibraryStorage storage;
    final calls = <String>[];

    setUp(() {
      temp = Directory.systemTemp.createTempSync('c40_duration_');
      storage = LibraryStorage(root: Directory('${temp.path}/Books'));
      calls.clear();
    });
    tearDown(() => deleteTempDirBestEffort(temp));

    LibraryStore storeWith({
      double? probe,
      Future<double?> Function()? ffprobe,
      Future<double?> Function()? player,
    }) => LibraryStore(
      alignment: AlignmentService(
        storage: storage,
        transcriptCache: TranscriptCache(
          directory: Directory('${temp.path}/transcript_cache'),
        ),
        transcriberFactory: () => throw StateError('no whisper'),
      ),
      audioProbe: (_, {fileName}) async {
        calls.add('probe');
        return AudioProbeResult.playable(durationSeconds: probe);
      },
      ffprobeDuration: (_) {
        calls.add('ffprobe');
        return ffprobe == null ? Future.value(null) : ffprobe();
      },
      playerDuration: (_) {
        calls.add('player');
        return player == null ? Future.value(null) : player();
      },
    );

    Future<StoredBook> addBook(LibraryStore store, {bool synced = true}) async {
      final dir = await storage.bookDir('a');
      final audio = await File('${dir.path}/audiobook.m4b')
          .writeAsString('fixture audio');
      final book = StoredBook(
        id: 'a',
        title: 'Book a',
        author: 'Author',
        segments: fixtureSegments,
        audioPath: audio.path,
        addedAt: DateTime.utc(2026, 12, 1),
      );
      await storage.save(book);
      await store.load();
      if (!synced) return store.latestBook(book);
      return (await store.importSyncBackup(store.latestBook(book), appleFixture))
          .book;
    }

    test('the attach probe comes first', () async {
      final store = storeWith(probe: 3.5, ffprobe: () async => 9);
      addTearDown(store.dispose);
      final book = await addBook(store);
      calls.clear();
      expect(await store.audioDurationSecondsForExport(book), 3.5);
      expect(calls, ['probe']);
    });

    test('then ffprobe, even when the probe threw', () async {
      final store = LibraryStore(
        storage: storage,
        audioProbe: (_, {fileName}) => throw const FileSystemException('x'),
        ffprobeDuration: (_) async => 4.25,
        playerDuration: (_) async => fail('player not needed'),
      );
      addTearDown(store.dispose);
      final book = await addBook(store, synced: false);
      expect(await store.audioDurationSecondsForExport(book), 4.25);
    });

    test('then the bundled player when ffprobe is missing', () async {
      final store = storeWith(
        ffprobe: () => throw const ProcessException('ffprobe', [], 'missing', 2),
        player: () async => 5.5,
      );
      addTearDown(store.dispose);
      final book = await addBook(store);
      calls.clear();
      expect(await store.audioDurationSecondsForExport(book), 5.5);
      expect(calls, ['probe', 'ffprobe', 'player']);
    });

    test('then 0, the format’s unknown, rather than the sync’s last word', () async {
      final store = storeWith(player: () async => 0);
      addTearDown(store.dispose);
      final book = await addBook(store);
      calls.clear();
      expect(await store.audioDurationSecondsForExport(book), 0);
      expect(calls, ['probe', 'ffprobe', 'player']);
    });

    test('without a sync it fails before guessing', () async {
      final store = storeWith();
      addTearDown(store.dispose);
      final book = await addBook(store, synced: false);
      await expectLater(
        store.audioDurationSecondsForExport(book),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('Sync this book'),
          ),
        ),
      );
    });

    test('a missing audio file says so', () async {
      final store = storeWith(probe: 3.5);
      addTearDown(store.dispose);
      final book = await addBook(store, synced: false);
      await File(book.audioPath!).delete();
      await expectLater(
        store.audioDurationSecondsForExport(book),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('audiobook file is missing'),
          ),
        ),
      );
      expect(calls, isEmpty);
    });
  });

  group('C10 three-button sheet on mobile', () {
    Future<AppConfirmChoice?> Function() openSheet(
      WidgetTester tester, {
      String? alternate,
    }) {
      AppConfirmChoice? result;
      return () async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async {
                    result = await showAppConfirmChoiceDialog(
                      context: context,
                      title: 'Remove “Book a”?',
                      message: 'Removes it.',
                      confirmLabel: 'Remove',
                      alternateLabel: alternate,
                      destructive: true,
                      mobileOverride: true,
                    );
                  },
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        return result;
      };
    }

    final alternateButton = find.byKey(
      const ValueKey<String>('app_confirm_alternate'),
    );

    testWidgets('the alternate is a full-width row above Cancel and Remove', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await openSheet(tester, alternate: 'Export Backup First')();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(BottomSheet), findsOneWidget);
      final alt = tester.getRect(alternateButton);
      final cancel = tester.getRect(find.widgetWithText(TextButton, 'Cancel'));
      final remove = tester.getRect(find.widgetWithText(TextButton, 'Remove'));
      expect(alt.bottom, lessThanOrEqualTo(cancel.top));
      expect(alt.left, closeTo(cancel.left, 0.5));
      expect(alt.right, closeTo(remove.right, 0.5));
      expect(find.text('Export Backup First'), findsOneWidget);
    });

    testWidgets('each button returns its choice', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      for (final (label, choice) in [
        ('Export Backup First', AppConfirmChoice.alternate),
        ('Cancel', AppConfirmChoice.cancel),
        ('Remove', AppConfirmChoice.confirm),
      ]) {
        AppConfirmChoice? got;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async => got = await showAppConfirmChoiceDialog(
                    context: context,
                    title: 'Remove “Book a”?',
                    message: 'Removes it.',
                    confirmLabel: 'Remove',
                    alternateLabel: 'Export Backup First',
                    mobileOverride: true,
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(TextButton, label));
        await tester.pumpAndSettle();
        expect(got, choice, reason: label);
      }
    });

    testWidgets('without an alternate the sheet keeps two buttons', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await openSheet(tester)();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(alternateButton, findsNothing);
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
