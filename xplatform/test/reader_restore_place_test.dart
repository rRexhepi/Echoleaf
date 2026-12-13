// Brief 40 C9: Import Sync Backup puts you back in your place, by the shared
// rule `.claude/brief40/shared/restore-place.md` (rev 4). Row numbers are the
// rule's section 8 test cases.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/alignment/sync_backup.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/formats/audio_format_probe.dart';
import 'package:ink_and_echo/persistence/reading_progress.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_test_support.dart';
import 'support/fake_reader_player.dart';
import 'support/reader_host.dart';
import 'support/restore_fixture.dart';

final _commitTime = DateTime.utc(2026, 12, 11, 9, 30, 0, 250);

class _Restore {
  _Restore(this.hosted, this.service, this.player);

  final HostedReader hosted;
  final RestoreAlignmentService service;
  final FakeReaderPlayer player;

  LibraryStore get store => hosted.store;
  StoredBook get saved => store.latestBook(hosted.book);
}

/// Opens Book A (or [segments]) at the saved place [place] sets, with its
/// audiobook loaded at [playerAt].
Future<_Restore> _open(
  WidgetTester tester, {
  List<TextSegment>? segments,
  List<Annotation> initialAnnotations = const [],
  Size? size,
  StoredBook Function(StoredBook book)? place,
  int? wordsPerPage = 250,
  Duration playerAt = Duration.zero,
  bool playing = false,
  bool scroll = false,
  bool spread = false,
}) async {
  late RestoreAlignmentService service;
  final player = FakeReaderPlayer(duration: const Duration(hours: 11));
  addTearDown(player.dispose);
  final hosted = await openHostedReader(
    tester,
    segments: segments ?? restoreBookA(),
    initialAnnotations: initialAnnotations,
    size: size ?? (spread ? const Size(2000, 1400) : const Size(1000, 1600)),
    settings: ReaderSettings(
      twoPages: spread ? ReaderTwoPagesMode.always : ReaderTwoPagesMode.never,
      scroll: scroll,
      size: 14,
    ),
    platform: TargetPlatform.linux,
    wordsPerPage: scroll ? null : wordsPerPage,
    player: player,
    audioPath: '/books/host/audiobook.m4a',
    storeHoldsBook: true,
    editBook: place,
    makeStore: (storage) => LibraryStore(
      storage: storage,
      alignment: service = RestoreAlignmentService(
        storage: storage,
        directory: (storage as HostStorage).directory,
      ),
      audioProbe: (_, {fileName}) async =>
          const AudioProbeResult.playable(durationSeconds: 3600),
      isAndroidOverride: false,
      clock: () => _commitTime,
    ),
    pickFile: ({required dialogTitle, required allowedExtensions}) async =>
        File('/backups/a.inkecho-sync.json'),
  );
  if (playerAt != Duration.zero) player.setPosition(playerAt);
  if (playing) await player.play();
  await tester.pumpAndSettle();
  return _Restore(hosted, service, player);
}

StoredBook Function(StoredBook) _at(
  int segment,
  int word, {
  int page = 0,
  double? audio,
  DateTime? stamp,
}) => (book) => book.copyWith(
  currentSegmentIndex: segment,
  currentPageInChapter: page,
  currentWordIndex: word,
  currentAudioSeconds: audio,
  progressUpdatedAt: stamp,
);

Future<void> _import(WidgetTester tester, _Restore restore) async {
  if (find.byType(ReaderHeader).evaluate().isEmpty) {
    final rect = tester.getRect(find.byType(CurlPageView));
    await tester.tapAt(Offset(rect.center.dx, rect.top + rect.height * 0.45));
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byTooltip('More options'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Import sync backup'));
  await tester.pumpAndSettle();
}

Finder _notice(String text) => find.text(text);
final _question = find.byKey(const ValueKey('reader_backup_place_question'));

void main() {
  setUpAll(loadReaderTestFonts);
  group('paged', _pagedRowTests);
  group('the question', _questionTests);
  group('live geometry and the follow hold', _geometryTests);
  group('the store', _storeTests);
  setUp(
    () => SharedPreferences.setMockInitialValues({
      kReaderControlsHintShownPref: true,
    }),
  );

  testWidgets('row 1: the walkthrough regression takes the backup place', (
    tester,
  ) async {
    final restore = await _open(
      tester,
      place: (book) => book.copyWith(
        currentGlobalWordIndex: 6,
        progressUpdatedAt: DateTime.utc(2026, 12, 8, 10, 1),
      ),
    );
    restore.service.progress = backupAt(
      1500,
      audio: 140,
      stamp: DateTime.utc(2026, 12, 7, 21, 30),
    );
    await _import(tester, restore);
    expect(
      _notice('Sync backup restored.\nRestored your place: Chapter One, 15%.'),
      findsOneWidget,
    );
    expect(restore.saved.currentGlobalWordIndex, 1500);
    expect(restore.saved.currentSegmentIndex, 1);
    expect(restore.saved.currentWordIndex, 1500);
    expect(restore.saved.currentAudioSeconds, 140);
    expect(restore.saved.progressUpdatedAt, _commitTime);
    expect(restore.player.seeks.last, 140);
  });
}

typedef _Row = ({
  String row,
  List<TextSegment> Function()? book,
  StoredBook Function(StoredBook)? place,
  Duration playerAt,
  int wordsPerPage,
  SyncBackupProgress progress,
  String notice,
  String? question,
  int afterWord,
  double? afterAudio,
});

_Row _row(
  String row, {
  List<TextSegment> Function()? book,
  StoredBook Function(StoredBook)? place,
  Duration playerAt = Duration.zero,
  int wordsPerPage = 250,
  required SyncBackupProgress progress,
  required String notice,
  String? question,
  required int afterWord,
  double? afterAudio,
}) => (
  row: row,
  book: book,
  place: place,
  playerAt: playerAt,
  wordsPerPage: wordsPerPage,
  progress: progress,
  notice: notice,
  question: question,
  afterWord: afterWord,
  afterAudio: afterAudio,
);

const _restored = 'Sync backup restored.';

final _pagedRows = <_Row>[
  _row(
    '2: nothing saved, first page',
    progress: backupAt(4200, audio: 5400),
    notice: '$_restored\nRestored your place: Chapter Two, 42%.',
    afterWord: 4200,
    afterAudio: 5400,
  ),
  _row(
    '4: local audio saved at exactly 0.0',
    place: _at(0, 0, audio: 0.0),
    progress: backupAt(4200, audio: 5400),
    notice: '$_restored\nRestored your place: Chapter Two, 42%.',
    afterWord: 4200,
    afterAudio: 5400,
  ),
  _row(
    '5: local audio 0.5 s',
    place: _at(0, 0, audio: 0.5),
    playerAt: const Duration(milliseconds: 500),
    progress: backupAt(4200, audio: 5400),
    notice: _restored,
    question: 'This backup was at Chapter Two, 42%. You are at 0% here.',
    afterWord: 0,
    afterAudio: 0.5,
  ),
  _row(
    '6: loaded player at 30 s, nothing saved',
    playerAt: const Duration(seconds: 30),
    progress: backupAt(4200, audio: 5400),
    notice: _restored,
    question: 'This backup was at Chapter Two, 42%. You are at 0% here.',
    afterWord: 0,
  ),
  _row(
    '7: turned to the second page',
    place: _at(1, 250, page: 1),
    progress: backupAt(4200),
    notice: _restored,
    question: 'This backup was at Chapter Two, 42%. You are at 2% here.',
    afterWord: 250,
  ),
  _row(
    '11: backup at the start, local at the start',
    progress: backupAt(0),
    notice: '$_restored\nRestored your place: Chapter One, 0%.',
    afterWord: 0,
  ),
  _row(
    '12: backup at the start with audio',
    progress: backupAt(0, audio: 12),
    notice: '$_restored\nRestored your place: Chapter One, 0%.',
    afterWord: 0,
    afterAudio: 12,
  ),
  _row(
    '13: backup at the start, local further on',
    place: _at(3, 1000, page: 4, audio: 9000),
    playerAt: const Duration(seconds: 9000),
    progress: backupAt(0),
    notice: _restored,
    question: 'This backup was at Chapter One, 0%. You are at 70% here.',
    afterWord: 7000,
    afterAudio: 9000,
  ),
  _row(
    '15: backup word on the page showing here',
    place: _at(2, 1000, page: 4),
    progress: backupAt(4200, audio: 5400, stamp: DateTime.utc(2027)),
    notice: _restored,
    afterWord: 4000,
  ),
  _row(
    '17: adjacent leaf, same percent',
    place: _at(2, 1200, page: 24),
    wordsPerPage: 50,
    progress: backupAt(4260),
    notice: _restored,
    question: 'This backup was at Chapter Two, 42%. You are at 42% here.',
    afterWord: 4200,
  ),
  _row(
    '19: local further than the backup, backup stamp newer',
    place: _at(
      3,
      1000,
      page: 4,
      audio: 9000,
      stamp: DateTime.utc(2026, 12, 8),
    ),
    playerAt: const Duration(seconds: 9000),
    progress: backupAt(4200, audio: 5400, stamp: DateTime.utc(2026, 12, 9)),
    notice: _restored,
    question: 'This backup was at Chapter Two, 42%. You are at 70% here.',
    afterWord: 7000,
    afterAudio: 9000,
  ),
  _row(
    '20: local behind the backup, local stamp newer',
    place: _at(
      1,
      1000,
      page: 4,
      audio: 1300,
      stamp: DateTime.utc(2026, 12, 10),
    ),
    playerAt: const Duration(seconds: 1300),
    progress: backupAt(4200, audio: 5400, stamp: DateTime.utc(2026, 12, 9)),
    notice: _restored,
    question: 'This backup was at Chapter Two, 42%. You are at 10% here.',
    afterWord: 1000,
    afterAudio: 1300,
  ),
  _row(
    '22: untitled third chapter',
    place: _at(1, 1000, page: 4),
    progress: backupAt(7500),
    notice: _restored,
    question: 'This backup was at Chapter 3, 75%. You are at 10% here.',
    afterWord: 1000,
  ),
  _row(
    '23: backup word beyond T',
    progress: backupAt(12000),
    notice: '$_restored\nRestored your place: Chapter 3, 100%.',
    afterWord: 10000,
  ),
  _row(
    '24: backup word exactly T, trailing empty segment',
    progress: backupAt(10000),
    notice: '$_restored\nRestored your place: Chapter 3, 100%.',
    afterWord: 10000,
  ),
  _row(
    '25: no chapters, at the start',
    book: restoreBookB,
    progress: backupAt(4200),
    notice: '$_restored\nRestored your place: 42%.',
    afterWord: 4200,
  ),
  _row(
    '26: no chapters, read here',
    book: restoreBookB,
    place: _at(0, 1000, page: 4),
    progress: backupAt(4200),
    notice: _restored,
    question: 'This backup was at 42%. You are at 10% here.',
    afterWord: 1000,
  ),
];

/// The saved place as a book-global word.
int _savedWord(_Restore restore) =>
    restore.saved.currentGlobalWordIndex ??
    globalWordIndexFor(
      restore.saved.segments,
      segmentIndex: restore.saved.currentSegmentIndex,
      wordIndex: restore.saved.currentWordIndex ?? 0,
    );

void _pagedRowTests() {
  for (final row in _pagedRows) {
    testWidgets('row ${row.row}', (tester) async {
      final restore = await _open(
        tester,
        segments: row.book?.call(),
        place: row.place,
        playerAt: row.playerAt,
        wordsPerPage: row.wordsPerPage,
      );
      restore.service.progress = row.progress;
      final pageBefore = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .controller
          .page;
      await _import(tester, restore);
      expect(_notice(row.notice), findsOneWidget);
      final question = row.question;
      if (question == null) {
        expect(_question, findsNothing);
      } else {
        expect(find.text(question), findsOneWidget);
        expect(find.text('Go There'), findsOneWidget);
        expect(find.text('Stay Here'), findsOneWidget);
        // Nothing moved while the question shows.
        expect(
          tester
              .widget<CurlPageView>(find.byType(CurlPageView))
              .controller
              .page,
          pageBefore,
        );
        await tester.tap(find.text('Stay Here'));
        await tester.pumpAndSettle();
        expect(_question, findsNothing);
      }
      expect(_savedWord(restore), row.afterWord);
      if (row.afterAudio != null) {
        expect(restore.saved.currentAudioSeconds, row.afterAudio);
      }
    });
  }
}

const _row19Question =
    'This backup was at Chapter Two, 42%. You are at 70% here.';

/// Row 19's reader, asked.
Future<_Restore> _asked(WidgetTester tester, {double? backupAudio = 5400}) async {
  final restore = await _open(
    tester,
    place: _at(3, 1000, page: 4, audio: 9000, stamp: DateTime.utc(2026, 12, 8)),
    playerAt: const Duration(seconds: 9000),
  );
  restore.service.progress = backupAt(
    4200,
    audio: backupAudio,
    stamp: DateTime.utc(2026, 12, 9),
  );
  await _import(tester, restore);
  expect(find.text(_row19Question), findsOneWidget);
  return restore;
}

void _questionTests() {
  testWidgets('row 19 Go There: the backup place, its audio, a new stamp', (
    tester,
  ) async {
    final restore = await _asked(tester);
    await tester.tap(find.text('Go There'));
    await tester.pumpAndSettle();
    expect(_question, findsNothing);
    expect(_savedWord(restore), 4200);
    expect(restore.saved.currentAudioSeconds, 5400);
    expect(restore.saved.progressUpdatedAt, _commitTime);
    expect(restore.player.seeks.last, 5400);
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
      13 + 4,
      reason: 'Chapter Two page 5 shows word 4200',
    );
  });

  testWidgets('row 37: Escape, Back and a tap outside answer Stay Here', (
    tester,
  ) async {
    for (final dismiss in ['escape', 'back', 'outside']) {
      final restore = await _asked(tester);
      switch (dismiss) {
        case 'escape':
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        case 'back':
          await tester.binding.handlePopRoute();
        case 'outside':
          await tester.tapAt(const Offset(4, 4));
      }
      await tester.pumpAndSettle();
      expect(_question, findsNothing, reason: dismiss);
      expect(_savedWord(restore), 7000, reason: dismiss);
      expect(restore.saved.currentAudioSeconds, 9000, reason: dismiss);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('row 32: a failed Go There says so and changes nothing', (
    tester,
  ) async {
    final restore = await _asked(tester);
    final storage = restore.store.storage as HostStorage;
    storage.failSaveOf = (book) => book.currentGlobalWordIndex == 4200;
    final seeks = restore.player.seeks.length;
    await tester.tap(find.text('Go There'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Sync restored. Reading progress could not be saved.'),
      findsOneWidget,
    );
    expect(_savedWord(restore), 7000);
    expect(restore.saved.currentAudioSeconds, 9000);
    expect(restore.player.seeks, hasLength(seeks));
  });

  testWidgets('row 33b: Go There while another operation runs is busy', (
    tester,
  ) async {
    final restore = await _asked(tester);
    final gate = Completer<void>();
    restore.service.gate = gate;
    final other = restore.store.importSyncBackup(
      restore.saved,
      File('/backups/b.inkecho-sync.json'),
    );
    await tester.tap(find.text('Go There'));
    await tester.pumpAndSettle();
    expect(
      find.text('An audio sync operation is already in progress.'),
      findsOneWidget,
    );
    expect(_savedWord(restore), 7000);
    gate.complete();
    await tester.runAsync(() => other);
  });

  for (final change in ['audio replaced', 're-aligned', 'removed']) {
    testWidgets('row 33: the book is $change while the question shows', (
      tester,
    ) async {
      final restore = await _asked(tester);
      final book = restore.saved;
      final beforeRevision = restore.store.syncRevisionFor(book.id);
      if (change == 'audio replaced') {
        // Row 33(a): replacing the audiobook bumps syncRevision even when the
        // destination path `audiobook.m4a` is reused.
        final replacement = File(
          '${restore.service.directory.path}/replacement.m4a',
        )..writeAsStringSync('new-audio');
        await tester.runAsync(
          () => restore.store.attachAudio(book, replacement),
        );
      } else if (change == 're-aligned') {
        // Row 33(b): re-aligning rewrites the same `alignment.json` and bumps
        // syncRevision.
        await tester.runAsync(() async {
          final job = restore.store.startAlignment(book);
          await job.done;
        });
        // Let the reader's async loadAlignment(fresh) on job completion finish
        // clearing its aligning spinner before pumpAndSettle().
        for (var i = 0; i < 25; i++) {
          await tester.pump();
          if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
        }
      } else {
        // Row 33(c): removing the book bumps syncRevision.
        await tester.runAsync(() => restore.store.delete(book));
      }
      expect(
        restore.store.syncRevisionFor(book.id),
        greaterThan(beforeRevision),
      );
      await tester.pumpAndSettle();
      expect(_question, findsNothing, reason: 'dismissed as Stay Here');
      if (change != 'removed') expect(_savedWord(restore), 7000);
    });
  }

  testWidgets('row 33: a late Go There after the sync changed applies '
      'nothing', (tester) async {
    final restore = await _asked(tester);
    final asked = restore.saved;
    final place = SyncBackupPlace.resolve(
      bookId: asked.id,
      segments: asked.segments,
      progress: backupAt(4200, audio: 5400),
      matchesBook: true,
    )!;
    final revision = restore.store.syncRevisionFor(asked.id);
    await tester.tap(find.text('Stay Here'));
    await tester.pumpAndSettle();
    restore.service.progress = null;
    await tester.runAsync(
      () => restore.store.importSyncBackup(
        asked,
        File('/backups/b.inkecho-sync.json'),
      ),
    );
    final epoch = restore.store.progressEpochFor(asked.id);
    final late = await tester.runAsync(
      () => restore.store.applyBackupPlace(
        asked,
        place,
        syncRevision: revision,
      ),
    );
    expect(late!.commit, BackupPlaceCommit.stale);
    expect(_savedWord(restore), 7000);
    expect(restore.store.progressEpochFor(asked.id), epoch);
  });

  testWidgets('row 35: a backup without audio leaves playback alone', (
    tester,
  ) async {
    final restore = await _open(
      tester,
      playerAt: const Duration(seconds: 2000),
      playing: true,
    );
    restore.service.progress = backupAt(4200);
    await _import(tester, restore);
    expect(
      find.text('This backup was at Chapter Two, 42%. You are at 0% here.'),
      findsOneWidget,
    );
    final seeks = restore.player.seeks.length;
    final savedAudio = restore.saved.currentAudioSeconds;
    await tester.tap(find.text('Go There'));
    await tester.pumpAndSettle();
    expect(_savedWord(restore), 4200);
    expect(restore.player.isPlaying, isTrue);
    expect(restore.player.position, const Duration(seconds: 2000));
    expect(restore.player.seeks, hasLength(seeks));
    expect(restore.saved.currentAudioSeconds, savedAudio);
  });

  testWidgets('row 31: a failed TAKE says so and changes nothing', (
    tester,
  ) async {
    final restore = await _open(tester);
    (restore.store.storage as HostStorage).failSaveOf = (book) =>
        book.currentGlobalWordIndex == 4200;
    restore.service.progress = backupAt(4200, audio: 5400);
    await _import(tester, restore);
    expect(
      find.textContaining(
        RegExp(r'^Sync restored\. Reading progress could not be saved\. .*Disk full'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Restored your place'), findsNothing);
    expect(_savedWord(restore), 0);
    expect(restore.player.seeks, isEmpty);
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
      0,
    );
  });

  testWidgets('rows 14 and 27: no place block, or another text: NONE', (
    tester,
  ) async {
    for (final unusable in ['no progress', 'other text']) {
      final restore = await _open(tester, place: _at(3, 1000, page: 4));
      restore.service.progress = unusable == 'no progress'
          ? null
          : backupAt(4200);
      restore.service.matchesBook = unusable != 'other text';
      await _import(tester, restore);
      expect(_notice(_restored), findsOneWidget, reason: unusable);
      expect(_question, findsNothing, reason: unusable);
      expect(_savedWord(restore), 7000, reason: unusable);
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('rows 36b and 36c: the backup audio is clamped to a known '
      'duration, never reset to 0', (tester) async {
    for (final backupDuration in [36000.0, 0.0]) {
      final restore = await _open(tester);
      restore.player.durationKnown = false;
      restore.service
        ..backupDurationSeconds = backupDuration
        ..progress = backupAt(4200, audio: backupDuration > 0 ? 40000 : 5400);
      await _import(tester, restore);
      expect(
        restore.saved.currentAudioSeconds,
        backupDuration > 0 ? 36000 : 5400,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });
}

void _geometryTests() {
  testWidgets('row 9: scroll mode, first screen: TAKE', (tester) async {
    final restore = await _open(tester, scroll: true);
    restore.service.progress = backupAt(4200);
    await _import(tester, restore);
    expect(
      _notice('$_restored\nRestored your place: Chapter Two, 42%.'),
      findsOneWidget,
    );
    expect(_savedWord(restore), 4200);
  });

  testWidgets('row 10: scroll mode, further into Chapter One: ASK', (
    tester,
  ) async {
    final restore = await _open(tester, scroll: true, place: _at(1, 600));
    restore.service.progress = backupAt(4200);
    await _import(tester, restore);
    expect(
      find.text('This backup was at Chapter Two, 42%. You are at 6% here.'),
      findsOneWidget,
    );
  });

  testWidgets('row 10b: scroll re-anchored deep in the first segment, the '
      'offset near 0, is not the start', (tester) async {
    final restore = await _open(
      tester,
      segments: restoreBookB(),
      scroll: true,
      place: _at(0, 2400),
    );
    final controller = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    expect(controller.offset.abs(), lessThan(400));
    restore.service.progress = backupAt(4200);
    await _import(tester, restore);
    expect(
      find.text('This backup was at 42%. You are at 24% here.'),
      findsOneWidget,
    );
  });

  testWidgets('scroll mode: the backup word on screen keeps the place', (
    tester,
  ) async {
    final restore = await _open(tester, scroll: true, place: _at(2, 1150));
    restore.service.progress = backupAt(4170);
    await _import(tester, restore);
    expect(_notice(_restored), findsOneWidget);
    expect(_question, findsNothing);
  });

  testWidgets(
    'scroll mode: bottom clipped line counts its rightmost word as visible and '
    'excludes off-screen lines below',
    (tester) async {
      final seg0 = const TextSegment(
        id: 'ch-0',
        title: 'Intro',
        text: 'Opening chapter words here.',
      );
      final words = [for (var i = 0; i < 400; i++) 'word${i.toString().padLeft(3, '0')}'];
      final seg1 = TextSegment(
        id: 'ch-1',
        title: 'Long Chapter',
        text: words.join(' '),
      );
      final restore = await _open(
        tester,
        segments: [seg0, seg1],
        size: const Size(1000, 500),
        scroll: true,
        place: _at(1, 0),
      );
      final scrollRect = tester.getRect(find.byType(CustomScrollView));
      var reserved = 0.0;
      RenderObject? node = tester.renderObject(find.byType(CustomScrollView));
      while (node != null) {
        if (node is RenderBox && node.constraints is ReaderPageSlotConstraints) {
          reserved =
              (node.constraints as ReaderPageSlotConstraints).bottomReservedInset;
          break;
        }
        node = node.parent;
      }
      final usableBottom = scrollRect.bottom - reserved;
      final editable = tester
          .state<EditableTextState>(
            find.descendant(
              of: find.byType(SelectableText).first,
              matching: find.byType(EditableText),
            ),
          )
          .renderEditable;
      // Map every word in seg1 to its global vertical bounds.
      final wordRects = <({int idx, double top, double bottom})>[];
      var offset = 0;
      for (var i = 0; i < words.length; i++) {
        final local = editable.getLocalRectForCaret(TextPosition(offset: offset));
        final topLeft = editable.localToGlobal(local.topLeft);
        wordRects.add((
          idx: i,
          top: topLeft.dy,
          bottom: topLeft.dy + local.height,
        ));
        offset += words[i].length + 1;
      }
      // Group words into visual lines by top coordinate.
      final lines = <List<({int idx, double top, double bottom})>>[];
      for (final w in wordRects) {
        if (lines.isEmpty || (w.top - lines.last.first.top).abs() > 2.0) {
          lines.add([w]);
        } else {
          lines.last.add(w);
        }
      }
      // Pick a line below the current bottom so we scroll forward (positive
      // delta) and place usableBottom at 40% down that line.
      final targetLineIndex = lines.indexWhere(
        (line) => line.first.top >= usableBottom,
      );
      expect(targetLineIndex, greaterThan(0));
      expect(targetLineIndex + 1, lessThan(lines.length));
      final bottomLine = lines[targetLineIndex];
      expect(bottomLine.length, greaterThan(2));
      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final lineH = bottomLine.first.bottom - bottomLine.first.top;
      final desiredTop = usableBottom - lineH * 0.4;
      final delta = bottomLine.first.top - desiredTop;
      expect(delta, greaterThan(0));
      controller.jumpTo(controller.offset + delta);
      await tester.pumpAndSettle();

      // The last word on bottomLine is visibly on screen -> KEEP.
      final seg0Words = 4; // 'Opening chapter words here.'
      final rightmostVisibleWord = seg0Words + bottomLine.last.idx;
      restore.service.progress = backupAt(rightmostVisibleWord);
      await _import(tester, restore);
      expect(_notice(_restored), findsOneWidget);
      expect(
        _question,
        findsNothing,
        reason: 'rightmost word on bottom visible line must be visible (KEEP)',
      );

      // The first word of the line strictly below usableBottom is off-screen -> ASK.
      final nextLineFirstWord = seg0Words + lines[targetLineIndex + 1].first.idx;
      restore.service.progress = backupAt(nextLineFirstWord);
      await _import(tester, restore);
      expect(
        _question,
        findsOneWidget,
        reason: 'word on off-screen line below viewport must ASK',
      );
    },
  );

  testWidgets(
    'scroll mode: paragraph whose text scrolled above viewport with only its '
    'inline note visible is not counted as visible',
    (tester) async {
      final seg0 = const TextSegment(
        id: 'ch-0',
        title: 'Intro',
        text: 'Opening chapter words here.',
      );
      final p0 = 'Alpha beta gamma delta epsilon zeta eta theta.';
      final rest = List.generate(
        20,
        (p) => List.generate(40, (w) => 'p${p}w$w').join(' '),
      ).join('\n\n');
      final seg1 = TextSegment(
        id: 'ch-1',
        title: 'Noted Chapter',
        text: '$p0\n\n$rest',
      );
      final longNote = List.generate(30, (i) => 'inline note detail $i').join(' ');
      final restore = await _open(
        tester,
        segments: [seg0, seg1],
        size: const Size(600, 600),
        scroll: true,
        place: _at(1, 0),
        initialAnnotations: [
          Annotation(
            id: 'note-0',
            segmentId: 'ch-1',
            paragraphIndex: 0,
            kind: AnnotationKind.note,
            color: HighlightColor.amber,
            quote: p0,
            note: longNote,
            createdAt: DateTime.utc(2026, 12, 1),
          ),
        ],
      );
      final scrollRect = tester.getRect(find.byType(CustomScrollView));
      final p0Finder = find.byWidgetPredicate(
        (w) =>
            w is SelectableText &&
            (w.textSpan?.toPlainText().contains('Alpha') ?? false),
      );
      final p0TextRect = tester.getRect(p0Finder);
      final noteFinder = find.textContaining('inline note detail 0');
      expect(noteFinder, findsOneWidget);
      final noteRect = tester.getRect(noteFinder);
      expect(noteRect.bottom, greaterThan(p0TextRect.bottom + 20));

      // Dismiss the one-time auto-hide on first scroll, then bring controls
      // back so subsequent scrolls keep the layout and ReaderHeader steady.
      tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!
          .jumpTo(200);
      await tester.pumpAndSettle();
      if (find.byType(ReaderHeader).evaluate().isEmpty) {
        await tester.tapAt(scrollRect.center);
        await tester.pumpAndSettle();
      }
      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final currentP0Bottom = tester.getRect(p0Finder).bottom;
      final scrollBy = (currentP0Bottom - scrollRect.top) + 6.0;
      controller.jumpTo(controller.offset + scrollBy);
      await tester.pumpAndSettle();

      // Confirm p0's text is above viewport top and its note is still inside.
      expect(
        tester.getRect(p0Finder).bottom,
        lessThanOrEqualTo(scrollRect.top),
      );
      expect(
        tester.getRect(noteFinder).bottom,
        greaterThan(scrollRect.top + 4.0),
      );

      // Backup points to p0's last word (seg0 has 4 words, p0 has 8 words -> word 11).
      // Since p0's text is off-screen above the viewport, this must ASK.
      restore.service.progress = backupAt(4 + 7);
      await _import(tester, restore);
      expect(
        _question,
        findsOneWidget,
        reason: 'only the note card is visible; paragraph 0 text is off-screen',
      );
    },
  );

  testWidgets('row 18: a spread holding the backup word on either leaf '
      'keeps the place', (tester) async {
    for (final backupWord in [3800, 4200]) {
      final restore = await _open(
        tester,
        spread: true,
        place: _at(2, 1000, page: 4),
      );
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).spread,
        isTrue,
      );
      restore.service.progress = backupAt(backupWord);
      await _import(tester, restore);
      expect(_notice(_restored), findsOneWidget, reason: '$backupWord');
      expect(_question, findsNothing, reason: '$backupWord');
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('row 41: a playing KEEP never follows the new map elsewhere', (
    tester,
  ) async {
    final restore = await _open(
      tester,
      place: _at(2, 1000, page: 4),
      playerAt: const Duration(milliseconds: 100500),
      playing: true,
    );
    restore.service
      ..narratedSegment = 'two'
      ..narratedWord = 2000
      ..progress = backupAt(4200, audio: 5400);
    final page = tester
        .widget<CurlPageView>(find.byType(CurlPageView))
        .controller
        .page;
    await _import(tester, restore);
    expect(_notice(_restored), findsOneWidget);
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
      page,
    );
  });

  testWidgets('row 42: a pending ASK while playing keeps the page', (
    tester,
  ) async {
    final restore = await _open(
      tester,
      place: _at(3, 1000, page: 4, audio: 9000),
      playerAt: const Duration(milliseconds: 100500),
      playing: true,
    );
    restore.service
      ..narratedSegment = 'three'
      ..narratedWord = 1400
      ..progress = backupAt(4200, audio: 5400);
    final page = tester
        .widget<CurlPageView>(find.byType(CurlPageView))
        .controller
        .page;
    await _import(tester, restore);
    expect(_question, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
      page,
    );
    await tester.tap(find.text('Stay Here'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
      page,
    );
  });

  /// Row 42's reader, asked, playing with the new map's narration at word
  /// 5000 (Chapter Two, word 2000), far from the page showing.
  Future<_Restore> askedWhilePlaying(WidgetTester tester, {bool spread = false}) async {
    final restore = await _open(
      tester,
      place: _at(3, 1000, page: 4),
      playerAt: const Duration(milliseconds: 100500),
      playing: true,
      spread: spread,
    );
    restore.service
      ..narratedSegment = 'two'
      ..narratedWord = 2000
      ..progress = backupAt(4200);
    await _import(tester, restore);
    expect(_question, findsOneWidget);
    return restore;
  }

  bool showsWord(WidgetTester tester, int word) => find
      .byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            RegExp('\\bw$word\\b').hasMatch(
              widget.textSpan?.toPlainText() ?? '',
            ),
      )
      .evaluate()
      .isNotEmpty;

  testWidgets('4.4: a live narration tick never turns the page while the '
      'question shows', (tester) async {
    final restore = await askedWhilePlaying(tester);
    expect(showsWord(tester, 7000), isTrue);
    restore.player.tick(const Duration(milliseconds: 100600));
    await tester.pumpAndSettle();
    expect(showsWord(tester, 7000), isTrue);
    expect(showsWord(tester, 5000), isFalse);
    expect(_question, findsOneWidget);
  });

  testWidgets('4.4: a map reload the store drives never follows while the '
      'question shows', (tester) async {
    final restore = await askedWhilePlaying(tester);
    // A reload of the library publishes a new alignment revision; the reader
    // reloads the map from disk.
    await tester.runAsync(() async {
      await restore.store.load();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(showsWord(tester, 7000), isTrue);
    expect(showsWord(tester, 5000), isFalse);
    expect(_question, findsOneWidget);
  });

  testWidgets('4.4: a reflow keeps the reading place, not the narrated word, '
      'while the question shows', (tester) async {
    await askedWhilePlaying(tester, spread: true);
    expect(showsWord(tester, 7000), isTrue);
    // Collapsing the spread relocates to the narrated word when not held.
    activeReaderSettings.value = activeReaderSettings.value.copyWith(
      twoPages: ReaderTwoPagesMode.never,
    );
    await tester.pumpAndSettle();
    expect(showsWord(tester, 7000), isTrue);
    expect(showsWord(tester, 5000), isFalse);
  });

  testWidgets('a reader under another route asks nothing over it and keeps '
      'its place (4.3)', (tester) async {
    final restore = await _open(tester, place: _at(3, 1000, page: 4));
    final gate = Completer<void>();
    restore.service
      ..gate = gate
      ..progress = backupAt(4200);
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Import sync backup'));
    await tester.pump();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Another route')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Another route'), findsOneWidget);
    expect(_question, findsNothing);
    expect(_savedWord(restore), 7000);
  });
}

void _storeTests() {
  Future<({LibraryStore store, RestoreAlignmentService service, StoredBook book, HostStorage storage})>
  storeWith(StoredBook Function(StoredBook)? place) async {
    final dir = Directory.systemTemp.createTempSync('echoleaf-restore-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final audio = File('${dir.path}/audiobook.m4a')..writeAsStringSync('a');
    final plain = StoredBook(
      id: 'a',
      title: 'Book A',
      author: 'Test',
      segments: restoreBookA(),
      audioPath: audio.path,
      addedAt: DateTime.utc(2026),
    );
    final storage = HostStorage(dir, books: [place?.call(plain) ?? plain]);
    late RestoreAlignmentService service;
    final store = LibraryStore(
      storage: storage,
      alignment: service = RestoreAlignmentService(
        storage: storage,
        directory: dir,
      ),
      audioProbe: (_, {fileName}) async =>
          const AudioProbeResult.playable(durationSeconds: 3600),
      isAndroidOverride: false,
      clock: () => _commitTime,
    );
    addTearDown(store.dispose);
    await store.load();
    return (
      store: store,
      service: service,
      book: store.bookById('a')!,
      storage: storage,
    );
  }

  final backup = File('/backups/a.inkecho-sync.json');

  test('row 39: reader gone, snapshot at the start, nothing saved since: '
      'TAKE', () async {
    final s = await storeWith(null);
    s.service.progress = backupAt(4200, audio: 5400);
    final result = await s.store.importSyncBackup(
      s.book,
      backup,
      decidePlace: (_) async => null,
      startSnapshot: BackupPlaceSnapshot.of(s.book, isStart: true),
    );
    expect(result.decision, BackupPlaceDecision.take);
    expect(result.placeCommit, BackupPlaceCommit.committed);
    expect(s.store.latestBook(s.book).currentGlobalWordIndex, 4200);
    expect(s.store.latestBook(s.book).currentAudioSeconds, 5400);
  });

  test('row 38: reader gone, snapshot not the start: KEEP', () async {
    final s = await storeWith(_at(3, 1000, page: 4, audio: 9000));
    s.service.progress = backupAt(4200, audio: 5400);
    final result = await s.store.importSyncBackup(
      s.book,
      backup,
      decidePlace: (_) async => null,
      startSnapshot: BackupPlaceSnapshot.of(s.book, isStart: false),
    );
    expect(result.decision, BackupPlaceDecision.keep);
    expect(result.placeCommit, BackupPlaceCommit.notRun);
    expect(s.store.latestBook(s.book).currentWordIndex, 1000);
  });

  test('row 40: reader gone, a save landed after the snapshot: KEEP', () async {
    final s = await storeWith(null);
    s.service.progress = backupAt(4200, audio: 5400);
    final snapshot = BackupPlaceSnapshot.of(s.book, isStart: true);
    await s.store.updateProgress(
      s.book,
      segmentIndex: 0,
      wordIndex: 0,
      audioSeconds: 3.0,
      now: _commitTime,
    );
    final epoch = s.store.progressEpochFor('a');
    final result = await s.store.importSyncBackup(
      s.book,
      backup,
      decidePlace: (_) async => null,
      startSnapshot: snapshot,
    );
    expect(result.decision, BackupPlaceDecision.keep);
    expect(result.placeCommit, BackupPlaceCommit.stale);
    expect(s.store.latestBook(s.book).currentAudioSeconds, 3.0);
    expect(s.store.progressEpochFor('a'), epoch);
    expect(result.notice, _restored);
  });

  test('row 30: a failed sync commit keeps the sync-failure path and leaves '
      'no map behind on a fresh book', () async {
    final s = await storeWith(null);
    s.storage.failSaveOf = (book) => book.alignmentPath != null;
    s.service.progress = backupAt(4200);
    await expectLater(
      s.store.importSyncBackup(s.book, backup),
      throwsA(isA<FileSystemException>()),
    );
    expect(File('${s.storage.directory.path}/alignment.json').existsSync(), isFalse);
    expect(s.store.latestBook(s.book).alignmentPath, isNull);
    expect(s.store.latestBook(s.book).currentGlobalWordIndex, isNull);
  });

  test('row 29: a book without words gives no place', () async {
    final s = await storeWith(
      (book) => StoredBook(
        id: book.id,
        title: book.title,
        author: book.author,
        segments: const [TextSegment(id: 'cover', title: 'Cover', text: '')],
        audioPath: book.audioPath,
        addedAt: book.addedAt,
      ),
    );
    s.service.progress = backupAt(0);
    final result = await s.store.importSyncBackup(s.book, backup);
    expect(result.decision, BackupPlaceDecision.none);
    expect(result.notice, _restored);
  });

  test('row 34b: an ordinary save queued before the restore is dropped, one '
      'after it applies', () async {
    final s = await storeWith(null);
    s.service.progress = backupAt(4200, audio: 5400);
    final staleEpoch = s.store.progressEpochFor('a');
    final staleAudioEpoch = s.store.audioProgressEpochFor('a');
    // Hold the restore's place write open so the ordinary save queues
    // behind it (review-notes item 1).
    final placeWrite = Completer<void>();
    final writing = Completer<void>();
    s.storage.beforeSave = (book) async {
      if (book.currentGlobalWordIndex != 4200 || placeWrite.isCompleted) return;
      writing.complete();
      await placeWrite.future;
    };
    final restoring = s.store.importSyncBackup(
      s.book,
      backup,
      decidePlace: (_) async => BackupPlaceDecision.take,
    );
    await writing.future;
    // (i) a save carrying the epochs from before the restore, queued behind
    // the restore write.
    final stale = s.store.updateAudioProgress(
      'a',
      audioSeconds: 12,
      expectedProgressEpoch: staleEpoch,
      expectedAudioProgressEpoch: staleAudioEpoch,
    );
    placeWrite.complete();
    final result = await restoring;
    await stale;
    expect(result.placeCommit, BackupPlaceCommit.committed);
    expect(s.store.latestBook(s.book).currentAudioSeconds, 5400);
    // (ii) a save with the current epochs is ordinary playback.
    await s.store.updateAudioProgress(
      'a',
      audioSeconds: 5410,
      expectedProgressEpoch: s.store.progressEpochFor('a'),
      expectedAudioProgressEpoch: s.store.audioProgressEpochFor('a'),
    );
    expect(s.store.latestBook(s.book).currentAudioSeconds, 5410);
  });

  test('the sync revision changes on every sync write, attach, align, and removal', () async {
    final s = await storeWith(null);
    final start = s.store.syncRevisionFor('a');
    s.service.progress = null;
    final first = await s.store.importSyncBackup(s.book, backup);
    expect(first.syncRevision, greaterThan(start));
    final second = await s.store.importSyncBackup(s.book, backup);
    expect(second.syncRevision, greaterThan(first.syncRevision));

    // Row 33(a): replacing audio bumps syncRevision even on the same filename.
    final replacement = File('${s.service.directory.path}/replacement.m4a')
      ..writeAsStringSync('new-audio');
    await s.store.attachAudio(s.store.latestBook(s.book), replacement);
    final afterAttach = s.store.syncRevisionFor('a');
    expect(afterAttach, greaterThan(second.syncRevision));

    // Row 33(b): completing an alignment job bumps syncRevision.
    final job = s.store.startAlignment(s.store.latestBook(s.book));
    await job.done;
    final afterAlign = s.store.syncRevisionFor('a');
    expect(afterAlign, greaterThan(afterAttach));

    await s.store.delete(s.book);
    expect(s.store.syncRevisionFor('a'), greaterThan(afterAlign));
  });

  test('labels and strings follow section 5', () {
    final book = restoreBookA();
    expect(backupChapterLabel(book, 1), 'Chapter One');
    expect(backupChapterLabel(book, 3), 'Chapter 3');
    expect(backupChapterLabel(restoreBookB(), 0), isNull);
    final place = SyncBackupPlace.resolve(
      bookId: 'a',
      segments: book,
      progress: backupAt(10000),
      matchesBook: true,
    )!;
    expect(place.segmentIndex, 3, reason: 'never the trailing empty segment');
    expect(place.wordInSegment, 4000);
    expect(backupTakeLine(place), 'Restored your place: Chapter 3, 100%.');
    expect(
      backupAskQuestion(place, 70),
      'This backup was at Chapter 3, 100%. You are at 70% here.',
    );
  });
}
