// Brief 40 C13, the reader half: the audio bar's Chapters chip always opens
// the rail on Chapters, and "Audiobook duration is not available yet" gets
// Retry, then says where to look.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_service.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';

import 'reader_test_support.dart';
import 'support/fake_reader_player.dart';
import 'support/reader_host.dart';

const _segments = [
  TextSegment(id: 'one', title: 'Chapter 1', text: 'First words here.'),
  TextSegment(id: 'two', title: 'Chapter 2', text: 'Second words here.'),
];

final _alignment = AlignmentMap(
  createdAt: DateTime.utc(2026),
  modelIdentifier: 'base.en',
  words: const [
    WordAnchor(
      segmentId: 'one',
      wordIndex: 0,
      startSeconds: 0,
      endSeconds: 1,
      confidence: 1,
    ),
  ],
  sentences: const [],
);

const _stillMissing =
    'Audiobook duration is still not available. Check the audio file and '
    'the audio output.';

/// Fails every import as if the player had no duration yet.
class _NoDurationStore extends LibraryStore {
  _NoDurationStore({required super.storage});

  final List<String> importedPaths = [];

  @override
  Future<SyncBackupImport> importSyncBackup(
    StoredBook book,
    File source, {
    double? attachedDurationSeconds,
    AnnotationStore? annotationStore,
    BackupPlaceDecider? decidePlace,
    BackupPlaceSnapshot? startSnapshot,
    int? expectedProgressEpoch,
  }) async {
    importedPaths.add(source.path);
    throw const AudioDurationUnavailableException();
  }
}

Future<void> _showChrome(WidgetTester tester) async {
  if (find.byType(ReaderHeader).evaluate().isNotEmpty) return;
  final rect = tester.getRect(find.byType(CurlPageView));
  await tester.tapAt(Offset(rect.center.dx, rect.top + 4));
  await tester.pumpAndSettle();
}

Future<void> _chooseFromOverflow(WidgetTester tester, String item) async {
  await _showChrome(tester);
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(loadReaderTestFonts);

  testWidgets('the Chapters chip opens the rail on Chapters and never closes '
      'it', (tester) async {
    final player = FakeReaderPlayer();
    addTearDown(player.dispose);
    await openHostedReader(
      tester,
      segments: _segments,
      size: const Size(1280, 820),
      platform: TargetPlatform.linux,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      alignment: _alignment,
    );
    await _showChrome(tester);
    ReaderChapterRail rail() =>
        tester.widget<ReaderChapterRail>(find.byType(ReaderChapterRail));
    final chip = find.descendant(
      of: find.byType(ReaderAudioBar),
      matching: find.text('Chapters'),
    );

    // From the collapsed rail on another tab.
    rail().onTabChange(ReaderSidebarTab.notes);
    await tester.pumpAndSettle();
    expect(rail().expanded, isFalse);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(rail().expanded, isTrue);
    expect(rail().tab, ReaderSidebarTab.chapters);

    // Tapping it again keeps the rail open on Chapters.
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(rail().expanded, isTrue);
    expect(rail().tab, ReaderSidebarTab.chapters);

    // The header's Contents button still toggles the rail closed.
    await tester.tap(find.byTooltip('Contents'));
    await tester.pumpAndSettle();
    expect(rail().expanded, isFalse);
  });

  testWidgets('export: Retry, then a second failure says to check the file '
      'and the output', (tester) async {
    final player = FakeReaderPlayer(durationKnown: false);
    addTearDown(player.dispose);
    await openHostedReader(
      tester,
      segments: _segments,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      alignment: _alignment,
    );
    await _chooseFromOverflow(tester, 'Export sync backup');
    expect(
      find.text(
        'Audiobook duration is not available yet. Try again in a moment.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text(_stillMissing), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('import: Retry imports the same file again without a picker', (
    tester,
  ) async {
    final player = FakeReaderPlayer(durationKnown: false);
    addTearDown(player.dispose);
    late _NoDurationStore store;
    var picks = 0;
    await openHostedReader(
      tester,
      segments: _segments,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      alignment: _alignment,
      makeStore: (storage) => store = _NoDurationStore(storage: storage),
      pickFile: ({required dialogTitle, required allowedExtensions}) async {
        picks++;
        return File('/backups/a.inkecho-sync.json');
      },
    );
    await _chooseFromOverflow(tester, 'Import sync backup');
    expect(
      find.text(
        'Audiobook duration is not available yet. Try again in a moment.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text(_stillMissing), findsOneWidget);
    expect(picks, 1);
    expect(store.importedPaths, [
      '/backups/a.inkecho-sync.json',
      '/backups/a.inkecho-sync.json',
    ]);
  });

  testWidgets('export and import count their failures apart', (tester) async {
    final player = FakeReaderPlayer(durationKnown: false);
    addTearDown(player.dispose);
    await openHostedReader(
      tester,
      segments: _segments,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      alignment: _alignment,
      makeStore: (storage) => _NoDurationStore(storage: storage),
      pickFile: ({required dialogTitle, required allowedExtensions}) async =>
          File('/backups/a.inkecho-sync.json'),
    );
    await _chooseFromOverflow(tester, 'Export sync backup');
    await _chooseFromOverflow(tester, 'Import sync backup');
    // The import's first failure, not a second one of the export's.
    expect(
      find.text(
        'Audiobook duration is not available yet. Try again in a moment.',
      ),
      findsOneWidget,
    );
    expect(find.text(_stillMissing), findsNothing);
  });

  test('the store export guard throws the type the reader offers Retry '
      'for', () async {
    final dir = Directory.systemTemp.createTempSync('echoleaf-c13-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = LibraryStore(storage: HostStorage(dir));
    addTearDown(store.dispose);
    final book = StoredBook(
      id: 'c13',
      title: 'C13',
      author: 'Test',
      segments: _segments,
      audioPath: '/books/c13/audiobook.m4a',
      addedAt: DateTime.utc(2026),
    );
    await expectLater(
      store.exportSyncBackup(
        book,
        File('${dir.path}/out.json'),
        appVersion: '0.0.0',
        durationSeconds: 0,
      ),
      throwsA(isA<AudioDurationUnavailableException>()),
    );
  });

  test('every duration guard throws the type the reader offers Retry for', () {
    expect(
      const AudioDurationUnavailableException(),
      isA<FormatException>().having(
        (e) => e.message,
        'message',
        'Audiobook duration is not available yet. Try again in a moment.',
      ),
    );
  });
}
