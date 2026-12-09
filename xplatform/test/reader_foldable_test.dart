import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart' show tokenizeWords;
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/annotations/annotation_store.dart';
import 'package:ink_and_echo/annotations/annotation_types.dart';
import 'package:ink_and_echo/audio/audio_player.dart';
import 'package:ink_and_echo/persistence/library_storage.dart';
import 'package:ink_and_echo/platform/form_factor.dart';
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_layout.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/reader/reader_settings_sheet.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:shared_preferences/shared_preferences.dart';

class _MemStorage extends LibraryStorage {
  final Directory _dir;
  _MemStorage()
    : _dir = Directory.systemTemp.createTempSync('echoleaf-f37-reader-');

  Future<void> cleanUpAsync() async {
    if (!_dir.existsSync()) return;
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        await _dir.delete(recursive: true);
        return;
      } on FileSystemException {
        if (!_dir.existsSync()) return;
        if (attempt == 4) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    }
  }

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
}

/// Unmounts [ReaderScreen], awaits all pending [AnnotationStore] and
/// [LibraryStore] disk queues inside real async I/O, and deletes the temp
/// fixture so Windows never hits sharing-violation errno 32 on teardown.
Future<void> _unmountAndCleanUpReader(
  WidgetTester tester, {
  required _MemStorage storage,
  required LibraryStore store,
  required String bookId,
  AnnotationStore? annotations,
}) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.runAsync(() async {
    if (annotations != null) {
      await annotations.flushPendingWrites();
    }
    await AnnotationStore.flushQueueFor(storage, bookId);
    await store.flushPendingWrites();
    await storage.cleanUpAsync();
  });
}

void _registerReaderFixtureTearDown(
  WidgetTester tester, {
  required _MemStorage storage,
  required LibraryStore store,
  required String bookId,
}) {
  addTearDown(() async {
    await tester.runAsync(() async {
      await AnnotationStore.flushQueueFor(storage, bookId);
      await store.flushPendingWrites();
      await storage.cleanUpAsync();
    });
    store.dispose();
  });
}

class _FakePlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = true;
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 20);
  double _rate = 1.0;
  String? _currentPath;
  final _posController = StreamController<Duration>.broadcast(sync: true);

  void emitNarration({required bool playing, required double seconds}) {
    _playing = playing;
    _position = Duration(microseconds: (seconds * 1000000).round());
    notifyListeners();
    if (_playing && !_posController.isClosed) {
      _posController.add(_position);
    }
  }

  void emitPositionTick(double seconds) {
    _position = Duration(microseconds: (seconds * 1000000).round());
    if (!_posController.isClosed) {
      _posController.add(_position);
    }
  }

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
    _position = Duration(
      milliseconds: (seconds * 1000).round().clamp(0, _duration.inMilliseconds),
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
  void setSleepTimer(Duration? duration) {}

  @override
  Future<void> stop() async {
    _playing = false;
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    await _posController.close();
    super.dispose();
  }
}

/// Builds a multi-chapter book with uniquely tagged paragraphs (`P00`, `P01`,
/// ...) and 1-second-per-word alignment so tests can verify exact leaf/page
/// placement, right-hand unfold anchoring, read-along auto-turns, and notes
/// jumps on real measured pagination.
({StoredBook book, AlignmentMap alignment}) _makeTestBook({
  bool withAudio = true,
  int paragraphsPerChapter = 36,
}) {
  final ch1Paras = <String>[];
  for (var p = 0; p < paragraphsPerChapter; p++) {
    final tag = 'ALPHA${p.toString().padLeft(2, '0')}';
    ch1Paras.add(
      '$tag Every afternoon as they were coming from school the children used '
      'to go and play in the garden with soft green grass and peach trees that '
      'broke out into delicate blossoms of pink and pearl.',
    );
  }
  final ch2Paras = <String>[];
  for (var p = 0; p < 16; p++) {
    final tag = 'BETA${p.toString().padLeft(2, '0')}';
    ch2Paras.add(
      '$tag Then the spring came and all over the country there were little '
      'blossoms and little birds singing sweetly in the orchard branches.',
    );
  }
  final seg1 = TextSegment(
    id: 'ch1',
    title: 'Chapter 1: The Garden',
    text: ch1Paras.join('\n\n'),
  );
  final seg2 = TextSegment(
    id: 'ch2',
    title: 'Chapter 2: The Spring',
    text: ch2Paras.join('\n\n'),
  );

  final wordAnchors = <WordAnchor>[];
  var t = 0.0;
  for (final seg in [seg1, seg2]) {
    final words = tokenizeWords(seg.text);
    for (var i = 0; i < words.length; i++) {
      wordAnchors.add(
        WordAnchor(
          segmentId: seg.id,
          wordIndex: i,
          startSeconds: t,
          endSeconds: t + 0.5,
          confidence: 0.96,
        ),
      );
      t += 0.5;
    }
  }

  final book = StoredBook(
    id: 'fold-test-book',
    title: 'The Selfish Giant',
    author: 'Oscar Wilde',
    audioPath: withAudio ? '/tmp/giant.m4b' : null,
    segments: [seg1, seg2],
    addedAt: DateTime.utc(2026, 12, 7),
  );
  final alignment = AlignmentMap(
    modelIdentifier: 'base.en',
    words: wordAnchors,
    sentences: const [],
    createdAt: DateTime.utc(2026, 12, 7),
  );
  return (book: book, alignment: alignment);
}

/// Test harness wrapping [child] in a controllable [MediaQuery] so widget tests
/// can simulate live fold/unfold/tabletop/cover transitions on the SAME widget
/// tree without remounting [Navigator] or [ReaderScreen].
class _FoldableTestHost extends StatelessWidget {
  final ValueNotifier<MediaQueryData> mediaNotifier;
  final TargetPlatform platform;
  final Widget child;

  const _FoldableTestHost({
    required this.mediaNotifier,
    this.platform = TargetPlatform.android,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<MediaQueryData>(
      valueListenable: mediaNotifier,
      builder: (_, mq, _) => MediaQuery(
        data: mq,
        child: MaterialApp(
          theme: buildTheme(Brightness.light).copyWith(platform: platform),
          home: child,
        ),
      ),
    );
  }
}

/// Returns all mounted `SelectableText` rects along with their leaf side.
List<({String text, Rect rect, LeafSide side})> _visibleParagraphs(
  WidgetTester tester,
) {
  final out = <({String text, Rect rect, LeafSide side})>[];
  for (final element in find.byType(SelectableText).evaluate()) {
    final widget = element.widget as SelectableText;
    final text = widget.textSpan?.toPlainText() ?? widget.data ?? '';
    final box = element.renderObject as RenderBox?;
    if (box == null || !box.hasSize) continue;
    final origin = box.localToGlobal(Offset.zero);
    final side = LeafSideScope.of(element);
    out.add((text: text, rect: origin & box.size, side: side));
  }
  return out;
}

/// Asserts that no mounted `SelectableText` crosses the horizontal span
/// `(gapStart, gapEnd)` (allowing exact abutment at the boundary).
void _expectNoTextCrossesVerticalGap(
  WidgetTester tester, {
  required double gapStart,
  required double gapEnd,
  String? reason,
}) {
  final paragraphs = _visibleParagraphs(tester);
  expect(paragraphs, isNotEmpty, reason: 'Expected visible paragraph text');
  for (final p in paragraphs) {
    final crosses = p.rect.left < gapEnd - 0.5 && p.rect.right > gapStart + 0.5;
    expect(
      crosses,
      isFalse,
      reason:
          '${reason ?? 'Paragraph'} crossed vertical fold [$gapStart, $gapEnd]: '
          'rect=${p.rect} text="${p.text.substring(0, p.text.length.clamp(0, 32))}"',
    );
  }
}

void main() {
  final originalSettings = activeReaderSettings.value;
  final originalTab = activeReaderSettingsTab.value;

  setUp(() {
    activeReaderSettings.value = const ReaderSettings();
    activeReaderSettingsTab.value = ReaderSettingsTab.themes;
  });

  tearDown(() {
    activeReaderSettings.value = originalSettings;
    activeReaderSettingsTab.value = originalTab;
  });

  group('WindowMetrics & FoldFeature (form_factor.dart)', () {
    test('window width & height size classes and supportsSideBySide', () {
      expect(windowWidthClassFor(360), WindowWidthClass.compact);
      expect(windowWidthClassFor(599.9), WindowWidthClass.compact);
      expect(windowWidthClassFor(600), WindowWidthClass.medium);
      expect(windowWidthClassFor(839.9), WindowWidthClass.medium);
      expect(windowWidthClassFor(840), WindowWidthClass.expanded);
      expect(windowWidthClassFor(1280), WindowWidthClass.expanded);

      expect(WindowWidthClass.compact.isAtLeastMedium, isFalse);
      expect(WindowWidthClass.medium.isAtLeastMedium, isTrue);
      expect(WindowWidthClass.expanded.isAtLeastExpanded, isTrue);

      expect(windowHeightClassFor(380), WindowHeightClass.compact);
      expect(windowHeightClassFor(479.9), WindowHeightClass.compact);
      expect(windowHeightClassFor(480), WindowHeightClass.medium);
      expect(windowHeightClassFor(899.9), WindowHeightClass.medium);
      expect(windowHeightClassFor(900), WindowHeightClass.expanded);

      // Open Flip landscape (840x380): expanded width + compact height -> no side-by-side.
      final flipLandscape = WindowMetrics.resolve(
        size: const Size(840, 380),
        displayFeatures: const [],
      );
      expect(flipLandscape.supportsSideBySide, isFalse);
      expect(flipLandscape.isCompactHeight, isTrue);

      // Cover screen (360x380): compact in both axes.
      final cover = WindowMetrics.resolve(
        size: const Size(360, 380),
        displayFeatures: const [],
      );
      expect(cover.isCoverOrSmallScreen, isTrue);
      expect(cover.supportsSideBySide, isFalse);

      // Fold inner (840x900 and 900x840): supports side-by-side.
      final foldPortrait = WindowMetrics.resolve(
        size: const Size(840, 900),
        displayFeatures: const [],
      );
      expect(foldPortrait.supportsSideBySide, isTrue);
      expect(foldPortrait.posture, DevicePosture.normal);
    });

    test('never treats cutouts or unknown display features as folds', () {
      final metrics = WindowMetrics.resolve(
        size: const Size(840, 900),
        displayFeatures: const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(410, 0, 20, 900),
            type: ui.DisplayFeatureType.cutout,
            state: ui.DisplayFeatureState.unknown,
          ),
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(0, 440, 840, 20),
            type: ui.DisplayFeatureType.cutout,
            state: ui.DisplayFeatureState.unknown,
          ),
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 0, 900),
            type: ui.DisplayFeatureType.unknown,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      expect(metrics.folds, isEmpty);
      expect(metrics.hasFolds, isFalse);
      expect(metrics.primaryVerticalFold, isNull);
      expect(metrics.tabletopFold, isNull);
      expect(metrics.posture, DevicePosture.normal);
    });

    test('accepts zero-width creases, rejects edge-aligned folds, parses postures & trifolds', () {
      final book = WindowMetrics.resolve(
        size: const Size(840, 900),
        displayFeatures: const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 0, 900),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
          // Edge-aligned split-screen fold should be ignored.
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(0, 0, 0, 900),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      expect(book.folds.length, 1);
      expect(book.posture, DevicePosture.book);
      expect(book.isBookPosture, isTrue);
      expect(book.primaryVerticalFold!.bounds, const Rect.fromLTWH(420, 0, 0, 900));

      final tabletop = WindowMetrics.resolve(
        size: const Size(900, 840),
        displayFeatures: const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(0, 420, 900, 0),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );
      expect(tabletop.posture, DevicePosture.tabletop);
      expect(tabletop.tabletopFold!.isHalfOpened, isTrue);

      final trifold = WindowMetrics.resolve(
        size: const Size(1020, 840),
        displayFeatures: const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(678, 0, 12, 840),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureFlat,
          ),
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(330, 0, 12, 840),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      expect(trifold.verticalFolds.length, 2);
      expect(trifold.verticalFolds.first.bounds.left, 330);
      expect(trifold.horizontalPanes, const [
        FoldFreeSpan(start: 0, end: 330),
        FoldFreeSpan(start: 342, end: 678),
        FoldFreeSpan(start: 690, end: 1020),
      ]);

      // Local projection shifts fold bounds accurately under uneven SafeArea.
      final local = projectFoldsToLocal(
        book.folds,
        localOrigin: const Offset(32, 24),
        localSize: const Size(808, 876),
      );
      expect(local.single.bounds, const Rect.fromLTWH(388, 0, 0, 876));
    });
  });

  group('Two pages setting (Auto / Always / Never)', () {
    test('persists and reloads all three values via SharedPreferences', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(loadReaderSettings(prefs).twoPages, ReaderTwoPagesMode.auto);

      for (final mode in ReaderTwoPagesMode.values) {
        await saveReaderSettings(prefs, ReaderSettings(twoPages: mode));
        expect(prefs.getString(kReaderTwoPagesPref), mode.name);
        expect(loadReaderSettings(prefs).twoPages, mode);
      }

      await prefs.setString(kReaderTwoPagesPref, 'bogus');
      expect(loadReaderSettings(prefs).twoPages, ReaderTwoPagesMode.auto);
    });

    testWidgets('Aa Layout tab shows Two pages Auto / Always / Never and persists selection', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      activeReaderSettingsTab.value = ReaderSettingsTab.layout;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderSettingsSheet(prefs: prefs, isPopover: true),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('reader_two_pages_section')),
        findsOneWidget,
      );
      expect(find.text('Two pages'), findsOneWidget);
      expect(find.text('Auto'), findsOneWidget);
      expect(find.text('Always'), findsOneWidget);
      expect(find.text('Never'), findsOneWidget);

      await tester.tap(find.text('Always'));
      await tester.pumpAndSettle();
      await flushReaderSettingsSaves();
      expect(activeReaderSettings.value.twoPages, ReaderTwoPagesMode.always);
      expect(prefs.getString(kReaderTwoPagesPref), 'always');

      await tester.tap(find.text('Never'));
      await tester.pumpAndSettle();
      await flushReaderSettingsSaves();
      expect(activeReaderSettings.value.twoPages, ReaderTwoPagesMode.never);
      expect(prefs.getString(kReaderTwoPagesPref), 'never');
    });
  });

  group('Fold-aware spread geometry & CurlPageView unequal leaves', () {
    test('shouldUseSpread honors Auto/Always/Never, vertical folds, and legacy desktop/tablet behavior', () {
      const avg19 = 8.93;
      const normalMargin = 0.08;
      final fold840 = [
        const FoldFeature(
          bounds: Rect.fromLTWH(420, 0, 0, 900),
          type: ui.DisplayFeatureType.fold,
          orientation: FoldOrientation.vertical,
          posture: FoldPosture.flat,
        ),
      ];

      // Legacy desktop & tablet Auto unchanged (no folds):
      expect(
        shouldUseSpread(
          viewportWidth: 1024,
          viewportHeight: 722,
          screenSize: const Size(1024, 768),
          isMobilePlatform: false,
          marginFraction: normalMargin,
          avgCharWidth: avg19,
        ),
        isTrue,
      );
      expect(
        shouldUseSpread(
          viewportWidth: 768,
          viewportHeight: 978,
          screenSize: const Size(768, 1024),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: avg19,
        ),
        isFalse,
      );

      // Fold 840x900: Auto spreads with vertical fold, Never does not.
      expect(
        shouldUseSpread(
          viewportWidth: 840,
          viewportHeight: 854,
          screenSize: const Size(840, 900),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: avg19,
          verticalFolds: fold840,
        ),
        isTrue,
      );
      expect(
        shouldUseSpread(
          viewportWidth: 840,
          viewportHeight: 854,
          screenSize: const Size(840, 900),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: avg19,
          twoPagesMode: ReaderTwoPagesMode.never,
          verticalFolds: fold840,
        ),
        isFalse,
      );

      // Open Flip landscape (840x360, compact height) with vertical fold: Auto stays single.
      expect(
        shouldUseSpread(
          viewportWidth: 840,
          viewportHeight: 314,
          screenSize: const Size(840, 360),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: avg19,
          verticalFolds: [
            const FoldFeature(
              bounds: Rect.fromLTWH(420, 0, 0, 360),
              type: ui.DisplayFeatureType.fold,
              orientation: FoldOrientation.vertical,
              posture: FoldPosture.flat,
            ),
          ],
        ),
        isFalse,
      );

      // Tablet 768x1024 without fold: Always forces spread; tiny 360x380 cover stays single.
      expect(
        shouldUseSpread(
          viewportWidth: 768,
          viewportHeight: 978,
          screenSize: const Size(768, 1024),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: avg19,
          twoPagesMode: ReaderTwoPagesMode.always,
        ),
        isTrue,
      );
      expect(
        shouldUseSpread(
          viewportWidth: 360,
          viewportHeight: 334,
          screenSize: const Size(360, 380),
          isMobilePlatform: true,
          marginFraction: normalMargin,
          avgCharWidth: avg19,
          twoPagesMode: ReaderTwoPagesMode.always,
        ),
        isFalse,
      );
    });

    testWidgets('CurlPageView uses genuinely unequal leaf rects and spreadParity=1', (tester) async {
      final controller = CurlPageController(initialPage: 1);
      addTearDown(controller.dispose);
      final pages = <int>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 840,
                height: 600,
                child: CurlPageView(
                  controller: controller,
                  pageCount: 6,
                  spread: true,
                  spreadParity: 1,
                  spreadGeometry: const CurlSpreadGeometry(
                    leftStart: 0,
                    leftWidth: 340,
                    rightStart: 360,
                    rightWidth: 480,
                  ),
                  pageTurnMode: PageTurnMode.none,
                  onPageChanged: pages.add,
                  pageBuilder: (ctx, idx) => Container(
                    key: ValueKey('leaf-page-$idx'),
                    alignment: Alignment.center,
                    child: Text('P$idx-${LeafSideScope.of(ctx).name}'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      // Parity=1 at anchor 1 shows page 1 on LEFT (width 340) and page 2 on RIGHT (width 480).
      expect(find.text('P1-left'), findsOneWidget);
      expect(find.text('P2-right'), findsOneWidget);
      final leftRect = tester.getRect(find.byKey(const ValueKey('leaf-page-1')));
      final rightRect = tester.getRect(find.byKey(const ValueKey('leaf-page-2')));
      expect(leftRect.width, 340.0);
      expect(rightRect.width, 480.0);
      expect(rightRect.left - leftRect.right, 20.0);

      // Forward turn -> (3, 4); backward from (1, 2) -> (0, 1).
      await controller.animateToPage(3);
      await tester.pump();
      expect(find.text('P3-left'), findsOneWidget);
      expect(find.text('P4-right'), findsOneWidget);

      await controller.animateToPage(1);
      await tester.pump();
      // Tap left edge to turn backward from (1, 2) to (0, 1).
      await tester.tapAt(Offset(leftRect.left + 20, leftRect.center.dy));
      await tester.pump();
      expect(find.text('P0-left'), findsOneWidget);
      expect(find.text('P1-right'), findsOneWidget);
      expect(pages.last, 0);
    });
  });

  group('Real ReaderScreen foldable widget tests', () {
    testWidgets('840x900 Fold (flat + book + uneven SafeArea): spread at fold, chrome & pill clear of crease', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final (:book, :alignment) = _makeTestBook(withAudio: true);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(840, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(840, 900),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(420, 0, 0, 900),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        ),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          child: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: alignment,
            pageTurnMode: PageTurnMode.slide,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Spread is active: both left and right leaves are rendered across x=420.
      final curl = tester.widget<CurlPageView>(find.byType(CurlPageView));
      expect(curl.spread, isTrue);
      expect(curl.spreadGeometry, isNotNull);
      expect(curl.spreadGeometry!.leftEnd, lessThanOrEqualTo(420.0));
      expect(curl.spreadGeometry!.rightStart, greaterThanOrEqualTo(420.0));
      _expectNoTextCrossesVerticalGap(tester, gapStart: 420, gapEnd: 420);

      // Start playback -> floating audio pill stays strictly on one side of x=420.
      player.emitNarration(playing: true, seconds: 2.0);
      await tester.pump();
      final pillFinder = find.byType(ReaderFloatingAudioControl);
      expect(pillFinder, findsOneWidget);
      final pillRect = tester.getRect(pillFinder);
      expect(
        pillRect.right <= 420.0 || pillRect.left >= 420.0,
        isTrue,
        reason: 'Floating audio pill $pillRect must not cross fold x=420',
      );

      // Tap middle of right page to reveal chrome -> header, audio bar, and
      // footer controls stay strictly clear of x=420.
      await tester.tapAt(const Offset(630, 450));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderHeader), findsOneWidget);
      expect(find.byType(ReaderAudioBar), findsOneWidget);
      final aaRect = tester.getRect(find.text('Aa'));
      final backRect = tester.getRect(find.bySemanticsLabel('Back to library'));
      final audioBarRect = tester.getRect(find.byType(ReaderAudioBar));
      expect(backRect.right, lessThanOrEqualTo(420.0));
      expect(aaRect.left, greaterThanOrEqualTo(420.0));
      expect(audioBarRect.left, greaterThanOrEqualTo(420.0));

      // Uneven SafeArea (left=32) + book posture: spine stays pinned to window x=420
      // using genuinely unequal leaf widths (388 left vs 420 right).
      media.value = const MediaQueryData(
        size: Size(840, 900),
        padding: EdgeInsets.only(left: 32),
        displayFeatures: [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 0, 900),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ],
      );
      await tester.pumpAndSettle();
      final bookCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
      expect(bookCurl.spread, isTrue);
      expect(bookCurl.spreadGeometry!.leftWidth, 388.0);
      expect(bookCurl.spreadGeometry!.rightWidth, 420.0);
      _expectNoTextCrossesVerticalGap(
        tester,
        gapStart: 420,
        gapEnd: 420,
        reason: 'Uneven SafeArea book posture',
      );
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    testWidgets('900x840 landscape off-center 24dp hinge uses unequal leaves & no-spread fills other pane', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final (:book, :alignment) = _makeTestBook(withAudio: true);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(900, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(900, 840),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(340, 0, 24, 840),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        ),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          child: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: alignment,
            pageTurnMode: PageTurnMode.slide,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Auto spreads across the off-center 24dp hinge with genuinely unequal leaf widths.
      final curl = tester.widget<CurlPageView>(find.byType(CurlPageView));
      expect(curl.spread, isTrue);
      expect(curl.spreadGeometry!.leftWidth, 340.0);
      expect(curl.spreadGeometry!.rightStart, 364.0);
      expect(curl.spreadGeometry!.rightWidth, 536.0);
      _expectNoTextCrossesVerticalGap(tester, gapStart: 340, gapEnd: 364);

      // Two pages = Never: no blank half -> meaningful player companion pane on
      // the left [0, 340], single reading page on the right [364, 900].
      activeReaderSettings.value = const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
      );
      await tester.pumpAndSettle();

      final companion = find.byKey(const ValueKey<String>('reader-fold-companion-player'));
      expect(companion, findsOneWidget);
      expect(tester.getRect(companion).right, lessThanOrEqualTo(340.0));
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
      _expectNoTextCrossesVerticalGap(tester, gapStart: 340, gapEnd: 364);

      // Scroll mode on vertical fold also keeps text outside the fold with companion pane.
      activeReaderSettings.value = const ReaderSettings(scroll: true);
      await tester.pumpAndSettle();
      expect(companion, findsOneWidget);
      _expectNoTextCrossesVerticalGap(tester, gapStart: 340, gapEnd: 364);

      // Off-center fold with larger pane on the LEFT (x=560..584): reading text
      // moves to [0, 560] and companion moves to [584, 900].
      media.value = const MediaQueryData(
        size: Size(900, 840),
        displayFeatures: [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(560, 0, 24, 840),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(companion).left, greaterThanOrEqualTo(584.0));
      _expectNoTextCrossesVerticalGap(tester, gapStart: 560, gapEnd: 584);
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    testWidgets('trifold (multiple vertical hinges) keeps content outside BOTH gaps in spread and single modes', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final (:book, :alignment) = _makeTestBook(withAudio: true);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(1020, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(1020, 840),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(330, 0, 12, 840),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureFlat,
            ),
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(678, 0, 12, 840),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        ),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          child: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: alignment,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Auto: Pane 0 holds companion, Panes 1 & 2 hold two-page spread.
      expect(
        find.byKey(const ValueKey<String>('reader-fold-companion-player')),
        findsOneWidget,
      );
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isTrue);
      _expectNoTextCrossesVerticalGap(tester, gapStart: 330, gapEnd: 342);
      _expectNoTextCrossesVerticalGap(tester, gapStart: 678, gapEnd: 690);

      // Never: Pane 0 rail, Pane 1 single page, Pane 2 trailing player companion.
      activeReaderSettings.value = const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
      expect(find.byType(ReaderChapterRail), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('reader-fold-companion-player')),
        findsOneWidget,
      );
      _expectNoTextCrossesVerticalGap(tester, gapStart: 330, gapEnd: 342);
      _expectNoTextCrossesVerticalGap(tester, gapStart: 678, gapEnd: 690);
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    testWidgets('cutout DisplayFeature is never treated as a fold in ReaderScreen', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final (:book, :alignment) = _makeTestBook(withAudio: false);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(840, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(840, 900),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(410, 0, 20, 900),
              type: ui.DisplayFeatureType.cutout,
              state: ui.DisplayFeatureState.unknown,
            ),
          ],
        ),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          child: ReaderScreen(
            store: store,
            book: book,
            initialAlignment: alignment,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // At 840dp with 19pt default and NO real fold, Auto stays single-page.
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    testWidgets('tabletop (Part C): page above fold, full audio deck below, flattens cleanly on zero-height hinge & avoids occluding hinge', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final (:book, :alignment) = _makeTestBook(withAudio: true);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(900, 840));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(900, 840),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(0, 410, 900, 20),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ],
        ),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          child: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: alignment,
            pageTurnMode: PageTurnMode.slide,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pagerStateTabletop = tester.state(find.byType(CurlPageView));
      final deckFinder = find.byKey(const ValueKey<String>('reader-tabletop-audio-deck'));
      expect(deckFinder, findsOneWidget);
      expect(find.byType(ReaderAudioBar), findsOneWidget);
      expect(find.byType(ReaderFloatingAudioControl), findsNothing);

      final pagerRect = tester.getRect(find.byType(CurlPageView));
      final deckRect = tester.getRect(deckFinder);
      expect(pagerRect.bottom, lessThanOrEqualTo(410.0));
      expect(deckRect.top, greaterThanOrEqualTo(430.0));

      // Start playback & remember visible anchor phrase.
      player.emitNarration(playing: true, seconds: 1.0);
      await tester.pump();
      final textBeforeFlatten = _visibleParagraphs(tester).first.text;

      // Flatten with a zero-height horizontal DisplayFeatureType.hinge (reported
      // by some Fold emulators in flat landscape): MUST exit tabletop cleanly!
      media.value = const MediaQueryData(
        size: Size(900, 840),
        displayFeatures: [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(0, 420, 900, 0),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      await tester.pumpAndSettle();

      expect(deckFinder, findsNothing);
      expect(find.byType(ReaderAudioBar), findsNothing);
      expect(find.byType(ReaderFloatingAudioControl), findsOneWidget);
      expect(identical(pagerStateTabletop, tester.state(find.byType(CurlPageView))), isTrue);
      expect(player.isPlaying, isTrue);
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains(textBeforeFlatten.substring(0, 12))),
        isTrue,
      );

      // Flatten with a physically occluding 24dp horizontal hinge: no forced
      // tabletop audio deck when chrome is hidden, yet page stays strictly above y=408.
      media.value = const MediaQueryData(
        size: Size(900, 840),
        displayFeatures: [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(0, 408, 900, 24),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      await tester.pumpAndSettle();

      expect(deckFinder, findsNothing);
      expect(find.byType(ReaderAudioBar), findsNothing);
      expect(tester.getRect(find.byType(CurlPageView)).bottom, lessThanOrEqualTo(408.0));
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    // Regression: tabletop audio deck disappears on pinch-to-half-open hinge,
    // floating audio pill appears, Pause is hit-testable, no overflow, same
    // pager State. Also confirms existing tabletop Part C behaviour.
    testWidgets(
      'tabletop audio deck -> pinch hinge: deck vanishes, floating pill appears, Pause toggles playback',
      (tester) async {
        final storage = _MemStorage();
        final store = LibraryStore(storage: storage);
        final player = _FakePlayer();
        addTearDown(player.dispose);
        final (:book, :alignment) = _makeTestBook(withAudio: true);
        _registerReaderFixtureTearDown(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );

        // --- Phase 1: Full 900×840 tabletop (half-open fold at y=410) ---
        await tester.binding.setSurfaceSize(const Size(900, 840));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final media = ValueNotifier<MediaQueryData>(
          const MediaQueryData(
            size: Size(900, 840),
            displayFeatures: [
              ui.DisplayFeature(
                bounds: Rect.fromLTWH(0, 410, 900, 20),
                type: ui.DisplayFeatureType.fold,
                state: ui.DisplayFeatureState.postureHalfOpened,
              ),
            ],
          ),
        );
        addTearDown(media.dispose);

        await tester.pumpWidget(
          _FoldableTestHost(
            mediaNotifier: media,
            child: ReaderScreen(
              store: store,
              book: book,
              player: player,
              initialAlignment: alignment,
              pageTurnMode: PageTurnMode.slide,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Verify existing tabletop (Part C) behaviour: audio deck present,
        // no floating pill, page above fold.
        final deckFinder =
            find.byKey(const ValueKey<String>('reader-tabletop-audio-deck'));
        expect(deckFinder, findsOneWidget);
        expect(find.byType(ReaderAudioBar), findsOneWidget);
        expect(
          find.byType(ReaderFloatingAudioControl),
          findsNothing,
          reason: 'Tabletop should NOT show floating audio pill',
        );

        final pagerStateTabletop =
            tester.state(find.byType(CurlPageView));
        final pagerRectTabletop = tester.getRect(
          find.byType(CurlPageView),
        );
        expect(pagerRectTabletop.bottom, lessThanOrEqualTo(410.0));

        // Start playback
        player.emitNarration(playing: true, seconds: 1.0);
        await tester.pumpAndSettle();
        expect(player.isPlaying, isTrue);

        // --- Phase 2: Pinch to half-open hinge 900×390 (y=305–325) ---
        await tester.binding.setSurfaceSize(const Size(900, 390));
        media.value = const MediaQueryData(
          size: Size(900, 390),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(0, 305, 900, 20),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ],
        );
        await tester.pumpAndSettle();

        // Full tabletop deck should be gone.
        expect(deckFinder, findsNothing);
        // No audio bar (chrome hidden; floating audio will appear).
        expect(find.byType(ReaderAudioBar), findsNothing);

        final floatingPill = find.byKey(
          const ValueKey<String>('reader-floating-audio-pill'),
        ).hitTestable();
        expect(floatingPill, findsOneWidget);

        final pause = find.descendant(
          of: floatingPill,
          matching: find.byTooltip('Pause'),
        ).hitTestable();
        expect(pause, findsOneWidget);
        expect(tester.getRect(pause).bottom, lessThanOrEqualTo(305.0));

        await tester.tap(pause);
        await tester.pumpAndSettle();
        expect(player.isPlaying, isFalse);
        expect(tester.takeException(), isNull);
        expect(
          tester.getRect(find.byType(CurlPageView)).bottom,
          lessThanOrEqualTo(305.0),
          reason: 'Page must stay above hinge top (305)',
        );

        // Same pager State — pager was not remounted.
        expect(
          identical(
            pagerStateTabletop,
            tester.state(find.byType(CurlPageView)),
          ),
          isTrue,
          reason: 'Pager State must be preserved across fold transition',
        );

        await _unmountAndCleanUpReader(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );
      },
    );

    testWidgets('cover transition (360x380) -> unfold (840x900): right-hand anchor, read-along auto-turn, audio & Navigator history retained', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final (:book, :alignment) = _makeTestBook(withAudio: true);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(360, 380));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(size: Size(360, 380), displayFeatures: []),
      );
      addTearDown(media.dispose);

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ValueListenableBuilder<MediaQueryData>(
          valueListenable: media,
          builder: (_, mq, _) => MediaQuery(
            data: mq,
            child: MaterialApp(
              navigatorKey: navKey,
              theme: buildTheme(Brightness.light)
                  .copyWith(platform: TargetPlatform.android),
              home: Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      navKey.currentState!.push(
                        MaterialPageRoute<void>(
                          builder: (_) => ReaderScreen(
                            store: store,
                            book: book,
                            player: player,
                            initialAlignment: alignment,
                            pageTurnMode: PageTurnMode.none,
                            readAlongMode: ReadAlongMode.word,
                          ),
                        ),
                      );
                    },
                    child: const Text('Open Book'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Push ReaderScreen onto Navigator on cover screen (360x380).
      await tester.tap(find.text('Open Book'));
      await tester.pumpAndSettle();
      expect(navKey.currentState!.canPop(), isTrue);
      expect(tester.takeException(), isNull);
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);

      final pagerStateCover = tester.state(find.byType(CurlPageView));

      // Advance audio narration to a deep mid-chapter word (around paragraph 14,
      // well past page 2 even on the larger unfolded leaf).
      final seg1Words = tokenizeWords(book.segments.first.text);
      final targetWordIdx = seg1Words.indexWhere((w) => w.startsWith('ALPHA14'));
      expect(targetWordIdx, greaterThan(200));
      final targetSeconds = targetWordIdx * 0.5 + 0.1;

      player.emitNarration(playing: true, seconds: targetSeconds);
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA14')),
        isTrue,
        reason: 'Cover screen must follow narration to ALPHA14',
      );

      // Unfold to 840x900 with vertical fold at x=420!
      await tester.binding.setSurfaceSize(const Size(840, 900));
      media.value = const MediaQueryData(
        size: Size(840, 900),
        displayFeatures: [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 0, 900),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      await tester.pumpAndSettle();

      // History, pager state, and audio playback survive unfold.
      expect(navKey.currentState!.canPop(), isTrue);
      expect(player.isPlaying, isTrue);
      expect(identical(pagerStateCover, tester.state(find.byType(CurlPageView))), isTrue);
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isTrue);

      // Part D: the page read on the cover screen (ALPHA14) MUST be on the
      // RIGHT-hand leaf, with the previous page on the LEFT-hand leaf!
      final unfoldedParas = _visibleParagraphs(tester);
      final rightParas = unfoldedParas.where((p) => p.side == LeafSide.right).toList();
      final leftParas = unfoldedParas.where((p) => p.side == LeafSide.left).toList();
      expect(leftParas, isNotEmpty, reason: 'Previous page must appear on left leaf');
      expect(
        rightParas.any((p) => p.text.contains('ALPHA14')),
        isTrue,
        reason: 'Cover-screen passage ALPHA14 must land on the RIGHT-hand page on unfold',
      );
      expect(
        leftParas.any((p) => p.text.contains('ALPHA14')),
        isFalse,
      );

      // Part B: audio narration advancing past the right leaf auto-turns the spread!
      final laterWordIdx = seg1Words.indexWhere((w) => w.startsWith('ALPHA28'));
      expect(laterWordIdx, greaterThan(targetWordIdx));
      player.emitPositionTick(laterWordIdx * 0.5 + 0.1);
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA28')),
        isTrue,
        reason: 'Audio-driven read-along must auto-turn the spread to ALPHA28',
      );

      // Fold back to cover screen (360x380): audio continues and lands on ALPHA28.
      await tester.binding.setSurfaceSize(const Size(360, 380));
      media.value = const MediaQueryData(size: Size(360, 380), displayFeatures: []);
      await tester.pumpAndSettle();

      expect(player.isPlaying, isTrue);
      expect(navKey.currentState!.canPop(), isTrue);
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA28')),
        isTrue,
        reason: 'Folding back to cover screen must retain the spoken word ALPHA28',
      );

      // Back navigation pops cleanly back to the home route.
      navKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('Open Book'), findsOneWidget);
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    void testPausedFold(
      String description, {
      int? wordsPerPageOverride,
      ReadAlongMode mode = ReadAlongMode.word,
      String? offscreenWord,
      bool unfoldFromCover = false,
    }) {
      testWidgets(description, (tester) async {
        final storage = _MemStorage();
        final store = LibraryStore(storage: storage);
        final player = _FakePlayer();
        addTearDown(player.dispose);
        final (:book, :alignment) = _makeTestBook();
        _registerReaderFixtureTearDown(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );

        const cover = MediaQueryData(size: Size(360, 380));
        const unfolded = MediaQueryData(
          size: Size(840, 900),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(420, 0, 0, 900),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        );
        final media = ValueNotifier(unfoldFromCover ? cover : unfolded);
        addTearDown(media.dispose);
        await tester.binding.setSurfaceSize(media.value.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        Future<void> resize(MediaQueryData geometry) async {
          await tester.binding.setSurfaceSize(geometry.size);
          media.value = geometry;
          await tester.pumpAndSettle();
        }

        final segment = book.segments.first;
        final words = tokenizeWords(segment.text);
        double secondsFor(String word) {
          final wordIndex = words.indexOf(word);
          final timing = alignment.words.singleWhere(
            (anchor) =>
                anchor.segmentId == segment.id && anchor.wordIndex == wordIndex,
          );
          return timing.startSeconds + 0.1;
        }

        await tester.pumpWidget(
          _FoldableTestHost(
            mediaNotifier: media,
            child: ReaderScreen(
              store: store,
              book: book,
              player: player,
              initialAlignment: alignment,
              pageTurnMode: PageTurnMode.none,
              readAlongMode: mode,
              wordsPerPageOverride: wordsPerPageOverride,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final pager = find.byType(CurlPageView);
        if (unfoldFromCover) {
          // ALPHA14 unfolds onto even page 14 on the right. Follow to
          // ALPHA27 to set the reading anchor on a later left leaf.
          expect(tester.widget<CurlPageView>(pager).spread, isFalse);
          player.emitNarration(playing: true, seconds: secondsFor('ALPHA14'));
          await tester.pumpAndSettle();
          await resize(unfolded);
          final firstSpread = tester.widget<CurlPageView>(pager);
          final firstAnchor = firstSpread.controller.effectivePage;
          expect(firstAnchor, greaterThan(0));
          player.emitPositionTick(secondsFor('ALPHA27'));
          await tester.pumpAndSettle();
          expect(
            firstSpread.controller.effectivePage,
            greaterThan(firstAnchor),
          );
        } else {
          player.emitNarration(playing: true, seconds: secondsFor('ALPHA00'));
          await tester.pumpAndSettle();
        }

        final spread = tester.widget<CurlPageView>(pager);
        expect(spread.spread, isTrue);
        if (unfoldFromCover) expect(spread.spreadParity, 1);
        final spreadAnchor = spread.controller.effectivePage;
        final spreadRect = tester.getRect(pager);
        final paragraphs = _visibleParagraphs(tester);
        final rightTags = paragraphs
            .where(
              (p) =>
                  p.side == LeafSide.right &&
                  spreadRect.contains(p.rect.topLeft),
            )
            .expand((p) => RegExp(r'\bALPHA\d{2}\b').allMatches(p.text));
        expect(rightTags, isNotEmpty);
        final spokenWord = offscreenWord ?? rightTags.first.group(0)!;
        expect(
          paragraphs.any(
            (p) => p.side == LeafSide.left && p.text.contains(spokenWord),
          ),
          isFalse,
        );
        expect(
          paragraphs.any(
            (p) => p.side == LeafSide.right && p.text.contains(spokenWord),
          ),
          offscreenWord == null,
        );

        final followPausedWord =
            offscreenWord == null && mode != ReadAlongMode.off;
        if (followPausedWord) {
          player.emitPositionTick(secondsFor(spokenWord));
          await tester.pumpAndSettle();
        } else {
          expect(
            paragraphs.any(
              (p) => p.side == LeafSide.left && p.text.contains('ALPHA00'),
            ),
            isTrue,
          );
        }
        await player.pause();
        if (!followPausedWord) await player.seekSeconds(secondsFor(spokenWord));
        await tester.pumpAndSettle();
        expect(spread.controller.effectivePage, spreadAnchor);

        await resize(cover);

        expect(tester.widget<CurlPageView>(pager).spread, isFalse);
        expect(player.isPlaying, isFalse);
        final coverRect = tester.getRect(pager);
        final expectedWord = followPausedWord ? spokenWord : 'ALPHA00';
        expect(
          _visibleParagraphs(tester).any(
            (p) =>
                p.side == LeafSide.single &&
                coverRect.contains(p.rect.topLeft) &&
                p.text.contains(expectedWord),
          ),
          isTrue,
          reason:
              'The single page must keep $expectedWord with audio paused at $spokenWord',
        );
        await _unmountAndCleanUpReader(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );
      });
    }

    testPausedFold(
      'folding keeps paused right-leaf narration visible (measured)',
    );
    testPausedFold(
      'folding keeps paused right-leaf narration visible (fallback)',
      wordsPerPageOverride: 32,
    );
    testPausedFold(
      'folding keeps paused right-leaf narration visible on a nonzero parity-1 spread',
      wordsPerPageOverride: 32,
      unfoldFromCover: true,
    );
    testPausedFold(
      'folding preserves the reading anchor with paused offscreen narration',
      offscreenWord: 'ALPHA28',
    );
    testPausedFold(
      'folding preserves the reading anchor with paused right-leaf narration and Read Along Off',
      mode: ReadAlongMode.off,
    );

    testWidgets('ebook-only book (no audio): silent unfold keeps right-hand anchor, scroll keeps anchor, Two pages Never shows rail companion', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final (:book, :alignment) = _makeTestBook(withAudio: false);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(360, 380));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(size: Size(360, 380), displayFeatures: []),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          child: ReaderScreen(
            store: store,
            book: book,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Advance manually on cover screen until a page starts at a deep ALPHA
      // paragraph (so the page's exact firstWordIndex anchor IS that tag).
      String? coverAnchorTag;
      final tagRe = RegExp(r'^ALPHA\d\d');
      for (var i = 0; i < 40; i++) {
        await tester.tapAt(const Offset(340, 190));
        await tester.pumpAndSettle();
        if (i < 10) continue;
        final visible = _visibleParagraphs(tester);
        if (visible.isEmpty) continue;
        final match = tagRe.firstMatch(visible.first.text.trimLeft());
        if (match != null && match.group(0) != 'ALPHA00') {
          coverAnchorTag = match.group(0);
          break;
        }
      }
      expect(coverAnchorTag, isNotNull);
      final coverAnchorSnippet = coverAnchorTag!;

      // Unfold to 840x900 with vertical fold at x=420 -> cover page becomes RIGHT-hand page!
      await tester.binding.setSurfaceSize(const Size(840, 900));
      media.value = const MediaQueryData(
        size: Size(840, 900),
        displayFeatures: [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 0, 900),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      await tester.pumpAndSettle();

      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isTrue);
      final rightParas =
          _visibleParagraphs(tester).where((p) => p.side == LeafSide.right).toList();
      expect(
        rightParas.any((p) => p.text.contains(coverAnchorSnippet)),
        isTrue,
        reason: 'Silent unfold must place $coverAnchorSnippet on RIGHT leaf',
      );

      // Two pages: Never on ebook-only book -> shows ReaderChapterRail in left pane (never blank).
      activeReaderSettings.value = const ReaderSettings(
        twoPages: ReaderTwoPagesMode.never,
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderChapterRail), findsOneWidget);
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains(coverAnchorSnippet)),
        isTrue,
      );
      _expectNoTextCrossesVerticalGap(tester, gapStart: 420, gapEnd: 420);

      // Switch to scroll mode, fold to cover, unfold again -> anchor word retained!
      activeReaderSettings.value = const ReaderSettings(scroll: true);
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains(coverAnchorSnippet)),
        isTrue,
      );

      await tester.binding.setSurfaceSize(const Size(360, 380));
      media.value = const MediaQueryData(size: Size(360, 380), displayFeatures: []);
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains(coverAnchorSnippet)),
        isTrue,
      );
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    testWidgets('Notes on the other half (Part E): split at fold, tap note moves page, list follows audio', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final (:book, :alignment) = _makeTestBook(withAudio: true);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
      final annotations = AnnotationStore(storage: storage, book: book);
      await tester.runAsync(() async {
        await annotations.load();
        await annotations.add(
          Annotation(
            id: 'note-early',
            segmentId: 'ch1',
            paragraphIndex: 0,
            kind: AnnotationKind.note,
            quote: 'ALPHA00 opening quote',
            note: 'First garden note',
            createdAt: DateTime.utc(2026, 12, 7, 1),
          ),
        );
        await annotations.add(
          Annotation(
            id: 'note-late',
            segmentId: 'ch1',
            paragraphIndex: 22,
            kind: AnnotationKind.note,
            quote: 'ALPHA22 deep chapter quote',
            note: 'Later passage note',
            createdAt: DateTime.utc(2026, 12, 7, 2),
          ),
        );
        await annotations.flushPendingWrites();
      });

      await tester.binding.setSurfaceSize(const Size(840, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(840, 900),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(420, 0, 0, 900),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        ),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          child: ReaderScreen(
            store: store,
            book: book,
            player: player,
            initialAlignment: alignment,
            annotationStore: annotations,
            pageTurnMode: PageTurnMode.none,
            readAlongMode: ReadAlongMode.word,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Reveal chrome and tap Contents -> opens ReaderChapterRail beside the page
      // split at x=420 (NOT as a bottom sheet).
      await tester.tapAt(const Offset(630, 450));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Contents'));
      await tester.pumpAndSettle();

      expect(find.byType(ReaderChapterRail), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('reader_chapters_sheet_surface')),
        findsNothing,
      );
      final railRect = tester.getRect(find.byType(ReaderChapterRail));
      final pagerRect = tester.getRect(find.byType(CurlPageView));
      expect(railRect.right, closeTo(420.0, 1.0));
      expect(pagerRect.left, greaterThanOrEqualTo(420.0));

      // Switch to Notes tab and tap the note at paragraph 22 -> page jumps to ALPHA22!
      await tester.tap(find.text('Notes'));
      await tester.pumpAndSettle();
      expect(find.text('Later passage note'), findsOneWidget);

      await tester.tap(find.text('Later passage note'));
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA22')),
        isTrue,
        reason: 'Tapping a note in the sidebar must move the page to that note',
      );

      // Audio playback follows along -> highlights the active note matching spoken passage.
      final seg1Words = tokenizeWords(book.segments.first.text);
      final alpha22Word = seg1Words.indexWhere((w) => w.startsWith('ALPHA22'));
      player.emitNarration(playing: true, seconds: alpha22Word * 0.5 + 0.1);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('sidebar-annotation-active-note-late')),
        findsOneWidget,
      );

      // Move audio back to paragraph 0 -> active note follows back to note-early.
      player.emitPositionTick(0.2);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('sidebar-annotation-active-note-early')),
        findsOneWidget,
      );
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
        annotations: annotations,
      );
    });

    testWidgets('read along off preserves place through resize (single -> spread)', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final player = _FakePlayer();
      addTearDown(player.dispose);
      final (:book, :alignment) = _makeTestBook(withAudio: true);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      await tester.binding.setSurfaceSize(const Size(360, 380));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(size: Size(360, 380), displayFeatures: []),
      );
      addTearDown(media.dispose);

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        ValueListenableBuilder<MediaQueryData>(
          valueListenable: media,
          builder: (_, mq, _) => MediaQuery(
            data: mq,
            child: MaterialApp(
              navigatorKey: navKey,
              theme: buildTheme(Brightness.light)
                  .copyWith(platform: TargetPlatform.android),
              home: Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () {
                      navKey.currentState!.push(
                        MaterialPageRoute<void>(
                          builder: (_) => ReaderScreen(
                            store: store,
                            book: book,
                            player: player,
                            initialAlignment: alignment,
                            pageTurnMode: PageTurnMode.none,
                            readAlongMode: ReadAlongMode.off,
                          ),
                        ),
                      );
                    },
                    child: const Text('Open Book'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Push ReaderScreen onto Navigator on cover screen (360x380).
      await tester.tap(find.text('Open Book'));
      await tester.pumpAndSettle();
      expect(navKey.currentState!.canPop(), isTrue);
      expect(tester.takeException(), isNull);
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);

      // Verify ALPHA00 is visible at initial position.
      final alpha00VisibleBefore = _visibleParagraphs(tester)
          .any((p) => p.text.contains('ALPHA00'));
      expect(alpha00VisibleBefore, isTrue, reason: 'ALPHA00 must be visible on initial single page');

      // Advance audio narration deep into the book (ALPHA28, ~14.1s).
      // Read-along is OFF, so the page must NOT follow the narration.
      final seg1Words = tokenizeWords(book.segments.first.text);
      final targetWordIdx = seg1Words.indexWhere((w) => w.startsWith('ALPHA28'));
      expect(targetWordIdx, greaterThan(200));
      final targetSeconds = targetWordIdx * 0.5 + 0.1;

      player.emitNarration(playing: true, seconds: targetSeconds);
      await tester.pumpAndSettle();
      expect(player.isPlaying, isTrue);

      // ALPHA28 must stay offscreen because read-along is off.
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA28')),
        isFalse,
        reason: 'ALPHA28 must stay offscreen when read-along is off',
      );
      // ALPHA00 must still be visible (anchor not overwritten).
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA00')),
        isTrue,
        reason: 'ALPHA00 must stay visible before resize',
      );

      // Resize from single page to spread: 360 -> 840 with vertical fold at x=420.
      await tester.binding.setSurfaceSize(const Size(840, 900));
      media.value = const MediaQueryData(
        size: Size(840, 900),
        displayFeatures: [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 0, 900),
            type: ui.DisplayFeatureType.fold,
            state: ui.DisplayFeatureState.postureFlat,
          ),
        ],
      );
      await tester.pumpAndSettle();

      // Mode actually flipped to spread.
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).spread,
        isTrue,
        reason: 'Must be in spread mode after resize',
      );
      // Playback continues.
      expect(player.isPlaying, isTrue);
      // ALPHA00 stays visible (anchor preserved through resize).
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA00')),
        isTrue,
        reason: 'ALPHA00 must stay visible after single->spread resize',
      );
      // ALPHA28 still offscreen (read-along never kicked in).
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA28')),
        isFalse,
        reason: 'ALPHA28 must stay offscreen after resize with read-along off',
      );

      // Back-navigation pops cleanly.
      navKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(find.text('Open Book'), findsOneWidget);
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });

    testWidgets('no-feature regression: desktop 1280x800 spreads & phone 412x915 stays single with bottom sheet', (tester) async {
      final storage = _MemStorage();
      final store = LibraryStore(storage: storage);
      final (:book, :alignment) = _makeTestBook(withAudio: false);
      _registerReaderFixtureTearDown(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );

      // Desktop wide window, no display features (using 14pt so Flutter's wide
      // 1-em Ahem test font exceeds the 45-char desktop spread threshold).
      activeReaderSettings.value = const ReaderSettings(size: 14.0);
      await tester.binding.setSurfaceSize(const Size(1600, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final media = ValueNotifier<MediaQueryData>(
        const MediaQueryData(size: Size(1600, 900), displayFeatures: []),
      );
      addTearDown(media.dispose);

      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          platform: TargetPlatform.linux,
          child: ReaderScreen(
            store: store,
            book: book,
            initialAlignment: alignment,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isTrue);

      // Phone 412x915, no display features: single-page + Contents opens bottom sheet.
      activeReaderSettings.value = const ReaderSettings();
      await tester.binding.setSurfaceSize(const Size(412, 915));
      media.value = const MediaQueryData(size: Size(412, 915), displayFeatures: []);
      await tester.pumpWidget(
        _FoldableTestHost(
          mediaNotifier: media,
          platform: TargetPlatform.android,
          child: ReaderScreen(
            store: store,
            book: book,
            initialAlignment: alignment,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);

      await tester.tapAt(const Offset(206, 450));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Contents'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('reader_chapters_sheet_surface')),
        findsOneWidget,
      );
      await _unmountAndCleanUpReader(
        tester,
        storage: storage,
        store: store,
        bookId: book.id,
      );
    });
  });
}
