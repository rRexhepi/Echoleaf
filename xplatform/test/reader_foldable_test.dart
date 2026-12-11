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
import 'package:ink_and_echo/reader/paginator.dart';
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
  Duration _position;
  final Duration _duration;
  double _rate = 1.0;
  String? _currentPath;
  final _posController = StreamController<Duration>.broadcast(sync: true);

  _FakePlayer({
    Duration position = Duration.zero,
    Duration duration = const Duration(minutes: 20),
  }) : _position = position,
       _duration = duration;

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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
      final scrubber = find.descendant(
        of: deckFinder,
        matching: find.byType(Slider),
      );
      expect(tester.getSize(scrubber).width, greaterThan(400.0));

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
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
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

    testWidgets('staged cover unfold: playing narration lands on the right, auto-turns, and keeps Navigator history', (tester) async {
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
                            // Written for the immersive start before brief 40 C1.
                            openImmersive: true,
                            store: store,
                            book: book,
                            player: player,
                            initialAlignment: alignment,
                            pageTurnMode: PageTurnMode.none,
                            readAlongMode: ReadAlongMode.word,
                            clock: tester.binding.clock.now,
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

      // Advance audio narration to a deep mid-chapter word (around paragraph 12,
      // well past page 2 even on the larger unfolded leaf).
      final seg1Words = tokenizeWords(book.segments.first.text);
      final targetWordIdx = seg1Words.indexOf('ALPHA12');
      expect(targetWordIdx, greaterThan(200));
      final targetSeconds = targetWordIdx * 0.5 + 0.1;

      player.emitNarration(playing: true, seconds: targetSeconds);
      await tester.pumpAndSettle();
      expect(
        _visibleParagraphs(tester).any((p) => p.text.contains('ALPHA12')),
        isTrue,
        reason: 'Cover screen must follow narration to ALPHA12',
      );

      // The new window size arrives a frame before the hinge metadata.
      await tester.binding.setSurfaceSize(const Size(840, 900));
      media.value = const MediaQueryData(size: Size(840, 900));
      await tester.pump();
      expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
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

      // Part D: the page read on the cover screen (ALPHA12) MUST be on the
      // RIGHT-hand leaf, with the previous page on the LEFT-hand leaf!
      final unfoldedParas = _visibleParagraphs(tester);
      final rightParas = unfoldedParas.where((p) => p.side == LeafSide.right).toList();
      final leftParas = unfoldedParas.where((p) => p.side == LeafSide.left).toList();
      expect(leftParas, isNotEmpty, reason: 'Previous page must appear on left leaf');
      expect(
        rightParas.any((p) => p.text.contains('ALPHA12')),
        isTrue,
        reason: 'Cover-screen passage ALPHA12 must land on the RIGHT-hand page on unfold',
      );
      expect(
        leftParas.any((p) => p.text.contains('ALPHA12')),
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

    for (final (measured, delivery) in [
      (true, 'direct'),
      (true, 'staged'),
      (true, 'zoomed before hinge'),
      (true, 'hinge after timeout'),
      (false, 'direct'),
      (false, 'staged'),
      (false, 'turned before hinge'),
    ]) {
      final pagination = measured ? 'measured' : 'fallback';
      testWidgets('$pagination cover anchoring ($delivery)', (
        tester,
      ) async {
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

        if (!measured) {
          // Exercise an intermediate wide layout that already has two pages.
          activeReaderSettings.value = const ReaderSettings(
            twoPages: ReaderTwoPagesMode.always,
          );
        }
        const cover = MediaQueryData(size: Size(360, 380));
        const wide = MediaQueryData(size: Size(840, 900));
        final folded = wide.copyWith(
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(wide.size.width / 2 - 10, 0, 20, 900),
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        );
        final media = ValueNotifier(cover);
        addTearDown(media.dispose);
        await tester.binding.setSurfaceSize(cover.size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final words = tokenizeWords(book.segments.first.text);
        final anchorWord = words.indexOf('ALPHA12');
        await tester.pumpWidget(
          _FoldableTestHost(
            mediaNotifier: media,
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book.copyWith(
                currentPageInChapter: 2,
                currentWordIndex: anchorWord,
              ),
              player: player,
              initialAlignment: alignment,
              readAlongMode: ReadAlongMode.off,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: measured ? null : 60,
              clock: tester.binding.clock.now,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final pager = find.byType(CurlPageView);
        CurlPageView curl() => tester.widget<CurlPageView>(pager);
        final pagerState = tester.state(pager);
        expect(curl().spread, isFalse);

        String firstPassage() => _visibleParagraphs(tester).first.text
            .trimLeft()
            .substring(0, 20);
        var passage = measured ? 'ALPHA12' : firstPassage();
        bool visibleOn(LeafSide side) => _visibleParagraphs(tester).any(
          (p) => p.side == side && p.text.contains(passage),
        );
        expect(visibleOn(LeafSide.single), isTrue);
        // Read Along Off keeps the saved/manual location even while audio is
        // playing a different part of the book.
        player.emitNarration(playing: true, seconds: words.indexOf('ALPHA30') / 2);
        await tester.pump();

        await tester.binding.setSurfaceSize(wide.size);
        CurlPageController? wideSpreadController;
        if (delivery != 'direct') {
          media.value = wide;
          await tester.pump(const Duration(milliseconds: 16));
          expect(curl().spread, !measured);
          expect(curl().spreadParity, 0);
          expect(visibleOn(measured ? LeafSide.single : LeafSide.left), isTrue);
          if (curl().spread) wideSpreadController = curl().controller;
        }
        if (delivery == 'zoomed before hinge') {
          media.value = wide.copyWith(textScaler: const TextScaler.linear(1.2));
          await tester.pump();
          media.value = wide;
          await tester.pump();
        } else if (delivery == 'turned before hinge') {
          await tester.tapAt(Offset(wide.size.width - 20, 450));
          await tester.pump();
          expect(curl().controller.page, 4);
          passage = firstPassage();
        } else if (delivery == 'hinge after timeout') {
          await tester.pump(const Duration(seconds: 1));
        }

        media.value = folded;
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.state(pager), same(pagerState));
        if (wideSpreadController != null) {
          expect(curl().controller, same(wideSpreadController));
        }
        expect(curl().spread, isTrue);
        final fromCover = delivery == 'direct' || delivery == 'staged';
        expect(curl().spreadParity, fromCover ? 1 : 0);
        expect(visibleOn(fromCover ? LeafSide.right : LeafSide.left), isTrue);
        expect(visibleOn(fromCover ? LeafSide.left : LeafSide.right), isFalse);
        expect(player.isPlaying, isTrue);
        _expectNoTextCrossesVerticalGap(
          tester,
          gapStart: wide.size.width / 2 - 10,
          gapEnd: wide.size.width / 2 + 10,
        );
        await _unmountAndCleanUpReader(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );
      });
    }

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
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
                            // Written for the immersive start before brief 40 C1.
                            openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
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

    testWidgets(
      'L2: tabletop audio deck handles short lower pane & high text scale without overflow while keeping transport tappable and pager stable',
      (tester) async {
        final storage = _MemStorage();
        final store = LibraryStore(storage: storage);
        final player = _FakePlayer(
          position: const Duration(hours: 10, minutes: 15, seconds: 30),
          duration: const Duration(hours: 12, minutes: 34, seconds: 56),
        );
        addTearDown(player.dispose);
        final (:book, :alignment) = _makeTestBook(withAudio: true);
        _registerReaderFixtureTearDown(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );

        // Phase 1: Narrow Flip tabletop (360x780) with minimum 80 dp lower pane
        // and 2.0x system text scale + multi-hour timestamps.
        await tester.binding.setSurfaceSize(const Size(360, 780));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final media = ValueNotifier<MediaQueryData>(
          const MediaQueryData(
            size: Size(360, 780),
            textScaler: TextScaler.linear(2.0),
            displayFeatures: [
              ui.DisplayFeature(
                bounds: Rect.fromLTWH(0, 680, 360, 20),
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
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              initialAlignment: alignment,
              pageTurnMode: PageTurnMode.slide,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final pagerState = tester.state(find.byType(CurlPageView));
        final deckFinder = find.byKey(
          const ValueKey<String>('reader-tabletop-audio-deck'),
        );
        expect(deckFinder, findsOneWidget);
        expect(tester.getRect(find.byType(CurlPageView)).bottom, lessThanOrEqualTo(680.0));
        expect(tester.getRect(deckFinder).top, greaterThanOrEqualTo(700.0));

        // Scoped compact layout is active (40 dp play button, not tall 52 dp).
        final playFinder = find.descendant(
          of: deckFinder,
          matching: find.byTooltip('Play'),
        );
        expect(playFinder, findsOneWidget);
        expect(tester.getRect(playFinder).width, 40.0);

        await tester.ensureVisible(playFinder);
        await tester.pumpAndSettle();
        await tester.tap(playFinder.hitTestable());
        await tester.pumpAndSettle();
        expect(player.isPlaying, isTrue);

        final fwdFinder = find.descendant(
          of: deckFinder,
          matching: find.byTooltip('Forward 15 seconds'),
        );
        final beforeSkip = player.position;
        await tester.tap(fwdFinder.hitTestable());
        await tester.pumpAndSettle();
        expect(player.position, beforeSkip + const Duration(seconds: 15));

        final pauseFinder = find.descendant(
          of: deckFinder,
          matching: find.byTooltip('Pause'),
        );
        await tester.tap(pauseFinder.hitTestable());
        await tester.pumpAndSettle();
        expect(player.isPlaying, isFalse);
        expect(tester.takeException(), isNull);

        // Phase 2: Extreme 2.5x text scale on the same 80 dp lower pane.
        media.value = const MediaQueryData(
          size: Size(360, 780),
          textScaler: TextScaler.linear(2.5),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(0, 680, 360, 20),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ],
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(identical(pagerState, tester.state(find.byType(CurlPageView))), isTrue);
        expect(tester.getRect(find.byType(CurlPageView)).bottom, lessThanOrEqualTo(680.0));
        expect(tester.getRect(deckFinder).top, greaterThanOrEqualTo(700.0));

        await tester.ensureVisible(playFinder);
        await tester.pumpAndSettle();
        await tester.tap(playFinder.hitTestable());
        await tester.pumpAndSettle();
        expect(player.isPlaying, isTrue);
        expect(tester.takeException(), isNull);

        // Phase 3: Fold tabletop (900x840) with short 180 dp lower pane at 2.0x scale:
        // scoped _ReaderShellMetrics selects compact layout (40 dp transport) so
        // controls fit cleanly without clipping.
        await tester.binding.setSurfaceSize(const Size(900, 840));
        media.value = const MediaQueryData(
          size: Size(900, 840),
          textScaler: TextScaler.linear(2.0),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(0, 640, 900, 20),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ],
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(identical(pagerState, tester.state(find.byType(CurlPageView))), isTrue);
        expect(tester.getRect(find.byType(CurlPageView)).bottom, lessThanOrEqualTo(640.0));
        expect(tester.getRect(deckFinder).top, greaterThanOrEqualTo(660.0));
        expect(tester.getRect(pauseFinder).width, 40.0);
        await tester.tap(pauseFinder.hitTestable());
        await tester.pumpAndSettle();
        expect(player.isPlaying, isFalse);

        await _unmountAndCleanUpReader(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );
      },
    );

    testWidgets(
      'L2: tabletop switch-to-audiobook bar scrolls without overflow at 80 dp height and 2.5x text scale',
      (tester) async {
        final player = _FakePlayer();
        addTearDown(player.dispose);
        final (:book, alignment: _) = _makeTestBook(withAudio: true);
        var switched = false;

        await tester.binding.setSurfaceSize(const Size(360, 780));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 780),
              textScaler: TextScaler.linear(2.5),
            ),
            child: MaterialApp(
              theme: buildTheme(Brightness.light)
                  .copyWith(platform: TargetPlatform.android),
              home: Scaffold(
                body: ReaderShell(
                  tabletopFold: const FoldFeature(
                    bounds: Rect.fromLTWH(0, 680, 360, 20),
                    type: ui.DisplayFeatureType.fold,
                    orientation: FoldOrientation.horizontal,
                    posture: FoldPosture.halfOpened,
                  ),
                  pageView: const ColoredBox(color: Color(0xFFF4EFE6)),
                  tabletopBottomPane: ReaderAudioBar(
                    player: player,
                    book: book,
                    palette: ReaderPalette.paper,
                    chapterLabel: 'Chapter 1',
                    readAlongMode: ReadAlongMode.word,
                    onReadAlongModeChanged: (_) {},
                    hasAlignment: true,
                    isAligning: false,
                    showSwitchToAudioBar: true,
                    activeBookTitle: 'Another Very Long Audiobook Title',
                    activeBookPlaying: true,
                    onSwitchToThisBook: () => switched = true,
                    onAttach: () {},
                    onAlign: () {},
                    onChapters: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final switchBar = find.byKey(
          const ValueKey<String>('reader-switch-audio-bar'),
        );
        expect(switchBar, findsOneWidget);
        expect(tester.getRect(switchBar).top, greaterThanOrEqualTo(700.0));
        await tester.tap(switchBar.hitTestable());
        await tester.pump();
        expect(switched, isTrue);
      },
    );

    testWidgets(
      'L3: desktop and tablet non-fold single->spread transitions keep standard even/odd pairing and reading place',
      (tester) async {
        final storage = _MemStorage();
        final store = LibraryStore(storage: storage);
        final (:book, :alignment) = _makeTestBook(withAudio: false);
        _registerReaderFixtureTearDown(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );

        // 1. Desktop narrow -> wide resize on an even page > 0 (wordsPerPageOverride
        // ensures deterministic exact global page index 2 -> even).
        activeReaderSettings.value = const ReaderSettings(size: 14.0);
        await tester.binding.setSurfaceSize(const Size(500, 800));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final media = ValueNotifier<MediaQueryData>(
          const MediaQueryData(size: Size(500, 800), displayFeatures: []),
        );
        addTearDown(media.dispose);

        await tester.pumpWidget(
          _FoldableTestHost(
            mediaNotifier: media,
            platform: TargetPlatform.linux,
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              initialAlignment: alignment,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 60,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
        // Flip forward twice to reach global page 2 (even, > 0).
        await tester.tapAt(const Offset(480, 400));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(480, 400));
        await tester.pumpAndSettle();
        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
          2,
        );
        final desktopPage2Snippet = _visibleParagraphs(tester).first.text.substring(0, 14);

        // Widen desktop window past spread threshold (no folds).
        await tester.binding.setSurfaceSize(const Size(1600, 900));
        media.value = const MediaQueryData(size: Size(1600, 900), displayFeatures: []);
        await tester.pumpAndSettle();

        final desktopCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(desktopCurl.spread, isTrue);
        expect(
          desktopCurl.spreadParity,
          0,
          reason: 'Desktop resize single->spread must keep standard (even, odd) parity 0',
        );
        expect(desktopCurl.controller.page, 2);
        final desktopLeft = _visibleParagraphs(tester)
            .where((p) => p.side == LeafSide.left)
            .toList();
        expect(
          desktopLeft.any((p) => p.text.contains(desktopPage2Snippet)),
          isTrue,
          reason: 'Even page 2 must stay on the LEFT leaf on desktop widen',
        );

        // 2. Measured desktop font-size step down (32pt single -> 14pt spread)
        // and desktop rail collapse on 1600x900 keep parity 0 & reading place
        // even when the reading anchor lands on an even page > 0.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        activeReaderSettings.value = const ReaderSettings(size: 32.0);
        await tester.binding.setSurfaceSize(const Size(1600, 900));
        media.value = const MediaQueryData(size: Size(1600, 900), displayFeatures: []);
        await tester.pumpWidget(
          _FoldableTestHost(
            mediaNotifier: media,
            platform: TargetPlatform.linux,
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              initialAlignment: alignment,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);

        // Advance deep enough that at 14pt the anchor sits on an even page > 0.
        for (var i = 0; i < 12; i++) {
          await tester.tapAt(const Offset(1560, 450));
          await tester.pumpAndSettle();
        }
        final desktopAnchorBeforeFontStep =
            _visibleParagraphs(tester).first.text.substring(0, 14);

        activeReaderSettings.value = const ReaderSettings(size: 14.0);
        await tester.pumpAndSettle();
        final afterFontCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(afterFontCurl.spread, isTrue);
        expect(
          afterFontCurl.spreadParity,
          0,
          reason: 'Font-size preference step down must keep parity 0',
        );
        expect(afterFontCurl.controller.page, greaterThanOrEqualTo(2));
        expect(afterFontCurl.controller.page.isEven, isTrue);
        expect(
          _visibleParagraphs(tester)
              .any((p) => p.text.contains(desktopAnchorBeforeFontStep)),
          isTrue,
          reason: 'Reading place must survive font-size step down to spread',
        );

        // Desktop rail open (collapses 1600x900 spread to single) -> collapse rail
        // back to spread on even page 2 keeps parity 0.
        await tester.tapAt(const Offset(800, 450));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Contents'));
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
        final desktopAnchorBeforeRailClose =
            _visibleParagraphs(tester).first.text.substring(0, 14);

        await tester.tap(find.byTooltip('Collapse contents'));
        await tester.pumpAndSettle();
        final afterDesktopRailCurl =
            tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(afterDesktopRailCurl.spread, isTrue);
        expect(
          afterDesktopRailCurl.spreadParity,
          0,
          reason: 'Desktop rail collapse must keep standard (even, odd) parity 0',
        );
        expect(afterDesktopRailCurl.controller.page.isEven, isTrue);
        expect(
          _visibleParagraphs(tester)
              .any((p) => p.text.contains(desktopAnchorBeforeRailClose)),
          isTrue,
        );

        // 3. Tablet 768x1024 (non-compact, no folds): Two pages Auto -> Always
        // on even page 2 keeps parity 0 and reading place.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        activeReaderSettings.value = const ReaderSettings(
          twoPages: ReaderTwoPagesMode.auto,
        );
        await tester.binding.setSurfaceSize(const Size(768, 1024));
        media.value = const MediaQueryData(size: Size(768, 1024), displayFeatures: []);
        await tester.pumpWidget(
          _FoldableTestHost(
            mediaNotifier: media,
            platform: TargetPlatform.android,
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              initialAlignment: alignment,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 60,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);

        await tester.tapAt(const Offset(740, 500));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(740, 500));
        await tester.pumpAndSettle();
        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
          2,
        );
        final tabletPage2Snippet = _visibleParagraphs(tester).first.text.substring(0, 14);

        activeReaderSettings.value = const ReaderSettings(
          twoPages: ReaderTwoPagesMode.always,
        );
        await tester.pumpAndSettle();

        final tabletCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(tabletCurl.spread, isTrue);
        expect(
          tabletCurl.spreadParity,
          0,
          reason: 'Tablet Two pages Always toggle must keep parity 0',
        );
        expect(tabletCurl.controller.page, 2);
        expect(
          _visibleParagraphs(tester)
              .where((p) => p.side == LeafSide.left)
              .any((p) => p.text.contains(tabletPage2Snippet)),
          isTrue,
        );

        await _unmountAndCleanUpReader(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );
      },
    );

    testWidgets(
      'L3: unfolded Fold rail/preference/posture transitions keep parity 0 while compact non-fold cover->unfold uses right-leaf pairing',
      (tester) async {
        final storage = _MemStorage();
        final store = LibraryStore(storage: storage);
        final (:book, :alignment) = _makeTestBook(withAudio: false);
        _registerReaderFixtureTearDown(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );

        const unfoldedFold = MediaQueryData(
          size: Size(840, 900),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(420, 0, 0, 900),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        );

        await tester.binding.setSurfaceSize(const Size(840, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final media = ValueNotifier<MediaQueryData>(unfoldedFold);
        addTearDown(media.dispose);

        await tester.pumpWidget(
          _FoldableTestHost(
            mediaNotifier: media,
            platform: TargetPlatform.android,
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              initialAlignment: alignment,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 60,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isTrue);
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spreadParity, 0);

        // 1. Open Notes/Chapters rail on unfolded Fold (collapses spread to single
        // beside rail, bodyVerticalFolds empty), advance to even page 2, then close rail.
        await tester.tapAt(const Offset(630, 450));
        await tester.pumpAndSettle();
        await tester.tap(find.bySemanticsLabel('Contents'));
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);

        await tester.tapAt(const Offset(820, 450));
        await tester.pumpAndSettle();
        await tester.tapAt(const Offset(820, 450));
        await tester.pumpAndSettle();
        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
          2,
        );
        final railPage2Snippet = _visibleParagraphs(tester).first.text.substring(0, 14);

        // Collapse rail back to unfolded spread -> must keep parity 0!
        await tester.tap(find.byTooltip('Collapse contents'));
        await tester.pumpAndSettle();
        final afterRailCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(afterRailCurl.spread, isTrue);
        expect(
          afterRailCurl.spreadParity,
          0,
          reason: 'Collapsing rail on an already-unfolded Fold must keep parity 0',
        );
        expect(afterRailCurl.controller.page, 2);
        expect(
          _visibleParagraphs(tester)
              .where((p) => p.side == LeafSide.left)
              .any((p) => p.text.contains(railPage2Snippet)),
          isTrue,
        );

        // 2. Two pages: Never -> Auto while already unfolded keeps parity 0.
        activeReaderSettings.value = const ReaderSettings(
          twoPages: ReaderTwoPagesMode.never,
        );
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
          2,
        );
        activeReaderSettings.value = const ReaderSettings(
          twoPages: ReaderTwoPagesMode.auto,
        );
        await tester.pumpAndSettle();
        final afterPrefCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(afterPrefCurl.spread, isTrue);
        expect(
          afterPrefCurl.spreadParity,
          0,
          reason: 'Two pages Never->Auto while unfolded must keep parity 0',
        );
        expect(afterPrefCurl.controller.page, 2);

        // 3. Tabletop (horizontal fold, non-compact) -> vertical fold spread keeps parity 0.
        await tester.binding.setSurfaceSize(const Size(900, 840));
        media.value = const MediaQueryData(
          size: Size(900, 840),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(0, 410, 900, 20),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ],
        );
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
          2,
        );

        await tester.binding.setSurfaceSize(const Size(840, 900));
        media.value = unfoldedFold;
        await tester.pumpAndSettle();
        final afterTabletopCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(afterTabletopCurl.spread, isTrue);
        expect(
          afterTabletopCurl.spreadParity,
          0,
          reason: 'Tabletop -> vertical fold spread is not a cover unfold and keeps parity 0',
        );
        expect(afterTabletopCurl.controller.page, 2);

        // 4. Unfolded Flip portrait (compact width WITH horizontal fold) rotated
        // to landscape vertical fold under Two pages Always is NOT a non-fold
        // cover transition, so it keeps parity 0.
        activeReaderSettings.value = const ReaderSettings(
          twoPages: ReaderTwoPagesMode.always,
        );
        await tester.binding.setSurfaceSize(const Size(412, 915));
        media.value = const MediaQueryData(
          size: Size(412, 915),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(0, 457, 412, 0),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        );
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
          2,
        );

        await tester.binding.setSurfaceSize(const Size(915, 412));
        media.value = const MediaQueryData(
          size: Size(915, 412),
          displayFeatures: [
            ui.DisplayFeature(
              bounds: Rect.fromLTWH(457, 0, 0, 412),
              type: ui.DisplayFeatureType.fold,
              state: ui.DisplayFeatureState.postureFlat,
            ),
          ],
        );
        await tester.pumpAndSettle();
        final afterFlipRotateCurl =
            tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(afterFlipRotateCurl.spread, isTrue);
        expect(
          afterFlipRotateCurl.spreadParity,
          0,
          reason: 'Rotating an already-unfolded Flip (with horizontal fold) must keep parity 0',
        );
        expect(afterFlipRotateCurl.controller.page, 2);

        // 5. Actual compact non-fold cover (360x380) -> unfold (840x900 vertical fold)
        // on even page 2 DOES activate right-leaf pairing (parity 1 -> spread (1, 2)).
        activeReaderSettings.value = const ReaderSettings();
        await tester.binding.setSurfaceSize(const Size(360, 380));
        media.value = const MediaQueryData(size: Size(360, 380), displayFeatures: []);
        await tester.pumpAndSettle();
        expect(tester.widget<CurlPageView>(find.byType(CurlPageView)).spread, isFalse);
        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).controller.page,
          2,
        );
        final coverPage2Snippet = _visibleParagraphs(tester).first.text.substring(0, 14);

        await tester.binding.setSurfaceSize(const Size(840, 900));
        media.value = unfoldedFold;
        await tester.pumpAndSettle();
        final afterUnfoldCurl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(afterUnfoldCurl.spread, isTrue);
        expect(
          afterUnfoldCurl.spreadParity,
          1,
          reason: 'Actual compact non-fold cover -> vertically folding spread on even page 2 must use parity 1',
        );
        expect(afterUnfoldCurl.controller.page, 1);
        expect(
          _visibleParagraphs(tester)
              .where((p) => p.side == LeafSide.right)
              .any((p) => p.text.contains(coverPage2Snippet)),
          isTrue,
          reason: 'Cover page 2 must land on the RIGHT leaf on unfold',
        );

        await _unmountAndCleanUpReader(
          tester,
          storage: storage,
          store: store,
          bookId: book.id,
        );
      },
    );
  });

  // --- Opening-chapters-reveals-active-chapter tests ---

  testWidgets('opening chapters reveals the active chapter', (tester) async {
    final storage = _MemStorage();
    final store = LibraryStore(storage: storage);
    addTearDown(store.dispose);

    // Build a multi-chapter book so chapter 21 (index 20) sits far below the
    // initial viewport in the 280×210 rail.  Preceding titles are long enough
    // to genuinely wrap at 13pt in a 280-wide column, producing variable row
    // heights and keeping the target outside the list viewport.
    final segments = <TextSegment>[];
    final wrapTitles = [
      'First Chapter: The Beginning of Our Great Journey and Adventure',
      'Second Chapter: When the Sun Rose Over the Quiet Forest Valley',
      'Third Chapter: The Children Gathered in the Ancient Stone Garden',
      'Fourth Chapter: They Found a Hidden Path Through the Tall Grass',
      'Fifth Chapter: Birds Sang Sweetly Among the Blooming Peach Trees',
      'Sixth Chapter: A Gentle Stream Flowed Beneath the Old Oak Tree',
      'Seventh Chapter: The Little Rabbit Hopped Across the Meadow',
      'Eighth Chapter: Clouds Drifted Slowly Across the Wide Blue Sky',
      'Ninth Chapter: The Garden Bloomed Brightly in the Spring Light',
      'Tenth Chapter: Friends Shared Stories Under the Warm Sunset Glow',
      'Eleventh Chapter: Footsteps Echoed Along the Winding Country Path',
      'Twelfth Chapter: A Gentle Breeze Carried the Scent of Wild Roses',
      'Thirteenth Chapter: The Old Clock Ticked Softly in the Corner',
      'Fourteenth Chapter: Butterflies Danced Among the Lavender Bushes',
      'Fifteenth Chapter: Moonlight Illuminated the Quiet Sleeping Lake',
      'Sixteenth Chapter: The Garden Wall Was Covered in Morning Dew',
      'Seventeenth Chapter: Stars Appeared One by One in the Dark Sky',
      'Eighteenth Chapter: The Children Laughter Filled the Warm Night',
      'Nineteenth Chapter: A Tiny Frog Croaked in the Shallow Pond',
      'Twentieth Chapter: The First Snow Flakes Drifted Gently Down',
      'Section 21',
      'Section 22',
      'Section 23',
      'Section 24',
      'Section 25',
    ];
    for (var c = 0; c < 25; c++) {
      segments.add(TextSegment(
        id: 'ch$c',
        title: wrapTitles[c],
        text: 'Para 0. ',
      ));
    }
    final book = StoredBook(
      id: 'opening-chapters-book',
      title: 'Opening Chapters Test',
      author: 'Test Author',
      segments: segments,
      addedAt: DateTime.utc(2026, 12, 7),
    );

    final annotations = AnnotationStore(storage: storage, book: book);
    await tester.runAsync(() async {
      await annotations.load();
      await annotations.flushPendingWrites();
    });

    // Chapter 21 is active (index 20).
    const activeChapterIndex = 20;
    final activeSegmentId = segments[activeChapterIndex].id;
    final activeAudioLocation = ValueNotifier<({
      String segmentId,
      int wordIndex,
    })?>(
      (segmentId: activeSegmentId, wordIndex: 0),
    );
    addTearDown(activeAudioLocation.dispose);

    var pickedIndex = -1;

    // Build the rail at 280×210 — rail is expanded from the start.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: 280,
            height: 210,
            child: ReaderChapterRail(
              book: book,
              annotations: annotations,
              currentSegmentIndex: activeChapterIndex,
              tab: ReaderSidebarTab.chapters,
              expanded: true,
              onTabChange: (_) {},
              onTabAndExpand: (_) {},
              onCollapse: () {},
              onExpand: () {},
              onPickChapter: (int idx) => pickedIndex = idx,
              onJumpToAnnotation: (_) {},
              onSettings: () {},
              expandedWidth: 280,
              showCollapseButton: false,
              activeAudioLocation: activeAudioLocation,
            ),
          ),
        ),
      ),
    );

    // Pump once to let the widget mount and the initial follow post-frame fire.
    await tester.pump();
    // Let the ensureVisible animation (220ms) settle.
    await tester.pumpAndSettle();

    // Find the target row by its unique title text and make it hit-testable.
    final targetFinder = find.text('Section 21').hitTestable();
    expect(targetFinder, findsOneWidget, reason: 'Chapter 21 row should exist');

    final targetRect = tester.getRect(targetFinder);
    final listRect = tester.getRect(find.byType(ListView));

    // Target row center must be inside the list viewport.
    final targetCenter = targetRect.center;
    expect(
      targetCenter.dx >= listRect.left &&
          targetCenter.dx <= listRect.right,
      isTrue,
      reason:
          'Target row center ($targetCenter) must be inside list viewport ($listRect)',
    );
    expect(
      targetCenter.dy >= listRect.top && targetCenter.dy <= listRect.bottom,
      isTrue,
      reason:
          'Target row center ($targetCenter) must be inside list viewport ($listRect)',
    );

    // Target row must be hit-testable (InkWell inside Material).
    expect(targetFinder, findsOneWidget);

    // Tap the target row and verify it selects chapter 20 (0-indexed).
    await tester.tap(targetFinder);
    await tester.pump();
    expect(pickedIndex, equals(20));

    await tester.runAsync(() async {
      await annotations.flushPendingWrites();
      await storage.cleanUpAsync();
    });
  });

  // --- Subsequent active row follow in Chapters, Notes, and Bookmarks rail ---

  group('ReaderChapterRail subsequent active row follow', () {
    void expectHitTestableInListViewport(
      WidgetTester tester,
      Finder finder, {
      required String label,
    }) {
      final hitTestable = finder.hitTestable();
      expect(
        hitTestable,
        findsOneWidget,
        reason: '$label must be mounted and hit-testable inside the list viewport',
      );
      final targetRect = tester.getRect(hitTestable);
      final listRect = tester.getRect(find.byType(ListView));
      final center = targetRect.center;
      expect(
        center.dx >= listRect.left && center.dx <= listRect.right,
        isTrue,
        reason: '$label center ($center) must be horizontally inside $listRect',
      );
      expect(
        center.dy >= listRect.top && center.dy <= listRect.bottom,
        isTrue,
        reason: '$label center ($center) must be vertically inside $listRect',
      );
    }

    StoredBook makeWrappedChaptersBook({String id = 'rail-follow-chapters'}) {
      final segments = <TextSegment>[];
      for (var c = 0; c < 30; c++) {
        final title = c < 22
            ? 'Chapter ${c + 1}: The Long Winding Forest Road Through the Ancient Garden Valley'
            : 'Section ${c + 1}';
        segments.add(
          TextSegment(
            id: 'ch$c',
            title: title,
            text: 'Paragraph zero for chapter ${c + 1}.',
          ),
        );
      }
      return StoredBook(
        id: id,
        title: 'Rail Follow Chapters',
        author: 'Test Author',
        segments: segments,
        addedAt: DateTime.utc(2026, 12, 7),
      );
    }

    StoredBook makeMultiParagraphBook({
      required String id,
      int paragraphCount = 30,
    }) {
      final paras = <String>[
        for (var p = 0; p < paragraphCount; p++)
          'PARA${p.toString().padLeft(2, '0')} Every afternoon the children walked '
              'along the sunlit garden wall beneath the blossoms.',
      ];
      return StoredBook(
        id: id,
        title: 'Rail Follow Annotations',
        author: 'Test Author',
        segments: [
          TextSegment(
            id: 'ch0',
            title: 'Chapter 1: The Garden',
            text: paras.join('\n\n'),
          ),
        ],
        addedAt: DateTime.utc(2026, 12, 7),
      );
    }

    testWidgets(
      'Chapters rail reveals distant subsequent chapter, then reverses direction on the same live rail',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final book = makeWrappedChaptersBook();
        final annotations = AnnotationStore(storage: storage, book: book);
        await tester.runAsync(() async {
          await annotations.load();
          await annotations.flushPendingWrites();
        });

        final activeSegment = ValueNotifier<int>(0);
        addTearDown(activeSegment.dispose);
        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          null,
        );
        addTearDown(activeAudio.dispose);
        var pickedIndex = -1;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: SizedBox(
                width: 280,
                height: 260,
                child: ValueListenableBuilder<int>(
                  valueListenable: activeSegment,
                  builder: (_, segIdx, _) => ReaderChapterRail(
                    book: book,
                    annotations: annotations,
                    currentSegmentIndex: segIdx,
                    tab: ReaderSidebarTab.chapters,
                    expanded: true,
                    onTabChange: (_) {},
                    onTabAndExpand: (_) {},
                    onCollapse: () {},
                    onExpand: () {},
                    onPickChapter: (idx) => pickedIndex = idx,
                    onJumpToAnnotation: (_) {},
                    onSettings: () {},
                    expandedWidth: 280,
                    showCollapseButton: false,
                    activeAudioLocation: activeAudio,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expectHitTestableInListViewport(
          tester,
          find.text(book.segments[0].title!),
          label: 'Initial chapter 1',
        );

        // Move active chapter far down past many wrapped rows (no user scroll).
        activeSegment.value = 24;
        await tester.pumpAndSettle();

        expectHitTestableInListViewport(
          tester,
          find.text('Section 25'),
          label: 'Subsequent distant chapter 25',
        );
        await tester.tap(find.text('Section 25').hitTestable());
        await tester.pump();
        expect(pickedIndex, equals(24));

        // Reverse direction via activeAudioLocation to a distant earlier row,
        // replacing an in-flight intermediate target mid-search.
        activeAudio.value = (segmentId: 'ch14', wordIndex: 0);
        await tester.pump();
        activeAudio.value = (segmentId: 'ch1', wordIndex: 0);
        await tester.pumpAndSettle();

        expectHitTestableInListViewport(
          tester,
          find.text(book.segments[1].title!),
          label: 'Reversed active chapter 2',
        );
        await tester.tap(find.text(book.segments[1].title!).hitTestable());
        await tester.pump();
        expect(pickedIndex, equals(1));

        await tester.runAsync(annotations.flushPendingWrites);
      },
    );

    testWidgets(
      'Notes rail reveals distant wrapped note on audio change and handles stale reverse target',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final book = makeMultiParagraphBook(
          id: 'rail-follow-notes',
          paragraphCount: 28,
        );
        final paragraphs = splitSegmentParagraphsWithOffsets(
          book.segments.first.text,
        );
        final annotations = AnnotationStore(storage: storage, book: book);

        // Create 28 wrapped notes. List sorts newest-first, so note-27 is at
        // index 0 and note-03 is near the bottom (index 24) behind 24 tall
        // multi-line quote+note rows.
        await tester.runAsync(() async {
          await annotations.load();
          for (var i = 0; i < 28; i++) {
            final tag = i.toString().padLeft(2, '0');
            await annotations.add(
              Annotation(
                id: 'note-$tag',
                segmentId: 'ch0',
                paragraphIndex: i,
                kind: AnnotationKind.note,
                quote:
                    'NOTE-$tag Long wrapped quotation from paragraph $i describing '
                    'the quiet orchard blossoms swaying in the warm spring wind.',
                note:
                    'Extended commentary for note $tag explaining why this passage '
                    'anchors the narrative turn in the chapter.',
                createdAt: DateTime.utc(2026, 12, 7, 0, i),
              ),
            );
          }
          await annotations.flushPendingWrites();
        });

        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          (segmentId: 'ch0', wordIndex: paragraphs[27].startWordIndex),
        );
        addTearDown(activeAudio.dispose);
        Annotation? jumped;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: SizedBox(
                width: 280,
                height: 280,
                child: ReaderChapterRail(
                  book: book,
                  annotations: annotations,
                  currentSegmentIndex: 0,
                  tab: ReaderSidebarTab.notes,
                  expanded: true,
                  onTabChange: (_) {},
                  onTabAndExpand: (_) {},
                  onCollapse: () {},
                  onExpand: () {},
                  onPickChapter: (_) {},
                  onJumpToAnnotation: (a) => jumped = a,
                  onSettings: () {},
                  expandedWidth: 280,
                  showCollapseButton: false,
                  activeAudioLocation: activeAudio,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expectHitTestableInListViewport(
          tester,
          find.byKey(const ValueKey<String>('sidebar-annotation-active-note-27')),
          label: 'Initial top note-27',
        );

        // Advance audio to paragraph 3 (note-03 sits at sorted index 24).
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[3].startWordIndex,
        );
        await tester.pumpAndSettle();

        final deepNoteFinder = find.byKey(
          const ValueKey<String>('sidebar-annotation-active-note-03'),
        );
        expectHitTestableInListViewport(
          tester,
          deepNoteFinder,
          label: 'Distant wrapped note-03',
        );
        await tester.tap(deepNoteFinder.hitTestable());
        await tester.pump();
        expect(jumped?.id, equals('note-03'));

        // Trigger a target mid-list, pump one frame, then supersede it with a
        // target in the opposite direction near the top (note-25, index 2).
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[14].startWordIndex,
        );
        await tester.pump();
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[25].startWordIndex,
        );
        await tester.pumpAndSettle();

        final reversedNoteFinder = find.byKey(
          const ValueKey<String>('sidebar-annotation-active-note-25'),
        );
        expectHitTestableInListViewport(
          tester,
          reversedNoteFinder,
          label: 'Reversed wrapped note-25',
        );
        await tester.tap(reversedNoteFinder.hitTestable());
        await tester.pump();
        expect(jumped?.id, equals('note-25'));

        await tester.runAsync(annotations.flushPendingWrites);
      },
    );

    testWidgets(
      'Bookmarks rail reveals distant wrapped bookmark and recovers from overshoot on compact rows',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final book = makeMultiParagraphBook(
          id: 'rail-follow-bookmarks',
          paragraphCount: 30,
        );
        final paragraphs = splitSegmentParagraphsWithOffsets(
          book.segments.first.text,
        );
        final annotations = AnnotationStore(storage: storage, book: book);

        // Mix compact rows (shorter than 72px estimate -> tests overshoot
        // recovery) and tall wrapped bookmark rows (taller than 72px -> tests
        // undershoot recovery).
        await tester.runAsync(() async {
          await annotations.load();
          for (var i = 0; i < 30; i++) {
            final tag = i.toString().padLeft(2, '0');
            final isWrapped = i >= 12;
            await annotations.add(
              Annotation(
                id: 'bm-$tag',
                segmentId: 'ch0',
                paragraphIndex: i,
                kind: AnnotationKind.bookmark,
                quote: isWrapped
                    ? 'BM-$tag Extended bookmarked passage spanning three lines '
                        'in the narrow rail column so estimated offsets miss.'
                    : 'BM-$tag Short',
                createdAt: DateTime.utc(2026, 12, 7, 0, i),
              ),
            );
          }
          await annotations.flushPendingWrites();
        });

        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          (segmentId: 'ch0', wordIndex: paragraphs[29].startWordIndex),
        );
        addTearDown(activeAudio.dispose);
        Annotation? jumped;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: SizedBox(
                width: 280,
                height: 260,
                child: ReaderChapterRail(
                  book: book,
                  annotations: annotations,
                  currentSegmentIndex: 0,
                  tab: ReaderSidebarTab.bookmarks,
                  expanded: true,
                  onTabChange: (_) {},
                  onTabAndExpand: (_) {},
                  onCollapse: () {},
                  onExpand: () {},
                  onPickChapter: (_) {},
                  onJumpToAnnotation: (a) => jumped = a,
                  onSettings: () {},
                  expandedWidth: 280,
                  showCollapseButton: false,
                  activeAudioLocation: activeAudio,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expectHitTestableInListViewport(
          tester,
          find.byKey(const ValueKey<String>('sidebar-annotation-active-bm-29')),
          label: 'Initial top bookmark bm-29',
        );

        // Move audio down to bm-04 (sorted index 25, past 18 wrapped rows + 7 compact rows).
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[4].startWordIndex,
        );
        await tester.pumpAndSettle();

        final deepBmFinder = find.byKey(
          const ValueKey<String>('sidebar-annotation-active-bm-04'),
        );
        expectHitTestableInListViewport(
          tester,
          deepBmFinder,
          label: 'Distant bookmark bm-04',
        );
        await tester.tap(deepBmFinder.hitTestable());
        await tester.pump();
        expect(jumped?.id, equals('bm-04'));

        // Move audio back up to bm-27 (sorted index 2).
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[27].startWordIndex,
        );
        await tester.pumpAndSettle();

        final reversedBmFinder = find.byKey(
          const ValueKey<String>('sidebar-annotation-active-bm-27'),
        );
        expectHitTestableInListViewport(
          tester,
          reversedBmFinder,
          label: 'Reversed wrapped bookmark bm-27',
        );
        await tester.tap(reversedBmFinder.hitTestable());
        await tester.pump();
        expect(jumped?.id, equals('bm-27'));

        await tester.runAsync(annotations.flushPendingWrites);
      },
    );

    testWidgets(
      'Rail protects manual drag and recovers when list ordering shifts active note',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final book = makeMultiParagraphBook(
          id: 'rail-follow-drag-order',
          paragraphCount: 30,
        );
        final paragraphs = splitSegmentParagraphsWithOffsets(
          book.segments.first.text,
        );
        final annotations = AnnotationStore(storage: storage, book: book);

        await tester.runAsync(() async {
          await annotations.load();
          for (var i = 0; i < 20; i++) {
            final tag = i.toString().padLeft(2, '0');
            await annotations.add(
              Annotation(
                id: 'drag-note-$tag',
                segmentId: 'ch0',
                paragraphIndex: i,
                kind: AnnotationKind.note,
                quote:
                    'DRAG-$tag Long wrapped quotation from paragraph $i with '
                    'extra text so rows wrap cleanly in the rail viewport.',
                note: 'Manual drag protection note $tag commentary line.',
                createdAt: DateTime.utc(2026, 12, 7, 0, i),
              ),
            );
          }
          await annotations.flushPendingWrites();
        });

        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          (segmentId: 'ch0', wordIndex: paragraphs[19].startWordIndex),
        );
        addTearDown(activeAudio.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: SizedBox(
                width: 280,
                height: 260,
                child: ReaderChapterRail(
                  book: book,
                  annotations: annotations,
                  currentSegmentIndex: 0,
                  tab: ReaderSidebarTab.notes,
                  expanded: true,
                  onTabChange: (_) {},
                  onTabAndExpand: (_) {},
                  onCollapse: () {},
                  onExpand: () {},
                  onPickChapter: (_) {},
                  onJumpToAnnotation: (_) {},
                  onSettings: () {},
                  expandedWidth: 280,
                  showCollapseButton: false,
                  activeAudioLocation: activeAudio,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start a manual drag and keep the finger down while audio jumps far away.
        final listRect = tester.getRect(find.byType(ListView));
        final drag = await tester.startGesture(
          Offset(listRect.center.dx, listRect.bottom - 12),
        );
        await drag.moveBy(const Offset(0, -24));
        await tester.pump();
        await drag.moveBy(const Offset(0, -80));
        await tester.pump();

        final offsetDuringDrag =
            tester.widget<ListView>(find.byType(ListView)).controller!.offset;
        expect(offsetDuringDrag, greaterThan(50.0));

        // Active target changes to a distant row during the drag -> must NOT jump.
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[1].startWordIndex,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        final offsetAfterAudioChange =
            tester.widget<ListView>(find.byType(ListView)).controller!.offset;
        expect(
          offsetAfterAudioChange,
          closeTo(offsetDuringDrag, 1.0),
          reason: 'Auto-follow must not override an active manual drag',
        );

        await drag.up();
        await tester.pumpAndSettle();

        // After the drag settles, a new active target resumes following.
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[18].startWordIndex,
        );
        await tester.pumpAndSettle();
        expectHitTestableInListViewport(
          tester,
          find.byKey(
            const ValueKey<String>('sidebar-annotation-active-drag-note-18'),
          ),
          label: 'Post-drag active note drag-note-18',
        );

        // Insert 10 newer notes so drag-note-18 shifts from index 1 down to
        // index 11 (far below the 260px viewport). The rail must re-reveal it
        // cleanly at its new list position.
        await tester.runAsync(() async {
          for (var i = 20; i < 30; i++) {
            await annotations.add(
              Annotation(
                id: 'newer-note-$i',
                segmentId: 'ch0',
                paragraphIndex: i,
                kind: AnnotationKind.note,
                quote:
                    'NEW-$i Newly added wrapped note pushing earlier notes far '
                    'down the sorted annotation list.',
                note: 'Extra commentary line for newer note $i.',
                createdAt: DateTime.utc(2026, 12, 7, 1, i),
              ),
            );
          }
          await annotations.flushPendingWrites();
        });
        await tester.pumpAndSettle();

        expectHitTestableInListViewport(
          tester,
          find.byKey(
            const ValueKey<String>('sidebar-annotation-active-drag-note-18'),
          ),
          label: 'Reordered active note drag-note-18',
        );

        await tester.runAsync(annotations.flushPendingWrites);
      },
    );

    Future<(StoredBook, AnnotationStore, List<SegmentParagraph>)>
    makeCompactNotesFixture(
      WidgetTester tester,
      _MemStorage storage, {
      required String id,
      int count = 24,
      String? quote,
    }) async {
      final book = StoredBook(
        id: id,
        title: 'Rail Follow Notes',
        author: 'Test Author',
        segments: [
          TextSegment(
            id: 'ch0',
            title: 'Chapter 1',
            text: List.generate(
              count,
              (i) => 'Paragraph number $i.',
            ).join('\n\n'),
          ),
        ],
        addedAt: DateTime.utc(2026, 12, 7),
      );
      final paragraphs = splitSegmentParagraphsWithOffsets(
        book.segments.single.text,
      );
      final annotations = AnnotationStore(storage: storage, book: book);
      await tester.runAsync(() async {
        await annotations.load();
        for (var i = 0; i < count; i++) {
          final tag = i.toString().padLeft(2, '0');
          await annotations.add(
            Annotation(
              id: 'note-$tag',
              segmentId: 'ch0',
              paragraphIndex: i,
              kind: AnnotationKind.note,
              quote: quote ?? 'Short quote $i',
              note: 'Note $i',
              createdAt: DateTime.utc(2026, 12, 7, 0, i),
            ),
          );
        }
        await annotations.flushPendingWrites();
      });
      return (book, annotations, paragraphs);
    }

    testWidgets(
      'Notes rail recovers follow after switching to empty Bookmarks mid-fling',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final (book, annotations, paragraphs) = await makeCompactNotesFixture(
          tester,
          storage,
          id: 'rail-follow-fling-empty-tab',
        );
        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          (segmentId: 'ch0', wordIndex: paragraphs[23].startWordIndex),
        );
        final tab = ValueNotifier<ReaderSidebarTab>(ReaderSidebarTab.notes);
        addTearDown(activeAudio.dispose);
        addTearDown(tab.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: SizedBox(
                width: 220,
                height: 250,
                child: ValueListenableBuilder<ReaderSidebarTab>(
                  valueListenable: tab,
                  builder: (_, selectedTab, _) => ReaderChapterRail(
                    book: book,
                    annotations: annotations,
                    currentSegmentIndex: 0,
                    tab: selectedTab,
                    expanded: true,
                    onTabChange: (next) => tab.value = next,
                    onTabAndExpand: (_) {},
                    onCollapse: () {},
                    onExpand: () {},
                    onPickChapter: (_) {},
                    onJumpToAnnotation: (_) {},
                    onSettings: () {},
                    expandedWidth: 220,
                    showCollapseButton: false,
                    activeAudioLocation: activeAudio,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final list = find.byType(ListView);
        await tester.fling(list, const Offset(0, -100), 1200);
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.widget<ListView>(list).controller!.position.isScrollingNotifier.value,
          isTrue,
        );

        await tester.tap(find.text('Bookmarks'));
        await tester.pumpAndSettle();
        expect(list, findsNothing);

        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[1].startWordIndex,
        );
        await tester.tap(find.text('Notes'));
        await tester.pumpAndSettle();
        expectHitTestableInListViewport(
          tester,
          find.byKey(const ValueKey<String>('sidebar-annotation-active-note-01')),
          label: 'Active note-01 after returning from empty Bookmarks',
        );

        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[3].startWordIndex,
        );
        await tester.pumpAndSettle();
        expectHitTestableInListViewport(
          tester,
          find.byKey(const ValueKey<String>('sidebar-annotation-active-note-03')),
          label: 'Subsequent active note-03 after returning from empty Bookmarks',
        );
      },
    );

    testWidgets(
      'Clearing active audio target cancels rail reveal animation without disrupting user fling or emitting build notifications',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final (book, annotations, paragraphs) = await makeCompactNotesFixture(
          tester,
          storage,
          id: 'rail-follow-clear-target',
          count: 15,
        );
        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          (segmentId: 'ch0', wordIndex: paragraphs[14].startWordIndex),
        );
        final attachAudio = ValueNotifier<bool>(true);
        addTearDown(activeAudio.dispose);
        addTearDown(attachAudio.dispose);

        var buildPhaseScrollNotifications = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: NotificationListener<ScrollNotification>(
                onNotification: (_) {
                  if (WidgetsBinding.instance.schedulerPhase.name ==
                      'persistentCallbacks') {
                    buildPhaseScrollNotifications++;
                  }
                  return false;
                },
                child: SizedBox(
                  width: 220,
                  height: 250,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: attachAudio,
                    builder: (_, enabled, _) => ReaderChapterRail(
                      book: book,
                      annotations: annotations,
                      currentSegmentIndex: 0,
                      tab: ReaderSidebarTab.notes,
                      expanded: true,
                      onTabChange: (_) {},
                      onTabAndExpand: (_) {},
                      onCollapse: () {},
                      onExpand: () {},
                      onPickChapter: (_) {},
                      onJumpToAnnotation: (_) {},
                      onSettings: () {},
                      expandedWidth: 220,
                      showCollapseButton: false,
                      activeAudioLocation: enabled ? activeAudio : null,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        double offset() =>
            tester.widget<ListView>(find.byType(ListView)).controller!.offset;

        // 1. Clearing audio value mid-ensureVisible stops the rail animation.
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[11].startWordIndex,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final offsetWhenCleared = offset();
        expect(offsetWhenCleared, greaterThan(5.0));

        activeAudio.value = null;
        await tester.pumpAndSettle();
        expect(
          offset(),
          closeTo(offsetWhenCleared, 1.0),
          reason: 'Rail reveal must stop at its current offset when target clears',
        );
        expect(buildPhaseScrollNotifications, 0);

        // 2. Detaching activeAudioLocation during build stops rail reveal
        //    without emitting synchronous scroll notifications during build.
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[14].startWordIndex,
        );
        await tester.pumpAndSettle();
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[11].startWordIndex,
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 40));
        final offsetWhenDetached = offset();
        expect(offsetWhenDetached, greaterThan(5.0));

        attachAudio.value = false;
        await tester.pump();
        final offsetAfterBuildDetach = offset();
        await tester.pumpAndSettle();
        expect(
          offset(),
          closeTo(offsetAfterBuildDetach, 1.0),
          reason: 'Widget-driven target clear must halt in-flight rail reveal',
        );
        expect(buildPhaseScrollNotifications, 0);

        // 3. Clearing target during an active user fling preserves the fling.
        attachAudio.value = true;
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[14].startWordIndex,
        );
        await tester.pumpAndSettle();

        final list = find.byType(ListView);
        await tester.fling(list, const Offset(0, -100), 1200);
        await tester.pump(const Duration(milliseconds: 16));
        final offsetDuringFling = offset();
        expect(
          tester.widget<ListView>(list).controller!.position.isScrollingNotifier.value,
          isTrue,
        );
        activeAudio.value = null;
        await tester.pumpAndSettle();
        expect(
          offset() - offsetDuringFling,
          greaterThan(10.0),
          reason: 'Clearing audio target must preserve an active user fling',
        );
        expect(buildPhaseScrollNotifications, 0);
      },
    );

    testWidgets(
      'Shrinking rail viewport re-reveals hidden settled target while preserving manual-scroll suppression',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final (book, annotations, paragraphs) = await makeCompactNotesFixture(
          tester,
          storage,
          id: 'rail-follow-resize',
        );
        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          (segmentId: 'ch0', wordIndex: paragraphs[11].startWordIndex),
        );
        addTearDown(activeAudio.dispose);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.binding.setSurfaceSize(const Size(600, 600));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: SizedBox(
                width: 220,
                height: 600,
                child: ReaderChapterRail(
                  book: book,
                  annotations: annotations,
                  currentSegmentIndex: 0,
                  tab: ReaderSidebarTab.notes,
                  expanded: true,
                  onTabChange: (_) {},
                  onTabAndExpand: (_) {},
                  onCollapse: () {},
                  onExpand: () {},
                  onPickChapter: (_) {},
                  onJumpToAnnotation: (_) {},
                  onSettings: () {},
                  expandedWidth: 220,
                  showCollapseButton: false,
                  activeAudioLocation: activeAudio,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final target = find.byKey(
          const ValueKey<String>('sidebar-annotation-active-note-11'),
        );
        expectHitTestableInListViewport(
          tester,
          target,
          label: 'Settled note-11 at height 600',
        );

        // Shrink viewport 600 -> 280 so settled note-11 falls below the fold,
        // then send a same-target audio tick.
        await tester.binding.setSurfaceSize(const Size(600, 280));
        await tester.pumpAndSettle();
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[11].startWordIndex + 1,
        );
        await tester.pumpAndSettle();
        expectHitTestableInListViewport(
          tester,
          target,
          label: 'Re-revealed note-11 after shrinking rail to height 280',
        );

        // Manual scroll away from note-11 must stay suppressed across resize.
        await tester.binding.setSurfaceSize(const Size(600, 600));
        await tester.pumpAndSettle();
        final list = find.byType(ListView);
        await tester.drag(list, const Offset(0, 400));
        await tester.pumpAndSettle();
        final suppressedOffset =
            tester.widget<ListView>(list).controller!.offset;

        await tester.binding.setSurfaceSize(const Size(600, 280));
        await tester.pumpAndSettle();
        expect(
          tester.widget<ListView>(list).controller!.offset,
          closeTo(suppressedOffset, 1.0),
          reason: 'Viewport resize must preserve manual-scroll suppression',
        );

        // A target that stays visible after shrinking must not jump/animate.
        await tester.binding.setSurfaceSize(const Size(600, 600));
        await tester.pumpAndSettle();
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[23].startWordIndex,
        );
        await tester.pumpAndSettle();
        final visibleTopOffset =
            tester.widget<ListView>(list).controller!.offset;

        await tester.binding.setSurfaceSize(const Size(600, 280));
        await tester.pumpAndSettle();
        expectHitTestableInListViewport(
          tester,
          find.byKey(const ValueKey<String>('sidebar-annotation-active-note-23')),
          label: 'Already-visible top note-23 after shrink',
        );
        expect(
          tester.widget<ListView>(list).controller!.offset,
          closeTo(visibleTopOffset, 1.0),
          reason: 'Resize must not scroll when tracked target stays visible',
        );

        // Gradual 0.5px height shrink from 600 -> 280 without any extra audio
        // tick must still re-reveal a settled row once it crosses out of view.
        await tester.binding.setSurfaceSize(const Size(600, 600));
        await tester.pumpAndSettle();
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[11].startWordIndex,
        );
        await tester.pumpAndSettle();
        expectHitTestableInListViewport(
          tester,
          target,
          label: 'Settled note-11 at height 600 before incremental shrink',
        );
        for (var h = 599.5; h >= 280.0; h -= 0.5) {
          await tester.binding.setSurfaceSize(Size(600, h));
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expectHitTestableInListViewport(
          tester,
          target,
          label: 'Re-revealed note-11 after 0.5px incremental shrink to 280',
        );
      },
    );

    testWidgets(
      'Switching between Notes and Bookmarks preserves in-flight annotation transfer state and result',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final (book, annotations, _) = await makeCompactNotesFixture(
          tester,
          storage,
          id: 'rail-pane-transfer-state',
        );
        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          null,
        );
        final tab = ValueNotifier<ReaderSidebarTab>(ReaderSidebarTab.notes);
        addTearDown(activeAudio.dispose);
        addTearDown(tab.dispose);

        final importCompleter = Completer<String?>();
        var importCalls = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: SizedBox(
                width: 480,
                height: 600,
                child: ValueListenableBuilder<ReaderSidebarTab>(
                  valueListenable: tab,
                  builder: (_, selectedTab, _) => ReaderChapterRail(
                    book: book,
                    annotations: annotations,
                    currentSegmentIndex: 0,
                    tab: selectedTab,
                    expanded: true,
                    onTabChange: (next) => tab.value = next,
                    onTabAndExpand: (_) {},
                    onCollapse: () {},
                    onExpand: () {},
                    onPickChapter: (_) {},
                    onJumpToAnnotation: (_) {},
                    onSettings: () {},
                    onImportAnnotations: () {
                      importCalls++;
                      return importCompleter.future;
                    },
                    expandedWidth: 480,
                    showCollapseButton: false,
                    activeAudioLocation: activeAudio,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final importButton = find.byKey(
          const ValueKey<String>('sidebar_annotations_import_button'),
        );
        await tester.tap(importButton);
        await tester.pumpAndSettle();
        expect(importCalls, 1);
        expect(tester.widget<OutlinedButton>(importButton).onPressed, isNull);

        await tester.tap(find.text('Bookmarks'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<OutlinedButton>(importButton).onPressed,
          isNull,
          reason:
              'In-flight import must keep Import disabled after switching to Bookmarks',
        );

        importCompleter.complete('Imported 2 notes');
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const ValueKey<String>('sidebar_annotations_import_result'),
          ),
          findsOneWidget,
        );
        expect(find.text('Imported 2 notes'), findsOneWidget);
        expect(
          tester.widget<OutlinedButton>(importButton).onPressed,
          isNotNull,
        );

        await tester.tap(find.text('Notes'));
        await tester.pumpAndSettle();
        expect(find.text('Imported 2 notes'), findsOneWidget);
      },
    );

    testWidgets(
      'Narrowing rail width at constant height re-reveals wrapped settled target while respecting visibility and suppression',
      (tester) async {
        final storage = _MemStorage();
        addTearDown(() => tester.runAsync(storage.cleanUpAsync));
        final (book, annotations, paragraphs) = await makeCompactNotesFixture(
          tester,
          storage,
          id: 'rail-follow-width-wrap',
          quote: 'Morning light shines on the hills above the water.',
        );
        final activeAudio = ValueNotifier<({String segmentId, int wordIndex})?>(
          (segmentId: 'ch0', wordIndex: paragraphs[19].startWordIndex),
        );
        final railWidth = ValueNotifier<double>(675);
        addTearDown(activeAudio.dispose);
        addTearDown(railWidth.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: Scaffold(
              body: ValueListenableBuilder<double>(
                valueListenable: railWidth,
                builder: (_, width, _) => SizedBox(
                  width: width,
                  height: 250,
                  child: ReaderChapterRail(
                    book: book,
                    annotations: annotations,
                    currentSegmentIndex: 0,
                    tab: ReaderSidebarTab.notes,
                    expanded: true,
                    onTabChange: (_) {},
                    onTabAndExpand: (_) {},
                    onCollapse: () {},
                    onExpand: () {},
                    onPickChapter: (_) {},
                    onJumpToAnnotation: (_) {},
                    onSettings: () {},
                    expandedWidth: width,
                    showCollapseButton: false,
                    activeAudioLocation: activeAudio,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final list = find.byType(ListView);
        final target = find.byKey(
          const ValueKey<String>('sidebar-annotation-active-note-19'),
        );
        final controller = tester.widget<ListView>(list).controller!;
        final wideViewport = tester.getRect(list);
        final wideRow = tester.getRect(target);
        expect(wideViewport.contains(wideRow.center), isTrue);

        // Narrow rail width at constant viewport height with no extra audio tick.
        railWidth.value = 480;
        await tester.pumpAndSettle();

        final narrowViewport = tester.getRect(list);
        final narrowRow = tester.getRect(target);
        expect(tester.widget<ListView>(list).controller, same(controller));
        expect(narrowViewport.height, wideViewport.height);
        expect(narrowRow.height, greaterThan(wideRow.height));
        expect(
          narrowRow.top,
          greaterThanOrEqualTo(narrowViewport.top - 0.5),
        );
        expect(
          narrowRow.bottom,
          lessThanOrEqualTo(narrowViewport.bottom + 0.5),
        );

        // When the active row remains fully visible across width changes, do
        // not animate or scroll.
        railWidth.value = 675;
        await tester.pumpAndSettle();
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[23].startWordIndex,
        );
        await tester.pumpAndSettle();
        final topTarget = find.byKey(
          const ValueKey<String>('sidebar-annotation-active-note-23'),
        );
        expectHitTestableInListViewport(
          tester,
          topTarget,
          label: 'Top note-23 visible at width 675',
        );
        final offsetBeforeNarrow = controller.offset;

        railWidth.value = 480;
        await tester.pump();
        expect(
          controller.position.isScrollingNotifier.value,
          isFalse,
          reason:
              'Width change must not start a scroll animation when active row stays fully visible',
        );
        await tester.pumpAndSettle();
        expect(controller.offset, closeTo(offsetBeforeNarrow, 0.5));
        expectHitTestableInListViewport(
          tester,
          topTarget,
          label: 'Top note-23 still visible at width 480',
        );

        // Manual-scroll suppression must also survive width-only narrowing.
        railWidth.value = 675;
        await tester.pumpAndSettle();
        activeAudio.value = (
          segmentId: 'ch0',
          wordIndex: paragraphs[19].startWordIndex,
        );
        await tester.pumpAndSettle();
        await tester.drag(list, const Offset(0, -400));
        await tester.pumpAndSettle();
        final suppressedOffset = controller.offset;

        railWidth.value = 480;
        await tester.pumpAndSettle();
        expect(
          controller.offset,
          closeTo(suppressedOffset, 1.0),
          reason: 'Width resize must preserve manual-scroll suppression',
        );
      },
    );
  });
}
