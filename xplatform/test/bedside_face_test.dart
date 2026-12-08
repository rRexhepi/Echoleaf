import 'dart:async';
import 'dart:io';
import 'dart:ui' show DisplayFeature, DisplayFeatureState, DisplayFeatureType;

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
  bool _ready = true;
  bool _playing = false;
  Duration _position = Duration.zero;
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
  }) : _position = position,
       _duration = duration,
       _playing = playing;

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

StoredBook _sampleBook({
  String id = 'giant',
  String title = 'The Selfish Giant',
  String author = 'Oscar Wilde',
  String? coverPath,
  bool audioOnly = false,
}) => StoredBook(
  id: id,
  title: title,
  author: author,
  coverPath: coverPath,
  audioPath: '/virtual/$id/book.m4b',
  segments: audioOnly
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
        ],
  addedAt: DateTime.utc(2026, 12, 7),
);

AlignmentMap _sampleAlignment() => AlignmentMap(
  createdAt: DateTime.utc(2026, 12, 7),
  modelIdentifier: 'base.en',
  words: const [
    WordAnchor(segmentId: 'ch1', wordIndex: 0, startSeconds: 0.0, endSeconds: 1.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 1, startSeconds: 1.0, endSeconds: 2.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 2, startSeconds: 2.0, endSeconds: 3.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 3, startSeconds: 3.0, endSeconds: 4.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 4, startSeconds: 4.0, endSeconds: 5.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 5, startSeconds: 5.0, endSeconds: 6.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 6, startSeconds: 6.0, endSeconds: 7.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 7, startSeconds: 7.0, endSeconds: 8.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch1', wordIndex: 11, startSeconds: 11.0, endSeconds: 12.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch2', wordIndex: 0, startSeconds: 20.0, endSeconds: 21.0, confidence: 0.95),
    WordAnchor(segmentId: 'ch2', wordIndex: 5, startSeconds: 30.0, endSeconds: 31.0, confidence: 0.95),
  ],
  sentences: const [
    SentenceAnchor(segmentId: 'ch1', sentenceIndex: 0, startSeconds: 0.0, endSeconds: 6.0),
    SentenceAnchor(segmentId: 'ch1', sentenceIndex: 1, startSeconds: 6.0, endSeconds: 12.0),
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

  test('BedsidePalette dims all night themes and keeps light themes undimmed', () {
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
        readerRelativeLuminance(dim.litWordInk),
        greaterThan(readerRelativeLuminance(dim.sentenceInk)),
      );
    }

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

  test('chapter progress resolves across audio chapters, alignment, audio-only and missing duration', () {
    final chapters = const [
      AudiobookChapter(title: 'Opening', startSeconds: 0),
      AudiobookChapter(title: 'The Wall', startSeconds: 100),
    ];
    final ch1 = resolveBedsideChapterProgress(
      position: const Duration(seconds: 50),
      duration: const Duration(seconds: 300),
      audioChapters: chapters,
      segments: const [],
      alignment: null,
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
      segments: const [],
      alignment: null,
    );
    expect(ch2.label, 'The Wall');
    expect(ch2.fraction, closeTo(0.5, 0.01));
    expect(ch2.percent, 50);

    final aligned = resolveBedsideChapterProgress(
      position: const Duration(seconds: 6),
      duration: const Duration(seconds: 40),
      audioChapters: const [],
      segments: _sampleBook().segments,
      alignment: _sampleAlignment(),
      activeSegmentId: 'ch1',
    );
    expect(aligned.label, 'Chapter 1');
    expect(aligned.fraction, closeTo(0.5, 0.02));
    expect(aligned.isChapterScoped, isTrue);

    final audioOnly = resolveBedsideChapterProgress(
      position: const Duration(seconds: 30),
      duration: const Duration(seconds: 120),
      audioChapters: const [],
      segments: const [],
      alignment: null,
      bookTitle: 'Audio Essay',
    );
    expect(audioOnly.label, 'Audio Essay');
    expect(audioOnly.percent, 25);
    expect(audioOnly.isChapterScoped, isFalse);

    final missingDuration = resolveBedsideChapterProgress(
      position: const Duration(seconds: 12),
      duration: null,
      audioChapters: const [],
      segments: const [],
      alignment: null,
    );
    expect(missingDuration.fraction, 0.0);
    expect(missingDuration.percent, isNull);
    expect(missingDuration.remaining, isNull);
    expect(missingDuration.elapsed, const Duration(seconds: 12));
  });

  testWidgets(
    'ReaderScreen opens Bedside from both ReaderAudioBar and AudioSheet while preserving audio session, anchor, and orientation',
    (tester) async {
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
        position: const Duration(seconds: 3),
        duration: const Duration(seconds: 60),
      );
      final coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      );
      await coordinator.switchToBook(book, autoPlay: false);

      addTearDown(() async {
        coordinator.dispose();
        storage.cleanUp();
      });

      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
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

      // 1. Open from ReaderAudioBar on portrait phone without orientation lock.
      await _tapPageSurface(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('reader-bedside-chip')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('reader-bedside-chip')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bedside_listening_face')), findsOneWidget);
      expect(orientationCalls, isEmpty);
      expect(coordinator.loadedBookId, book.id);

      // Toggle play directly on shared player.
      await tester.tap(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      await tester.pump();
      expect(player.isPlaying, isTrue);
      await tester.tap(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      await tester.pump();
      expect(player.isPlaying, isFalse);

      // Close Bedside and verify same reader state/anchor survived untouched.
      await tester.tap(find.byKey(const ValueKey<String>('bedside_close_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bedside_listening_face')), findsNothing);
      expect(tester.state(find.byType(CurlPageView)), same(initialCurlState));
      expect(coordinator.loadedBookId, book.id);

      // 2. Open from AudioSheet (overflow menu -> Audio controls -> Bedside).
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio controls'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('audio_sheet_bedside_pill')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey<String>('audio_sheet_bedside_pill')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bedside_listening_face')), findsOneWidget);
      expect(orientationCalls, isEmpty);

      // Escape key closes Bedside cleanly.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey<String>('bedside_listening_face')), findsNothing);
      expect(tester.state(find.byType(CurlPageView)), same(initialCurlState));
    },
  );

  testWidgets(
    'Bedside lights active spoken word, tracks live stream/sleep updates, and dims in night themes',
    (tester) async {
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.amberNight,
      );
      final player = _FakePlayer(
        position: const Duration(seconds: 3, milliseconds: 200),
        duration: const Duration(seconds: 40),
        playing: true,
      );
      player.setSleepRemaining(const Duration(minutes: 15));
      addTearDown(player.dispose);

      await tester.binding.setSurfaceSize(const Size(844, 390));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: BedsideListeningFace(
            book: _sampleBook(),
            player: player,
            alignment: _sampleAlignment(),
          ),
        ),
      );
      await tester.pump();

      // Night theme dimming & cover scrim active.
      final scaffold = tester.widget<Scaffold>(
        find.byKey(const ValueKey<String>('bedside_listening_face')),
      );
      final expectedDim = BedsidePalette.fromReaderPalette(ReaderPalette.amberNight);
      expect(scaffold.backgroundColor, expectedDim.background);
      expect(find.byKey(const ValueKey<String>('bedside_cover_dim_scrim')), findsOneWidget);

      // Active sentence and lit word ("children" at wordIndex 3).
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

      // Sleep countdown updates live on ticks.
      expect(find.text('15:00'), findsOneWidget);
      player.setSleepRemaining(const Duration(minutes: 14, seconds: 59));
      await tester.pump();
      expect(find.text('14:59'), findsOneWidget);

      // High-cadence stream advances word within sentence and into next sentence.
      player.setPosition(const Duration(seconds: 4, milliseconds: 200), emitStream: true);
      await tester.pump();
      await tester.pump();
      final lit2 = (sentenceWidget().textSpan! as TextSpan)
          .children!
          .whereType<TextSpan>()
          .singleWhere((s) => s.style?.fontWeight == FontWeight.w600);
      expect(lit2.text, 'played');

      player.setPosition(const Duration(seconds: 7, milliseconds: 200), emitStream: true);
      await tester.pump();
      await tester.pump();
      final span3 = sentenceWidget().textSpan! as TextSpan;
      expect(span3.toPlainText(), 'Soft green grass covered the garden.');
      final lit3 = span3.children!.whereType<TextSpan>().singleWhere(
        (s) => s.style?.fontWeight == FontWeight.w600,
      );
      expect(lit3.text, 'green');

      // Clearing sleep timer hides countdown badge.
      player.setSleepRemaining(null);
      await tester.pump();
      expect(find.byKey(const ValueKey<String>('bedside_sleep_countdown_badge')), findsNothing);
    },
  );

  testWidgets(
    'Bedside handles audio-only, missing cover/title/duration, Flip cover size, cutouts, and folds without overflow',
    (tester) async {
      final player = _FakePlayer(position: const Duration(seconds: 15), duration: null);
      addTearDown(player.dispose);

      // 1. Flip cover screen (360x380) with large text scale, audio-only, missing cover & empty title.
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
            home: BedsideListeningFace(
              book: audioOnlyBook,
              player: player,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Untitled audiobook'), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('bedside_play_pause_button')), findsOneWidget);
      expect(find.byKey(const ValueKey<String>('bedside_close_button')), findsOneWidget);

      // 2. Unfolded Fold with vertical fold at x=420: cover left, sentence & play right of fold.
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
      final coverRect = tester.getRect(find.byKey(const ValueKey<String>('bedside_cover_art')));
      final playRect = tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      expect(coverRect.right, lessThanOrEqualTo(420));
      expect(playRect.left, greaterThanOrEqualTo(420));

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
      final topCover = tester.getRect(find.byKey(const ValueKey<String>('bedside_cover_art')));
      final bottomPlay = tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      expect(topCover.bottom, lessThanOrEqualTo(440));
      expect(bottomPlay.top, greaterThanOrEqualTo(460));

      // 4. Phone landscape (844x390) with side cutouts & bottom nav keeps controls inside safe area.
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
      final landCover = tester.getRect(find.byKey(const ValueKey<String>('bedside_cover_art')));
      final landClose = tester.getRect(find.byKey(const ValueKey<String>('bedside_close_button')));
      final landPlay = tester.getRect(find.byKey(const ValueKey<String>('bedside_play_pause_button')));
      expect(landCover.left, greaterThanOrEqualTo(cutouts.left));
      expect(landClose.right, lessThanOrEqualTo(landscape.width - cutouts.right));
      expect(landPlay.bottom, lessThanOrEqualTo(landscape.height - cutouts.bottom));
    },
  );

  testWidgets(
    'Bedside respects AudioCoordinator ownership when another book owns playback',
    (tester) async {
      final storage = _InMemoryStorage();
      final store = LibraryStore(storage: storage);
      final bookA = _sampleBook(id: 'book-a', title: 'Book A');
      final bookB = _sampleBook(id: 'book-b', title: 'Book B');
      await storage.save(bookA);
      await storage.save(bookB);
      await store.load();
      final player = _FakePlayer(position: const Duration(seconds: 3));
      final coordinator = AudioCoordinator(
        store: store,
        player: player,
        fileExists: (_) => true,
      );
      await coordinator.switchToBook(bookB, autoPlay: true);
      addTearDown(storage.cleanUp);

      await tester.binding.setSurfaceSize(const Size(844, 390));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(
          home: BedsideListeningFace(
            book: bookA,
            player: player,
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
    },
  );
}
