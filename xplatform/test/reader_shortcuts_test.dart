// Brief 40 C5: the Windows and Linux reader shortcuts.
import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';

import 'reader_test_support.dart';
import 'support/fake_reader_player.dart';
import 'support/reader_host.dart';

const _segments = [
  TextSegment(
    id: 'one',
    title: 'Chapter 1',
    text: 'Alpha beta gamma delta.\n\nEpsilon zeta eta theta.',
  ),
];

Future<void> _ctrl(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
  PhysicalKeyboardKey? physicalKey,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key, physicalKey: physicalKey);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

bool _onFirstPage() =>
    find.textContaining('Alpha beta').evaluate().isNotEmpty &&
    find.textContaining('Epsilon zeta').evaluate().isEmpty;

void main() {
  setUpAll(loadReaderTestFonts);
  group('after a selection', _afterSelectionTests);

  testWidgets('Ctrl+B bookmarks the page by the top-bar rule and removes '
      'every bookmark on it', (tester) async {
    final hosted = await openHostedReader(
      tester,
      segments: _segments,
      platform: TargetPlatform.linux,
      initialAnnotations: const [],
    );
    await _ctrl(tester, LogicalKeyboardKey.keyB);
    final marks = hosted.annotations.items;
    expect(marks.single.kind, AnnotationKind.bookmark);
    expect(marks.single.paragraphIndex, 0);

    // A duplicate on the same paragraph goes too, as with the button.
    final first = marks.single;
    await tester.runAsync(
      () => hosted.annotations.add(
        Annotation(
          id: 'duplicate',
          segmentId: first.segmentId,
          paragraphIndex: first.paragraphIndex,
          kind: AnnotationKind.bookmark,
          quote: first.quote,
          createdAt: DateTime.utc(2026),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _ctrl(tester, LogicalKeyboardKey.keyB);
    expect(hosted.annotations.items, isEmpty);
  });

  testWidgets('Ctrl+Shift+B opens the rail on Bookmarks on a wide window', (
    tester,
  ) async {
    await openHostedReader(
      tester,
      segments: _segments,
      size: const Size(1280, 820),
      platform: TargetPlatform.linux,
    );
    await _ctrl(tester, LogicalKeyboardKey.keyB, shift: true);
    final rail = tester.widget<ReaderChapterRail>(
      find.byType(ReaderChapterRail),
    );
    expect(rail.expanded, isTrue);
    expect(rail.tab, ReaderSidebarTab.bookmarks);
  });

  testWidgets('Ctrl+Shift+B opens the annotations sheet without a rail', (
    tester,
  ) async {
    await openHostedReader(
      tester,
      segments: _segments,
      size: const Size(480, 760),
      platform: TargetPlatform.linux,
    );
    await _ctrl(tester, LogicalKeyboardKey.keyB, shift: true);
    expect(
      find.byKey(const ValueKey('reader_annotations_sheet_surface')),
      findsOneWidget,
    );
  });

  testWidgets('Space plays and pauses a book with an audiobook', (
    tester,
  ) async {
    final player = FakeReaderPlayer();
    addTearDown(player.dispose);
    await openHostedReader(
      tester,
      segments: _segments,
      platform: TargetPlatform.linux,
      wordsPerPage: 4,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
    );
    expect(_onFirstPage(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(player.isPlaying, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(player.isPlaying, isFalse);
    expect(player.toggles, 2);
    expect(_onFirstPage(), isTrue);
  });

  // Space does what the reader's play control does in that state, and turns
  // the page where that control is unavailable.
  testWidgets('Space turns the page while the audiobook is not ready', (
    tester,
  ) async {
    final player = _StalledPlayer();
    addTearDown(player.dispose);
    await openHostedReader(
      tester,
      segments: _segments,
      platform: TargetPlatform.linux,
      wordsPerPage: 4,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
    );
    expect(_onFirstPage(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(_onFirstPage(), isFalse);
    expect(player.toggles, 0);
  });

  testWidgets("Space plays this book's audiobook in place of another book's", (
    tester,
  ) async {
    // The coordinator disposes the player.
    final player = FakeReaderPlayer();
    late AudioCoordinator coordinator;
    final hosted = await openHostedReader(
      tester,
      segments: _segments,
      platform: TargetPlatform.linux,
      wordsPerPage: 4,
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      storeHoldsBook: true,
      makeStore: (storage) {
        (storage as HostStorage).books.add(
          StoredBook(
            id: 'other-book',
            title: 'Another Book',
            author: 'Test Author',
            segments: _segments,
            audioPath: '/books/other/audiobook.m4a',
            addedAt: DateTime.utc(2026),
          ),
        );
        return LibraryStore(storage: storage);
      },
      makeCoordinator: (store, player) => coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      ),
    );
    await tester.runAsync(
      () => coordinator.switchToBook(hosted.store.bookById('other-book')!),
    );
    await tester.pumpAndSettle();
    expect(coordinator.isLoaded('other-book'), isTrue);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
    expect(coordinator.isLoaded(hosted.book.id), isTrue);
    expect(player.currentPath, '/books/host/audiobook.m4a');
    expect(player.isPlaying, isTrue);
    expect(_onFirstPage(), isTrue);
    // Stop the coordinator's timers before the test ends.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(player.isPlaying, isFalse);
  });

  testWidgets('Space turns the page in a book without an audiobook', (
    tester,
  ) async {
    await openHostedReader(
      tester,
      segments: _segments,
      platform: TargetPlatform.linux,
      wordsPerPage: 4,
    );
    expect(_onFirstPage(), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(_onFirstPage(), isFalse);
  });

  testWidgets('Ctrl+= and Ctrl+− step the text size, with + and the keypad '
      'too', (tester) async {
    await openHostedReader(
      tester,
      segments: _segments,
      platform: TargetPlatform.linux,
      settings: const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
        size: 20,
      ),
    );
    double size() => activeReaderSettings.value.size!;
    await _ctrl(tester, LogicalKeyboardKey.equal);
    expect(size(), 21);
    // A layout whose = key types + gives the logical key `add`.
    await _ctrl(
      tester,
      LogicalKeyboardKey.add,
      physicalKey: PhysicalKeyboardKey.equal,
    );
    expect(size(), 22);
    await _ctrl(tester, LogicalKeyboardKey.numpadAdd);
    expect(size(), 23);
    await _ctrl(tester, LogicalKeyboardKey.minus);
    expect(size(), 22);
    await _ctrl(tester, LogicalKeyboardKey.numpadSubtract);
    expect(size(), 21);
  });
}

void _afterSelectionTests() {
  testWidgets('the shortcuts still work after a selection menu closes', (
    tester,
  ) async {
    final hosted = await openHostedReader(
      tester,
      segments: _segments,
      platform: TargetPlatform.linux,
    );
    final text = find.byType(SelectableText).first;
    final rect = tester.getRect(text);
    final mouse = await tester.startGesture(
      rect.topLeft + const Offset(4, 8),
      kind: PointerDeviceKind.mouse,
    );
    for (var step = 1; step <= 5; step++) {
      await mouse.moveTo(rect.topLeft + Offset(4 + 30.0 * step, 8));
      await tester.pump();
    }
    await mouse.up();
    await tester.pumpAndSettle();
    expect(find.text('Add Note…'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Add Note…'), findsNothing);

    await _ctrl(tester, LogicalKeyboardKey.keyB);
    expect(hosted.annotations.items.single.kind, AnnotationKind.bookmark);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));
}

/// Its audiobook never finishes loading, so the play control stays off.
class _StalledPlayer extends FakeReaderPlayer {
  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) => Completer<void>().future;
}
