import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType, SemanticsAction;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;

import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/audio/audiobook_chapters.dart';
import 'package:ink_and_echo/main.dart' show activeReadAlongMode;
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/bedside_face.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

class _FakePlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready;
  bool _playing;
  Duration _position;
  final Duration? _duration;
  double _rate = 1.0;
  String? _currentPath;
  Duration? _sleepRemaining;
  bool _hasSleepTimer = false;
  final StreamController<Duration> _posStream =
      StreamController<Duration>.broadcast();

  _FakePlayer({
    Duration position = const Duration(seconds: 2),
    Duration? duration = const Duration(minutes: 10),
    bool playing = false,
    bool ready = true,
  }) : _position = position,
       _duration = duration,
       _playing = playing,
       _ready = ready;

  @override
  bool get isReady => _ready;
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
  String? get currentPath => _currentPath;
  @override
  Duration? get sleepRemaining => _sleepRemaining;
  @override
  bool get hasSleepTimer => _hasSleepTimer;

  void setPosition(Duration d, {bool emitStream = false}) {
    _position = d;
    if (emitStream) {
      _posStream.add(d);
    } else {
      notifyListeners();
    }
  }

  void setSleepRemaining(Duration? d) {
    _sleepRemaining = d;
    _hasSleepTimer = d != null;
    notifyListeners();
  }

  void expireSleepTimer() {
    _sleepRemaining = null;
    _hasSleepTimer = false;
    _playing = false;
    notifyListeners();
  }

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => _posStream.stream;

  @override
  Future<void> initSession() async {}

  @override
  Future<void> loadFile(
    String path, {
    String? bookId,
    String? title,
    String? author,
  }) async {
    _currentPath = path;
    _ready = true;
    notifyListeners();
  }

  @override
  Duration? readyDurationFor(String? path) =>
      (_ready && path != null && path == _currentPath) ? _duration : null;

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
  Future<void> togglePlay() => _playing ? pause() : play();

  @override
  Future<void> seekSeconds(double seconds) async {
    final maxMs = _duration?.inMilliseconds;
    final ms = (seconds * 1000).round();
    _position = Duration(
      milliseconds: maxMs == null ? ms.clamp(0, 1 << 30) : ms.clamp(0, maxMs),
    );
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) =>
      seekSeconds((_position + delta).inMilliseconds / 1000.0);

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) => setSleepRemaining(duration);

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    await _posStream.close();
    super.dispose();
  }
}

class _InMemoryStorage extends LibraryStorage {
  final Map<String, StoredBook> _books = {};
  final Directory _dir = Directory.systemTemp.createTempSync(
    'echoleaf_bedside_test_',
  );

  Directory get rootDir => _dir;

  void cleanUp() {
    if (_dir.existsSync()) _dir.deleteSync(recursive: true);
  }

  @override
  Future<List<StoredBook>> loadAll() async => _books.values.toList();

  @override
  Future<StoredBook?> find(String id) async => _books[id];

  @override
  Future<Directory> bookDir(String id) async {
    final d = Directory('${_dir.path}/$id');
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  @override
  Future<void> save(StoredBook book) async => _books[book.id] = book;

  @override
  Future<void> delete(String id) async => _books.remove(id);
}

class _TrackingChapterLoader extends AudiobookChapterLoader {
  final AudiobookChapterLoader delegate;
  final VoidCallback onDone;

  const _TrackingChapterLoader({
    required super.storage,
    required this.delegate,
    required this.onDone,
  });

  @override
  Future<List<AudiobookChapter>> loadFor(
    StoredBook book, {
    double? durationSeconds,
  }) async {
    try {
      return await delegate.loadFor(book, durationSeconds: durationSeconds);
    } finally {
      onDone();
    }
  }
}

StoredBook _sampleBook({
  String id = 'giant',
  String title = 'The Selfish Giant',
  String author = 'Oscar Wilde',
  String? coverPath,
  String? audioPath,
  bool audioOnly = false,
  List<TextSegment>? segments,
}) => StoredBook(
  id: id,
  title: title,
  author: author,
  coverPath: coverPath,
  audioPath: audioPath ?? '/virtual/$id/book.m4b',
  segments: segments ??
      (audioOnly
          ? const []
          : const [
              TextSegment(
                id: 'ch1',
                title: 'Chapter 1',
                text:
                    'Every afternoon the children played here. '
                    'Soft green grass covered the garden.',
              ),
              TextSegment(
                id: 'ch2',
                title: 'Chapter 2',
                text: 'One day the Giant came back.',
              ),
            ]),
  addedAt: DateTime.utc(2026, 12, 7),
);

AlignmentMap _sampleAlignment() => AlignmentMap(
  createdAt: DateTime.utc(2026, 12, 7),
  modelIdentifier: 'base.en',
  words: const [
    WordAnchor(segmentId: 'ch1', wordIndex: 0, startSeconds: 1.0, endSeconds: 2.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 1, startSeconds: 2.0, endSeconds: 3.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 2, startSeconds: 3.0, endSeconds: 4.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 3, startSeconds: 4.0, endSeconds: 5.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 4, startSeconds: 5.0, endSeconds: 6.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 5, startSeconds: 6.0, endSeconds: 7.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 6, startSeconds: 7.0, endSeconds: 8.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 7, startSeconds: 8.0, endSeconds: 9.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 11, startSeconds: 12.0, endSeconds: 13.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch2', wordIndex: 0, startSeconds: 20.0, endSeconds: 21.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch2', wordIndex: 5, startSeconds: 30.0, endSeconds: 31.0, confidence: 0.95),
  ],
  sentences: const [
    SentenceAnchor(segmentId: 'ch1', sentenceIndex: 0, startSeconds: 1.0, endSeconds: 7.0),
    SentenceAnchor(segmentId: 'ch1', sentenceIndex: 1, startSeconds: 7.0, endSeconds: 13.0),
    SentenceAnchor(segmentId: 'ch2', sentenceIndex: 0, startSeconds: 20.0, endSeconds: 31.0),
  ],
);

Future<void> _tapPageSurface(WidgetTester tester) async {
  final rect = tester.getRect(find.byType(CurlPageView));
  await tester.tapAt(Offset(rect.center.dx, rect.top + 8));
  await tester.pump();
}

void main() {
  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
    activeReadAlongMode.value = ReadAlongMode.sentence;
  });

  test('BedsidePalette dims night themes with WCAG contrast floor and keeps light themes undimmed', () {
    const nightThemes = [
      ReaderTheme.slate,
      ReaderTheme.midnight,
      ReaderTheme.amberNight,
      ReaderTheme.dark,
      ReaderTheme.black,
    ];
    for (final theme in nightThemes) {
      final base = const ReaderSettings().copyWith(theme: theme).resolvePalette(
        Brightness.dark,
      );
      final dim = BedsidePalette.fromReaderPalette(base);
      expect(dim.isDimmed, isTrue, reason: '${theme.name} should dim');
      expect(dim.coverScrim.a, greaterThan(0), reason: '${theme.name} cover scrim');
      expect(
        readerRelativeLuminance(dim.background),
        lessThanOrEqualTo(readerRelativeLuminance(base.background)),
      );
      expect(
        readerRelativeLuminance(dim.sentenceInk),
        lessThan(readerRelativeLuminance(base.ink)),
      );
      expect(
        readerContrastRatio(dim.sentenceInk, dim.background),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.name} sentence ink contrast floor',
      );
      expect(
        readerContrastRatio(dim.secondaryInk, dim.background),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.name} secondary ink contrast floor',
      );
      expect(
        readerContrastRatio(dim.litWordInk, dim.litWordBackground),
        greaterThanOrEqualTo(4.5),
        reason: '${theme.name} lit word contrast floor',
      );
      expect(
        readerContrastRatio(dim.accent, dim.background),
        greaterThanOrEqualTo(3.0),
        reason: '${theme.name} accent contrast floor',
      );
    }

    // Low-contrast custom dark theme (~3.3:1) must not degrade below its base contrast.
    const lowContrastDark = ReaderPalette(
      background: Color(0xFF1A1A1A),
      ink: Color(0xFF707070),
      muted: Color(0xFF666666),
      accent: Color(0xFF887050),
      word: Color(0xFF342A1B),
      underline: Color(0xFF887050),
      chrome: Color(0xFF222222),
      line: Color(0xFF333333),
      isDark: true,
    );
    final customDim = BedsidePalette.fromReaderPalette(lowContrastDark);
    expect(
      readerContrastRatio(customDim.sentenceInk, customDim.background),
      greaterThanOrEqualTo(
        readerContrastRatio(lowContrastDark.ink, lowContrastDark.background),
      ),
    );
    expect(
      readerContrastRatio(customDim.secondaryInk, customDim.background),
      greaterThanOrEqualTo(
        readerContrastRatio(lowContrastDark.muted, lowContrastDark.background),
      ),
    );

    for (final theme in const [
      ReaderTheme.paper,
      ReaderTheme.white,
      ReaderTheme.sepia,
      ReaderTheme.sage,
      ReaderTheme.mist,
      ReaderTheme.blush,
    ]) {
      final base = const ReaderSettings().copyWith(theme: theme).resolvePalette(
        Brightness.light,
      );
      final bedside = BedsidePalette.fromReaderPalette(base);
      expect(bedside.isDimmed, isFalse, reason: '${theme.name} should not dim');
      expect(bedside.background, base.background);
      expect(bedside.coverScrim.a, 0.0);
    }
  });

  test('chapter progress resolves audio chapters, partial alignment frontier, outlier filtering, audio-only and missing duration', () {
    final chapters = const [
      AudiobookChapter(title: 'Opening', startSeconds: 0),
      AudiobookChapter(title: 'The Wall', startSeconds: 100),
    ];
    final ch1 = resolveBedsideChapterProgress(
      position: const Duration(seconds: 50),
      duration: const Duration(seconds: 300),
      audioChapters: chapters,
    );
    expect(ch1.label, 'Opening');
    expect(ch1.fraction, closeTo(0.5, 0.01));
    expect(ch1.percent, 50);
    expect(ch1.remaining, const Duration(seconds: 50));
    expect(ch1.isChapterScoped, isTrue);

    final ch2 = resolveBedsideChapterProgress(
      position: const Duration(seconds: 200),
      duration: const Duration(seconds: 300),
      audioChapters: chapters,
    );
    expect(ch2.label, 'The Wall');
    expect(ch2.fraction, closeTo(0.5, 0.01));

    // Partial alignment: ch1 has 12 words aligned up to 13s; ch2 is unaligned; book is 300s.
    final partialAlign = AlignmentMap(
      createdAt: DateTime.utc(2026, 12, 7),
      modelIdentifier: 'base.en',
      words: const [
        // Early low-confidence outlier at 0.0s must be ignored by shared loader filter.
        WordAnchor(segmentId: 'ch1', wordIndex: 0, startSeconds: 0.0, endSeconds: 0.5, confidence: 0.2),
        WordAnchor(segmentId: 'ch1', wordIndex: 0, startSeconds: 10.0, endSeconds: 11.0, confidence: 0.95),
        WordAnchor(segmentId: 'ch1', wordIndex: 1, startSeconds: 11.0, endSeconds: 12.0, confidence: 0.95),
        WordAnchor(segmentId: 'ch1', wordIndex: 2, startSeconds: 12.0, endSeconds: 13.0, confidence: 0.95),
      ],
      sentences: const [],
    );
    final partialTimeline = BedsideAlignedTimeline.build(
      _sampleBook().segments,
      partialAlign,
      durationSeconds: 300,
    );
    expect(partialTimeline.chapters.single.startSeconds, 10.0);
    expect(partialTimeline.hasUnalignedTrailingSegments, isTrue);

    // Inside partially aligned ch1 (word 2 of 12): honest word ratio (~25%), no fake frontier remaining time.
    final insidePartial = resolveBedsideChapterProgress(
      position: const Duration(seconds: 12),
      duration: const Duration(seconds: 300),
      audioChapters: const [],
      alignedTimeline: partialTimeline,
      activeWordIndex: 2,
      activeSegmentWordCount: 12,
      bookTitle: 'The Selfish Giant',
    );
    expect(insidePartial.label, 'Chapter 1');
    expect(insidePartial.percent, 25);
    expect(insidePartial.remaining, isNull);
    expect(insidePartial.isChapterScoped, isTrue);

    // Past partial alignment frontier (150s of 300s): falls back to whole-book progress (50%), NOT 100% / -00:00.
    final pastFrontier = resolveBedsideChapterProgress(
      position: const Duration(seconds: 150),
      duration: const Duration(seconds: 300),
      audioChapters: const [],
      alignedTimeline: partialTimeline,
      bookTitle: 'The Selfish Giant',
    );
    expect(pastFrontier.label, 'The Selfish Giant');
    expect(pastFrontier.percent, 50);
    expect(pastFrontier.isChapterScoped, isFalse);

    // Unaligned audio-only uses book title (never a stale chapter label).
    final audioOnly = resolveBedsideChapterProgress(
      position: const Duration(seconds: 30),
      duration: const Duration(seconds: 120),
      audioChapters: const [],
      bookTitle: 'Audio Essay',
    );
    expect(audioOnly.label, 'Audio Essay');
    expect(audioOnly.percent, 25);
    expect(audioOnly.isChapterScoped, isFalse);

    final missingDuration = resolveBedsideChapterProgress(
      position: const Duration(seconds: 12),
      duration: null,
      audioChapters: const [],
    );
    expect(missingDuration.fraction, 0.0);
    expect(missingDuration.percent, isNull);
    expect(missingDuration.remaining, isNull);
    expect(missingDuration.elapsed, const Duration(seconds: 12));
  });

  testWidgets(
    'ReaderScreen entry points expose Semantics tap actions, advance word anchor on pause/sleep stop, and preserve anchor when paused without movement',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {

      final orientationCalls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setPreferredOrientations') {
            orientationCalls.add(call);
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      final storage = _InMemoryStorage();
      final store = LibraryStore(storage: storage);
      final book = _sampleBook();
      await storage.save(book);
      await store.load();
      final player = _FakePlayer(
        position: const Duration(seconds: 4),
        duration: const Duration(seconds: 60),
      );
      final coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      );
      await coordinator.switchToBook(book, autoPlay: false);

      addTearDown(storage.cleanUp);

      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            audioCoordinator: coordinator,
            initialAlignment: _sampleAlignment(),
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialCurlState = tester.state(find.byType(CurlPageView));

      // 1. ReaderAudioBar Bedside chip has SemanticsAction.tap and opens Bedside without orientation lock.
      await _tapPageSurface(tester);
      await tester.pumpAndSettle();
      final barChip = find.byKey(const ValueKey<String>('reader-bedside-chip'));
      expect(barChip, findsOneWidget);
      expect(
        tester.getSemantics(barChip).getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );

      await tester.tap(barChip);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bedside_listening_face')), findsOneWidget);
      expect(orientationCalls, isEmpty);

      // Play/Pause and Close expose screen-reader tap actions.
      final playFinder = find.byKey(const ValueKey<String>('bedside_play_pause_button'));
      final closeFinder = find.byKey(const ValueKey<String>('bedside_close_button'));
      expect(
        tester.getSemantics(playFinder).getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );
      expect(
        tester.getSemantics(closeFinder).getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );

      // Close without moving playback -> reader stays on Chapter 1 untouched.
      await tester.tap(closeFinder);
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(CurlPageView)), same(initialCurlState));
      expect(find.textContaining('Every afternoon'), findsOneWidget);

      // 2. Open via AudioSheet (verify pill SemanticsAction.tap), play into Chapter 2,
      // let sleep timer stop audio, then close -> reader lands on Chapter 2 & persists it!
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio controls'));
      await tester.pumpAndSettle();
      final sheetPill = find.byKey(const ValueKey<String>('audio_sheet_bedside_pill'));
      expect(sheetPill, findsOneWidget);
      expect(
        tester.getSemantics(sheetPill).getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );

      await tester.tap(sheetPill);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bedside_listening_face')), findsOneWidget);

      // Start playback, advance into Chapter 2 (22s), then expire sleep timer (pausing audio).
      await tester.tap(playFinder);
      await tester.pump();
      player.setSleepRemaining(const Duration(seconds: 2));
      player.setPosition(const Duration(seconds: 22), emitStream: true);
      await tester.pump();
      await tester.pump();
      player.expireSleepTimer();
      await tester.pump();
      expect(player.isPlaying, isFalse);

      // Close Bedside while paused after sleep timer stop -> ReaderScreen is on Chapter 2!
      await tester.tap(closeFinder);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bedside_listening_face')), findsNothing);
      expect(find.textContaining('One day the Giant came back.'), findsOneWidget);
      expect(store.bookById(book.id)?.currentSegmentIndex, 1);
      expect(coordinator.loadedBookId, book.id);

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'Bedside tracks live stream/sleep/bookState updates, handles pre-roll and past-frontier, and respects Space focus',
    (tester) async {
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.amberNight,
      );
      final book = _sampleBook();
      final stateNotifier = ValueNotifier<BedsideBookState>(
        BedsideBookState(book: book, alignment: null, tracker: null),
      );
      final player = _FakePlayer(
        position: const Duration(milliseconds: 200),
        duration: const Duration(seconds: 60),
        playing: true,
      );
      player.setSleepRemaining(const Duration(minutes: 15));
      addTearDown(() async {
        stateNotifier.dispose();
        await player.dispose();
      });

      await tester.binding.setSurfaceSize(const Size(844, 390));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: BedsideListeningFace(
            book: book,
            player: player,
            bookStateListenable: stateNotifier,
          ),
        ),
      );
      await tester.pump();

      // Initially unaligned -> fallback title stage.
      expect(find.byKey(const ValueKey<String>('bedside_fallback_stage')), findsOneWidget);

      // Alignment finishes while Bedside is open -> live update without reopen.
      final align = _sampleAlignment();
      stateNotifier.value = BedsideBookState(
        book: book,
        alignment: align,
        tracker: ReadAlongTracker(align, segments: book.segments),
      );
      await tester.pump();

      // Still at 0.2s (pre-roll before first anchor at 1.0s) -> calm fallback card.
      expect(find.byKey(const ValueKey<String>('bedside_fallback_stage')), findsOneWidget);

      // Advance into first sentence ("children" at 4.2s).
      player.setPosition(const Duration(seconds: 4, milliseconds: 200), emitStream: true);
      await tester.pump();
      await tester.pump();

      final expectedDim = BedsidePalette.fromReaderPalette(ReaderPalette.amberNight);
      Text sentenceWidget() => tester.widget<Text>(
        find.byKey(const ValueKey<String>('bedside_active_sentence')),
      );
      final span1 = sentenceWidget().textSpan! as TextSpan;
      expect(span1.toPlainText(), 'Every afternoon the children played here.');
      final lit1 = span1.children!.whereType<TextSpan>().singleWhere(
        (s) => s.style?.fontWeight == FontWeight.w600,
      );
      expect(lit1.text, 'children');
      expect(lit1.style?.backgroundColor, expectedDim.litWordBackground);

      // Sleep countdown ticks live.
      expect(find.text('15:00'), findsOneWidget);
      player.setSleepRemaining(const Duration(minutes: 14, seconds: 59));
      await tester.pump();
      expect(find.text('14:59'), findsOneWidget);

      // Past partial frontier (50s > last anchor 31s + 2s with 60s total) -> clean fallback, not frozen sentence.
      player.setPosition(const Duration(seconds: 50), emitStream: true);
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('bedside_fallback_stage')), findsOneWidget);

      // Space toggles playback when root has primary focus.
      expect(player.isPlaying, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(player.isPlaying, isFalse);

      // Moving keyboard focus to Close button prevents root Space from toggling playback.
      final closeFocus = Focus.of(
        tester.element(
          find.descendant(
            of: find.byKey(const ValueKey<String>('bedside_close_button')),
            matching: find.byIcon(Icons.close),
          ),
        ),
      );
      closeFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(player.isPlaying, isFalse);
    },
  );

  testWidgets(
    'Bedside scrolls long sentences to keep lit word visible, resets on next sentence, and keeps >= 48dp touch targets on Flip cover',
    (tester) async {
      final longSentence = '${List.generate(45, (i) => 'word$i').join(' ')}.';
      final book = _sampleBook(
        segments: [
          TextSegment(
            id: 'ch1',
            title: 'Chapter 1',
            text: '$longSentence Short next sentence.',
          ),
        ],
      );
      final align = AlignmentMap(
        createdAt: DateTime.utc(2026, 12, 7),
        modelIdentifier: 'base.en',
        words: [
          for (var i = 0; i < 48; i++)
            WordAnchor(
              segmentId: 'ch1',
              wordIndex: i,
              startSeconds: i.toDouble(),
              endSeconds: (i + 1).toDouble(),
              confidence: 0.95,
            ),
        ],
        sentences: const [
          SentenceAnchor(segmentId: 'ch1', sentenceIndex: 0, startSeconds: 0.0, endSeconds: 45.0),
          SentenceAnchor(segmentId: 'ch1', sentenceIndex: 1, startSeconds: 45.0, endSeconds: 48.0),
        ],
      );
      final player = _FakePlayer(
        position: const Duration(milliseconds: 500),
        duration: const Duration(seconds: 60),
        playing: true,
      );
      addTearDown(player.dispose);

      const coverSize = Size(360, 380);
      await tester.binding.setSurfaceSize(coverSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: coverSize,
            textScaler: TextScaler.linear(1.5),
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: book,
              player: player,
              alignment: align,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Touch targets >= 48x48 even on Flip cover size.
      final closeSize = tester.getSize(find.byKey(const ValueKey<String>('bedside_close_button')));
      final playSize = tester.getSize(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      expect(closeSize.width, greaterThanOrEqualTo(48));
      expect(closeSize.height, greaterThanOrEqualTo(48));
      expect(playSize.width, greaterThanOrEqualTo(48));
      expect(playSize.height, greaterThanOrEqualTo(48));

      ScrollableState scrollState() => tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('bedside_sentence_scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollState().position.maxScrollExtent, greaterThan(0));
      expect(scrollState().position.pixels, 0.0);

      // Advance to the last word of the long sentence -> auto-scrolls down to keep lit word visible.
      player.setPosition(const Duration(seconds: 44, milliseconds: 200), emitStream: true);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(scrollState().position.pixels, greaterThan(0.0));

      // Advance into the next short sentence -> scroll offset resets back to 0.
      player.setPosition(const Duration(seconds: 46, milliseconds: 200), emitStream: true);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(scrollState().position.pixels, 0.0);
    },
  );

  testWidgets(
    'Desktop Bedside without coordinator loads chapters.json via shared AudiobookChapterLoader',
    (tester) async {
      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final dir = await storage.bookDir('desktop-book');
      final audioFile = File('${dir.path}/audiobook.m4b')..writeAsBytesSync([0, 1]);
      File('${dir.path}/chapters.json').writeAsStringSync(
        jsonEncode({
          'chapters': [
            {'title': 'Prologue', 'startSeconds': 0.0},
            {'title': 'Into the Woods', 'startSeconds': 100.0},
          ],
        }),
      );
      final book = _sampleBook(
        id: 'desktop-book',
        audioPath: audioFile.path,
        audioOnly: true,
      );
      final player = _FakePlayer(
        position: const Duration(seconds: 150),
        duration: const Duration(seconds: 200),
      );
      addTearDown(player.dispose);

      await tester.binding.setSurfaceSize(const Size(900, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final loaded = Completer<void>();
      final baseLoader = AudiobookChapterLoader(storage: storage);
      final trackingLoader = _TrackingChapterLoader(
        storage: storage,
        delegate: baseLoader,
        onDone: () {
          if (!loaded.isCompleted) loaded.complete();
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: BedsideListeningFace(
            book: book,
            player: player,
            chapterLoader: trackingLoader,
          ),
        ),
      );
      for (var i = 0; i < 30 && !loaded.isCompleted; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(loaded.isCompleted, isTrue);
      await tester.pumpAndSettle();

      expect(find.text('Into the Woods'), findsOneWidget);
      expect(find.text('50% · -00:50'), findsOneWidget);
    },
  );

  testWidgets(
    'Bedside handles missing cover/title/duration, cutouts, folds, and ownership mismatch without overflow',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {

      final player = _FakePlayer(
        position: const Duration(seconds: 15),
        duration: null,
        ready: false,
      );
      addTearDown(player.dispose);

      // 1. Flip cover (360x380), unready player (Play SemanticsAction.tap disabled), missing cover & title.
      final audioOnlyBook = _sampleBook(
        title: '',
        author: '',
        coverPath: '/nonexistent/missing-cover.jpg',
        audioOnly: true,
      );
      await tester.binding.setSurfaceSize(const Size(360, 380));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 380),
            padding: EdgeInsets.fromLTRB(12, 24, 12, 16),
            textScaler: TextScaler.linear(1.6),
          ),
          child: MaterialApp(
            home: BedsideListeningFace(book: audioOnlyBook, player: player),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Untitled audiobook'), findsOneWidget);
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey<String>('bedside_play_pause_button')))
            .getSemanticsData()
            .hasAction(SemanticsAction.tap),
        isFalse,
      );

      // 2. Unfolded Fold with vertical fold at x=420: cover left, controls right.
      const foldSize = Size(840, 900);
      await tester.binding.setSurfaceSize(foldSize);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: foldSize,
            displayFeatures: [
              DisplayFeature(
                bounds: Rect.fromLTWH(420, 0, 0, 900),
                type: DisplayFeatureType.fold,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey<String>('bedside_vertical_fold_layout')), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_cover_art'))).right,
        lessThanOrEqualTo(420),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button'))).left,
        greaterThanOrEqualTo(420),
      );

      // 3. Tabletop horizontal half-open fold at y=440..460: cover/text above, controls below.
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: foldSize,
            displayFeatures: [
              DisplayFeature(
                bounds: Rect.fromLTWH(0, 440, 840, 20),
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureHalfOpened,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey<String>('bedside_tabletop_layout')), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_cover_art'))).bottom,
        lessThanOrEqualTo(440),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button'))).top,
        greaterThanOrEqualTo(460),
      );

      // 4. Phone landscape (844x390) with side cutouts & bottom nav stays inside safe area.
      const landscape = Size(844, 390);
      const cutouts = EdgeInsets.fromLTRB(44, 0, 44, 24);
      await tester.binding.setSurfaceSize(landscape);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: landscape, padding: cutouts, viewPadding: cutouts),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_cover_art'))).left,
        greaterThanOrEqualTo(cutouts.left),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_close_button'))).right,
        lessThanOrEqualTo(landscape.width - cutouts.right),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button'))).bottom,
        lessThanOrEqualTo(landscape.height - cutouts.bottom),
      );

      // 5. Trifold (two vertical hinges) — Play/Pause stays in a hinge-free pane.
      const trifoldSize = Size(1020, 840);
      await tester.binding.setSurfaceSize(trifoldSize);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: trifoldSize,
            displayFeatures: [
              DisplayFeature(
                bounds: Rect.fromLTWH(330, 0, 12, 840),
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
              DisplayFeature(
                bounds: Rect.fromLTWH(678, 0, 12, 840),
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final playRect =
          tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      final hinge1 = const Rect.fromLTWH(330, 0, 12, 840);
      final hinge2 = const Rect.fromLTWH(678, 0, 12, 840);
      expect(
        !playRect.overlaps(hinge1),
        isTrue,
        reason: 'Play/Pause rect $playRect must not overlap hinge $hinge1',
      );
      expect(
        !playRect.overlaps(hinge2),
        isTrue,
        reason: 'Play/Pause rect $playRect must not overlap hinge $hinge2',
      );

      // 6. Trifold (second hinge at 610–622) — Play/Pause avoids both hinges.
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: trifoldSize,
            displayFeatures: [
              DisplayFeature(
                bounds: const Rect.fromLTWH(330, 0, 12, 840),
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
              DisplayFeature(
                bounds: const Rect.fromLTWH(610, 0, 12, 840),
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      final playRect2 =
          tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      final hinge3 = const Rect.fromLTWH(330, 0, 12, 840);
      final hinge4 = const Rect.fromLTWH(610, 0, 12, 840);
      expect(
        !playRect2.overlaps(hinge3),
        isTrue,
        reason: 'Play/Pause rect $playRect2 must not overlap hinge $hinge3',
      );
      expect(
        !playRect2.overlaps(hinge4),
        isTrue,
        reason: 'Play/Pause rect $playRect2 must not overlap hinge $hinge4',
      );

      // 7. Ownership mismatch when another book owns AudioCoordinator.
      final storage = _InMemoryStorage();
      final store = LibraryStore(storage: storage);
      final bookA = _sampleBook(id: 'book-a', title: 'Book A');
      final bookB = _sampleBook(id: 'book-b', title: 'Book B');
      await storage.save(bookA);
      await storage.save(bookB);
      await store.load();
      final coordPlayer = _FakePlayer(position: const Duration(seconds: 4));
      final coordinator = AudioCoordinator(
        store: store,
        player: coordPlayer,
        fileExists: (_) => true,
      );
      await coordinator.switchToBook(bookB, autoPlay: true);
      addTearDown(storage.cleanUp);

      await tester.pumpWidget(
        MaterialApp(
          home: BedsideListeningFace(
            book: bookA,
            player: coordPlayer,
            coordinator: coordinator,
            alignment: _sampleAlignment(),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('“Book B” is active'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('bedside_active_sentence')), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'Bedside avoids per-word hidden ReaderScreen rebuilds/pagination while persisting on pause, sleep, background hide, and close',
    (tester) async {
      // 6 multi-paragraph chapters so ch5..ch6 sit outside the initial lazy
      // measured-pagination window (>= 3 pages ahead from ch1).
      final bodyBlock = List.generate(
        60,
        (w) => 'paragraphword$w',
      ).join(' ');
      final segments = [
        for (var i = 0; i < 6; i++)
          TextSegment(
            id: 'ch${i + 1}',
            title: 'Chapter ${i + 1}',
            text:
                'MarkerChapter${i + 1} opening line here. '
                '$bodyBlock. $bodyBlock. $bodyBlock.',
          ),
      ];
      final words = <WordAnchor>[];
      final sentences = <SentenceAnchor>[];
      for (var i = 0; i < 6; i++) {
        final base = (i + 1) * 20.0;
        for (var w = 0; w < 5; w++) {
          words.add(
            WordAnchor(
              segmentId: 'ch${i + 1}',
              wordIndex: w,
              startSeconds: base + w * 2.0,
              endSeconds: base + (w + 1) * 2.0,
              confidence: 0.95,
            ),
          );
        }
        sentences.add(
          SentenceAnchor(
            segmentId: 'ch${i + 1}',
            sentenceIndex: 0,
            startSeconds: base,
            endSeconds: base + 10.0,
          ),
        );
      }
      final align = AlignmentMap(
        createdAt: DateTime.utc(2026, 12, 7),
        modelIdentifier: 'base.en',
        words: words,
        sentences: sentences,
      );

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final store = LibraryStore(storage: storage);
      final book = _sampleBook(id: 'long-bedside', segments: segments);
      await storage.save(book);
      await store.load();
      final player = _FakePlayer(
        position: const Duration(seconds: 21),
        duration: const Duration(seconds: 200),
      );
      final coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      );
      await coordinator.switchToBook(book, autoPlay: false);

      final paginatedSegments = <String>[];
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() {
        if (tester.binding.lifecycleState == AppLifecycleState.hidden) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        if (tester.binding.lifecycleState != AppLifecycleState.resumed) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            audioCoordinator: coordinator,
            initialAlignment: align,
            pageTurnMode: PageTurnMode.none,
            onSegmentPaginated: paginatedSegments.add,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Open Bedside via chrome bar chip.
      await _tapPageSurface(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('reader-bedside-chip')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bedside_listening_face')),
        findsOneWidget,
      );

      final shellBefore = tester.widget(
        find.byType(ReaderShell, skipOffstage: false),
      );
      paginatedSegments.clear();

      // Start playback and emit spoken word ticks across chapters 1..5.
      await tester.tap(
        find.byKey(const ValueKey<String>('bedside_play_pause_button')),
      );
      await tester.pump();
      for (final sec in [21, 23, 25, 41, 43, 61, 63, 81, 83, 101, 103]) {
        player.setPosition(Duration(seconds: sec), emitStream: true);
        await tester.pump();
      }

      // Zero hidden ReaderScreen rebuilds and zero hidden segment paginations.
      expect(paginatedSegments, isEmpty);
      expect(
        tester.widget(find.byType(ReaderShell, skipOffstage: false)),
        same(shellBefore),
      );

      // Pause persists the spoken word immediately without rebuilding or paginating ReaderScreen.
      await player.pause();
      await tester.pump();
      expect(store.bookById(book.id)?.currentSegmentIndex, 4);
      expect(store.bookById(book.id)?.currentWordIndex, 1);
      expect(paginatedSegments, isEmpty);
      expect(
        tester.widget(find.byType(ReaderShell, skipOffstage: false)),
        same(shellBefore),
      );

      // Resume, advance to ch5 word 3 (107s), then expire sleep timer -> persists immediately.
      await player.play();
      await tester.pump();
      player.setSleepRemaining(const Duration(seconds: 2));
      player.setPosition(const Duration(seconds: 107), emitStream: true);
      await tester.pump();
      player.expireSleepTimer();
      await tester.pump();
      expect(store.bookById(book.id)?.currentSegmentIndex, 4);
      expect(store.bookById(book.id)?.currentWordIndex, 3);
      expect(paginatedSegments, isEmpty);
      expect(
        tester.widget(find.byType(ReaderShell, skipOffstage: false)),
        same(shellBefore),
      );

      // Resume, advance to ch6 word 3 (127s), and background-hide app -> persists immediately.
      await player.play();
      await tester.pump();
      player.setPosition(const Duration(seconds: 127), emitStream: true);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(store.bookById(book.id)?.currentSegmentIndex, 5);
      expect(store.bookById(book.id)?.currentWordIndex, 3);
      expect(paginatedSegments, isEmpty);
      expect(
        tester.widget(find.byType(ReaderShell, skipOffstage: false)),
        same(shellBefore),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // Pause and close Bedside -> ReaderScreen lands on Chapter 6 without
      // having paginated intermediate skipped Chapter 3.
      await player.pause();
      await tester.pump();
      await tester.tap(
        find.byKey(const ValueKey<String>('bedside_close_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bedside_listening_face')),
        findsNothing,
      );
      expect(find.textContaining('MarkerChapter6'), findsOneWidget);
      expect(store.bookById(book.id)?.currentSegmentIndex, 5);
      expect(store.bookById(book.id)?.currentWordIndex, 3);
      expect(paginatedSegments, contains('ch6'));
      expect(paginatedSegments, isNot(contains('ch3')));

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
    },
  );

  testWidgets(
    'Bedside returns to spoken word in scroll and two-page spread modes without hidden per-word rebuilds',
    (tester) async {
      // 1. Scroll mode.
      activeReaderSettings.value = const ReaderSettings(scroll: true);
      final storage1 = _InMemoryStorage();
      addTearDown(storage1.cleanUp);
      final store1 = LibraryStore(storage: storage1);
      final book1 = _sampleBook(id: 'scroll-bedside');
      await storage1.save(book1);
      await store1.load();
      final player1 = _FakePlayer(
        position: const Duration(seconds: 2),
        duration: const Duration(seconds: 60),
      );
      final coordinator1 = AudioCoordinator(
        store: store1,
        player: player1,
        fileExists: (_) => true,
      );
      await coordinator1.switchToBook(book1, autoPlay: false);

      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store1,
            book: book1,
            audioCoordinator: coordinator1,
            initialAlignment: _sampleAlignment(),
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tapAt(const Offset(206, 200));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('reader-bedside-chip')));
      await tester.pumpAndSettle();

      final scrollShellBefore = tester.widget(
        find.byType(ReaderShell, skipOffstage: false),
      );
      await player1.play();
      await tester.pump();
      for (final sec in [3, 5, 8, 21, 23]) {
        player1.setPosition(Duration(seconds: sec), emitStream: true);
        await tester.pump();
      }
      expect(
        tester.widget(find.byType(ReaderShell, skipOffstage: false)),
        same(scrollShellBefore),
      );
      await player1.pause();
      await tester.pump();
      expect(store1.bookById(book1.id)?.currentSegmentIndex, 1);

      await tester.tap(
        find.byKey(const ValueKey<String>('bedside_close_button')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('One day the Giant came back.'), findsOneWidget);
      expect(store1.bookById(book1.id)?.currentSegmentIndex, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator1.dispose();

      // 2. Two-page spread mode on unfolded Fold (840x900 with vertical fold).
      activeReaderSettings.value = const ReaderSettings(
        scroll: false,
        twoPages: ReaderTwoPagesMode.always,
      );
      final storage2 = _InMemoryStorage();
      addTearDown(storage2.cleanUp);
      final store2 = LibraryStore(storage: storage2);
      final book2 = _sampleBook(id: 'spread-bedside');
      await storage2.save(book2);
      await store2.load();
      final player2 = _FakePlayer(
        position: const Duration(seconds: 2),
        duration: const Duration(seconds: 60),
      );
      final coordinator2 = AudioCoordinator(
        store: store2,
        player: player2,
        fileExists: (_) => true,
      );
      await coordinator2.switchToBook(book2, autoPlay: false);

      const foldSize = Size(840, 900);
      await tester.binding.setSurfaceSize(foldSize);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: foldSize,
            displayFeatures: [
              DisplayFeature(
                bounds: Rect.fromLTWH(420, 0, 0, 900),
                type: DisplayFeatureType.fold,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store2,
              book: book2,
              audioCoordinator: coordinator2,
              initialAlignment: _sampleAlignment(),
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _tapPageSurface(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('reader-bedside-chip')));
      await tester.pumpAndSettle();

      final spreadShellBefore = tester.widget(
        find.byType(ReaderShell, skipOffstage: false),
      );
      await player2.play();
      await tester.pump();
      for (final sec in [3, 5, 8, 21, 25]) {
        player2.setPosition(Duration(seconds: sec), emitStream: true);
        await tester.pump();
      }
      expect(
        tester.widget(find.byType(ReaderShell, skipOffstage: false)),
        same(spreadShellBefore),
      );
      await player2.pause();
      await tester.pump();

      await tester.tap(
        find.byKey(const ValueKey<String>('bedside_close_button')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('One day the Giant came back.'), findsOneWidget);
      expect(store2.bookById(book2.id)?.currentSegmentIndex, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator2.dispose();
    },
  );

  testWidgets(
    'Bedside keeps reader text place when Read Along is Off across pause, hide, and close',
    (tester) async {
      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final store = LibraryStore(storage: storage);
      final book = _sampleBook(id: 'read-along-off-bedside');
      await storage.save(book);
      await store.load();
      final player = _FakePlayer(
        position: const Duration(seconds: 2),
        duration: const Duration(seconds: 60),
      );
      final coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      );
      await coordinator.switchToBook(book, autoPlay: false);

      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() {
        if (tester.binding.lifecycleState == AppLifecycleState.hidden) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        if (tester.binding.lifecycleState != AppLifecycleState.resumed) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            audioCoordinator: coordinator,
            initialAlignment: _sampleAlignment(),
            readAlongMode: ReadAlongMode.off,
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _tapPageSurface(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('reader-bedside-chip')));
      await tester.pumpAndSettle();

      await player.play();
      await tester.pump();
      player.setPosition(const Duration(seconds: 22), emitStream: true);
      await tester.pump();
      await player.pause();
      await tester.pump();

      // Pause persists audio time but preserves reader's Chapter 1 place.
      expect(store.bookById(book.id)?.currentSegmentIndex, 0);
      expect(store.bookById(book.id)?.currentWordIndex, 0);
      expect(store.bookById(book.id)?.currentAudioSeconds, closeTo(22.0, 0.5));

      // Background hide also keeps reader's Chapter 1 place.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(store.bookById(book.id)?.currentSegmentIndex, 0);
      expect(store.bookById(book.id)?.currentWordIndex, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // Closing Bedside keeps ReaderScreen on Chapter 1.
      await tester.tap(
        find.byKey(const ValueKey<String>('bedside_close_button')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Every afternoon'), findsOneWidget);
      expect(store.bookById(book.id)?.currentSegmentIndex, 0);
      expect(store.bookById(book.id)?.currentWordIndex, 0);

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
    },
  );

  testWidgets(
    'Disposing ReaderScreen via popUntil while Bedside is open does not double-dispose _bedsideState and persists spoken place',
    (tester) async {
      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final store = LibraryStore(storage: storage);
      final book = _sampleBook(id: 'pop-until-bedside');
      await storage.save(book);
      await store.load();
      final player = _FakePlayer(
        position: const Duration(seconds: 2),
        duration: const Duration(seconds: 60),
      );
      final coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      );
      await coordinator.switchToBook(book, autoPlay: false);

      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          theme: buildTheme(Brightness.light),
          home: const Scaffold(body: Text('LibraryRoot')),
        ),
      );
      navKey.currentState!.push<void>(
        MaterialPageRoute<void>(
          builder: (_) => ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            audioCoordinator: coordinator,
            initialAlignment: _sampleAlignment(),
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await _tapPageSurface(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey<String>('reader-bedside-chip')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('bedside_listening_face')),
        findsOneWidget,
      );

      await player.play();
      await tester.pump();
      player.setPosition(const Duration(seconds: 22), emitStream: true);
      await tester.pump();

      // Pop both Bedside and ReaderScreen in one popUntil.
      navKey.currentState!.popUntil((route) => route.isFirst);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('LibraryRoot'), findsOneWidget);
      expect(store.bookById(book.id)?.currentSegmentIndex, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      coordinator.dispose();
    },
  );

  testWidgets(
    'Bedside projects trifold hinges to SafeArea-local coords with crease padding under uneven 48dp left inset and preserves two-leaf and tabletop layouts',
    (tester) async {
      final player = _FakePlayer(
        position: const Duration(seconds: 4),
        duration: const Duration(seconds: 60),
      );
      player.setSleepRemaining(const Duration(minutes: 15));
      addTearDown(player.dispose);

      // 1. Trifold (1020x840) with uneven 48dp left SafeArea inset and hinges
      // at window 330..342 and 678..690.
      const trifoldSize = Size(1020, 840);
      const unevenLeftInset = EdgeInsets.only(left: 48);
      const hinge1 = Rect.fromLTWH(330, 0, 12, 840);
      const hinge2 = Rect.fromLTWH(678, 0, 12, 840);
      await tester.binding.setSurfaceSize(trifoldSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: trifoldSize,
            padding: unevenLeftInset,
            viewPadding: unevenLeftInset,
            displayFeatures: [
              DisplayFeature(
                bounds: hinge1,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
              DisplayFeature(
                bounds: hinge2,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('bedside_vertical_fold_layout')),
        findsOneWidget,
      );

      final coverRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_cover_art')),
      );
      final playRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_play_pause_button')),
      );
      final closeRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_close_button')),
      );
      // Cover stays inside SafeArea left inset and clears hinge1 by >= 8dp half-creasePad.
      expect(coverRect.left, greaterThanOrEqualTo(48));
      expect(coverRect.right, lessThanOrEqualTo(hinge1.left - 8));
      expect(coverRect.overlaps(hinge1), isFalse);
      final sentenceRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_active_sentence')),
      );
      expect(sentenceRect.left, greaterThanOrEqualTo(hinge1.right + 8));
      expect(sentenceRect.right, lessThanOrEqualTo(hinge2.left - 8));
      // Controls clear hinge2 by >= 8dp half-creasePad and stay inside right edge.
      expect(playRect.left, greaterThanOrEqualTo(hinge2.right + 8));
      expect(playRect.right, lessThanOrEqualTo(trifoldSize.width));
      expect(closeRect.left, greaterThanOrEqualTo(hinge2.right + 8));
      expect(closeRect.right, lessThanOrEqualTo(trifoldSize.width));
      for (final key in const [
        'bedside_chapter_label',
        'bedside_chapter_progress_bar',
        'bedside_sleep_countdown_badge',
      ]) {
        final rect = tester.getRect(find.byKey(ValueKey<String>(key)));
        expect(rect.left, greaterThanOrEqualTo(hinge2.right + 8));
        expect(rect.right, lessThanOrEqualTo(trifoldSize.width));
      }

      // 2. Two-leaf vertical fold with uneven 48dp left inset preserves crease padding.
      const foldSize = Size(840, 900);
      const singleFold = Rect.fromLTWH(420, 0, 0, 900);
      await tester.binding.setSurfaceSize(foldSize);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: foldSize,
            padding: unevenLeftInset,
            viewPadding: unevenLeftInset,
            displayFeatures: [
              DisplayFeature(
                bounds: singleFold,
                type: DisplayFeatureType.fold,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('bedside_vertical_fold_layout')),
        findsOneWidget,
      );
      final twoLeafCover = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_cover_art')),
      );
      final twoLeafPlay = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_play_pause_button')),
      );
      expect(twoLeafCover.left, greaterThanOrEqualTo(48));
      expect(twoLeafCover.right, lessThanOrEqualTo(singleFold.left - 8));
      expect(twoLeafPlay.left, greaterThanOrEqualTo(singleFold.right + 8));

      // 3. Horizontal tabletop with uneven top/left insets stays split cleanly.
      const tabletopHinge = Rect.fromLTWH(0, 440, 840, 20);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: foldSize,
            padding: EdgeInsets.fromLTRB(48, 24, 0, 0),
            viewPadding: EdgeInsets.fromLTRB(48, 24, 0, 0),
            displayFeatures: [
              DisplayFeature(
                bounds: tabletopHinge,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureHalfOpened,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('bedside_tabletop_layout')),
        findsOneWidget,
      );
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_cover_art'))).bottom,
        lessThanOrEqualTo(tabletopHinge.top - 8),
      );
      expect(
        tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button'))).top,
        greaterThanOrEqualTo(tabletopHinge.bottom + 8),
      );
    },
  );

  testWidgets(
    'Bedside sentence scroll measurement inherits ambient DefaultTextStyle',
    (tester) async {
      final sentenceText = '${List.generate(26, (i) => 'wide$i').join(' ')}.';
      final book = _sampleBook(
        segments: [
          TextSegment(id: 'ch1', title: 'Chapter 1', text: sentenceText),
        ],
      );
      final align = AlignmentMap(
        createdAt: DateTime.utc(2026, 12, 7),
        modelIdentifier: 'base.en',
        words: [
          for (var i = 0; i < 26; i++)
            WordAnchor(
              segmentId: 'ch1',
              wordIndex: i,
              startSeconds: i.toDouble(),
              endSeconds: (i + 1).toDouble(),
              confidence: 0.95,
            ),
        ],
        sentences: const [
          SentenceAnchor(
            segmentId: 'ch1',
            sentenceIndex: 0,
            startSeconds: 0.0,
            endSeconds: 26.0,
          ),
        ],
      );
      final player = _FakePlayer(
        position: const Duration(milliseconds: 500),
        duration: const Duration(seconds: 30),
        playing: true,
      );
      addTearDown(player.dispose);

      const coverSize = Size(360, 380);
      await tester.binding.setSurfaceSize(coverSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(size: coverSize),
          child: MaterialApp(
            theme: ThemeData(
              textTheme: const TextTheme(
                bodyMedium: TextStyle(letterSpacing: 6.0),
              ),
            ),
            home: BedsideListeningFace(
              book: book,
              player: player,
              alignment: align,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      ScrollableState scrollState() => tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('bedside_sentence_scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollState().position.maxScrollExtent, greaterThan(0));

      // Advance to the final word: with letterSpacing merged from DefaultTextStyle,
      // the computed word box sits near the bottom and scrolls all the way down.
      player.setPosition(const Duration(seconds: 25, milliseconds: 200), emitStream: true);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(
        scrollState().position.pixels,
        closeTo(scrollState().position.maxScrollExtent, 1.0),
      );
    },
  );

  testWidgets(
    'Bedside keeps fold-free safe slots on 900x550 trifold with narrow first pane and single-usable-slot fold',
    (tester) async {
      final player = _FakePlayer(
        position: const Duration(seconds: 4),
        duration: const Duration(seconds: 60),
      );
      addTearDown(player.dispose);

      // 1. Codex repro: 900x550 trifold with hinges x=144..155 and x=575..585.
      // First pane is 144 - 8 = 136dp (< 140dp minPane), so Bedside must use
      // the two usable fold-free slots [163..567] and [593..900] instead of
      // falling back to a flat landscape Row across both hinges.
      const trifoldSize = Size(900, 550);
      const hinge1 = Rect.fromLTWH(144, 0, 11, 550);
      const hinge2 = Rect.fromLTWH(575, 0, 10, 550);
      await tester.binding.setSurfaceSize(trifoldSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: trifoldSize,
            displayFeatures: [
              DisplayFeature(
                bounds: hinge1,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
              DisplayFeature(
                bounds: hinge2,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('bedside_vertical_fold_layout')),
        findsOneWidget,
      );

      final coverRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_cover_art')),
      );
      final sentenceRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_active_sentence')),
      );
      final playRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_play_pause_button')),
      );
      final closeRect = tester.getRect(
        find.byKey(const ValueKey<String>('bedside_close_button')),
      );
      expect(coverRect.left, greaterThanOrEqualTo(hinge1.right + 8));
      expect(coverRect.right, lessThanOrEqualTo(hinge2.left - 8));
      expect(sentenceRect.left, greaterThanOrEqualTo(hinge2.right + 8));
      expect(sentenceRect.right, lessThanOrEqualTo(trifoldSize.width));
      expect(playRect.left, greaterThanOrEqualTo(hinge2.right + 8));
      expect(closeRect.left, greaterThanOrEqualTo(hinge2.right + 8));
      for (final rect in [coverRect, sentenceRect, playRect, closeRect]) {
        expect(rect.overlaps(hinge1), isFalse);
        expect(rect.overlaps(hinge2), isFalse);
      }

      // 2. Single usable fold-free slot (600x500 with hinge at 100..112):
      // left slot is 92dp (< 140dp), right slot is 120..600 (480dp). Confines
      // content to the safe right slot instead of drawing across the hinge.
      const singleSlotSize = Size(600, 500);
      const edgeHinge = Rect.fromLTWH(100, 0, 12, 500);
      await tester.binding.setSurfaceSize(singleSlotSize);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: singleSlotSize,
            displayFeatures: [
              DisplayFeature(
                bounds: edgeHinge,
                type: DisplayFeatureType.hinge,
                state: DisplayFeatureState.postureFlat,
              ),
            ],
          ),
          child: MaterialApp(
            home: BedsideListeningFace(
              book: _sampleBook(),
              player: player,
              alignment: _sampleAlignment(),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey<String>('bedside_single_fold_pane_layout')),
        findsOneWidget,
      );
      for (final key in const [
        'bedside_cover_art',
        'bedside_active_sentence',
        'bedside_play_pause_button',
        'bedside_close_button',
      ]) {
        final rect = tester.getRect(find.byKey(ValueKey<String>(key)));
        expect(rect.left, greaterThanOrEqualTo(edgeHinge.right + 8));
        expect(rect.overlaps(edgeHinge), isFalse);
      }
    },
  );

  testWidgets(
    'Bedside keeps Play and Exit tappable in a narrow trifold with a sleep timer',
    (tester) async {
      const hinge1 = Rect.fromLTWH(115, 0, 10, 500);
      const hinge2 = Rect.fromLTWH(235, 0, 10, 500);
      final player = _FakePlayer(position: const Duration(seconds: 4));
      player.setSleepRemaining(const Duration(minutes: 15));
      addTearDown(player.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var closed = false;
      final book = _sampleBook();
      final alignment = _sampleAlignment();
      Future<void> pumpTrifold(Size size) async {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: size,
              displayFeatures: const [
                DisplayFeature(
                  bounds: hinge1,
                  type: DisplayFeatureType.hinge,
                  state: DisplayFeatureState.postureFlat,
                ),
                DisplayFeature(
                  bounds: hinge2,
                  type: DisplayFeatureType.hinge,
                  state: DisplayFeatureState.postureFlat,
                ),
              ],
            ),
            child: MaterialApp(
              home: BedsideListeningFace(
                book: book,
                player: player,
                alignment: alignment,
                onClose: () => closed = true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
      }

      await pumpTrifold(const Size(360, 500));
      expect(find.text('15:00'), findsOneWidget);

      // The widest fold-free slot is the first, at 107dp with crease clearance.
      for (final key in const [
        'bedside_cover_art',
        'bedside_active_sentence',
        'bedside_play_pause_button',
        'bedside_close_button',
        'bedside_sleep_countdown_badge',
      ]) {
        final rect = tester.getRect(find.byKey(ValueKey<String>(key)));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(hinge1.left - 8));
      }

      final play = find.byTooltip('Play');
      final exit = find.byTooltip('Exit bedside');
      expect(play.hitTestable(), findsOneWidget);
      expect(exit.hitTestable(), findsOneWidget);
      await tester.tap(play.hitTestable());
      await tester.pump();
      expect(player.isPlaying, isTrue);

      await pumpTrifold(const Size(360, 220));
      final pause = find.byTooltip('Pause');
      expect(pause.hitTestable(), findsNothing);
      await tester.ensureVisible(pause);
      await tester.pump();
      await tester.tap(pause.hitTestable());
      await tester.pump();
      expect(player.isPlaying, isFalse);
      await tester.ensureVisible(exit);
      await tester.pump();
      await tester.tap(exit.hitTestable());
      expect(closed, isTrue);
    },
  );

  for (final twoPanes in [false, true]) {
    testWidgets(
      'Bedside fits large text and an active sleep timer in a 140dp '
      '${twoPanes ? 'controls pane' : 'single pane'}',
      (tester) async {
        const size = Size(393, 360);
        final firstHinge = Rect.fromLTWH(twoPanes ? 148 : 115, 0, 10, 360);
        const lastHinge = Rect.fromLTWH(235, 0, 10, 360);
        // The second hinge leaves a 140dp pane after the 8dp crease clearance.
        const controlsPane = Rect.fromLTRB(253, 0, 393, 360);
        final coverPane = twoPanes
            ? const Rect.fromLTRB(0, 0, 140, 360)
            : controlsPane;
        final player = _FakePlayer(position: const Duration(seconds: 4));
        player.setSleepRemaining(const Duration(minutes: 15));
        addTearDown(player.dispose);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        var closed = false;
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(2),
              displayFeatures: [
                for (final hinge in [firstHinge, lastHinge])
                  DisplayFeature(
                    bounds: hinge,
                    type: DisplayFeatureType.hinge,
                    state: DisplayFeatureState.postureFlat,
                  ),
              ],
            ),
            child: MaterialApp(
              home: BedsideListeningFace(
                book: _sampleBook(),
                player: player,
                alignment: _sampleAlignment(),
                onClose: () => closed = true,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        void expectInside(Finder element, Rect pane) {
          final rect = tester.getRect(element);
          expect(rect.isEmpty, isFalse);
          expect(pane.intersect(rect), rect);
        }

        expectInside(
          find.byKey(const ValueKey<String>('bedside_cover_art')),
          coverPane,
        );
        expectInside(find.text('15:00'), controlsPane);

        final play = find.byTooltip('Play');
        await tester.ensureVisible(play);
        await tester.pump();
        expectInside(play, controlsPane);
        await tester.tap(play.hitTestable());
        await tester.pump();
        expect(player.isPlaying, isTrue);

        final exit = find.byTooltip('Exit bedside');
        await tester.ensureVisible(exit);
        await tester.pump();
        expectInside(exit, controlsPane);
        await tester.tap(exit.hitTestable());
        expect(closed, isTrue);
      },
    );
  }

  testWidgets(
    'Bedside scroll dedupe re-reveals paused lit word when ambient DefaultTextStyle or boldText changes',
    (tester) async {
      final sentenceText = '${List.generate(22, (i) => 'echo$i').join(' ')}.';
      final book = _sampleBook(
        segments: [
          TextSegment(id: 'ch1', title: 'Chapter 1', text: sentenceText),
        ],
      );
      final align = AlignmentMap(
        createdAt: DateTime.utc(2026, 12, 7),
        modelIdentifier: 'base.en',
        words: [
          for (var i = 0; i < 22; i++)
            WordAnchor(
              segmentId: 'ch1',
              wordIndex: i,
              startSeconds: i.toDouble(),
              endSeconds: (i + 1).toDouble(),
              confidence: 0.95,
            ),
        ],
        sentences: const [
          SentenceAnchor(
            segmentId: 'ch1',
            sentenceIndex: 0,
            startSeconds: 0.0,
            endSeconds: 22.0,
          ),
        ],
      );
      // Paused directly on the final word (21.2s); word index will not change.
      final player = _FakePlayer(
        position: const Duration(seconds: 21, milliseconds: 200),
        duration: const Duration(seconds: 30),
        playing: false,
      );
      addTearDown(player.dispose);

      const coverSize = Size(360, 380);
      await tester.binding.setSurfaceSize(coverSize);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Widget buildApp({required double letterSpacing, required bool boldText}) =>
          MediaQuery(
            data: MediaQueryData(size: coverSize, boldText: boldText),
            child: MaterialApp(
              theme: ThemeData(
                textTheme: TextTheme(
                  bodyMedium: TextStyle(letterSpacing: letterSpacing),
                ),
              ),
              home: BedsideListeningFace(
                book: book,
                player: player,
                alignment: align,
              ),
            ),
          );

      // Initially normal typography: sentence fits cleanly or needs little scroll.
      await tester.pumpWidget(buildApp(letterSpacing: 0.0, boldText: false));
      await tester.pumpAndSettle();

      ScrollableState scrollState() => tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey<String>('bedside_sentence_scroll')),
          matching: find.byType(Scrollable),
        ),
      );
      final initialPixels = scrollState().position.pixels;
      final initialMax = scrollState().position.maxScrollExtent;

      // Toggle boldText + wider ambient letterSpacing while still paused on the
      // same word and same viewport size/textScaler -> sentence rewraps taller
      // and scroll dedupe must invalidate to reveal the paused lit word.
      await tester.pumpWidget(buildApp(letterSpacing: 6.0, boldText: true));
      await tester.pumpAndSettle();

      expect(scrollState().position.maxScrollExtent, greaterThan(initialMax));
      expect(scrollState().position.pixels, greaterThan(initialPixels));
      expect(
        scrollState().position.pixels,
        closeTo(scrollState().position.maxScrollExtent, 1.0),
      );
    },
  );
}
