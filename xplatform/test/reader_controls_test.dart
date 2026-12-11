// Brief 40 C1: the reader opens with its controls showing, hides them once by
// itself on the first page turn or a quarter screen of scrolling, teaches the
// middle tap once, and never moves the text when the controls show or hide.
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'reader_test_support.dart';
import 'support/fake_reader_player.dart';
import 'support/reader_host.dart';

const _hint = 'Click the middle of the page to show or hide the controls.';

List<TextSegment> _book({int paragraphs = 24}) => [
  TextSegment(
    id: 'one',
    title: 'Chapter 1',
    text: [
      for (var i = 0; i < paragraphs; i++)
        'Paragraph $i holds a few plain words that wrap across the page '
            'so the reader has text to lay out.',
    ].join('\n\n'),
  ),
];

bool _controlsShow() => find.byType(ReaderHeader).evaluate().isNotEmpty;

/// The rect of every paragraph on screen, by its text.
Map<String, Rect> _paragraphRects(WidgetTester tester) => {
  for (final element in find.byType(SelectableText).evaluate())
    ((element.widget as SelectableText).textSpan?.toPlainText() ?? ''):
        tester.getRect(find.byWidget(element.widget)),
};

/// A middle tap below the header, spaced from the last tap.
Future<void> _tapMiddle(WidgetTester tester) async {
  final pager = find.byType(CurlPageView);
  final rect = tester.getRect(
    pager.evaluate().isNotEmpty ? pager : find.byType(CustomScrollView),
  );
  await tester.pump(kDoubleTapTimeout);
  await tester.tapAt(Offset(rect.center.dx, rect.top + rect.height * 0.45));
  await tester.pumpAndSettle();
}

Future<FakeReaderPlayer> _audioPlayer(WidgetTester tester) async {
  final player = FakeReaderPlayer();
  addTearDown(player.dispose);
  return player;
}

void main() {
  setUpAll(loadReaderTestFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the controls do not move the text', () {
    Future<void> expectStillText(WidgetTester tester) async {
      expect(_controlsShow(), isTrue);
      final shown = _paragraphRects(tester);
      final page = tester.widget<CurlPageView>(find.byType(CurlPageView));
      final pageShown = page.controller.page;
      await _tapMiddle(tester);
      expect(_controlsShow(), isFalse);
      expect(_paragraphRects(tester), shown);
      expect(page.controller.page, pageShown);
      await _tapMiddle(tester);
      expect(_controlsShow(), isTrue);
      expect(_paragraphRects(tester), shown);
    }

    testWidgets('on a phone with an audiobook', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(),
        player: await _audioPlayer(tester),
        audioPath: '/books/host/audiobook.m4a',
      );
      // Header and audio controls are drawn over the page, as on Apple.
      final page = tester.getRect(find.byType(CurlPageView));
      final header = tester.getRect(find.byType(ReaderHeader));
      final controls = tester.getRect(find.byType(ReaderAudioBar));
      expect(header.top, page.top);
      expect(controls.top, greaterThan(page.top));
      expect(controls.bottom, lessThanOrEqualTo(page.bottom));
      await expectStillText(tester);
    });

    testWidgets('on a phone without an audiobook', (tester) async {
      await openHostedReader(tester, segments: _book());
      await expectStillText(tester);
    });

    testWidgets('in scroll mode', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(),
        player: await _audioPlayer(tester),
        audioPath: '/books/host/audiobook.m4a',
        settings: const ReaderSettings(
          twoPages: ReaderTwoPagesMode.never,
          scroll: true,
        ),
      );
      expect(_controlsShow(), isTrue);
      final shown = _paragraphRects(tester);
      final scroll = find.byType(CustomScrollView);
      final rect = tester.getRect(scroll);
      await tester.pump(kDoubleTapTimeout);
      await tester.tapAt(Offset(rect.center.dx, rect.top + rect.height * 0.45));
      await tester.pumpAndSettle();
      expect(_controlsShow(), isFalse);
      expect(_paragraphRects(tester), shown);
    });

    testWidgets('on an open Fold spread', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(paragraphs: 40),
        size: const Size(840, 900),
        settings: const ReaderSettings(),
        player: await _audioPlayer(tester),
        audioPath: '/books/host/audiobook.m4a',
        wrap: (reader) => Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              displayFeatures: const [
                ui.DisplayFeature(
                  bounds: Rect.fromLTWH(420, 0, 0, 900),
                  type: ui.DisplayFeatureType.fold,
                  state: ui.DisplayFeatureState.postureFlat,
                ),
              ],
            ),
            child: reader,
          ),
        ),
      );
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).spread,
        isTrue,
      );
      final rect = tester.getRect(find.byType(CurlPageView));
      expect(_controlsShow(), isTrue);
      final shown = _paragraphRects(tester);
      // The gutter between the leaves is open page, never text.
      await tester.pump(kDoubleTapTimeout);
      await tester.tapAt(Offset(rect.center.dx, rect.top + rect.height * 0.45));
      await tester.pumpAndSettle();
      expect(_controlsShow(), isFalse);
      expect(_paragraphRects(tester), shown);
    });
  });

  testWidgets('in tabletop the page above the fold stays put', (tester) async {
    await openHostedReader(
      tester,
      segments: _book(paragraphs: 40),
      size: const Size(900, 840),
      settings: const ReaderSettings(),
      player: await _audioPlayer(tester),
      audioPath: '/books/host/audiobook.m4a',
      wrap: (reader) => Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            displayFeatures: const [
              ui.DisplayFeature(
                bounds: Rect.fromLTWH(0, 420, 900, 0),
                type: ui.DisplayFeatureType.fold,
                state: ui.DisplayFeatureState.postureHalfOpened,
              ),
            ],
          ),
          child: reader,
        ),
      ),
    );
    final page = tester.getRect(find.byType(CurlPageView));
    expect(page.bottom, lessThanOrEqualTo(420));
    expect(_controlsShow(), isTrue);
    final shown = _paragraphRects(tester);
    await tester.pump(kDoubleTapTimeout);
    await tester.tapAt(Offset(page.center.dx, page.top + page.height * 0.6));
    await tester.pumpAndSettle();
    expect(_controlsShow(), isFalse);
    expect(_paragraphRects(tester), shown);
  });

  testWidgets('in scroll mode, text under the header is not on the page', (
    tester,
  ) async {
    final hosted = await openHostedReader(
      tester,
      segments: _book(paragraphs: 60),
      settings: const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
        scroll: true,
      ),
    );
    final scroll = find.byType(CustomScrollView);
    final controller = tester.widget<CustomScrollView>(scroll).controller!;
    final viewportTop = tester.getRect(scroll).top;
    final header = tester.getRect(find.byType(ReaderHeader));
    // Put paragraph 5's top under the header, 20 px into the viewport.
    final target = find.textContaining('Paragraph 5 holds');
    controller.jumpTo(
      controller.offset + tester.getRect(target).top - viewportTop - 20,
    );
    await tester.pumpAndSettle();
    expect(tester.getRect(target).top, lessThan(header.bottom));
    if (!_controlsShow()) await _tapMiddle(tester);
    await tester.tap(find.byTooltip('Bookmark this page'));
    await tester.pumpAndSettle();
    expect(hosted.annotations.items.single.paragraphIndex, 6);
  });

  for (final withAudio in [false, true]) {
    testWidgets('in scroll mode, text under the audio controls is not on the '
        'page (${withAudio ? 'with' : 'without'} an audiobook)', (
      tester,
    ) async {
      final long = List.filled(40, 'word').join(' ');
      final hosted = await openHostedReader(
        tester,
        segments: [
          TextSegment(
            id: 'one',
            title: 'Chapter 1',
            text: [
              for (var i = 0; i < 30; i++) i == 12 ? 'Short marked line.' : long,
            ].join('\n\n'),
          ),
        ],
        settings: const ReaderSettings(
          twoPages: ReaderTwoPagesMode.never,
          scroll: true,
        ),
        player: withAudio ? await _audioPlayer(tester) : null,
        audioPath: withAudio ? '/books/host/audiobook.m4a' : null,
        initialAnnotations: [
          Annotation(
            id: 'marked',
            segmentId: 'one',
            paragraphIndex: 12,
            kind: AnnotationKind.bookmark,
            quote: 'Short marked line.',
            createdAt: DateTime.utc(2026),
          ),
        ],
      );
      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final marked = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            (widget.textSpan?.toPlainText() ?? '').contains('Short marked'),
      );
      for (var step = 0; step < 40 && marked.evaluate().isEmpty; step++) {
        controller.jumpTo(controller.offset + 300);
        await tester.pumpAndSettle();
      }
      if (!_controlsShow()) await _tapMiddle(tester);
      final bar = tester.getRect(find.byType(ReaderAudioBar));
      // Put the short paragraph fully under the audio controls.
      controller.jumpTo(
        controller.offset + tester.getRect(marked).top - bar.top - 4,
      );
      await tester.pumpAndSettle();
      if (!_controlsShow()) await _tapMiddle(tester);
      expect(tester.getRect(marked).top, greaterThan(bar.top));
      expect(tester.getRect(marked).bottom, lessThan(bar.bottom));
      expect(find.byTooltip('Bookmark this page'), findsOneWidget);
      expect(find.byTooltip('Remove bookmark'), findsNothing);
      expect(hosted.annotations.items, hasLength(1));
    });
  }

  testWidgets('in scroll mode the end of a chapter scrolls out from under '
      'the audio controls', (tester) async {
    await openHostedReader(
      tester,
      segments: [
        ..._book(paragraphs: 30),
        const TextSegment(id: 'two', title: 'Chapter 2', text: 'Next words.'),
      ],
      size: const Size(412, 560),
      settings: const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
        scroll: true,
      ),
      player: await _audioPlayer(tester),
      audioPath: '/books/host/audiobook.m4a',
    );
    final controller = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final next = find.byKey(const ValueKey('scroll-next-chapter'));
    for (var step = 0; step < 60; step++) {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      if (next.evaluate().isNotEmpty &&
          controller.offset >= controller.position.maxScrollExtent) {
        break;
      }
    }
    if (!_controlsShow()) await _tapMiddle(tester);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    if (!_controlsShow()) await _tapMiddle(tester);
    expect(
      tester.getRect(next).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(ReaderAudioBar)).top),
    );
  });

  testWidgets('in scroll mode at the end of a chapter, hiding and showing '
      'the controls moves nothing', (tester) async {
    await openHostedReader(
      tester,
      segments: [
        ..._book(paragraphs: 30),
        const TextSegment(id: 'two', title: 'Chapter 2', text: 'Next words.'),
      ],
      size: const Size(412, 560),
      settings: const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
        scroll: true,
      ),
      player: await _audioPlayer(tester),
      audioPath: '/books/host/audiobook.m4a',
    );
    final controller = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final next = find.byKey(const ValueKey('scroll-next-chapter'));
    for (var step = 0; step < 60; step++) {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      if (next.evaluate().isNotEmpty &&
          controller.offset >= controller.position.maxScrollExtent) {
        break;
      }
    }
    if (!_controlsShow()) await _tapMiddle(tester);
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(_controlsShow(), isTrue);
    final shown = tester.getRect(next).top;

    await _tapMiddle(tester);
    expect(_controlsShow(), isFalse);
    expect(tester.getRect(next).top, shown);

    await _tapMiddle(tester);
    expect(_controlsShow(), isTrue);
    expect(tester.getRect(next).top, shown);
  });

  // While the controls hide, the room is measured anew at their next show.
  // (The text may move as the audiobook goes: its floating capsule goes too.)
  for (final hidden in [false, true]) {
  testWidgets('in scroll mode the end room follows the audio bar when the '
      'audiobook goes while the controls ${hidden ? 'hide' : 'show'}', (
    tester,
  ) async {
    late HostStorage storage;
    final hosted = await openHostedReader(
      tester,
      segments: [
        ..._book(paragraphs: 30),
        const TextSegment(id: 'two', title: 'Chapter 2', text: 'Next words.'),
      ],
      size: const Size(412, 560),
      settings: const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
        scroll: true,
      ),
      player: await _audioPlayer(tester),
      audioPath: '/books/host/audiobook.m4a',
      storeHoldsBook: true,
      makeStore: (host) {
        storage = host as HostStorage;
        return LibraryStore(storage: host);
      },
    );
    // Read fresh: the scroll view is rebuilt as the chrome and book change.
    ScrollController controller() => tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final next = find.byKey(const ValueKey('scroll-next-chapter'));
    final bar = find.byType(ReaderAudioBar);
    /// The room under the chapter's end footer, with the controls showing.
    Future<double> endRoom() async {
      for (var step = 0; step < 60; step++) {
        controller().jumpTo(controller().position.maxScrollExtent);
        await tester.pumpAndSettle();
        if (next.evaluate().isNotEmpty &&
            controller().offset >= controller().position.maxScrollExtent) {
          break;
        }
      }
      if (!_controlsShow()) await _tapMiddle(tester);
      expect(_controlsShow(), isTrue);
      final footer = tester
          .widgetList<Column>(
            find.ancestor(of: next, matching: find.byType(Column)),
          )
          .firstWhere(
            (column) =>
                column.children.length == 2 &&
                column.children.last is ValueListenableBuilder<double>,
          );
      return tester.getSize(find.byWidget(footer.children.last)).height;
    }

    expect(await endRoom(), tester.getRect(bar).height);
    final audioBarHeight = tester.getRect(bar).height;

    if (hidden) {
      await _tapMiddle(tester);
      expect(_controlsShow(), isFalse);
    }

    // The audiobook goes (a reload finds the book without it): the bar
    // turns into the shorter attach bar and the end room with it.
    final index = storage.books.indexWhere((b) => b.id == hosted.book.id);
    final book = storage.books[index];
    storage.books[index] = StoredBook(
      id: book.id,
      title: book.title,
      author: book.author,
      segments: book.segments,
      addedAt: book.addedAt,
    );
    await tester.runAsync(hosted.store.load);
    await tester.pumpAndSettle();
    final room = await endRoom();
    expect(tester.getRect(bar).height, lessThan(audioBarHeight));
    expect(room, tester.getRect(bar).height);
  });
  }

  testWidgets('in scroll mode a change of audio bar while the controls hide '
      'moves nothing, and the next show measures the new bar', (tester) async {
    // The coordinator disposes the player.
    final player = FakeReaderPlayer();
    late AudioCoordinator coordinator;
    final hosted = await openHostedReader(
      tester,
      segments: [
        ..._book(paragraphs: 30),
        const TextSegment(id: 'two', title: 'Chapter 2', text: 'Next words.'),
      ],
      size: const Size(412, 560),
      settings: const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
        scroll: true,
      ),
      player: player,
      audioPath: '/books/host/audiobook.m4a',
      storeHoldsBook: true,
      makeStore: (storage) {
        (storage as HostStorage).books.add(
          StoredBook(
            id: 'other-book',
            title: 'Another Book',
            author: 'Test Author',
            segments: _book(paragraphs: 2),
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
    // Read fresh: the scroll view is rebuilt as the chrome changes.
    ScrollController controller() => tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    final next = find.byKey(const ValueKey('scroll-next-chapter'));
    final bar = find.byType(ReaderAudioBar);
    for (var step = 0; step < 60; step++) {
      controller().jumpTo(controller().position.maxScrollExtent);
      await tester.pumpAndSettle();
      if (next.evaluate().isNotEmpty &&
          controller().offset >= controller().position.maxScrollExtent) {
        break;
      }
    }
    if (!_controlsShow()) await _tapMiddle(tester);
    controller().jumpTo(controller().position.maxScrollExtent);
    await tester.pumpAndSettle();
    final switchBarHeight = tester.getRect(bar).height;
    await _tapMiddle(tester);
    expect(_controlsShow(), isFalse);
    final hiddenTop = tester.getRect(next).top;

    // This book's audio takes over, as from the floating capsule: the bar
    // loses its switch row while hidden.
    await tester.runAsync(
      () => coordinator.switchToBook(hosted.store.bookById(hosted.book.id)!),
    );
    await tester.pumpAndSettle();
    expect(coordinator.isLoaded(hosted.book.id), isTrue);
    expect(_controlsShow(), isFalse);
    expect(tester.getRect(next).top, hiddenTop);

    // The next show measures the changed bar.
    await _tapMiddle(tester);
    expect(_controlsShow(), isTrue);
    expect(tester.getRect(bar).height, isNot(switchBarHeight));
    final footer = tester
        .widgetList<Column>(
          find.ancestor(of: next, matching: find.byType(Column)),
        )
        .firstWhere(
          (column) =>
              column.children.length == 2 &&
              column.children.last is ValueListenableBuilder<double>,
        );
    expect(
      tester.getSize(find.byWidget(footer.children.last)).height,
      tester.getRect(bar).height,
    );
    await player.pause();
    await tester.pumpAndSettle();
  });

  group('the one automatic hide', () {
    testWidgets('a key turn hides the controls, a later turn leaves them', (
      tester,
    ) async {
      await openHostedReader(
        tester,
        segments: _book(),
        platform: TargetPlatform.linux,
        wordsPerPage: 30,
      );
      expect(_controlsShow(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(_controlsShow(), isFalse);

      await _tapMiddle(tester);
      expect(_controlsShow(), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(_controlsShow(), isTrue, reason: 'only the first turn hides');
    });

    testWidgets('an edge tap turns the page and hides the controls', (
      tester,
    ) async {
      await openHostedReader(tester, segments: _book(), wordsPerPage: 30);
      final rect = tester.getRect(find.byType(CurlPageView));
      await tester.tapAt(Offset(rect.right - 12, rect.center.dy));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
        1,
      );
      expect(_controlsShow(), isFalse);
    });

    testWidgets('a turn the reader makes, as read-along does, hides them too', (
      tester,
    ) async {
      await openHostedReader(tester, segments: _book(), wordsPerPage: 30);
      final controller = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .controller;
      await controller.animateToPage(1);
      await tester.pumpAndSettle();
      expect(_controlsShow(), isFalse);
    });

    testWidgets('opening on a saved page is not a turn', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(),
        wordsPerPage: 30,
        editBook: (book) => book.copyWith(
          currentPageInChapter: 3,
          currentWordIndex: 95,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
        3,
      );
      expect(_controlsShow(), isTrue);
    });

    testWidgets('a follow scroll the reader makes does not count toward the '
        'quarter screen', (tester) async {
      final player = await _audioPlayer(tester);
      final segments = _book(paragraphs: 80);
      await openHostedReader(
        tester,
        segments: segments,
        settings: const ReaderSettings(
          twoPages: ReaderTwoPagesMode.never,
          scroll: true,
        ),
        player: player,
        audioPath: '/books/host/audiobook.m4a',
        alignment: AlignmentMap(
          createdAt: DateTime.utc(2026),
          modelIdentifier: 'base.en',
          words: const [
            WordAnchor(
              segmentId: 'one',
              wordIndex: 200,
              startSeconds: 100,
              endSeconds: 102,
              confidence: 1,
            ),
          ],
          sentences: const [
            SentenceAnchor(
              segmentId: 'one',
              sentenceIndex: 0,
              startSeconds: 100,
              endSeconds: 102,
            ),
          ],
        ),
      );
      final target = find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            RegExp(r'Paragraph 10 holds').hasMatch(
              widget.textSpan?.toPlainText() ?? '',
            ),
      );
      final viewport = tester.getRect(find.byType(CustomScrollView));
      expect(
        target.evaluate().isEmpty ||
            tester.getRect(target).top > viewport.bottom,
        isTrue,
        reason: 'the narrated paragraph starts below the screen',
      );
      await player.play();
      player.tick(const Duration(milliseconds: 100500));
      await tester.pumpAndSettle();
      // Read-along scrolled the narrated paragraph into view: more than a
      // quarter screen of the reader's own scrolling.
      expect(tester.getRect(target).top, lessThan(viewport.bottom));
      expect(_controlsShow(), isTrue);
    });

    testWidgets('TalkBack keeps them showing', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(),
        wordsPerPage: 30,
        wrap: (reader) => Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(accessibleNavigation: true),
            child: reader,
          ),
        ),
      );
      await tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .controller
          .animateToPage(1, fromUser: true);
      await tester.pumpAndSettle();
      expect(_controlsShow(), isTrue);
    });

    testWidgets('scroll mode hides them after a quarter screen of the '
        "reader's own scrolling", (tester) async {
      await openHostedReader(
        tester,
        segments: _book(paragraphs: 60),
        settings: const ReaderSettings(
          twoPages: ReaderTwoPagesMode.never,
          scroll: true,
        ),
      );
      final scroll = find.byType(CustomScrollView);
      final height = tester.getSize(scroll).height;
      final start = tester.getCenter(scroll);
      final controller = tester.widget<CustomScrollView>(scroll).controller!;
      final gesture = await tester.startGesture(start);
      final from = controller.offset;
      // Past the touch slop, then up to a fifth of the screen.
      await gesture.moveBy(const Offset(0, -24));
      await tester.pump();
      while (controller.offset - from < height * 0.2) {
        await gesture.moveBy(const Offset(0, -10));
        await tester.pump();
      }
      expect(_controlsShow(), isTrue, reason: 'less than a quarter');
      while (controller.offset - from < height * 0.3) {
        await gesture.moveBy(const Offset(0, -10));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(_controlsShow(), isFalse);
    });

    testWidgets('a scroll the reader makes itself does not hide them', (
      tester,
    ) async {
      await openHostedReader(
        tester,
        segments: _book(paragraphs: 60),
        settings: const ReaderSettings(
          twoPages: ReaderTwoPagesMode.never,
          scroll: true,
        ),
      );
      final pick = tester.widget<ReaderHeader>(find.byType(ReaderHeader));
      expect(pick, isNotNull);
      // Jumping to the chapter again re-anchors the scroll programmatically.
      await pickReaderChapter(tester, 0);
      expect(_controlsShow(), isTrue);
    });
  });

  group('the one-time hint', () {
    testWidgets('says Tap on a touch platform', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(),
        wordsPerPage: 30,
        platform: TargetPlatform.android,
      );
      expect(
        find.text('Tap the middle of the page to show or hide the controls.'),
        findsOneWidget,
      );
    });

    testWidgets('sits on the left leaf of a desktop spread', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(paragraphs: 40),
        size: const Size(1400, 900),
        settings: const ReaderSettings(twoPages: ReaderTwoPagesMode.always),
        platform: TargetPlatform.linux,
      );
      final pager = find.byType(CurlPageView);
      expect(tester.widget<CurlPageView>(pager).spread, isTrue);
      final hint = tester.getRect(find.text(_hint));
      expect(hint.right, lessThanOrEqualTo(tester.getRect(pager).center.dx));
    });

    testWidgets('shows on the first open, as text a screen reader reads, and '
        'goes on the middle tap, never to return', (tester) async {
      final handle = tester.ensureSemantics();
      await openHostedReader(
        tester,
        segments: _book(),
        wordsPerPage: 30,
        platform: TargetPlatform.linux,
      );
      expect(find.text(_hint), findsOneWidget);
      expect(find.bySemanticsLabel(_hint), findsOneWidget);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(kReaderControlsHintShownPref), isTrue);

      await _tapMiddle(tester);
      expect(find.text(_hint), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      await openHostedReader(tester, segments: _book(), wordsPerPage: 30);
      expect(find.text(_hint), findsNothing);
      handle.dispose();
    });

    testWidgets('goes on a page turn', (tester) async {
      await openHostedReader(
        tester,
        segments: _book(),
        wordsPerPage: 30,
        platform: TargetPlatform.linux,
      );
      expect(find.text(_hint), findsOneWidget);
      await tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .controller
          .animateToPage(1, fromUser: true);
      await tester.pumpAndSettle();
      expect(find.text(_hint), findsNothing);
    });
  });
}
