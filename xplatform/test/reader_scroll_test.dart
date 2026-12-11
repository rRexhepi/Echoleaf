import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/paginator.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'support/temp_dir.dart';

class _TempLibraryStorage extends LibraryStorage {
  _TempLibraryStorage()
      : _dir = Directory.systemTemp.createTempSync('echoleaf-scroll-test-');

  final Directory _dir;

  @override
  Future<Directory> bookDir(String id) async {
    final d = Directory('${_dir.path}/$id');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  @override
  Future<List<StoredBook>> loadAll() async => const [];

  @override
  Future<void> save(StoredBook book) async {}

  Future<void> cleanup() async {
    if (_dir.existsSync()) {
      await deleteTempDirBestEffort(_dir);
    }
  }
}

class _TrackingLibraryStore extends LibraryStore {
  _TrackingLibraryStore({required super.storage});

  int persistProgressCalls = 0;
  int? lastSegmentIndex;
  int? lastPageInChapter;
  int? lastWordIndex;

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
    lastSegmentIndex = segmentIndex;
    lastPageInChapter = pageInChapter;
    lastWordIndex = wordIndex;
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
  final Duration _duration = const Duration(seconds: 600);
  final _posController = StreamController<Duration>.broadcast(sync: true);
  final List<double> seekCalls = [];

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
  }) =>
      _posController.stream;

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
    seekCalls.add(seconds);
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

  bool _disposed = false;

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _posController.close();
    super.dispose();
  }
}

/// Builds a tall multi-chapter book with uniquely tagged paragraphs so tests
/// can pinpoint exact paragraphs and segment-local word indices.
({StoredBook book, AlignmentMap alignment, List<int> ch1ParaStarts, List<int> ch2ParaStarts})
    _makeLongMultiChapterBook({int ch1Paragraphs = 18, int ch2Paragraphs = 12}) {
  String buildParagraph(String prefix, int index) {
    final filler = List<String>.generate(
      14,
      (w) => 'w${index}_$w',
    ).join(' ');
    return '$prefix$index $filler.';
  }

  final ch1Text = [
    for (var i = 0; i < ch1Paragraphs; i++) buildParagraph('ParaOne_', i),
  ].join('\n\n');
  final ch2Text = [
    for (var i = 0; i < ch2Paragraphs; i++) buildParagraph('ParaTwo_', i),
  ].join('\n\n');

  final ch1Parsed = splitSegmentParagraphsWithOffsets(ch1Text);
  final ch2Parsed = splitSegmentParagraphsWithOffsets(ch2Text);
  final ch1Starts = [for (final p in ch1Parsed) p.startWordIndex];
  final ch2Starts = [for (final p in ch2Parsed) p.startWordIndex];

  final words = <WordAnchor>[];
  final sentences = <SentenceAnchor>[];
  var t = 0.0;
  var audioIdx = 0;
  for (var i = 0; i < ch1Starts.length; i++) {
    words.add(WordAnchor(
      segmentId: 'ch1',
      wordIndex: ch1Starts[i],
      startSeconds: t,
      endSeconds: t + 1.0,
      audioIndex: audioIdx++,
      confidence: 1.0,
    ));
    sentences.add(SentenceAnchor(
      segmentId: 'ch1',
      sentenceIndex: i,
      startSeconds: t,
      endSeconds: t + 9.0,
    ));
    t += 10.0;
  }
  for (var i = 0; i < ch2Starts.length; i++) {
    words.add(WordAnchor(
      segmentId: 'ch2',
      wordIndex: ch2Starts[i],
      startSeconds: t,
      endSeconds: t + 1.0,
      audioIndex: audioIdx++,
      confidence: 1.0,
    ));
    sentences.add(SentenceAnchor(
      segmentId: 'ch2',
      sentenceIndex: i,
      startSeconds: t,
      endSeconds: t + 9.0,
    ));
    t += 10.0;
  }

  final book = StoredBook(
    id: 'scroll-book',
    title: 'Scroll Novel',
    author: 'Jane Author',
    segments: [
      TextSegment(id: 'ch1', title: 'Chapter 1: Opening', text: ch1Text),
      TextSegment(id: 'ch2', title: 'Chapter 2: Journey', text: ch2Text),
    ],
    addedAt: DateTime.utc(2026),
  );

  final alignment = AlignmentMap(
    words: words,
    sentences: sentences,
    createdAt: DateTime.utc(2026),
    modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
  );

  return (
    book: book,
    alignment: alignment,
    ch1ParaStarts: ch1Starts,
    ch2ParaStarts: ch2Starts,
  );
}

Finder _richTextContaining(String marker) =>
    find.textContaining(marker, findRichText: true);

Future<void> _openParagraphMenuAt(WidgetTester tester, Finder target) async {
  final center = tester.getCenter(target);
  final mouse = await tester.createGesture(
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await mouse.down(center);
  await mouse.up();
  await tester.pumpAndSettle();
}

void main() {
  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
  });

  testWidgets(
    'scroll mode renders continuous paragraphs, cover without literal Cover, chapter opening, and exact source annotation offsets',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      final book = StoredBook(
        id: 'cover-and-opening',
        title: 'Mockingbird Classic',
        author: 'Harper Writer',
        segments: const [
          TextSegment(id: 'cover', title: 'Cover', text: 'Cover'),
          TextSegment(
            id: 'ch01_split_000',
            title: 'ch01_split_000',
            text: 'Chapter 1\n\n'
                'FirstBodyParagraph begins the story cleanly.\n\n'
                'SecondBodyParagraph continues without a page break.\n\n'
                'ThirdBodyParagraph carries an exact annotation.',
          ),
        ],
        addedAt: DateTime.utc(2026),
      );

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 760);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: book,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Cover segment renders book title/author typographic cover, never literal "Cover"
      // inside the cover page surface, and never mounts CurlPageView.
      expect(find.byType(CurlPageView), findsNothing);
      final coverSurface =
          find.byKey(const ValueKey(('reader-scroll-cover', 'cover')));
      expect(coverSurface, findsOneWidget);
      expect(
        find.descendant(
          of: coverSurface,
          matching: find.text('Mockingbird Classic'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: coverSurface, matching: find.text('Harper Writer')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: coverSurface, matching: find.text('Cover')),
        findsNothing,
      );

      // The audio controls are drawn over the page bottom while they show
      // (brief 40 C1): scroll the footer out from under them, then advance
      // from cover to chapter 1 via its button.
      final nextChapter = find.byKey(const ValueKey('scroll-next-chapter'));
      final controls = find.text('No audiobook attached');
      expect(
        tester.getRect(nextChapter).overlaps(tester.getRect(controls)),
        isTrue,
      );
      // A short scroll brings it out, under a quarter screen so the controls
      // stay.
      await tester.drag(coverSurface, const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(controls, findsOneWidget);
      expect(
        tester.getRect(nextChapter).bottom,
        lessThan(tester.getRect(controls).top),
      );
      await tester.tap(nextChapter);
      await tester.pumpAndSettle();

      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.byType(CurlPageView), findsNothing);
      // Filename-like title is sanitized; duplicate leading "Chapter 1" is suppressed.
      expect(find.text('ch01_split_000'), findsNothing);
      expect(find.text('Chapter 1'), findsWidgets);
      expect(_richTextContaining('FirstBodyParagraph'), findsOneWidget);
      expect(_richTextContaining('SecondBodyParagraph'), findsOneWidget);
      expect(_richTextContaining('ThirdBodyParagraph'), findsOneWidget);

      // Verify paragraph 3's right-click menu saves exact segment-local source
      // paragraphIndex == 3 (NOT shifted to 2 even though leading duplicate
      // heading paragraph 0 was suppressed).
      final thirdParaFinder = _richTextContaining('ThirdBodyParagraph');
      await _openParagraphMenuAt(tester, thirdParaFinder);

      // Tap Bookmark in the paragraph menu.
      await tester.tap(find.text('Bookmark'));
      // Allow async AnnotationStore.add -> File.writeAsString to complete on the
      // real IO event loop while pumping FakeAsync microtasks.
      String savedJson = '';
      for (var i = 0; i < 20; i++) {
        await tester.pump();
        savedJson = await tester.runAsync(() async {
              final bookDir = await storage.bookDir(book.id);
              final annFile = File('${bookDir.path}/annotations.json');
              if (annFile.existsSync()) {
                final text = annFile.readAsStringSync();
                if (text.isNotEmpty) return text;
              }
              await Future<void>.delayed(const Duration(milliseconds: 20));
              return '';
            }) ??
            '';
        if (savedJson.isNotEmpty) break;
      }
      await tester.pumpAndSettle();

      // Bookmark icon renders on paragraph 3 and annotations.json records exact
      // segment-local source paragraphIndex == 3 (unshifted by skipped heading).
      // The paragraph's mark, not the header's filled button.
      expect(
        find.descendant(
          of: find.byType(CustomScrollView),
          matching: find.byKey(
            const ValueKey<String>('paragraph-bookmark-mark'),
          ),
        ),
        findsOneWidget,
      );
      expect(savedJson, contains('"segmentId":"ch01_split_000"'));
      expect(savedJson, contains('"paragraphIndex":3'));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'scroll follow advances smoothly down lines, deduplicates in-flight ticks, and jumps across chapters without persisting per follow',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      final now = DateTime.utc(2026, 1, 1, 12);
      final fixture = _makeLongMultiChapterBook();
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            initialAlignment: fixture.alignment,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final scrollView =
          tester.widget<CustomScrollView>(find.byType(CustomScrollView));
      final controller = scrollView.controller!;
      final savesBefore = store.persistProgressCalls;

      // Start narrating paragraph 0 (already inside the reading viewport).
      player.emitNarration(playing: true, seconds: 0.5);
      await tester.pump();
      expect(controller.offset, closeTo(0.0, 1.0));

      // Rapid ticks on the same paragraph stay steady (no micro-scrolls).
      player.emitPositionTick(1.0);
      player.emitPositionTick(1.5);
      await tester.pump(const Duration(milliseconds: 50));
      expect(controller.offset, closeTo(0.0, 1.0));

      // Advance narration to paragraph 3 (below the comfort bottom, mounted in cacheExtent).
      player.emitPositionTick(30.5);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      final midFlightOffset = controller.offset;
      expect(midFlightOffset, greaterThan(0.0));

      // Additional rapid ticks on the same paragraph mid-flight must not reset
      // the in-flight animation backward.
      player.emitPositionTick(30.7);
      player.emitPositionTick(30.9);
      await tester.pump(const Duration(milliseconds: 80));
      expect(controller.offset, greaterThanOrEqualTo(midFlightOffset));

      await tester.pumpAndSettle();
      expect(_richTextContaining('ParaOne_3'), findsOneWidget);
      final settledRect = tester.getRect(_richTextContaining('ParaOne_3'));
      // Paragraph 3 should sit comfortably in the upper-middle reading zone.
      expect(settledRect.top, greaterThan(40));
      expect(settledRect.top, lessThan(450));
      // Follow scrolls do not hammer disk with persistProgress.
      expect(store.persistProgressCalls, savesBefore);

      // Far jump within the same long chapter (unmounted paragraph 14) re-centers
      // lazily in one frame without eager layout or persisting progress.
      player.emitPositionTick(140.5);
      await tester.pumpAndSettle();
      expect(_richTextContaining('ParaOne_14'), findsOneWidget);
      expect(store.persistProgressCalls, savesBefore);

      // Cross-chapter jump into chapter 2, paragraph 4!
      final ch2Para4Time = (fixture.ch1ParaStarts.length + 4) * 10.0 + 0.5;
      player.emitPositionTick(ch2Para4Time);
      await tester.pumpAndSettle();
      expect(_richTextContaining('ParaTwo_4'), findsOneWidget);
      expect(_richTextContaining('ParaOne_14'), findsNothing);
      expect(store.persistProgressCalls, savesBefore);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'manual scroll suspends follow for 4s, persists word anchor, resumes on expiry and early re-entry',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      var now = DateTime.utc(2026, 1, 1, 12);
      final fixture = _makeLongMultiChapterBook();
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            initialAlignment: fixture.alignment,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Start playing at paragraph 0.
      player.emitNarration(playing: true, seconds: 0.5);
      await tester.pump();
      final savesBeforeDrag = store.persistProgressCalls;

      // User drags down significantly into the chapter.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -900));
      await tester.pumpAndSettle();

      final scrollView =
          tester.widget<CustomScrollView>(find.byType(CustomScrollView));
      final offsetAfterDrag = scrollView.controller!.offset;
      expect(offsetAfterDrag, greaterThan(400));
      // Manual scroll persisted updated non-zero word anchor.
      expect(store.persistProgressCalls, greaterThan(savesBeforeDrag));
      expect(store.lastWordIndex, isNotNull);
      expect(store.lastWordIndex!, greaterThan(0));

      // Within 4s suspension, audio ticks on paragraph 0 must NOT yank user back.
      now = now.add(const Duration(seconds: 2));
      player.emitPositionTick(1.0);
      await tester.pumpAndSettle();
      expect(scrollView.controller!.offset, closeTo(offsetAfterDrag, 2.0));

      // Once 4s suspension expires, follow resumes and returns to paragraph 0.
      now = now.add(const Duration(seconds: 3));
      player.emitPositionTick(1.5);
      await tester.pumpAndSettle();
      expect(_richTextContaining('ParaOne_0'), findsOneWidget);
      expect(scrollView.controller!.offset, lessThan(150));

      // Now test early re-entry: drag down into the chapter, find whichever
      // paragraph is comfortably centered in the viewport, then advance
      // narration into that paragraph within 1s -> clears 4s suspension so
      // moving further ahead follows immediately without waiting 4s.
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -850));
      await tester.pumpAndSettle();

      now = now.add(const Duration(seconds: 1));
      int? midPara;
      for (var p = 1; p < fixture.ch1ParaStarts.length - 4; p++) {
        final f = _richTextContaining('ParaOne_$p');
        if (f.evaluate().isEmpty) continue;
        final r = tester.getRect(f);
        if (r.top >= 120 && r.bottom <= 480) {
          midPara = p;
          break;
        }
      }
      expect(midPara, isNotNull);

      // Narration enters the comfortable zone of user's viewport -> clears 4s suspend.
      player.emitPositionTick(midPara! * 10.0 + 0.5);
      await tester.pump();

      // Immediately advance narration 4 paragraphs further (still < 4s since drag).
      final farPara = midPara + 4;
      now = now.add(const Duration(milliseconds: 500));
      player.emitPositionTick(farPara * 10.0 + 0.5);
      await tester.pumpAndSettle();
      expect(_richTextContaining('ParaOne_$farPara'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'scroll follow does not yank during active drag, open paragraph menu, or unrelated AudioCoordinator book',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      final now = DateTime.utc(2026, 1, 1, 12);
      final fixture = _makeLongMultiChapterBook();
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            initialAlignment: fixture.alignment,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;

      // 1. Open paragraph menu on paragraph 0 -> follow is held while menu is open.
      await _openParagraphMenuAt(tester, _richTextContaining('ParaOne_0'));
      expect(find.text('Bookmark'), findsOneWidget);

      player.emitNarration(playing: true, seconds: 30.5); // paragraph 3
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.offset, closeTo(0.0, 1.0));

      // Dismiss menu -> next audio tick resumes follow smoothly to paragraph 3.
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      player.emitPositionTick(30.8);
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(200));

      // 2. Active text selection holds follow so audio ticks never yank.
      final editable = tester.state<EditableTextState>(
        find.byType(EditableText).first,
      );
      editable.userUpdateTextEditingValue(
        editable.textEditingValue.copyWith(
          selection: const TextSelection(baseOffset: 0, extentOffset: 8),
        ),
        SelectionChangedCause.drag,
      );
      await tester.pump();
      final offsetWithSelection = controller.offset;
      player.emitPositionTick(60.5); // paragraph 6
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.offset, closeTo(offsetWithSelection, 2.0));

      // Clear selection -> follow resumes.
      editable.userUpdateTextEditingValue(
        editable.textEditingValue.copyWith(
          selection: const TextSelection.collapsed(offset: 0),
        ),
        SelectionChangedCause.tap,
      );
      await tester.pump();

      // 3. While user holds an active finger drag, follow must not yank.
      final gesture = await tester.startGesture(const Offset(200, 400));
      await gesture.moveBy(const Offset(0, 120));
      await tester.pump();
      final offsetDuringDrag = controller.offset;
      player.emitPositionTick(50.5); // paragraph 5
      await tester.pump(const Duration(milliseconds: 100));
      expect(controller.offset, closeTo(offsetDuringDrag, 2.0));
      await gesture.up();
      await tester.pumpAndSettle();

      await tester.pumpWidget(const SizedBox.shrink());

      // 3. AudioCoordinator gating: another book playing never scrolls this book.
      final coordinator = AudioCoordinator(store: store, player: player);
      addTearDown(coordinator.dispose);
      final otherBook = StoredBook(
        id: 'other-book',
        title: 'Other Book',
        author: 'Other',
        segments: const [TextSegment(id: 'o1', text: 'Other book text.')],
        audioPath: '/tmp/fake-other.mp3',
        addedAt: DateTime.utc(2026),
      );
      await coordinator.switchToBook(otherBook, autoPlay: true);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book,
            audioCoordinator: coordinator,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            initialAlignment: fixture.alignment,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gatedController = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      player.emitPositionTick(80.5); // paragraph 8
      await tester.pumpAndSettle();
      expect(gatedController.offset, closeTo(0.0, 1.0));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pages -> scroll -> resize -> pages preserves exact source word anchor without drift',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      final fixture = _makeLongMultiChapterBook(ch1Paragraphs: 45);
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: false);

      tester.view.physicalSize = const Size(420, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book,
            pageTurnMode: PageTurnMode.none,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(CurlPageView), findsOneWidget);

      // Flip forward 2 pages via keyboard in measured pagination.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();

      final pageBeforeScroll =
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page;
      final anchorWordBeforeScroll = store.lastWordIndex;
      expect(pageBeforeScroll, 2);
      expect(anchorWordBeforeScroll, isNotNull);
      expect(anchorWordBeforeScroll!, greaterThan(0));

      // Find which paragraph holds anchorWordBeforeScroll.
      var expectedParaIdx = 0;
      for (var i = 0; i < fixture.ch1ParaStarts.length; i++) {
        if (fixture.ch1ParaStarts[i] <= anchorWordBeforeScroll) {
          expectedParaIdx = i;
        }
      }

      // Switch Pages -> Scroll.
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: true);
      await tester.pumpAndSettle();

      expect(find.byType(CurlPageView), findsNothing);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(_richTextContaining('ParaOne_$expectedParaIdx'), findsOneWidget);

      // Resize viewport and change margins while in scroll mode -> zero drift.
      tester.view.physicalSize = const Size(360, 600);
      await tester.pumpAndSettle();
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(margins: ReaderMargins.wide);
      await tester.pumpAndSettle();
      expect(_richTextContaining('ParaOne_$expectedParaIdx'), findsOneWidget);

      // Restore viewport & margins, then switch Scroll -> Pages.
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(margins: ReaderMargins.normal);
      tester.view.physicalSize = const Size(420, 720);
      await tester.pumpAndSettle();

      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: false);
      await tester.pumpAndSettle();

      expect(find.byType(CurlPageView), findsOneWidget);
      final pageAfterRoundTrip =
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page;
      expect(pageAfterRoundTrip, pageBeforeScroll);

      // Now switch to scroll, manually scroll further down, and return to pages:
      // pages must advance to the new scrolled-to word's page.
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: true);
      await tester.pumpAndSettle();

      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1000));
      await tester.pumpAndSettle();
      final wordAfterManualScroll = store.lastWordIndex!;
      expect(wordAfterManualScroll, greaterThan(anchorWordBeforeScroll));

      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: false);
      await tester.pumpAndSettle();

      final pageAfterManualScroll =
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page;
      expect(pageAfterManualScroll, greaterThan(pageBeforeScroll));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'long novel in scroll mode uses lazy rendering without eager whole-book pagination',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      final paginatedSegments = <String>[];
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      final hugeChapterText = [
        for (var p = 0; p < 80; p++)
          'LazyPara_$p ${List<String>.filled(30, 'novel').join(' ')}.',
      ].join('\n\n');

      final segments = [
        for (var c = 0; c < 40; c++)
          TextSegment(
            id: 'chap_$c',
            title: 'Chapter ${c + 1}',
            text: c == 0 ? hugeChapterText : 'Chapter ${c + 1} prose content.',
          ),
      ];

      final book = StoredBook(
        id: 'long-novel',
        title: 'War and Peace',
        author: 'Leo Tolstoy',
        segments: segments,
        addedAt: DateTime.utc(2026),
      );

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: book,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            onSegmentPaginated: paginatedSegments.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Zero chapters were eagerly paginated when opening in scroll mode.
      expect(paginatedSegments, isEmpty);
      // Opening paragraphs are mounted, while far-off paragraph 75 is NOT built.
      expect(_richTextContaining('LazyPara_0'), findsOneWidget);
      expect(_richTextContaining('LazyPara_75'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'pending seek from Play from here ignores stale pre-seek ticks and resumes follow on arrival',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      var now = DateTime.utc(2026, 1, 1, 12);
      final fixture = _makeLongMultiChapterBook();
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book.copyWith(audioPath: '/tmp/scroll-book.m4a'),
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            initialAlignment: fixture.alignment,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Start playing near paragraph 0, then manually drag down to paragraph 4.
      player.emitNarration(playing: true, seconds: 0.5);
      await tester.pump();
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -650));
      await tester.pumpAndSettle();

      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final offsetAtMidChapter = controller.offset;
      expect(offsetAtMidChapter, greaterThan(250));

      // Open paragraph menu on a visible mid-chapter paragraph and tap Play from here.
      final visiblePara = _richTextContaining('ParaOne_3');
      expect(visiblePara, findsOneWidget);
      await _openParagraphMenuAt(tester, visiblePara);
      await tester.tap(find.text('Play from Here'));
      await tester.pumpAndSettle();

      expect(player.seekCalls, isNotEmpty);
      final soughtSeconds = player.seekCalls.last;
      expect(soughtSeconds, closeTo(30.0, 1.0));

      // Stale pre-seek tick from t = 0.5s must be ignored (must NOT yank back to top).
      now = now.add(const Duration(milliseconds: 200));
      player.emitPositionTick(0.5);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(offsetAtMidChapter, 2.0));

      // Playback arrives near soughtSeconds -> clears pending seek and suspension,
      // so advancing narration to paragraph 7 immediately follows without 4s wait.
      player.emitPositionTick(soughtSeconds + 0.2);
      await tester.pump();
      player.emitPositionTick(70.5);
      await tester.pumpAndSettle();
      expect(_richTextContaining('ParaOne_7'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'keyboard PageDown scrolls smoothly, suspends follow for 4s, and advances chapter at end',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      var now = DateTime.utc(2026, 1, 1, 12);
      final fixture = _makeLongMultiChapterBook(ch1Paragraphs: 4, ch2Paragraphs: 4);
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            initialAlignment: fixture.alignment,
            clock: () => now,
          ),
        ),
      );
      await tester.pumpAndSettle();

      player.emitNarration(playing: true, seconds: 0.5);
      await tester.pump();

      final controller = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      expect(controller.offset, closeTo(0.0, 1.0));

      // PageDown scrolls down smoothly and suspends follow.
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
      await tester.pumpAndSettle();
      final offsetAfterKey = controller.offset;
      expect(offsetAfterKey, greaterThan(100));

      // Within 4s suspension, tick at paragraph 0 does not yank back.
      now = now.add(const Duration(seconds: 1));
      player.emitPositionTick(0.8);
      await tester.pumpAndSettle();
      expect(controller.offset, closeTo(offsetAfterKey, 2.0));

      // Press PageDown until we cross from Chapter 1 into Chapter 2.
      for (var i = 0; i < 6; i++) {
        if (_richTextContaining('ParaTwo_0').evaluate().isNotEmpty) break;
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pumpAndSettle();
      }
      expect(_richTextContaining('ParaTwo_0'), findsOneWidget);
      expect(store.lastSegmentIndex, 1);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'scroll progress footer lazily computes Page X of Y for single-column viewport, tracks beyond page 1, and preserves mode across toggle and resize',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      final paginatedSegments = <String>[];
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      final ch1Text = [
        for (var i = 0; i < 36; i++)
          'ChapOne_$i ${List<String>.generate(14, (w) => 'w${i}_$w').join(' ')}.',
      ].join('\n\n');
      final ch2Text = [
        for (var i = 0; i < 16; i++)
          'ChapTwo_$i ${List<String>.generate(14, (w) => 't${i}_$w').join(' ')}.',
      ].join('\n\n');

      final segments = [
        TextSegment(id: 'chap_0', title: 'Chapter 1: First', text: ch1Text),
        TextSegment(id: 'chap_1', title: 'Chapter 2: Second', text: ch2Text),
        for (var c = 2; c < 20; c++)
          TextSegment(
            id: 'chap_$c',
            title: 'Chapter ${c + 1}',
            text: 'Unvisited chapter ${c + 1} prose content.',
          ),
      ];

      final book = StoredBook(
        id: 'scroll-progress-book',
        title: 'Progress Novel',
        author: 'Progress Author',
        segments: segments,
        addedAt: DateTime.utc(2026),
      );

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 700);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: book,
            pageTurnMode: PageTurnMode.none,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            onSegmentPaginated: paginatedSegments.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Default footer mode shows reading time and paginates ZERO chapters.
      final timeFooter = find.textContaining('min left in chapter');
      expect(timeFooter, findsOneWidget);
      expect(paginatedSegments, isEmpty);

      // Tap footer to cycle to Page X of Y: lazily measures ONLY chapter 0.
      await tester.tap(timeFooter);
      await tester.pumpAndSettle();

      final pageLabelRe = RegExp(r'^Page (\d+) of (\d+)$');
      ({int page, int total}) readPageFooter() {
        final matchFinder = find.byWidgetPredicate(
          (w) => w is Text && w.data != null && pageLabelRe.hasMatch(w.data!),
        );
        expect(matchFinder, findsOneWidget);
        final m = pageLabelRe.firstMatch(tester.widget<Text>(matchFinder).data!)!;
        return (page: int.parse(m.group(1)!), total: int.parse(m.group(2)!));
      }

      final initial = readPageFooter();
      expect(initial.page, 1);
      expect(initial.total, greaterThan(2));
      expect(paginatedSegments, ['chap_0']);

      // Scroll down well beyond page 1 in scroll mode: Page X advances past 1
      // using the cached chapter pagination (zero extra paginations).
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -1400));
      await tester.pumpAndSettle();

      final afterScroll = readPageFooter();
      expect(afterScroll.page, greaterThan(1));
      expect(afterScroll.total, initial.total);
      expect(paginatedSegments, ['chap_0']);

      // Toggle Scroll -> Pages: footer mode (`Page X of Y`) is preserved and
      // matches the exact same page X of Y on this single-column viewport.
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: false);
      await tester.pumpAndSettle();
      expect(find.byType(CurlPageView), findsOneWidget);

      final inPages = readPageFooter();
      expect(inPages.page, afterScroll.page);
      expect(inPages.total, afterScroll.total);

      // Toggle Pages -> Scroll: footer stays in `Page X of Y` mode with same X/Y.
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: true);
      await tester.pumpAndSettle();
      expect(find.byType(CustomScrollView), findsOneWidget);
      final backInScroll = readPageFooter();
      expect(backInScroll.page, afterScroll.page);
      expect(backInScroll.total, afterScroll.total);

      // Resize viewport (shorter height) while in scroll mode: footer preserves
      // `Page X of Y` mode and refreshes total page count for the new viewport.
      tester.view.physicalSize = const Size(420, 480);
      await tester.pumpAndSettle();
      final afterShorterResize = readPageFooter();
      expect(afterShorterResize.total, greaterThan(initial.total));
      expect(afterShorterResize.page, greaterThan(1));

      // Resize to a wide spread-eligible desktop viewport (1280x800): scroll
      // mode remains single-column and lazily measures ONLY chapter 0 under
      // single-column geometry without touching chapters 2..19.
      tester.view.physicalSize = const Size(1280, 800);
      await tester.pumpAndSettle();
      final atDesktop = readPageFooter();
      expect(atDesktop.page, greaterThanOrEqualTo(1));
      expect(atDesktop.total, greaterThan(1));
      expect(atDesktop.total, lessThan(afterShorterResize.total));
      expect(paginatedSegments.every((id) => id == 'chap_0' || id == 'chap_1'), isTrue);

      // Navigate to Chapter 2 via keyboard / next chapter: footer preserves
      // `Page X of Y` mode and updates to Chapter 2's page 1 of Y2.
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: true);
      await tester.pumpAndSettle();
      // Scroll to bottom and press Next chapter button.
      final nextBtn = find.byKey(const ValueKey('scroll-next-chapter'));
      for (var i = 0; i < 20; i++) {
        if (nextBtn.evaluate().isNotEmpty) break;
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await tester.pumpAndSettle();
      }
      expect(nextBtn, findsOneWidget);
      await tester.tap(nextBtn);
      await tester.pumpAndSettle();

      final inChap2 = readPageFooter();
      expect(inChap2.page, 1);
      expect(inChap2.total, greaterThan(1));
      expect(paginatedSegments.contains('chap_1'), isTrue);
      expect(paginatedSegments.contains('chap_2'), isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'scroll follow refreshes Page X of Y footer beyond page 1 without eagerly paginating unvisited chapters',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      final now = DateTime.utc(2026, 1, 1, 12);
      final fixture = _makeLongMultiChapterBook(ch1Paragraphs: 28, ch2Paragraphs: 8);
      final paginatedSegments = <String>[];
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: true);

      tester.view.physicalSize = const Size(420, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: fixture.book,
            pageTurnMode: PageTurnMode.slide,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
            initialAlignment: fixture.alignment,
            clock: () => now,
            onSegmentPaginated: paginatedSegments.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Switch footer to Page X of Y.
      await tester.tap(find.textContaining('min left in chapter'));
      await tester.pumpAndSettle();
      expect(paginatedSegments, ['ch1']);

      final pageLabelRe = RegExp(r'^Page (\d+) of (\d+)$');
      ({int page, int total}) readPageFooter() {
        final matchFinder = find.byWidgetPredicate(
          (w) => w is Text && w.data != null && pageLabelRe.hasMatch(w.data!),
        );
        expect(matchFinder, findsOneWidget);
        final m = pageLabelRe.firstMatch(tester.widget<Text>(matchFinder).data!)!;
        return (page: int.parse(m.group(1)!), total: int.parse(m.group(2)!));
      }

      final start = readPageFooter();
      expect(start.page, 1);
      expect(start.total, greaterThan(2));

      // Narrate paragraph 0 (comfort band) -> stays on Page 1, no extra pagination.
      player.emitNarration(playing: true, seconds: 0.5);
      await tester.pump();
      expect(readPageFooter().page, 1);
      expect(paginatedSegments, ['ch1']);

      // Advance narration down to paragraph 12 -> smooth/lazy follow updates
      // footer beyond page 1 using cached chapter pages.
      player.emitPositionTick(120.5);
      await tester.pumpAndSettle();
      final afterFollow = readPageFooter();
      expect(afterFollow.page, greaterThan(1));
      expect(afterFollow.total, start.total);
      expect(paginatedSegments, ['ch1']);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'front matter first paragraph without chapter opening aligns mid-paragraph anchor without topPadding offset drift',
    (tester) async {
      final storage = _TempLibraryStorage();
      final store = _TrackingLibraryStore(storage: storage);
      final player = _FakeAudioPlayer();
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        await storage.cleanup();
      });

      // Single very long paragraph in a front-matter segment (`Preface` ->
      // `opening.hasHeader == false`) spanning multiple pages so page 1 begins
      // mid-paragraph 0.
      final longSinglePara = List<String>.generate(
        260,
        (i) => 'frontword$i',
      ).join(' ');
      final book = StoredBook(
        id: 'front-matter-top-padding',
        title: 'Front Matter Book',
        author: 'Test Author',
        segments: [
          TextSegment(id: 'preface', title: 'Preface', text: longSinglePara),
        ],
        addedAt: DateTime.utc(2026),
      );

      activeReaderSettings.value = const ReaderSettings(scroll: false);

      tester.view.physicalSize = const Size(420, 680);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: book,
            pageTurnMode: PageTurnMode.none,
            readAlongMode: ReadAlongMode.sentence,
            player: player,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Advance to page 1 (which starts mid-paragraph 0 at word W > 0).
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      final midParaWord = store.lastWordIndex!;
      expect(midParaWord, greaterThan(10));

      // Switch Pages -> Scroll: item 0 has `topPadding` above paragraph 0, so
      // `initialScrollOffset` must include `topPadding` and place paragraph 0's
      // target line directly at the viewport top (not shifted down by topPadding).
      activeReaderSettings.value =
          activeReaderSettings.value.copyWith(scroll: true);
      await tester.pumpAndSettle();

      final scrollViewFinder = find.byType(CustomScrollView);
      final controller =
          tester.widget<CustomScrollView>(scrollViewFinder).controller!;
      final viewportTop = tester.getTopLeft(scrollViewFinder).dy;
      final textTop = tester.getTopLeft(find.byType(SelectableText).first).dy;
      final textTopInViewport = textTop - viewportTop;

      // Because `initialScrollOffset = topPadding + line.top`, the paragraph's
      // rendered `SelectableText` top must sit at `-line.top`, which is strictly
      // closer to 0 than `-controller.offset` by `topPadding` (14..24px).
      final impliedTopPadding = controller.offset - (-textTopInViewport);
      expect(impliedTopPadding, greaterThanOrEqualTo(14.0));
      expect(impliedTopPadding, lessThanOrEqualTo(24.0));

      // A tiny 1px manual drag & release must preserve the exact anchored word
      // (without drifting by a line due to uncompensated `topPadding`).
      await tester.drag(scrollViewFinder, const Offset(0, -1));
      await tester.pumpAndSettle();
      expect((store.lastWordIndex! - midParaWord).abs(), lessThanOrEqualTo(1));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
