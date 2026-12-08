import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_shaders/flutter_shaders.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

class _StubLibraryStorage extends LibraryStorage {
  _StubLibraryStorage()
    : _dir = Directory(
        '${Directory.systemTemp.path}/echoleaf-read-along-follow-stub',
      );

  final Directory _dir;

  @override
  Future<Directory> bookDir(String id) async => _dir;

  @override
  Future<List<StoredBook>> loadAll() async => const [];

  @override
  Future<void> save(StoredBook book) async {}
}

class _CountingLibraryStore extends LibraryStore {
  _CountingLibraryStore({required super.storage});

  int persistProgressCalls = 0;

  @override
  Future<void> updateProgress(
    StoredBook book, {
    int? segmentIndex,
    int? pageInChapter,
    int? wordIndex,
    int? globalWordIndex,
    int? totalWordCount,
    int? totalPageCount,
    double? audioSeconds,
    DateTime? lastOpenedAt,
    DateTime? now,
    int? expectedProgressEpoch,
  }) async {
    persistProgressCalls++;
    await super.updateProgress(
      book,
      segmentIndex: segmentIndex,
      pageInChapter: pageInChapter,
      wordIndex: wordIndex,
      globalWordIndex: globalWordIndex,
      totalWordCount: totalWordCount,
      totalPageCount: totalPageCount,
      audioSeconds: audioSeconds,
      lastOpenedAt: lastOpenedAt,
      now: now,
      expectedProgressEpoch: expectedProgressEpoch,
    );
  }
}

class _FakeAudioPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _playing = false;
  Duration _position = Duration.zero;
  double _rate = 1.0;
  final Duration _duration = const Duration(seconds: 60);
  final _posController = StreamController<Duration>.broadcast(sync: true);

  void emitNarration({required bool playing, required double seconds}) {
    _playing = playing;
    _position = Duration(microseconds: (seconds * 1000000).round());
    notifyListeners();
    if (_playing) {
      _posController.add(_position);
    }
  }

  void emitPositionTick(double seconds) {
    _position = Duration(microseconds: (seconds * 1000000).round());
    _posController.add(_position);
  }

  @override
  bool get isReady => true;

  @override
  bool get isPlaying => _playing;

  @override
  ja.ProcessingState get processingState => ja.ProcessingState.ready;

  @override
  Duration get position => _position;

  @override
  Duration get bufferedPosition => _position;

  @override
  Duration? get duration => _duration;

  @override
  double get rate => _rate;

  @override
  String? get currentPath => null;

  @override
  Duration? get sleepRemaining => null;

  @override
  bool get hasSleepTimer => false;

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => _posController.stream;

  @override
  Future<void> initSession() async {}

  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {}

  @override
  Duration? readyDurationFor(String? path) => _duration;

  @override
  Future<void> play() async {
    _playing = true;
    notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() async {
    _playing = !_playing;
    notifyListeners();
  }

  @override
  Future<void> seekSeconds(double seconds) async {
    _position = Duration(microseconds: (seconds * 1000000).round());
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) async {
    _position += delta;
    notifyListeners();
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) {}

  @override
  Future<void> dispose() async {
    await _posController.close();
    super.dispose();
  }
}

StoredBook _makeBook() => StoredBook(
  id: 'follow-book',
  title: 'Follow Test',
  author: 'Author',
  segments: const [
    TextSegment(
      id: 'ch1',
      title: 'Chapter 1',
      text:
          'AlphaZero one two three four five.\n\n'
          'BetaOne six seven eight nine ten.\n\n'
          'GammaTwo eleven twelve thirteen fourteen fifteen.\n\n'
          'DeltaThree sixteen seventeen eighteen nineteen twenty.',
    ),
  ],
  addedAt: DateTime.utc(2026),
);

AlignmentMap _makeAlignment() => AlignmentMap(
  words: const [
    WordAnchor(
      segmentId: 'ch1',
      wordIndex: 0,
      startSeconds: 0.0,
      endSeconds: 1.0,
      audioIndex: 0,
      confidence: 1.0,
    ),
    WordAnchor(
      segmentId: 'ch1',
      wordIndex: 6,
      startSeconds: 10.0,
      endSeconds: 11.0,
      audioIndex: 6,
      confidence: 1.0,
    ),
    WordAnchor(
      segmentId: 'ch1',
      wordIndex: 12,
      startSeconds: 20.0,
      endSeconds: 21.0,
      audioIndex: 12,
      confidence: 1.0,
    ),
    WordAnchor(
      segmentId: 'ch1',
      wordIndex: 18,
      startSeconds: 30.0,
      endSeconds: 31.0,
      audioIndex: 18,
      confidence: 1.0,
    ),
  ],
  sentences: const [
    SentenceAnchor(
      segmentId: 'ch1',
      sentenceIndex: 0,
      startSeconds: 0.0,
      endSeconds: 9.0,
    ),
    SentenceAnchor(
      segmentId: 'ch1',
      sentenceIndex: 1,
      startSeconds: 10.0,
      endSeconds: 19.0,
    ),
    SentenceAnchor(
      segmentId: 'ch1',
      sentenceIndex: 2,
      startSeconds: 20.0,
      endSeconds: 29.0,
    ),
    SentenceAnchor(
      segmentId: 'ch1',
      sentenceIndex: 3,
      startSeconds: 30.0,
      endSeconds: 39.0,
    ),
  ],
  createdAt: DateTime.utc(2026),
  modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
);

Finder _pageText(String marker) =>
    find.textContaining(marker, findRichText: true);

void main() {
  Future<void> pumpReader(
    WidgetTester tester, {
    required LibraryStore store,
    required _FakeAudioPlayer player,
    required PageTurnMode pageTurnMode,
    required DateTime Function() clock,
  }) async {
    tester.view.physicalSize = const Size(420, 760);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: ReaderScreen(
          store: store,
          book: _makeBook(),
          pageTurnMode: pageTurnMode,
          readAlongMode: ReadAlongMode.sentence,
          swipeToFlipEnabled: true,
          player: player,
          initialAlignment: _makeAlignment(),
          clock: clock,
          wordsPerPageOverride: 6,
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'PageTurnMode.none follows adjacent and non-adjacent narration turns instantly',
    (tester) async {
      final store = LibraryStore(storage: _StubLibraryStorage());
      final player = _FakeAudioPlayer();
      final now = DateTime.utc(2026, 1, 1, 12);
      addTearDown(store.dispose);
      addTearDown(player.dispose);

      await pumpReader(
        tester,
        store: store,
        player: player,
        pageTurnMode: PageTurnMode.none,
        clock: () => now,
      );

      expect(_pageText('AlphaZero'), findsOneWidget);

      // Adjacent narration follow: page 0 -> page 1 switches immediately.
      player.emitNarration(playing: true, seconds: 10.5);
      await tester.pump();
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(_pageText('AlphaZero'), findsNothing);
      expect(find.byType(ShaderBuilder), findsNothing);

      // Non-adjacent narration follow: page 1 -> page 3 switches immediately
      // without suspending follow after the prior automatic turn.
      player.emitPositionTick(30.5);
      await tester.pump();
      expect(_pageText('DeltaThree'), findsOneWidget);
      expect(_pageText('BetaOne'), findsNothing);
      expect(find.byType(ShaderBuilder), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'PageTurnMode.slide animates adjacent and non-adjacent narration page turns',
    (tester) async {
      final store = LibraryStore(storage: _StubLibraryStorage());
      final player = _FakeAudioPlayer();
      final now = DateTime.utc(2026, 1, 1, 12);
      addTearDown(store.dispose);
      addTearDown(player.dispose);

      await pumpReader(
        tester,
        store: store,
        player: player,
        pageTurnMode: PageTurnMode.slide,
        clock: () => now,
      );

      expect(_pageText('AlphaZero'), findsOneWidget);

      // Adjacent follow: page 0 -> page 1 shows both pages mid-slide.
      player.emitNarration(playing: true, seconds: 10.5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_pageText('AlphaZero'), findsOneWidget);
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(find.byType(ShaderBuilder), findsNothing);
      await tester.pumpAndSettle();
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(_pageText('AlphaZero'), findsNothing);

      // Non-adjacent follow: page 1 -> page 3 also animates through slide.
      player.emitPositionTick(30.5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(_pageText('DeltaThree'), findsOneWidget);
      expect(find.byType(ShaderBuilder), findsNothing);
      await tester.pumpAndSettle();
      expect(_pageText('DeltaThree'), findsOneWidget);
      expect(_pageText('BetaOne'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'PageTurnMode.curl follows adjacent and non-adjacent narration turns cleanly',
    (tester) async {
      final store = LibraryStore(storage: _StubLibraryStorage());
      final player = _FakeAudioPlayer();
      final now = DateTime.utc(2026, 1, 1, 12);
      addTearDown(store.dispose);
      addTearDown(player.dispose);

      await pumpReader(
        tester,
        store: store,
        player: player,
        pageTurnMode: PageTurnMode.curl,
        clock: () => now,
      );

      expect(_pageText('AlphaZero'), findsOneWidget);

      player.emitNarration(playing: true, seconds: 10.5);
      await tester.pumpAndSettle();
      expect(_pageText('BetaOne'), findsOneWidget);

      player.emitPositionTick(30.5);
      await tester.pumpAndSettle();
      expect(_pageText('DeltaThree'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'manual page turn suspends narration follow for 4s and resumes afterward',
    (tester) async {
      final store = LibraryStore(storage: _StubLibraryStorage());
      final player = _FakeAudioPlayer();
      var now = DateTime.utc(2026, 1, 1, 12);
      addTearDown(store.dispose);
      addTearDown(player.dispose);

      await pumpReader(
        tester,
        store: store,
        player: player,
        pageTurnMode: PageTurnMode.slide,
        clock: () => now,
      );

      // Start playing on page 0.
      player.emitNarration(playing: true, seconds: 0.5);
      await tester.pump();
      expect(_pageText('AlphaZero'), findsOneWidget);

      // User manually turns ahead to page 1 via keyboard arrow key.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(_pageText('BetaOne'), findsOneWidget);

      // Within the 4s manual suspension window, narration still on page 0
      // must NOT snap the user back.
      now = now.add(const Duration(seconds: 2));
      player.emitPositionTick(1.0);
      await tester.pumpAndSettle();
      expect(_pageText('BetaOne'), findsOneWidget);

      // Once the 4s suspension expires, follow resumes and slides back to page 0.
      now = now.add(const Duration(seconds: 3));
      player.emitPositionTick(1.5);
      await tester.pumpAndSettle();
      expect(_pageText('AlphaZero'), findsOneWidget);

      // Edge tap manual turn also suspends follow, and resumes immediately
      // when narration enters the user's chosen page.
      final pagerRect = tester.getRect(find.byType(CurlPageView));
      await tester.tapAt(Offset(pagerRect.right - 20, pagerRect.center.dy));
      await tester.pumpAndSettle();
      expect(_pageText('BetaOne'), findsOneWidget);

      // Narration enters page 1 (currently visible) -> clears suspension.
      now = now.add(const Duration(seconds: 1));
      player.emitPositionTick(10.5);
      await tester.pump();

      // Narration moves to page 2 -> follows immediately without waiting 4s.
      player.emitPositionTick(20.5);
      await tester.pumpAndSettle();
      expect(_pageText('GammaTwo'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'narration retries page follow in newly selected mode after an in-flight follow is dropped',
    (tester) async {
      final store = LibraryStore(storage: _StubLibraryStorage());
      final player = _FakeAudioPlayer();
      final now = DateTime.utc(2026, 1, 1, 12);
      var mode = PageTurnMode.slide;
      late StateSetter updateMode;
      addTearDown(store.dispose);
      addTearDown(player.dispose);

      tester.view.physicalSize = const Size(420, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: StatefulBuilder(
            builder: (_, setState) {
              updateMode = setState;
              return ReaderScreen(
                store: store,
                book: _makeBook(),
                pageTurnMode: mode,
                readAlongMode: ReadAlongMode.sentence,
                swipeToFlipEnabled: true,
                player: player,
                initialAlignment: _makeAlignment(),
                clock: () => now,
                wordsPerPageOverride: 6,
              );
            },
          ),
        ),
      );
      await tester.pump();
      expect(_pageText('AlphaZero'), findsOneWidget);

      // Start an animated slide follow turn from page 0 to page 1.
      player.emitNarration(playing: true, seconds: 10.5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(_pageText('AlphaZero'), findsOneWidget);
      expect(_pageText('BetaOne'), findsOneWidget);

      // Switch pageTurnMode mid-flight: CurlPageView resets transient state and
      // drops the in-flight follow without calling onPageChanged.
      updateMode(() => mode = PageTurnMode.none);
      await tester.pumpAndSettle();
      expect(_pageText('AlphaZero'), findsOneWidget);
      expect(_pageText('BetaOne'), findsNothing);

      // Because .whenComplete cleared _pendingFollowTurn, the next narration
      // tick retries immediately and completes in the newly selected None mode.
      player.emitPositionTick(10.8);
      await tester.pump();
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(_pageText('AlphaZero'), findsNothing);
      expect(find.byType(ShaderBuilder), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'superseded in-flight follow does not suspend or persist progress and retries immediately if dropped',
    (tester) async {
      final store = _CountingLibraryStore(storage: _StubLibraryStorage());
      final player = _FakeAudioPlayer();
      var now = DateTime.utc(2026, 1, 1, 12);
      var mode = PageTurnMode.slide;
      late StateSetter updateMode;
      addTearDown(store.dispose);
      addTearDown(player.dispose);

      tester.view.physicalSize = const Size(420, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: StatefulBuilder(
            builder: (_, setState) {
              updateMode = setState;
              return ReaderScreen(
                store: store,
                book: _makeBook(),
                pageTurnMode: mode,
                readAlongMode: ReadAlongMode.sentence,
                swipeToFlipEnabled: true,
                player: player,
                initialAlignment: _makeAlignment(),
                clock: () => now,
                wordsPerPageOverride: 6,
              );
            },
          ),
        ),
      );
      await tester.pump();
      final savesBefore = store.persistProgressCalls;

      // Start slide follow 0 -> 1 and stop mid-flight.
      player.emitNarration(playing: true, seconds: 10.5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(_pageText('AlphaZero'), findsOneWidget);
      expect(_pageText('BetaOne'), findsOneWidget);

      // Supersede mid-flight with a follow tick to page 2: commits page 1
      // synchronously without treating it as a manual turn (no persist, no 4s
      // suspend), then slides cleanly to page 2.
      player.emitPositionTick(20.5);
      await tester.pump();
      expect(store.persistProgressCalls, savesBefore);
      await tester.pump(const Duration(milliseconds: 60));
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(_pageText('GammaTwo'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(_pageText('GammaTwo'), findsOneWidget);
      expect(store.persistProgressCalls, savesBefore);

      // Start follow 2 -> 3 within 1s (proving no false 4s suspension), then
      // supersede mid-flight toward page 1 and drop that replacing turn via a
      // mode switch. Next tick retries page 1 immediately without 4s block.
      now = now.add(const Duration(seconds: 1));
      player.emitPositionTick(30.5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(_pageText('GammaTwo'), findsOneWidget);
      expect(_pageText('DeltaThree'), findsOneWidget);

      player.emitPositionTick(10.5);
      await tester.pump();
      expect(store.persistProgressCalls, savesBefore);

      updateMode(() => mode = PageTurnMode.none);
      await tester.pumpAndSettle();
      expect(_pageText('DeltaThree'), findsOneWidget);

      now = now.add(const Duration(seconds: 1));
      player.emitPositionTick(10.8);
      await tester.pump();
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(store.persistProgressCalls, savesBefore);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'returning to origin page mid-follow reverses directly without committing target or persisting',
    (tester) async {
      final store = _CountingLibraryStore(storage: _StubLibraryStorage());
      final player = _FakeAudioPlayer();
      var now = DateTime.utc(2026, 1, 1, 12);
      addTearDown(store.dispose);
      addTearDown(player.dispose);

      await pumpReader(
        tester,
        store: store,
        player: player,
        pageTurnMode: PageTurnMode.slide,
        clock: () => now,
      );

      final controller =
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller;
      final savesBefore = store.persistProgressCalls;
      expect(controller.page, 0);

      // Start slide follow 0 -> 1 and pause mid-flight.
      player.emitNarration(playing: true, seconds: 10.5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(controller.page, 0);
      expect(controller.effectivePage, 1);
      expect(_pageText('AlphaZero'), findsOneWidget);
      expect(_pageText('BetaOne'), findsOneWidget);

      // Narration skips back to origin page 0 mid-flight: enters pager's
      // reverse-to-origin path immediately without committing page 1.
      player.emitPositionTick(0.5);
      await tester.pump();
      expect(controller.page, 0);
      expect(controller.effectivePage, 0);

      await tester.pump(const Duration(milliseconds: 60));
      expect(controller.page, 0);
      expect(_pageText('AlphaZero'), findsOneWidget);
      expect(_pageText('BetaOne'), findsOneWidget);

      await tester.pumpAndSettle();
      expect(controller.page, 0);
      expect(_pageText('AlphaZero'), findsOneWidget);
      expect(_pageText('BetaOne'), findsNothing);
      expect(store.persistProgressCalls, savesBefore);

      // Follow remains unsuspended and immediately follows a subsequent turn.
      now = now.add(const Duration(seconds: 1));
      player.emitPositionTick(10.5);
      await tester.pumpAndSettle();
      expect(controller.page, 1);
      expect(_pageText('BetaOne'), findsOneWidget);
      expect(store.persistProgressCalls, savesBefore);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
