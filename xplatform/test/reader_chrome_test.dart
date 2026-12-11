import 'dart:async';
import 'dart:io';
import 'dart:ui'
    show
        DisplayFeature,
        DisplayFeatureState,
        DisplayFeatureType,
        SemanticsAction,
        Tristate;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/audio/audio_coordinator.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/main.dart' show activeReadAlongMode;
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_settings_sheet.dart';
import 'package:ink_and_echo/reader/reader_theme.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:ink_and_echo/widgets/app_header.dart';
import 'package:ink_and_echo/widgets/app_scaffold.dart';

/// The node's rect in logical window coordinates.
Rect _logicalRect(SemanticsNode node, double devicePixelRatio) {
  var rect = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) rect = MatrixUtils.transformRect(transform, rect);
  }
  return Rect.fromLTRB(
    rect.left / devicePixelRatio,
    rect.top / devicePixelRatio,
    rect.right / devicePixelRatio,
    rect.bottom / devicePixelRatio,
  );
}

class _FakePlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = true;
  bool _playing = false;
  Duration _position = const Duration(minutes: 4, seconds: 38);
  final Duration _duration = const Duration(minutes: 14, seconds: 10);
  double _rate = 1.0;
  String? _currentPath;
  Duration? _sleepRemaining;
  bool _hasSleepTimer = false;
  final List<Duration> skips = [];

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

  void setPlaying(bool v) {
    _playing = v;
    notifyListeners();
  }

  void setReady(bool ready) {
    _ready = ready;
    notifyListeners();
  }

  void setPosition(Duration d) {
    _position = d;
    notifyListeners();
  }

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) => const Stream<Duration>.empty();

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
    final maxMs = _duration.inMilliseconds;
    _position = Duration(
      milliseconds: (seconds * 1000).round().clamp(0, maxMs),
    );
    notifyListeners();
  }

  @override
  Future<void> skip(Duration delta) async {
    skips.add(delta);
    await seekSeconds((_position + delta).inMilliseconds / 1000.0);
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) {
    _sleepRemaining = duration;
    _hasSleepTimer = duration != null;
    notifyListeners();
  }

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    super.dispose();
  }
}

class _InMemoryStorage extends LibraryStorage {
  final Map<String, StoredBook> _books = {};
  final Directory _tempDir = Directory.systemTemp.createTempSync(
    'echoleaf_chrome_test_',
  );

  void cleanUp() {
    if (_tempDir.existsSync()) {
      _tempDir.deleteSync(recursive: true);
    }
  }

  @override
  Future<List<StoredBook>> loadAll() async => _books.values.toList();

  @override
  Future<StoredBook?> find(String id) async => _books[id];

  @override
  Future<Directory> bookDir(String id) async {
    final dir = Directory('${_tempDir.path}/$id');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  @override
  Future<void> save(StoredBook book) async {
    _books[book.id] = book;
  }

  @override
  Future<void> delete(String id) async {
    _books.remove(id);
  }
}

StoredBook _makeBook({
  String id = 'selfish-giant',
  bool withAudio = true,
}) => StoredBook(
  id: id,
  title: 'The Selfish Giant',
  author: 'Oscar Wilde',
  segments: const [
    TextSegment(
      id: 'ch1',
      title: 'Chapter 1',
      text:
          'Every afternoon, as they were coming from school, the children used '
          'to go and play in the Giant’s garden.\n\n'
          'It was a large lovely garden, with soft green grass.',
    ),
    TextSegment(
      id: 'ch2',
      title: 'Chapter 2',
      text: 'One day the Giant came back from visiting the Cornish ogre.',
    ),
  ],
  audioPath: withAudio ? '/virtual/selfish-giant/demo.m4b' : null,
  addedAt: DateTime.utc(2026, 12, 1),
);

AlignmentMap _makeAlignment() => AlignmentMap(
  createdAt: DateTime.utc(2026, 12, 1),
  modelIdentifier: 'base.en',
  words: const [
    WordAnchor(
      segmentId: 'ch1',
      wordIndex: 0,
      startSeconds: 0.0,
      endSeconds: 1.0,
      confidence: 0.95,
    ),
  ],
  sentences: const [
    SentenceAnchor(
      segmentId: 'ch1',
      sentenceIndex: 0,
      startSeconds: 0.0,
      endSeconds: 5.0,
    ),
  ],
);

/// Shows the reader's controls unless they show (they do on open since
/// brief 40 C1).
Future<void> _showControls(WidgetTester tester) async {
  if (find.byType(ReaderHeader).evaluate().isEmpty) {
    await _tapPageSurface(tester);
  }
}

/// Hides the reader's controls if they show.
Future<void> _hideControls(WidgetTester tester) async {
  if (find.byType(ReaderHeader).evaluate().isNotEmpty) {
    await _tapPageSurface(tester);
  }
}

Future<void> _tapPageSurface(WidgetTester tester) async {
  final pageRect = tester.getRect(find.byType(CurlPageView));
  // Tap the middle of the page (avoids the 25% left/right edge turn zones,
  // the header drawn over the page top, the controls and floating audio pill
  // at the bottom, and the progress footer).
  // With the controls hidden the top margin is open page; once they show,
  // the header covers it, so tap lower (brief 40 C1). Space taps apart so the
  // page text never reads two as a double tap.
  final controlsShow = find.byType(ReaderHeader).evaluate().isNotEmpty;
  await tester.pump(kDoubleTapTimeout);
  await tester.tapAt(
    Offset(
      pageRect.center.dx,
      controlsShow ? pageRect.top + pageRect.height * 0.4 : pageRect.top + 8,
    ),
  );
  await tester.pump();
}

SemanticsFinder _audioButton(String label) => find.semantics.byPredicate(
  (node) =>
      node.label == label && node.getSemanticsData().flagsCollection.isButton,
);

void _expectAudioButton(String label, {bool hasTap = true}) {
  final nodes = _audioButton(label).evaluate();
  expect(nodes, hasLength(1), reason: label);
  expect(
    nodes.single.getSemanticsData().hasAction(SemanticsAction.tap),
    hasTap,
    reason: label,
  );
}

Future<void> _tapAudioButton(WidgetTester tester, String label) async {
  _expectAudioButton(label);
  tester.semantics.tap(_audioButton(label));
  await tester.pump();
}

Future<void> _pumpAudioReader(
  WidgetTester tester,
  _FakePlayer player, {
  Size size = const Size(412, 915),
  List<DisplayFeature> displayFeatures = const [],
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  tester.view.displayFeatures = displayFeatures;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDisplayFeatures);
  final storage = _InMemoryStorage();
  final book = _makeBook();
  await storage.save(book);
  final store = LibraryStore(storage: storage);
  await store.load();
  addTearDown(() {
    store.dispose();
    storage.cleanUp();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light),
      home: ReaderScreen(
        store: store,
        book: book,
        player: player,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 100,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _expectTransportTraversal(
  WidgetTester tester,
  Finder player, {
  List<Finder> beforeTransport = const [],
  List<SemanticsNode> afterTransport = const [],
  bool playing = false,
  bool enabled = true,
}) {
  SemanticsNode control(IconData icon) => tester.getSemantics(
    find.descendant(of: player, matching: find.byIcon(icon)),
  );

  final transport = [
    control(CupertinoIcons.gobackward_15),
    control(playing ? Icons.pause : Icons.play_arrow),
    control(CupertinoIcons.goforward_15),
  ];
  expect(
    tester.semantics.simulatedAccessibilityTraversal(),
    containsAllInOrder([
      ...beforeTransport.map(
        (finder) => tester.getSemantics(
          find.descendant(of: player, matching: finder),
        ),
      ),
      ...transport,
      ...afterTransport,
    ]),
  );
  expect(transport.map((node) => node.label), [
    'Back 15 seconds',
    playing ? 'Pause' : 'Play',
    'Forward 15 seconds',
  ]);
  for (final node in transport) {
    final data = node.getSemanticsData();
    expect(data.flagsCollection.isButton, isTrue, reason: node.label);
    expect(
      data.flagsCollection.isEnabled,
      enabled ? Tristate.isTrue : Tristate.isFalse,
      reason: node.label,
    );
    expect(data.hasAction(SemanticsAction.tap), enabled, reason: node.label);
  }
}

void main() {
  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
    activeReadAlongMode.value = ReadAlongMode.sentence;
  });

  testWidgets(
    'controls show on open; middle tap toggles header, rail, and audio panel while preserving pageView state',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeBook(withAudio: true);
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: _makeAlignment(),
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pump();

      // Bars and desktop rail show on open (brief 40 C1); a middle tap hides
      // them.
      expect(find.byType(ReaderHeader), findsOneWidget);
      final pageStateBefore = tester.state(find.byType(CurlPageView));
      await _hideControls(tester);
      expect(find.byType(ReaderHeader), findsNothing);
      expect(find.byType(ReaderAudioBar), findsNothing);
      expect(find.byType(ReaderChapterRail), findsNothing);

      // Tap middle of page to reveal bars + desktop rail.
      await _tapPageSurface(tester);

      expect(find.byType(ReaderHeader), findsOneWidget);
      expect(find.byType(ReaderAudioBar), findsOneWidget);
      expect(find.byType(ReaderChapterRail), findsOneWidget);
      expect(find.bySemanticsLabel('Back to library'), findsOneWidget);
      expect(find.bySemanticsLabel('Reading settings'), findsOneWidget);
      expect(find.bySemanticsLabel('Contents'), findsOneWidget);
      expect(find.bySemanticsLabel('More options'), findsOneWidget);
      expect(find.text('The Selfish Giant'), findsOneWidget);
      expect(find.text('Aa'), findsOneWidget);
      expect(find.text('1×'), findsOneWidget);
      expect(find.text('Sleep'), findsOneWidget);
      expect(find.text('Sentence'), findsOneWidget);
      expect(find.text('Chapters'), findsOneWidget);

      // Persistent pageView slot must preserve CurlPageView State when chrome/rail mount.
      final pageStateShown = tester.state(find.byType(CurlPageView));
      expect(identical(pageStateBefore, pageStateShown), isTrue);

      // Tap middle again to hide bars + desktop rail.
      await _tapPageSurface(tester);

      expect(find.byType(ReaderHeader), findsNothing);
      expect(find.byType(ReaderAudioBar), findsNothing);
      expect(find.byType(ReaderChapterRail), findsNothing);
      expect(
        identical(pageStateBefore, tester.state(find.byType(CurlPageView))),
        isTrue,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'floating audio control appears only while playing with bars hidden, stays out of ReaderShell rebuilds, and expands to full bars',
    (tester) async {
      void expectAudioSemantics({String? playback, bool floating = false}) {
        final expectedControls = {
          'Play': playback == 'Play' ? 1 : 0,
          'Pause': playback == 'Pause' ? 1 : 0,
          'Back 15 seconds': playback == null ? 0 : 1,
          'Forward 15 seconds': playback == null ? 0 : 1,
          'Show audio controls': floating ? 1 : 0,
        };
        for (final entry in expectedControls.entries) {
          expect(
            find.semantics.byLabel(entry.key).evaluate(),
            hasLength(entry.value),
            reason: entry.key,
          );
        }

        final progress = find.semantics.byLabel('Audio progress').evaluate();
        expect(progress, hasLength(floating ? 1 : 0));
        expect(
          progress.where(
            (node) => node.getSemanticsData().hasAction(SemanticsAction.tap),
          ),
          isEmpty,
          reason: 'The progress indicator has no tap action.',
        );
        if (floating) {
          final pill = find.byKey(const ValueKey('reader-floating-audio-pill'));
          expect(
            progress.single.rect.width,
            lessThan(tester.getSize(pill).width),
          );

          final pillRect = tester.getRect(pill).inflate(1);
          bool insidePill(SemanticsNode node) {
            final rect = _logicalRect(node, tester.view.devicePixelRatio);
            return pillRect.contains(rect.topLeft) &&
                pillRect.contains(rect.bottomRight);
          }

          final unlabelledTaps = find.semantics
              .byPredicate(
                (node) =>
                    node.getSemanticsData().hasAction(SemanticsAction.tap) &&
                    node.label.isEmpty &&
                    insidePill(node),
              )
              .evaluate();
          expect(
            unlabelledTaps,
            isEmpty,
            reason: 'No node in the floating pill offers an unlabelled tap.',
          );
        }
      }

      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeBook(withAudio: true);
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: _makeAlignment(),
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pump();
      await _hideControls(tester);

      // Paused + bars hidden -> no floating controls rendered.
      expect(find.byTooltip('Show audio controls'), findsNothing);
      expect(find.byIcon(CupertinoIcons.gobackward_15), findsNothing);
      expectAudioSemantics();

      final shellBefore = tester.widget<ReaderShell>(find.byType(ReaderShell));

      // Start playback -> floating pill appears without rebuilding ReaderShell.
      player.setPlaying(true);
      await tester.pump();

      expect(
        identical(tester.widget<ReaderShell>(find.byType(ReaderShell)), shellBefore),
        isTrue,
      );
      expect(find.byTooltip('Show audio controls'), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.gobackward_15), findsOneWidget);
      expect(find.byIcon(CupertinoIcons.goforward_15), findsOneWidget);
      expect(find.byIcon(Icons.pause), findsOneWidget);
      expectAudioSemantics(playback: 'Pause', floating: true);

      // Forward 15s works directly from the floating pill.
      await tester.tap(find.byIcon(CupertinoIcons.goforward_15));
      await tester.pump();
      expect(player.skips, [const Duration(seconds: 15)]);

      // Position tick does not rebuild ReaderShell.
      player.setPosition(const Duration(minutes: 6));
      await tester.pump();
      expect(
        identical(tester.widget<ReaderShell>(find.byType(ReaderShell)), shellBefore),
        isTrue,
      );

      // Pausing via the floating pill keeps the pill visible with Play in reach
      // without rebuilding ReaderShell.
      await tester.tap(find.bySemanticsLabel('Pause'));
      await tester.pump();
      expect(player.isPlaying, isFalse);
      expect(
        identical(tester.widget<ReaderShell>(find.byType(ReaderShell)), shellBefore),
        isTrue,
      );
      expect(find.byTooltip('Show audio controls'), findsOneWidget);
      expect(find.bySemanticsLabel('Play'), findsOneWidget);
      expect(find.byIcon(Icons.play_arrow), findsOneWidget);
      expectAudioSemantics(playback: 'Play', floating: true);

      // Tapping Play on the preserved pill resumes playback cleanly.
      await tester.tap(find.bySemanticsLabel('Play'));
      await tester.pump();
      expect(player.isPlaying, isTrue);
      expect(find.bySemanticsLabel('Pause'), findsOneWidget);

      // An external pause (not triggered from the pill) hides the pill.
      player.setPlaying(false);
      await tester.pump();
      expect(find.byTooltip('Show audio controls'), findsNothing);

      // Pause via the pill again, then expand to full bars: hiding full bars
      // while still paused leaves the reader clean (pill stays hidden).
      player.setPlaying(true);
      await tester.pump();
      await tester.tap(find.bySemanticsLabel('Pause'));
      await tester.pump();
      expect(find.bySemanticsLabel('Play'), findsOneWidget);

      // Expand chevron reveals full chrome and hides the floating pill.
      await tester.tap(find.byTooltip('Show audio controls'));
      await tester.pump();

      expect(find.byType(ReaderHeader), findsOneWidget);
      expect(find.byType(ReaderAudioBar), findsOneWidget);
      expect(find.byTooltip('Show audio controls'), findsNothing);
      expectAudioSemantics(playback: 'Play');

      player.setPlaying(true);
      await tester.pump();
      expectAudioSemantics(playback: 'Pause');
      player.setPlaying(false);
      await tester.pump();

      await _hideControls(tester);
      expect(find.byType(ReaderHeader), findsNothing);
      expect(find.byTooltip('Show audio controls'), findsNothing);

      // Other-book playback (isActiveAudioBook: false) never renders the pill.
      player.setPlaying(true);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: ReaderFloatingAudioControl(
              player: player,
              palette: ReaderPalette.paper,
              isActiveAudioBook: false,
              onExpand: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byTooltip('Show audio controls'), findsNothing);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'floating and expanded transport buttons run playback actions through semantics',
    (tester) async {
      final player = _FakePlayer();
      addTearDown(player.dispose);
      await _pumpAudioReader(tester, player);
      await _hideControls(tester);
      player.setPlaying(true);
      await tester.pump();

      const back = 'Back 15 seconds';
      const forward = 'Forward 15 seconds';
      player.setReady(false);
      await tester.pump();
      for (final label in [back, 'Pause', forward]) {
        _expectAudioButton(label, hasTap: false);
      }
      _expectAudioButton('Show audio controls');
      player.setReady(true);
      await tester.pump();

      final position = player.position;
      const skip = Duration(seconds: 15);
      await _tapAudioButton(tester, back);
      expect(player.position, position - skip);
      await _tapAudioButton(tester, forward);
      expect(player.position, position);
      await _tapAudioButton(tester, 'Pause');
      expect(player.isPlaying, isFalse);
      await _tapAudioButton(tester, 'Play');
      expect(player.isPlaying, isTrue);
      await _tapAudioButton(tester, 'Show audio controls');
      expect(find.byType(ReaderAudioBar), findsOneWidget);
      expect(find.semantics.byLabel('Show audio controls').evaluate(), isEmpty);

      await _tapAudioButton(tester, forward);
      expect(player.position, position + skip);
      await _tapAudioButton(tester, back);
      expect(player.position, position);
      await _tapAudioButton(tester, 'Pause');
      expect(player.isPlaying, isFalse);
      await _tapAudioButton(tester, 'Play');
      expect(player.isPlaying, isTrue);

      player.setReady(false);
      await tester.pump();
      for (final label in [back, 'Pause', forward]) {
        _expectAudioButton(label, hasTap: false);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  group('reader semantic traversal', () {
    late _FakePlayer player;

    setUp(() {
      player = _FakePlayer();
      addTearDown(player.dispose);
    });

    testWidgets('floating pill starts with rewind, before progress', (
      tester,
    ) async {
      await _pumpAudioReader(tester, player);
      await _hideControls(tester);
      player.setPlaying(true);
      await tester.pump();

      _expectTransportTraversal(
        tester,
        find.byKey(const ValueKey('reader-floating-audio-pill')),
        afterTransport: [
          find.semantics.byLabel('Audio progress').evaluate().single,
          find.semantics.byLabel('Show audio controls').evaluate().single,
        ],
        playing: true,
      );
    });

    testWidgets('expanded stacked bar puts rewind after the scrubber', (
      tester,
    ) async {
      await _pumpAudioReader(tester, player);
      await _hideControls(tester);
      player.setPlaying(true);
      await tester.pump();
      await _tapAudioButton(tester, 'Show audio controls');

      _expectTransportTraversal(
        tester,
        find.byType(ReaderAudioBar),
        beforeTransport: [
          find.byType(Slider),
          find.text(formatDuration(player.duration!)),
        ],
        playing: true,
      );
    });

    testWidgets('compact landscape bar puts rewind after the scrubber', (
      tester,
    ) async {
      await _pumpAudioReader(tester, player, size: const Size(915, 412));
      await _showControls(tester);

      _expectTransportTraversal(
        tester,
        find.byType(ReaderAudioBar),
        beforeTransport: [
          find.text(formatDuration(player.position)),
          find.byType(Slider),
          find.text(formatDuration(player.duration!)),
        ],
      );
    });

    const tabletopSize = Size(900, 1100);
    for (final lowerPaneHeight in [550.0, 100.0]) {
      final compact = lowerPaneHeight == 100.0;
      testWidgets(
        '${compact ? 'compact' : 'stacked'} tabletop deck puts rewind after the scrubber',
        (tester) async {
          await _pumpAudioReader(
            tester,
            player,
            size: tabletopSize,
            displayFeatures: [
              DisplayFeature(
                bounds: Rect.fromLTWH(
                  0,
                  tabletopSize.height - lowerPaneHeight - 20,
                  tabletopSize.width,
                  20,
                ),
                type: DisplayFeatureType.fold,
                state: DisplayFeatureState.postureHalfOpened,
              ),
            ],
          );
          final deck = find.byKey(const ValueKey('reader-tabletop-audio-deck'));
          final elapsed = find.text(formatDuration(player.position));

          _expectTransportTraversal(
            tester,
            deck,
            beforeTransport: [
              if (compact) elapsed,
              find.byType(Slider),
              if (!compact) elapsed,
              find.text(formatDuration(player.duration!)),
            ],
          );
        },
      );
    }

    testWidgets('fold companion puts rewind after the scrubber', (tester) async {
      activeReaderSettings.value = const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
      );
      await _pumpAudioReader(
        tester,
        player,
        size: const Size(900, 840),
        displayFeatures: const [
          DisplayFeature(
            bounds: Rect.fromLTWH(340, 0, 24, 840),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureFlat,
          ),
        ],
      );

      _expectTransportTraversal(
        tester,
        find.byKey(const ValueKey('reader-fold-companion-player')),
        beforeTransport: [
          find.byType(Slider),
          find.text(formatDuration(player.duration!)),
        ],
      );
    });

    testWidgets('Audio controls sheet orders and enables its transport buttons', (
      tester,
    ) async {
      await _pumpAudioReader(tester, player);
      await _showControls(tester);
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio controls'));
      await tester.pumpAndSettle();

      for (final ready in [true, false]) {
        player.setReady(ready);
        await tester.pump();
        _expectTransportTraversal(
          tester,
          find.byKey(const ValueKey('reader_audio_sheet_surface')),
          beforeTransport: [
            find.byType(Slider),
            find.text('-${formatDuration(player.duration! - player.position)}'),
          ],
          enabled: ready,
        );
      }
    });

    for (final size in [const Size(412, 915), const Size(1000, 800)]) {
      testWidgets('reader traversal has no silent stops at ${size.width} dp', (
        tester,
      ) async {
        List<SemanticsNode> expectSpokenStops() {
          final traversal = tester.semantics
              .simulatedAccessibilityTraversal()
              .toList();
          expect(
            traversal.where(
              (node) => node.label.trim().isEmpty && node.value.trim().isEmpty,
            ),
            isEmpty,
            reason: 'Every stop in the reader should have spoken content.',
          );
          return traversal;
        }

        await _pumpAudioReader(tester, player, size: size);
        // The controls show on open (brief 40 C1); hide them the way a
        // screen reader does, which leaves the text unfocused.
        tester.semantics.tap(find.semantics.byLabel('Reading area'));
        await tester.pump();
        expect(find.byType(ReaderHeader), findsNothing);
        expectSpokenStops();
        final readingArea = find.semantics.byLabel('Reading area');
        final paragraph = find.semantics.byLabel(RegExp('^Every afternoon'));
        expect(
          readingArea.evaluate().single.hintOverrides?.onTapHint,
          'show controls',
        );
        expect(
          paragraph.evaluate().single.hintOverrides?.onTapHint,
          'show controls',
        );
        tester.semantics.tap(readingArea);
        await tester.pump();
        expect(
          readingArea.evaluate().single.hintOverrides?.onTapHint,
          'hide controls',
        );
        expect(
          paragraph.evaluate().single.hintOverrides?.onTapHint,
          'hide controls',
        );
        final traversal = expectSpokenStops();
        final aaIndex = traversal.indexWhere(
          (node) => node.label == 'Reading settings',
        );
        expect(aaIndex, greaterThanOrEqualTo(2));
        expect(aaIndex, lessThan(traversal.length - 1));
        expect(traversal[aaIndex - 2].label, 'The Selfish Giant');
        expect(traversal[aaIndex - 1].label, 'Bookmark this page');
        expect(traversal[aaIndex + 1].label, 'Contents');

        tester.semantics.tap(paragraph);
        await tester.pump();
        expect(find.byType(ReaderHeader), findsNothing);
      });
    }

    testWidgets('collapsed desktop rail buttons have spoken labels', (
      tester,
    ) async {
      await _pumpAudioReader(tester, player, size: const Size(1000, 800));
      await _showControls(tester);

      final rail = find.byType(ReaderChapterRail);
      final controls = {
        Icons.list: 'Chapters',
        Icons.bookmark_outline: 'Bookmarks',
        Icons.text_snippet_outlined: 'Notes',
        Icons.more_horiz: 'Reader options',
      };
      final nodes = [
        for (final icon in controls.keys)
          tester.getSemantics(
            find.descendant(of: rail, matching: find.byIcon(icon)),
          ),
      ];
      expect(
        tester.semantics.simulatedAccessibilityTraversal(),
        containsAllInOrder(nodes),
      );
      expect(nodes.map((node) => node.label), orderedEquals(controls.values));
      expect(
        nodes.map((node) => node.getSemanticsData().flagsCollection.isSelected),
        [Tristate.isTrue, Tristate.isFalse, Tristate.isFalse, Tristate.none],
      );
      for (final node in nodes) {
        final data = node.getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue, reason: node.label);
        expect(data.hasAction(SemanticsAction.tap), isTrue, reason: node.label);
      }
    });

    testWidgets('desktop More options comes before the reader page text', (
      tester,
    ) async {
      await _pumpAudioReader(tester, player, size: const Size(1000, 800));
      await _showControls(tester);

      final more = find.byTooltip('More options');
      // The header is drawn over the top of the page (brief 40 C1).
      expect(
        tester.getTopLeft(more).dy,
        lessThan(tester.getTopLeft(find.textContaining('Every afternoon')).dy),
      );
      final pageText = find.semantics
          .byLabel(RegExp('^Every afternoon'))
          .evaluate()
          .single;
      expect(
        tester.semantics.simulatedAccessibilityTraversal(),
        containsAllInOrder([
          tester.getSemantics(find.byTooltip('Bookmark this page')),
          tester.getSemantics(find.byTooltip('Reading settings')),
          tester.getSemantics(find.byTooltip('Contents')),
          tester.getSemantics(more),
          pageText,
        ]),
      );
      final centers = [
        for (final label in [
          'Bookmark this page',
          'Reading settings',
          'Contents',
          'More options',
        ])
          tester.getCenter(find.byTooltip(label)).dx,
      ];
      expect(centers, orderedEquals([...centers]..sort()));
    });

    testWidgets('each paragraph is one traversal stop with its custom actions', (
      tester,
    ) async {
      await _pumpAudioReader(tester, player);
      final paragraphs = _makeBook().segments.first.text.split('\n\n');
      final actionIds = {
        for (final label in [
          'Play from Here (Align Audio First)',
          'Highlight',
          'Add Note…',
          'Copy Paragraph',
          'Bookmark',
          'Paragraph actions',
          'Select text',
        ])
          CustomSemanticsAction.getIdentifier(
            CustomSemanticsAction(label: label),
          ),
      };
      final paragraphStops = tester.semantics
          .simulatedAccessibilityTraversal()
          .where((node) {
            final ids = node.getSemanticsData().customSemanticsActionIds;
            return (ids?.any(actionIds.contains) ?? false) ||
                paragraphs.contains(node.label.trim()) ||
                paragraphs.contains(node.value.trim());
          });

      expect(paragraphStops.map((node) => node.label), orderedEquals(paragraphs));
      for (final node in paragraphStops) {
        expect(node.value, isEmpty, reason: 'Avoid speaking the text twice.');
        final customActions = node.getSemanticsData().customSemanticsActionIds;
        expect(
          customActions?.where(
            (id) => CustomSemanticsAction.getAction(id)?.action == null,
          ),
          unorderedEquals(actionIds),
        );
      }
    });
  });

  testWidgets(
    'expanded player chips, attach and switch activate through their labeled semantics',
    (tester) async {
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final book = _makeBook();
      var readAlongMode = ReadAlongMode.sentence;
      var attachments = 0;
      var alignments = 0;
      var chapterRequests = 0;
      var bedsideRequests = 0;
      var switches = 0;

      Future<void> pumpPanel(
        StoredBook book, {
        bool hasAlignment = true,
        bool isAligning = false,
        bool showSwitch = false,
        VoidCallback? onSwitch,
      }) => tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ReaderAudioBar(
                player: player,
                book: book,
                palette: ReaderPalette.paper,
                chapterLabel: 'Chapter 1',
                readAlongMode: readAlongMode,
                onReadAlongModeChanged: (mode) => readAlongMode = mode,
                hasAlignment: hasAlignment,
                isAligning: isAligning,
                showSwitchToAudioBar: showSwitch,
                activeBookTitle: 'Other book',
                activeBookPlaying: true,
                onSwitchToThisBook: onSwitch,
                onAttach: () => attachments++,
                onAlign: () => alignments++,
                onChapters: () => chapterRequests++,
                onBedside: () => bedsideRequests++,
              ),
            ),
          ),
        ),
      );

      await pumpPanel(book);
      await _tapAudioButton(tester, 'Chapters');
      expect(chapterRequests, 1);
      await _tapAudioButton(tester, 'Bedside');
      expect(bedsideRequests, 1);

      await _tapAudioButton(tester, 'Playback speed 1×');
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.25×'));
      await tester.pumpAndSettle();
      expect(player.rate, 1.25);

      await _tapAudioButton(tester, 'Sleep timer Sleep');
      await tester.pumpAndSettle();
      await tester.tap(find.text('15 min'));
      await tester.pumpAndSettle();
      expect(player.sleepRemaining, const Duration(minutes: 15));

      await _tapAudioButton(tester, 'Read-along highlight Sentence');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Word'));
      await tester.pumpAndSettle();
      expect(readAlongMode, ReadAlongMode.word);

      await pumpPanel(book, hasAlignment: false);
      await _tapAudioButton(tester, 'Align audio with text');
      expect(alignments, 1);
      await pumpPanel(book, hasAlignment: false, isAligning: true);
      _expectAudioButton('Aligning audio', hasTap: false);

      await pumpPanel(_makeBook(withAudio: false));
      await _tapAudioButton(tester, 'Attach audiobook');
      expect(attachments, 1);

      await pumpPanel(book, showSwitch: true, onSwitch: () => switches++);
      await _tapAudioButton(tester, 'Play this audiobook');
      expect(switches, 1);
      await pumpPanel(book, showSwitch: true);
      _expectAudioButton('Play this audiobook', hasTap: false);
    },
  );

  testWidgets(
    'Enter activates floating audio, Space plays and arrows turn reader pages',
    (tester) async {
      final player = _FakePlayer();
      addTearDown(player.dispose);
      await _pumpAudioReader(tester, player);
      // The reader's keys sit on its focus scope (brief 40 C5).
      final readerFocus = FocusScope.of(
        tester.element(find.byType(ReaderShell)),
      );
      player.setPlaying(true);
      await tester.pump();

      final pauseFocus = Focus.of(tester.element(find.byIcon(Icons.pause)));
      pauseFocus.requestFocus();
      await tester.pump();
      expect(pauseFocus.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(player.isPlaying, isFalse);
      expect(find.byTooltip('Play'), findsOneWidget);

      // Leaving the button hands focus back to the reader's scope.
      pauseFocus.unfocus();
      await tester.pump();
      expect(readerFocus.hasPrimaryFocus, isTrue);
      final controller = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .controller;
      final page = controller.effectivePage;
      // A book with an audiobook: Space plays and pauses on Windows and
      // Linux (brief 40 C5) and leaves the page alone.
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(player.isPlaying, isTrue);
      expect(controller.effectivePage, page);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      expect(player.isPlaying, isFalse);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(controller.effectivePage, page + 1);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(controller.effectivePage, page);
      expect(player.isPlaying, isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Aa header button opens ReaderSettingsSheet, theme changes update ReaderPalette live, and overflow preserves existing actions',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeBook(withAudio: true);
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: _makeAlignment(),
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pump();

      // Default theme is Paper (#F4EFE6).
      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        ReaderPalette.paper.background,
      );

      // Reveal chrome.
      await _showControls(tester);

      // Switch to Dark theme via activeReaderSettings -> Scaffold and Header update live.
      activeReaderSettings.value = activeReaderSettings.value.copyWith(
        theme: ReaderTheme.dark,
      );
      await tester.pump();

      expect(
        tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
        ReaderPalette.dark.background,
      );
      expect(
        tester.widget<ReaderHeader>(find.byType(ReaderHeader)).palette,
        ReaderPalette.dark,
      );

      // Tap Aa -> opens top-right popover without changing book layout, and
      // Escape returns focus to the Aa button.
      final pageRectBefore = tester.getRect(find.byType(ReaderScreen));
      await tester.tap(find.byTooltip('Reading settings'));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSettingsSheet), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('reader_settings_popover_container')),
        findsOneWidget,
      );
      expect(tester.getRect(find.byType(ReaderScreen)), pageRectBefore);

      // Dismiss Aa popover with Escape -> focus returns to the Aa button.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(ReaderSettingsSheet), findsNothing);
      final aaInkWell = tester.widget<InkWell>(
        find
            .descendant(
              of: find.byTooltip('Reading settings'),
              matching: find.byType(InkWell),
            )
            .first,
      );
      expect(aaInkWell.focusNode?.hasFocus, isTrue);

      // Tap overflow -> preserves existing annotations, audio, align, backup, replace actions.
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      expect(find.text('All annotations'), findsOneWidget);
      expect(find.text('Audio controls'), findsOneWidget);
      expect(find.text('Re-align audio with text'), findsOneWidget);
      expect(find.text('Export sync backup'), findsOneWidget);
      expect(find.text('Import sync backup'), findsOneWidget);
      expect(find.text('Replace audiobook…'), findsOneWidget);

      // Dismiss overflow menu cleanly.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Change Read-Along mode from full audio panel chip (Sentence -> Word).
      await tester.tap(find.text('Sentence'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Word'));
      await tester.pumpAndSettle();
      expect(find.text('Word'), findsOneWidget);
      expect(activeReadAlongMode.value, ReadAlongMode.word);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'full audio panel shows Attach prompt when no audio, and Align chip when unaligned',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(412, 915));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final noAudioBook = _makeBook(withAudio: false);
      await storage.save(noAudioBook);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: noAudioBook,
            player: player,
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pump();

      await _showControls(tester);
      expect(find.text('No audiobook attached'), findsOneWidget);
      expect(find.text('Attach…'), findsOneWidget);
      expect(find.bySemanticsLabel('Attach audiobook'), findsOneWidget);

      // Unaligned book with audio shows Align chip.
      final unalignedBook = _makeBook(
        id: 'selfish-giant-unaligned',
        withAudio: true,
      );
      await storage.save(unalignedBook);
      await store.load();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            key: const ValueKey('unaligned'),
            store: store,
            book: unalignedBook,
            player: player,
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pump();
      await _showControls(tester);
      expect(find.text('Align'), findsOneWidget);
      expect(find.bySemanticsLabel('Align audio with text'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'ReaderShell, ReaderHeader, ReaderAudioBar, and floating controls never overflow on extreme short/narrow windows',
    (tester) async {
      final book = _makeBook(withAudio: true);
      final player = _FakePlayer()..setPlaying(true);
      addTearDown(player.dispose);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final size in const [
        Size(844, 360),
        Size(667, 320),
        Size(480, 300),
        Size(340, 260),
        Size(320, 200),
      ]) {
        await tester.binding.setSurfaceSize(size);
        // Hidden chrome with floating audio pill.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: ReaderShell(
                pageView: const ColoredBox(color: Color(0xFFF4EFE6)),
                floatingAudio: ReaderFloatingAudioControl(
                  player: player,
                  palette: ReaderPalette.paper,
                  isActiveAudioBook: true,
                  onExpand: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'floating pill must not overflow at $size',
        );

        // Shown chrome with header + full audio panel.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: ReaderShell(
                header: ReaderHeader(
                  title: book.title,
                  palette: ReaderPalette.paper,
                  onBack: () {},
                  onReaderSettings: () {},
                  onChapters: () {},
                  onOverflow: () {},
                ),
                pageView: const ColoredBox(color: Color(0xFFF4EFE6)),
                audioBar: ReaderAudioBar(
                  player: player,
                  book: book,
                  palette: ReaderPalette.paper,
                  chapterLabel: 'Chapter 1',
                  readAlongMode: ReadAlongMode.sentence,
                  onReadAlongModeChanged: (_) {},
                  hasAlignment: true,
                  isAligning: false,
                  onAttach: () {},
                  onAlign: () {},
                  onChapters: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'shown chrome must not overflow at $size',
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'ReaderScreen renders brief phone/landscape/desktop viewports without overflow and avoids keyboard inset resize',
    (tester) async {
      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeBook(withAudio: true);
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer();
      player.setPlaying(true);
      addTearDown(() {
        store.dispose();
        player.dispose();
      });
      addTearDown(() => tester.binding.setSurfaceSize(null));

      for (final size in const [
        Size(412, 915),
        Size(915, 412),
        Size(844, 360),
        Size(667, 320),
        Size(340, 260),
        Size(1280, 800),
        Size(1920, 1080),
      ]) {
        await tester.binding.setSurfaceSize(size);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              key: ValueKey('win-${size.width}x${size.height}'),
              store: store,
              book: book,
              player: player,
              initialAlignment: _makeAlignment(),
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.takeException(),
          isNull,
          reason: 'floating pill must not overflow at $size',
        );

        // Scaffold avoids shrinking chrome when a modal keyboard opens.
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).resizeToAvoidBottomInset,
          isFalse,
        );

        // Toggle chrome on and verify full audio panel + header do not overflow.
        await _showControls(tester);
        expect(find.byType(ReaderHeader), findsOneWidget);
        expect(find.byType(ReaderAudioBar), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: 'shown chrome must not overflow at $size',
        );
      }

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'desktop shows exactly one back control (in ReaderHeader, never duplicated in ReaderChapterRail) with and without rail',
    (tester) async {
      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeBook(withAudio: true);
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });
      addTearDown(tester.view.reset);

      for (final entry in const [
        (size: Size(1280, 800), expectRail: true),
        (size: Size(1000, 800), expectRail: true),
        (size: Size(600, 800), expectRail: true),
        (size: Size(480, 800), expectRail: false),
      ]) {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = entry.size;
        await tester.pumpWidget(
          MaterialApp(
            key: ValueKey('desktop-back-${entry.size.width}x${entry.size.height}'),
            theme: buildTheme(Brightness.light),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => Navigator.of(ctx).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ReaderScreen(
                          store: store,
                          book: book,
                          player: player,
                          initialAlignment: _makeAlignment(),
                          pageTurnMode: PageTurnMode.none,
                          wordsPerPageOverride: 100,
                        ),
                      ),
                    ),
                    child: const Text('Open book'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.tap(find.text('Open book'));
        await tester.pumpAndSettle();

        // Reveal reader bars (+ rail on desktop widths >= 520).
        await _showControls(tester);
        await tester.pump();

        expect(find.byType(ReaderHeader), findsOneWidget);
        expect(
          find.byType(ReaderChapterRail),
          entry.expectRail ? findsOneWidget : findsNothing,
          reason: 'rail visibility at ${entry.size}',
        );

        // Exactly one back chevron and semantic Back control across the whole screen.
        expect(
          find.byIcon(CupertinoIcons.chevron_back),
          findsOneWidget,
          reason: 'only one back chevron at ${entry.size}',
        );
        expect(
          find.bySemanticsLabel('Back to library'),
          findsOneWidget,
          reason: 'only one Back to library control at ${entry.size}',
        );
        expect(
          find.descendant(
            of: find.byType(ReaderHeader),
            matching: find.byIcon(CupertinoIcons.chevron_back),
          ),
          findsOneWidget,
        );

        if (entry.expectRail) {
          expect(
            find.descendant(
              of: find.byType(ReaderChapterRail),
              matching: find.byIcon(CupertinoIcons.chevron_back),
            ),
            findsNothing,
            reason: 'rail must not duplicate the title bar back chevron',
          );
          // Rail keeps its chapters, bookmarks, notes, and settings items.
          expect(
            find.descendant(
              of: find.byType(ReaderChapterRail),
              matching: find.byIcon(Icons.list),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byType(ReaderChapterRail),
              matching: find.byIcon(Icons.bookmark_outline),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byType(ReaderChapterRail),
              matching: find.byIcon(Icons.text_snippet_outlined),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byType(ReaderChapterRail),
              matching: find.byIcon(Icons.more_horiz),
            ),
            findsOneWidget,
          );

          // Expanding the rail still leaves exactly one back chevron (in ReaderHeader).
          await tester.tap(
            find.descendant(
              of: find.byType(ReaderChapterRail),
              matching: find.byIcon(Icons.list),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byIcon(CupertinoIcons.chevron_back), findsOneWidget);
        }

        // Tapping the single title-bar back arrow returns to the library screen.
        await tester.tap(find.bySemanticsLabel('Back to library'));
        await tester.pumpAndSettle();
        expect(find.text('Open book'), findsOneWidget);
        expect(find.byType(ReaderScreen), findsNothing);
      }

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'new built-in and Custom themes apply palette tokens across page, header, footer, and floating audio pill',
    (tester) async {
      final previous = activeReaderSettings.value;
      addTearDown(() => activeReaderSettings.value = previous);

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final storage = _InMemoryStorage();
      addTearDown(storage.cleanUp);
      final book = _makeBook(withAudio: true);
      await storage.save(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer()..setPlaying(true);
      addTearDown(() {
        store.dispose();
        player.dispose();
      });
      const customColors = CustomReaderThemeColors(
        page: Color(0xFFF0F6FB),
        text: Color(0xFF1D3046),
        accent: Color(0xFF31728A),
      );
      final customPalette = customColors.derivePalette();

      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.midnight,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(
            platform: TargetPlatform.android,
          ),
          home: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: _makeAlignment(),
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pump();
      await _hideControls(tester);

      for (final entry in [
        (
          settings: const ReaderSettings(theme: ReaderTheme.midnight),
          expected: ReaderPalette.midnight,
        ),
        (
          settings: const ReaderSettings(
            theme: ReaderTheme.custom,
            customColors: customColors,
          ),
          expected: customPalette,
        ),
      ]) {
        activeReaderSettings.value = entry.settings;
        await tester.pump();

        // Page Scaffold and immersive floating audio pill match the active palette.
        expect(
          tester.widget<Scaffold>(find.byType(Scaffold)).backgroundColor,
          entry.expected.background,
        );
        final pill = tester.widget<Container>(
          find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
        );
        final pillDeco = pill.decoration! as BoxDecoration;
        expect(pillDeco.color, readerSurfaceChrome(entry.expected));
        expect(pillDeco.color!.a, 1.0);
        final playIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
            matching: find.byIcon(Icons.pause),
          ),
        );
        expect(playIcon.color, entry.expected.onAccent);

        // Progress footer uses the active palette's muted ink.
        final footerElement = tester.element(
          find.textContaining('min left in chapter'),
        );
        expect(
          DefaultTextStyle.of(footerElement).style.color,
          entry.expected.muted,
        );

        // Reveal chrome -> Header and audio bar reflect the same palette.
        await _showControls(tester);
        expect(
          tester.widget<ReaderHeader>(find.byType(ReaderHeader)).palette,
          entry.expected,
        );

        // Hide chrome again before next iteration.
        await _hideControls(tester);
      }

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'every reading theme paints opaque audio controls and floating player',
    (tester) async {
      const customColors = CustomReaderThemeColors(
        page: Color(0xFFF0F6FB),
        text: Color(0xFF1D3046),
        accent: Color(0xFF31728A),
      );
      final player = _FakePlayer()..setPlaying(true);
      addTearDown(player.dispose);
      final bookWithAudio = _makeBook(withAudio: true);
      final bookNoAudio = _makeBook(withAudio: false);

      final variants = <({String label, ReaderPalette palette})>[
        for (final theme in ReaderTheme.values)
          if (theme == ReaderTheme.system) ...[
            (
              label: 'system(light)',
              palette: const ReaderSettings(
                theme: ReaderTheme.system,
              ).resolvePalette(Brightness.light),
            ),
            (
              label: 'system(dark)',
              palette: const ReaderSettings(
                theme: ReaderTheme.system,
              ).resolvePalette(Brightness.dark),
            ),
          ] else if (theme == ReaderTheme.custom)
            (
              label: 'custom',
              palette: const ReaderSettings(
                theme: ReaderTheme.custom,
                customColors: customColors,
              ).resolvePalette(Brightness.light),
            )
          else
            (
              label: theme.name,
              palette: ReaderSettings(
                theme: theme,
              ).resolvePalette(Brightness.light),
            ),
      ];

      for (final variant in variants) {
        final palette = variant.palette;
        final expectedSurface = readerSurfaceChrome(palette);
        expect(
          expectedSurface.a,
          1.0,
          reason: '${variant.label} readerSurfaceChrome must be opaque',
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildReaderThemeData(palette),
            home: Scaffold(
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ReaderHeader(
                    title: 'Test Book',
                    palette: palette,
                    onBack: () {},
                    onReaderSettings: () {},
                    onChapters: () {},
                    onOverflow: () {},
                  ),
                  SizedBox(
                    height: 80,
                    child: ReaderFloatingAudioControl(
                      player: player,
                      palette: palette,
                      isActiveAudioBook: true,
                      onExpand: () {},
                    ),
                  ),
                  ReaderAudioBar(
                    player: player,
                    book: bookWithAudio,
                    palette: palette,
                    chapterLabel: 'Chapter 1',
                    readAlongMode: ReadAlongMode.word,
                    onReadAlongModeChanged: (_) {},
                    hasAlignment: true,
                    isAligning: false,
                    onAttach: () {},
                    onAlign: () {},
                    onChapters: () {},
                  ),
                  ReaderAudioBar(
                    player: player,
                    book: bookWithAudio,
                    palette: palette,
                    chapterLabel: 'Chapter 1',
                    readAlongMode: ReadAlongMode.word,
                    onReadAlongModeChanged: (_) {},
                    hasAlignment: true,
                    isAligning: false,
                    showSwitchToAudioBar: true,
                    activeBookTitle: 'Other Book',
                    activeBookPlaying: true,
                    onSwitchToThisBook: () {},
                    onAttach: () {},
                    onAlign: () {},
                    onChapters: () {},
                  ),
                  ReaderAudioBar(
                    player: player,
                    book: bookNoAudio,
                    palette: palette,
                    chapterLabel: 'Chapter 1',
                    readAlongMode: ReadAlongMode.word,
                    onReadAlongModeChanged: (_) {},
                    hasAlignment: false,
                    isAligning: false,
                    onAttach: () {},
                    onAlign: () {},
                    onChapters: () {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();

        final headerContainer = tester.widget<Container>(
          find
              .descendant(
                of: find.byType(ReaderHeader),
                matching: find.byType(Container),
              )
              .first,
        );
        final headerColor = (headerContainer.decoration! as BoxDecoration).color!;
        expect(headerColor, expectedSurface, reason: '${variant.label} header');
        expect(headerColor.a, 1.0, reason: '${variant.label} header alpha');

        final pillContainer = tester.widget<Container>(
          find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
        );
        final pillColor = (pillContainer.decoration! as BoxDecoration).color!;
        expect(pillColor, expectedSurface, reason: '${variant.label} floating pill');
        expect(pillColor.a, 1.0, reason: '${variant.label} floating pill alpha');

        final fullPanel = tester.widget<Container>(
          find.byKey(const ValueKey<String>('reader-full-audio-panel')),
        );
        final fullPanelColor = (fullPanel.decoration! as BoxDecoration).color!;
        expect(fullPanelColor, expectedSurface, reason: '${variant.label} full panel');
        expect(fullPanelColor.a, 1.0, reason: '${variant.label} full panel alpha');

        final switchBar = tester.widget<Material>(
          find.byKey(const ValueKey<String>('reader-switch-audio-bar')),
        );
        expect(switchBar.color, expectedSurface, reason: '${variant.label} switch bar');
        expect(switchBar.color!.a, 1.0, reason: '${variant.label} switch bar alpha');

        final attachBar = tester.widget<Container>(
          find.byKey(const ValueKey<String>('reader-attach-audio-bar')),
        );
        final attachColor = (attachBar.decoration! as BoxDecoration).color!;
        expect(attachColor, expectedSurface, reason: '${variant.label} attach bar');
        expect(attachColor.a, 1.0, reason: '${variant.label} attach bar alpha');
      }

      // Also verify the floating switch-to-audiobook bar is opaque.
      final tempDir = Directory.systemTemp.createTempSync('audit35_switch_');
      final audioFileA = File('${tempDir.path}/book-a.m4b')
        ..writeAsBytesSync(const [0, 1, 2, 3]);
      final audioFileB = File('${tempDir.path}/book-b.m4b')
        ..writeAsBytesSync(const [4, 5, 6, 7]);
      final storage = _InMemoryStorage();
      final store = LibraryStore(storage: storage);
      final bookA = _makeBook(
        id: 'book-a',
        withAudio: true,
      ).copyWith(audioPath: audioFileA.path);
      final bookB = _makeBook(
        id: 'book-b',
        withAudio: true,
      ).copyWith(audioPath: audioFileB.path);
      await storage.save(bookA);
      await storage.save(bookB);
      await store.ensureLoaded();
      final coordPlayer = _FakePlayer();
      final coordinator = AudioCoordinator(store: store, player: coordPlayer);
      await coordinator.switchToBook(bookA, autoPlay: true);
      addTearDown(() async {
        await coordinator.unload();
        coordPlayer.dispose();
        store.dispose();
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });
      activeReaderSettings.value = const ReaderSettings(
        theme: ReaderTheme.paper,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            store: store,
            book: bookB,
            audioCoordinator: coordinator,
            pageTurnMode: PageTurnMode.none,
            wordsPerPageOverride: 100,
          ),
        ),
      );
      await tester.pump();
      await _hideControls(tester);
      final floatingSwitch = tester.widget<DecoratedBox>(
        find.byKey(const ValueKey<String>('reader-floating-switch-bar')),
      );
      final switchColor = (floatingSwitch.decoration as BoxDecoration).color!;
      expect(switchColor, readerSurfaceChrome(ReaderPalette.paper));
      expect(switchColor.a, 1.0);
      await coordinator.unload();
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'reader audio sheet, chapter sheet, and mobile AppScaffold respect cutout and nav bar safe areas',
    (tester) async {
      const landscapeSize = Size(997, 448);
      const landscapeInsets = EdgeInsets.fromLTRB(32, 24, 32, 24);
      tester.view.physicalSize = landscapeSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. Mobile AppScaffold clears left/right cutouts while allowing lists to
      // scroll edge-to-edge under the bottom gesture bar (no double bottom inset).
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: landscapeSize,
            padding: landscapeInsets,
            viewPadding: landscapeInsets,
          ),
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: const AppScaffold(
              mobileFormFactorOverride: true,
              header: AppHeader(title: 'Echoleaf'),
              body: SizedBox.expand(
                key: ValueKey<String>('mobile-body-probe'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bodyRect = tester.getRect(
        find.byKey(const ValueKey<String>('mobile-body-probe')),
      );
      expect(bodyRect.left, greaterThanOrEqualTo(landscapeInsets.left));
      expect(
        bodyRect.right,
        lessThanOrEqualTo(landscapeSize.width - landscapeInsets.right),
      );
      expect(bodyRect.bottom, landscapeSize.height);

      // Build a multi-chapter book with attached audio opened via ReaderScreen.
      final manyChapterBook = StoredBook(
        id: 'many-chapters',
        title: 'The Selfish Giant',
        author: 'Oscar Wilde',
        segments: [
          for (var i = 1; i <= 20; i++)
            TextSegment(
              id: 'ch$i',
              title: 'Chapter $i',
              text:
                  'Every afternoon, as they were coming from school, the '
                  'children used to go and play in the Giant’s garden.',
            ),
        ],
        audioPath: '/virtual/selfish-giant/demo.m4b',
        addedAt: DateTime.utc(2026, 12, 1),
      );
      final storage = _InMemoryStorage();
      await storage.save(manyChapterBook);
      final store = LibraryStore(storage: storage);
      await store.ensureLoaded();
      final player = _FakePlayer();
      addTearDown(() {
        store.dispose();
        player.dispose();
      });

      // 2. On Pixel landscape (997x448), opening AudioSheet through ReaderScreen
      // shows the speed, Sleep, and Align pills completely without clipping on open.
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: landscapeSize,
            padding: landscapeInsets,
            viewPadding: landscapeInsets,
          ),
          child: MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.android,
            ),
            home: ReaderScreen(
              store: store,
              book: manyChapterBook,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _showControls(tester);
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio controls'));
      await tester.pumpAndSettle();

      final audioSurface = find.byKey(
        const ValueKey<String>('reader_audio_sheet_surface'),
      );
      expect(audioSurface, findsOneWidget);
      final openLimitBottom = landscapeSize.height - landscapeInsets.bottom;
      for (final label in const ['1.0x', 'Sleep', 'Align']) {
        final pillRect = tester.getRect(
          find.descendant(of: audioSurface, matching: find.text(label)),
        );
        expect(
          pillRect.bottom,
          lessThanOrEqualTo(openLimitBottom),
          reason: '$label pill must be fully visible above nav bar on landscape open',
        );
      }

      // 3. With tall top cutout (56 dp), side cutouts (48 dp), and a large
      // bottom inset (80 dp) in a short mobile viewport (340 dp tall, forcing
      // AudioSheet to scroll), opening AudioSheet and showReaderChapterSheet
      // through ReaderScreen keeps their top edges clear of padding.top when
      // expanded, side content clear of left/right cutouts, and scrolled-to-end
      // controls clear of the 80 dp bottom inset.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      const narrowShortSize = Size(448, 340);
      const largeInsets = EdgeInsets.fromLTRB(48, 56, 48, 80);
      tester.view.physicalSize = narrowShortSize;
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: narrowShortSize,
            padding: largeInsets,
            viewPadding: largeInsets,
          ),
          child: MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.android,
            ),
            home: ReaderScreen(
              store: store,
              book: manyChapterBook,
              player: player,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _showControls(tester);

      // Open AudioSheet via ReaderScreen overflow menu, drag to max height,
      // and scroll to the end.
      await tester.tap(find.byTooltip('More options'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Audio controls'));
      await tester.pumpAndSettle();

      await tester.drag(
        find.descendant(of: audioSurface, matching: find.text('The Selfish Giant')),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
      final audioSheetRect = tester.getRect(audioSurface);
      expect(audioSheetRect.top, greaterThanOrEqualTo(largeInsets.top));

      final audioScroll = tester.state<ScrollableState>(
        find.descendant(of: audioSurface, matching: find.byType(Scrollable)),
      );
      expect(audioScroll.position.maxScrollExtent, greaterThan(0));
      audioScroll.position.jumpTo(audioScroll.position.maxScrollExtent);
      await tester.pumpAndSettle();

      final alignPillRect = tester.getRect(
        find.descendant(of: audioSurface, matching: find.text('Align')),
      );
      expect(
        alignPillRect.bottom,
        lessThanOrEqualTo(narrowShortSize.height - largeInsets.bottom),
      );

      // Dismiss AudioSheet and open chapter sheet via ReaderScreen Contents button.
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(audioSurface, findsNothing);

      await tester.tap(find.byTooltip('Contents'));
      await tester.pumpAndSettle();

      final chaptersSurface = find.byKey(
        const ValueKey<String>('reader_chapters_sheet_surface'),
      );
      expect(chaptersSurface, findsOneWidget);
      final initialChaptersHeight = tester.getRect(chaptersSurface).height;
      // Drag the chapter ListView (bound to DraggableScrollableSheet's
      // ScrollController) upward to expand the sheet to maxChildSize.
      await tester.drag(
        find.descendant(of: chaptersSurface, matching: find.byType(ListView)),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
      final chaptersRect = tester.getRect(chaptersSurface);
      expect(chaptersRect.height, greaterThan(initialChaptersHeight));
      expect(chaptersRect.top, greaterThanOrEqualTo(largeInsets.top));
      final chaptersLabelRect = tester.getRect(
        find.descendant(of: chaptersSurface, matching: find.text('CHAPTERS')),
      );
      expect(chaptersLabelRect.left, greaterThanOrEqualTo(largeInsets.left));

      final chapterScroll = tester.state<ScrollableState>(
        find.descendant(of: chaptersSurface, matching: find.byType(Scrollable)),
      );
      chapterScroll.position.jumpTo(chapterScroll.position.maxScrollExtent);
      await tester.pumpAndSettle();

      final lastChapterRect = tester.getRect(
        find.descendant(
          of: chaptersSurface,
          matching: find.text('Chapter 20'),
        ),
      );
      expect(
        lastChapterRect.bottom,
        lessThanOrEqualTo(narrowShortSize.height - largeInsets.bottom),
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
