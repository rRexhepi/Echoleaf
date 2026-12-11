import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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

import 'reader_test_support.dart';

class _FakePlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = true;
  bool _playing = false;
  Duration _position = const Duration(seconds: 12);
  final Duration _duration = const Duration(minutes: 15);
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

  void setPlaying(bool v) {
    _playing = v;
    notifyListeners();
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

  bool _disposed = false;
  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _posController.close();
    super.dispose();
  }
}

class _TempStorage extends LibraryStorage {
  final Directory _dir = Directory.systemTemp.createTempSync(
    'echoleaf_brief22_',
  );
  final Map<String, StoredBook> _books = {};

  void seed(StoredBook book) => _books[book.id] = book;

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
  Future<void> save(StoredBook book) async {
    _books[book.id] = book;
  }

  @override
  Future<void> delete(String id) async {
    _books.remove(id);
  }

  void cleanUp() {
    if (_dir.existsSync()) _dir.deleteSync(recursive: true);
  }
}

final _proseWords =
    '''
Every afternoon as they were coming from school the children used to go and
play in the garden with soft green grass and twelve peach trees that broke out
into delicate blossoms of pink and pearl in spring and bore rich fruit in the
autumn while the birds sat on the branches and sang so sweetly that everyone
stopped to listen together under the quiet sky.
'''
        .trim()
        .split(RegExp(r'\s+'));

StoredBook _makeBook({
  String id = 'brief22-book',
  String title = 'The Selfish Giant',
  bool withAudio = true,
  int? wordIndex,
  int pageInChapter = 0,
  int paragraphs = 34,
  int wordsPerParagraph = 55,
  int? markerWordIndex,
}) {
  final ch1 = List.generate(paragraphs, (p) {
    return List.generate(wordsPerParagraph, (w) {
      final idx = p * wordsPerParagraph + w;
      if (markerWordIndex != null && idx == markerWordIndex) {
        return 'anchorMarker$idx';
      }
      final word = _proseWords[idx % _proseWords.length];
      return w == wordsPerParagraph - 1 ? '$word.' : word;
    }).join(' ');
  }).join('\n\n');

  final ch2 = List.generate(10, (p) {
    return List.generate(
      40,
      (w) => 'chap2p${p}w$w${w == 39 ? '.' : ''}',
    ).join(' ');
  }).join('\n\n');

  return StoredBook(
    id: id,
    title: title,
    author: 'Oscar Wilde',
    audioPath: withAudio ? '/virtual/$id/audio.m4b' : null,
    currentWordIndex: wordIndex,
    currentPageInChapter: pageInChapter,
    segments: [
      TextSegment(id: 'ch1', title: 'Chapter 1', text: ch1),
      TextSegment(id: 'ch2', title: 'Chapter 2', text: ch2),
    ],
    addedAt: DateTime.utc(2026, 12, 6),
  );
}

List<Rect> _laidOutTextLineRectsInside(WidgetTester tester, Finder scope) {
  final rects = <Rect>[];
  final selectables = find.descendant(
    of: scope,
    matching: find.byType(SelectableText),
  );
  for (final element in selectables.evaluate()) {
    final renderEditable = _findDescendantRenderEditable(element.renderObject);
    if (renderEditable != null && renderEditable.attached) {
      final plain = renderEditable.plainText;
      if (plain.isNotEmpty) {
        final boxes = renderEditable.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: plain.length),
        );
        final origin = renderEditable.localToGlobal(Offset.zero);
        for (final box in boxes) {
          final r = box.toRect().shift(origin);
          if (r.width > 0 && r.height > 0) {
            rects.add(r);
          }
        }
        continue;
      }
    }
    final box = element.renderObject as RenderBox?;
    if (box != null && box.attached && box.hasSize) {
      rects.add(box.localToGlobal(Offset.zero) & box.size);
    }
  }
  return rects;
}

RenderEditable? _findDescendantRenderEditable(RenderObject? root) {
  if (root == null) return null;
  if (root is RenderEditable) return root;
  RenderEditable? found;
  root.visitChildren((child) {
    found ??= _findDescendantRenderEditable(child);
  });
  return found;
}

String _firstVisibleWord(WidgetTester tester) {
  final texts = tester
      .widgetList<SelectableText>(find.byType(SelectableText))
      .map((w) => w.textSpan!.toPlainText().trim())
      .where((t) => t.isNotEmpty)
      .toList();
  expect(texts, isNotEmpty);
  return texts.first.split(RegExp(r'\s+')).first;
}

String _allVisibleText(WidgetTester tester) => tester
    .widgetList<SelectableText>(find.byType(SelectableText))
    .map((w) => w.textSpan!.toPlainText())
    .join('\n');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(loadReaderTestFonts);

  tearDown(() {
    activeReaderSettings.value = const ReaderSettings();
  });

  const viewports = <String, ({Size size, TargetPlatform platform, bool spread})>{
    'phone': (
      size: Size(412, 915),
      platform: TargetPlatform.android,
      spread: false,
    ),
    'tablet': (
      size: Size(1024, 768),
      platform: TargetPlatform.android,
      spread: true,
    ),
    'desktop': (
      size: Size(1280, 800),
      platform: TargetPlatform.linux,
      spread: true,
    ),
    'wide-desktop': (
      size: Size(1920, 1080),
      platform: TargetPlatform.linux,
      spread: true,
    ),
  };

  for (final vp in viewports.entries) {
    for (final theme in const [ReaderTheme.paper, ReaderTheme.dark]) {
      for (final scale in const [1.0, 2.0]) {
        testWidgets(
          '${vp.key} ${theme.name} textScale=$scale: no laid-out text line intersects the floating audio control',
          (tester) async {
            final storage = _TempStorage();
            final book = _makeBook(withAudio: true);
            storage.seed(book);
            final store = LibraryStore(storage: storage);
            await store.load();
            final player = _FakePlayer()..setPlaying(true);
            addTearDown(() async {
              await player.dispose();
              store.dispose();
              storage.cleanUp();
            });

            tester.view.physicalSize = vp.value.size;
            tester.view.devicePixelRatio = 1.0;
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);

            activeReaderSettings.value = ReaderSettings(theme: theme);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(
                  Brightness.light,
                ).copyWith(platform: vp.value.platform),
                builder: (context, child) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: TextScaler.linear(scale)),
                  child: child!,
                ),
                home: ReaderScreen(
                  // Written for the immersive start before brief 40 C1.
                  openImmersive: true,
                  store: store,
                  book: book,
                  player: player,
                  pageTurnMode: PageTurnMode.none,
                ),
              ),
            );
            await tester.pumpAndSettle();

            final curlFinder = find.byType(CurlPageView);
            expect(curlFinder, findsOneWidget);
            if (scale == 1.0) {
              expect(
                tester.widget<CurlPageView>(curlFinder).spread,
                vp.value.spread,
              );
            }
            final isSpread = tester.widget<CurlPageView>(curlFinder).spread;

            final pillFinder = find.byKey(
              const ValueKey<String>('reader-floating-audio-pill'),
            );
            expect(pillFinder, findsOneWidget);
            final controlRect = tester.getRect(pillFinder);
            expect(controlRect.height, greaterThanOrEqualTo(scale > 1.0 ? 70 : 50));

            final footerFinder = find.textContaining('min left in chapter');
            expect(footerFinder, findsOneWidget);
            final footerRect = tester.getRect(footerFinder);
            expect(
              controlRect.bottom,
              lessThanOrEqualTo(footerRect.top),
              reason: 'floating control must sit above the progress footer',
            );

            final lineRects = _laidOutTextLineRectsInside(tester, curlFinder);
            expect(lineRects, isNotEmpty);
            for (final lineRect in lineRects) {
              expect(
                lineRect.overlaps(controlRect),
                isFalse,
                reason:
                    'line $lineRect intersected floating control $controlRect '
                    'at ${vp.key} ${theme.name} scale=$scale',
              );
              expect(
                lineRect.bottom,
                lessThanOrEqualTo(controlRect.top),
                reason:
                    'line bottom ${lineRect.bottom} fell below floating '
                    'control top ${controlRect.top} at ${vp.key} '
                    '${theme.name} scale=$scale',
              );
            }

            // On two-page spreads, verify BOTH left and right columns are
            // populated and stop cleanly above the floating strip.
            if (isSpread) {
              final midX = vp.value.size.width / 2.0;
              expect(
                lineRects.any((r) => r.right <= midX),
                isTrue,
                reason: 'left spread column must have laid-out lines',
              );
              expect(
                lineRects.any((r) => r.left >= midX),
                isTrue,
                reason: 'right spread column must have laid-out lines',
              );
            }

            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
          },
        );
      }
    }
  }

  testWidgets(
    'a book without audio keeps full page height down to the 46 px progress footer',
    (tester) async {
      final storage = _TempStorage();
      final noAudio = _makeBook(id: 'no-audio', withAudio: false);
      final withAudio = _makeBook(id: 'with-audio', withAudio: true);
      storage
        ..seed(noAudio)
        ..seed(withAudio);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer()..setPlaying(true);
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        storage.cleanUp();
      });

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // Open book WITH audio first to capture the floating control top edge.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            key: const ValueKey('with-audio'),
            store: store,
            book: withAudio,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final withAudioPages = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .pageCount;
      final pillTop = tester
          .getRect(
            find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
          )
          .top;
      final withAudioLines = _laidOutTextLineRectsInside(
        tester,
        find.byType(CurlPageView),
      );
      final withAudioMaxBottom = withAudioLines
          .map((r) => r.bottom)
          .reduce((a, b) => a > b ? a : b);
      expect(withAudioMaxBottom, lessThanOrEqualTo(pillTop));

      // Open identical book WITHOUT audio.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            key: const ValueKey('no-audio'),
            store: store,
            book: noAudio,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
        findsNothing,
      );
      final noAudioPages = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .pageCount;
      final noAudioLines = _laidOutTextLineRectsInside(
        tester,
        find.byType(CurlPageView),
      );
      final noAudioMaxBottom = noAudioLines
          .map((r) => r.bottom)
          .reduce((a, b) => a > b ? a : b);

      // No-audio keeps the full 46 px footer height and fits more lines per
      // page, extending into the zone that an attached-audio book reserves.
      final curlBottom = tester.getRect(find.byType(CurlPageView)).bottom;
      expect(915.0 - curlBottom, closeTo(46.0, 0.5));
      expect(noAudioMaxBottom, greaterThan(pillTop));
      expect(noAudioPages, lessThan(withAudioPages));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'starting, pausing from pill, resuming, and externally pausing playback never reflows page or first word',
    (tester) async {
      final storage = _TempStorage();
      final book = _makeBook(withAudio: true);
      storage.seed(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer(); // Starts paused -> pill hidden.
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        storage.cleanUp();
      });

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final shell0 = tester.widget<ReaderShell>(find.byType(ReaderShell));
      final pages0 = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .pageCount;
      final firstWord0 = _firstVisibleWord(tester);
      final text0 = _allVisibleText(tester);
      final lines0 = _laidOutTextLineRectsInside(
        tester,
        find.byType(CurlPageView),
      );

      // Start playback -> pill mounts without rebuilding ReaderShell or reflowing.
      player.setPlaying(true);
      await tester.pump();
      expect(
        identical(tester.widget<ReaderShell>(find.byType(ReaderShell)), shell0),
        isTrue,
      );
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).pageCount,
        pages0,
      );
      expect(_firstVisibleWord(tester), firstWord0);
      expect(_allVisibleText(tester), text0);
      final pillRect = tester.getRect(
        find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
      );
      for (final line in lines0) {
        expect(line.bottom, lessThanOrEqualTo(pillRect.top));
      }

      // Pause from the pill -> stays identical.
      await tester.tap(find.bySemanticsLabel('Pause'));
      await tester.pump();
      expect(_firstVisibleWord(tester), firstWord0);
      expect(_allVisibleText(tester), text0);

      // Resume from the pill -> stays identical.
      await tester.tap(find.bySemanticsLabel('Play'));
      await tester.pump();
      expect(_firstVisibleWord(tester), firstWord0);
      expect(_allVisibleText(tester), text0);

      // External pause hides the pill -> stays identical.
      player.setPlaying(false);
      await tester.pump();
      expect(
        find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
        findsNothing,
      );
      expect(_firstVisibleWord(tester), firstWord0);
      expect(_allVisibleText(tester), text0);
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).pageCount,
        pages0,
      );

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final scale in const [1.0, 2.0]) {
    testWidgets(
      'hidden-chrome switch-to-audio bar shares the reserved strip with zero reflow on switch (textScale=$scale)',
      (tester) async {
        final storage = _TempStorage();
        final audioFileA = File('${storage._dir.path}/book-a.m4b')
          ..writeAsBytesSync(const [0, 1, 2, 3]);
        final audioFileB = File('${storage._dir.path}/book-b.m4b')
          ..writeAsBytesSync(const [4, 5, 6, 7]);
        final bookA = _makeBook(
          id: 'book-a',
          title: '“Book A” 日本語 📖',
          withAudio: true,
        ).copyWith(audioPath: audioFileA.path);
        final bookB = _makeBook(
          id: 'book-b',
          title: 'Book B',
          withAudio: true,
        ).copyWith(audioPath: audioFileB.path);
        storage
          ..seed(bookA)
          ..seed(bookB);
        final store = LibraryStore(storage: storage);
        await store.load();
        final player = _FakePlayer();
        final coordinator = AudioCoordinator(player: player, store: store);
        final loadedA = await coordinator.switchToBook(bookA, autoPlay: true);
        expect(loadedA, isTrue);
        addTearDown(() async {
          await coordinator.unload();
          await player.dispose();
          store.dispose();
          storage.cleanUp();
        });

        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: bookB,
              audioCoordinator: coordinator,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Immersive chrome: no header, no full audioBar; switch bar is inside
        // the floating strip above the progress footer.
        expect(find.byType(ReaderHeader), findsNothing);
        expect(find.byType(ReaderAudioBar), findsNothing);
        final switchFinder = find.byKey(
          const ValueKey<String>('reader-floating-switch-bar'),
        );
        expect(switchFinder, findsOneWidget);
        expect(find.text('Play this audiobook'), findsOneWidget);

        final switchRect = tester.getRect(switchFinder);
        final pagesBefore = tester
            .widget<CurlPageView>(find.byType(CurlPageView))
            .pageCount;
        final firstWordBefore = _firstVisibleWord(tester);
        final textBefore = _allVisibleText(tester);
        final linesBefore = _laidOutTextLineRectsInside(
          tester,
          find.byType(CurlPageView),
        );
        for (final line in linesBefore) {
          expect(line.overlaps(switchRect), isFalse);
          expect(line.bottom, lessThanOrEqualTo(switchRect.top));
        }

        // Switch playback onto Book B -> swaps switch bar for floating pill
        // inside the exact same reserved strip with zero reflow.
        await tester.tap(find.text('Play this audiobook'));
        await tester.pumpAndSettle();

        expect(switchFinder, findsNothing);
        final pillFinder = find.byKey(
          const ValueKey<String>('reader-floating-audio-pill'),
        );
        expect(pillFinder, findsOneWidget);
        final pillRect = tester.getRect(pillFinder);

        expect(
          tester.widget<CurlPageView>(find.byType(CurlPageView)).pageCount,
          pagesBefore,
        );
        expect(_firstVisibleWord(tester), firstWordBefore);
        expect(_allVisibleText(tester), textBefore);

        final linesAfter = _laidOutTextLineRectsInside(
          tester,
          find.byType(CurlPageView),
        );
        for (final line in linesAfter) {
          expect(line.overlaps(pillRect), isFalse);
          expect(line.bottom, lessThanOrEqualTo(pillRect.top));
        }
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await coordinator.unload();
      },
    );
  }

  testWidgets(
    'word anchor survives one-time re-pagination, text scale changes, and full-chrome toggles',
    (tester) async {
      const savedWord = 777;
      final storage = _TempStorage();
      final book = _makeBook(
        withAudio: true,
        wordIndex: savedWord,
        markerWordIndex: savedWord,
      );
      storage.seed(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer()..setPlaying(true);
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        storage.cleanUp();
      });

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scaleNotifier = ValueNotifier<double>(1.0);
      addTearDown(scaleNotifier.dispose);

      await tester.pumpWidget(
        ValueListenableBuilder<double>(
          valueListenable: scaleNotifier,
          builder: (_, scale, _) => MaterialApp(
            theme: buildTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));
      final pagesAt1x = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .pageCount;

      // System text scale 1.0 -> 2.0 re-paginates while preserving the anchor.
      scaleNotifier.value = 2.0;
      await tester.pumpAndSettle();
      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));
      final pagesAt2x = tester
          .widget<CurlPageView>(find.byType(CurlPageView))
          .pageCount;
      expect(pagesAt2x, greaterThan(pagesAt1x));
      final pillAt2x = tester.getRect(
        find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
      );
      for (final line in _laidOutTextLineRectsInside(
        tester,
        find.byType(CurlPageView),
      )) {
        expect(line.bottom, lessThanOrEqualTo(pillAt2x.top));
      }

      // Return to 1.0x -> exact anchor preserved.
      scaleNotifier.value = 1.0;
      await tester.pumpAndSettle();
      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));
      expect(
        tester.widget<CurlPageView>(find.byType(CurlPageView)).pageCount,
        pagesAt1x,
      );

      // Toggle full chrome shown and hidden -> preserves CurlPageView state
      // and keeps the word anchor.
      final curlStateBefore = tester.state(find.byType(CurlPageView));
      final curlRectHidden = tester.getRect(find.byType(CurlPageView));
      await tester.tapAt(
        Offset(curlRectHidden.center.dx, curlRectHidden.top + 8),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderHeader), findsOneWidget);
      expect(find.byType(ReaderAudioBar), findsOneWidget);
      expect(
        identical(curlStateBefore, tester.state(find.byType(CurlPageView))),
        isTrue,
      );
      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));

      final curlRectShown = tester.getRect(find.byType(CurlPageView));
      // The controls do not move the page (brief 40 C1), and the header
      // covers its top, so hide them from lower on the page.
      expect(curlRectShown, curlRectHidden);
      await tester.tapAt(
        Offset(
          curlRectShown.center.dx,
          curlRectShown.top + curlRectShown.height * 0.4,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderHeader), findsNothing);
      expect(
        identical(curlStateBefore, tester.state(find.byType(CurlPageView))),
        isTrue,
      );
      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final scale in const [1.0, 2.0]) {
    testWidgets(
      'scroll mode lets the last paragraph and chapter nav clear the floating control and keeps sentence follow above it (textScale=$scale)',
      (tester) async {
        final storage = _TempStorage();
        final paragraphs = List.generate(18, (p) {
          final words = List.generate(
            9,
            (w) => 'w${p}_$w',
          ).join(' ');
          return 'ParaMarker_$p $words.';
        });
        final ch1Text = paragraphs.join('\n\n');
        final parsed = splitSegmentParagraphsWithOffsets(ch1Text);
        final words = <WordAnchor>[];
        final sentences = <SentenceAnchor>[];
        var t = 0.0;
        for (var i = 0; i < parsed.length; i++) {
          words.add(
            WordAnchor(
              segmentId: 'ch1',
              wordIndex: parsed[i].startWordIndex,
              startSeconds: t,
              endSeconds: t + 1.0,
              confidence: 1.0,
            ),
          );
          sentences.add(
            SentenceAnchor(
              segmentId: 'ch1',
              sentenceIndex: i,
              startSeconds: t,
              endSeconds: t + 8.0,
            ),
          );
          t += 10.0;
        }

        final book = StoredBook(
          id: 'scroll-brief22',
          title: 'Scroll Audio Book',
          author: 'Oscar Wilde',
          audioPath: '/virtual/scroll-brief22/audio.m4b',
          segments: [
            TextSegment(id: 'ch1', title: 'Chapter 1', text: ch1Text),
            const TextSegment(
              id: 'ch2',
              title: 'Chapter 2',
              text: 'Chapter two begins cleanly.',
            ),
          ],
          addedAt: DateTime.utc(2026, 12, 6),
        );
        final alignment = AlignmentMap(
          words: words,
          sentences: sentences,
          createdAt: DateTime.utc(2026, 12, 6),
          modelIdentifier: 'test',
        );
        storage.seed(book);
        final store = LibraryStore(storage: storage);
        await store.load();
        final player = _FakePlayer()..setPlaying(true);
        addTearDown(() async {
          await player.dispose();
          store.dispose();
          storage.cleanUp();
        });

        activeReaderSettings.value = const ReaderSettings(scroll: true);
        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              initialAlignment: alignment,
              readAlongMode: ReadAlongMode.sentence,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final pillFinder = find.byKey(
          const ValueKey<String>('reader-floating-audio-pill'),
        );
        expect(pillFinder, findsOneWidget);
        final pillRect = tester.getRect(pillFinder);

        // Emit narration on a mid-to-late multi-line paragraph so read-along
        // follow positions the entire sentence cleanly above the floating pill.
        const targetPara = 10;
        player.emitNarration(playing: true, seconds: targetPara * 10.0 + 0.5);
        await tester.pumpAndSettle();

        final followedPara = find.textContaining(
          'ParaMarker_$targetPara',
          findRichText: true,
        );
        expect(followedPara, findsOneWidget);
        final followedRect = tester.getRect(followedPara);
        expect(
          followedRect.bottom,
          lessThanOrEqualTo(pillRect.top),
          reason:
              'followed multi-line sentence $followedRect must clear '
              'floating control $pillRect at scale=$scale',
        );

        // Scroll all the way to the end of the chapter.
        final scrollView = find.byType(CustomScrollView);
        final scrollable = tester.state<ScrollableState>(
          find.descendant(of: scrollView, matching: find.byType(Scrollable)).first,
        );
        for (var i = 0; i < 30; i++) {
          final maxExtent = scrollable.position.maxScrollExtent;
          if (maxExtent.isFinite &&
              scrollable.position.pixels >= maxExtent - 1.0 &&
              find.byKey(const ValueKey('scroll-next-chapter')).evaluate().isNotEmpty) {
            break;
          }
          await tester.drag(scrollView, const Offset(0, -600));
          await tester.pumpAndSettle();
        }
        scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
        await tester.pumpAndSettle();

        final lastParaFinder = find.textContaining(
          'ParaMarker_17',
          findRichText: true,
        );
        expect(lastParaFinder, findsOneWidget);
        final lastParaRect = tester.getRect(lastParaFinder);
        expect(
          lastParaRect.bottom,
          lessThanOrEqualTo(pillRect.top),
          reason:
              'last paragraph $lastParaRect must scroll fully above '
              'floating control $pillRect at scale=$scale',
        );

        final nextBtn = find.byKey(const ValueKey('scroll-next-chapter'));
        expect(nextBtn, findsOneWidget);
        expect(
          tester.getRect(nextBtn).bottom,
          lessThanOrEqualTo(pillRect.top),
          reason: 'Next chapter button must also clear the floating control',
        );
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'scroll read-along follow lifts a multi-line sentence whose tail enters the floating control strip',
    (tester) async {
      final storage = _TempStorage();
      final paragraphs = List.generate(14, (p) {
        final words = List.generate(
          24,
          (w) => 'lineword_${p}_$w',
        ).join(' ');
        return 'SentPara_$p $words.';
      });
      final ch1Text = paragraphs.join('\n\n');
      final parsed = splitSegmentParagraphsWithOffsets(ch1Text);
      final words = <WordAnchor>[];
      final sentences = <SentenceAnchor>[];
      var t = 0.0;
      for (var i = 0; i < parsed.length; i++) {
        words.add(
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: parsed[i].startWordIndex,
            startSeconds: t,
            endSeconds: t + 1.0,
            confidence: 1.0,
          ),
        );
        sentences.add(
          SentenceAnchor(
            segmentId: 'ch1',
            sentenceIndex: i,
            startSeconds: t,
            endSeconds: t + 8.0,
          ),
        );
        t += 10.0;
      }
      final book = StoredBook(
        id: 'scroll-sentence-lift',
        title: 'Sentence Lift',
        author: 'Oscar Wilde',
        audioPath: '/virtual/scroll-sentence-lift/audio.m4b',
        segments: [
          TextSegment(id: 'ch1', title: 'Chapter 1', text: ch1Text),
        ],
        addedAt: DateTime.utc(2026, 12, 6),
      );
      final alignment = AlignmentMap(
        words: words,
        sentences: sentences,
        createdAt: DateTime.utc(2026, 12, 6),
        modelIdentifier: 'test',
      );
      storage.seed(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer()..setPlaying(true);
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        storage.cleanUp();
      });

      activeReaderSettings.value = const ReaderSettings(scroll: true);
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            player: player,
            initialAlignment: alignment,
            readAlongMode: ReadAlongMode.sentence,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pillRect = tester.getRect(
        find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
      );

      // Find a mounted paragraph whose bottom currently extends into the
      // floating control strip before follow runs.
      int? bottomParaIdx;
      for (var p = 0; p < paragraphs.length; p++) {
        final f = find.textContaining('SentPara_$p', findRichText: true);
        if (f.evaluate().isEmpty) continue;
        final rect = tester.getRect(f);
        if (rect.top < pillRect.top && rect.bottom > pillRect.top - 16.0) {
          bottomParaIdx = p;
          break;
        }
      }
      expect(
        bottomParaIdx,
        isNotNull,
        reason: 'initial scroll viewport should have a sentence crossing the bottom band',
      );

      player.emitNarration(playing: true, seconds: bottomParaIdx! * 10.0 + 0.5);
      await tester.pumpAndSettle();

      final liftedRect = tester.getRect(
        find.textContaining('SentPara_$bottomParaIdx', findRichText: true),
      );
      expect(
        liftedRect.bottom,
        lessThanOrEqualTo(pillRect.top),
        reason: 'sentence follow must lift $liftedRect above floating control $pillRect',
      );
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'geometry changes never pull a reader away from a manual page during follow suspension',
    (tester) async {
      final storage = _TempStorage();
      // Every word is globally unique so page identity cannot false-match.
      final uniqueText = List.generate(40, (p) {
        return List.generate(55, (w) {
          final idx = p * 55 + w;
          return w == 54 ? 'uniqWord$idx.' : 'uniqWord$idx';
        }).join(' ');
      }).join('\n\n');
      final book = StoredBook(
        id: 'manual-hold-book',
        title: 'Manual Hold',
        author: 'Oscar Wilde',
        audioPath: '/virtual/manual-hold/audio.m4b',
        segments: [
          TextSegment(id: 'ch1', title: 'Chapter 1', text: uniqueText),
        ],
        addedAt: DateTime.utc(2026, 12, 6),
      );
      final alignment = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 0,
            startSeconds: 0.0,
            endSeconds: 2.0,
            confidence: 1.0,
          ),
        ],
        sentences: const [
          SentenceAnchor(
            segmentId: 'ch1',
            sentenceIndex: 0,
            startSeconds: 0.0,
            endSeconds: 20.0,
          ),
        ],
        createdAt: DateTime.utc(2026, 12, 6),
        modelIdentifier: 'test',
      );
      storage.seed(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer()..emitNarration(playing: true, seconds: 0.5);
      final now = DateTime.utc(2026, 12, 6, 12, 0, 0);
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        storage.cleanUp();
      });

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final scaleNotifier = ValueNotifier<double>(1.0);
      addTearDown(scaleNotifier.dispose);

      await tester.pumpWidget(
        ValueListenableBuilder<double>(
          valueListenable: scaleNotifier,
          builder: (_, scale, _) => MaterialApp(
            theme: buildTheme(Brightness.light),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              initialAlignment: alignment,
              readAlongMode: ReadAlongMode.word,
              pageTurnMode: PageTurnMode.none,
              clock: () => now,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final page0Text = _allVisibleText(tester);

      // Manually turn two pages ahead while audio stays on word 0 (suspends follow).
      final curlRect = tester.getRect(find.byType(CurlPageView));
      await tester.tapAt(Offset(curlRect.right - 20, curlRect.center.dy));
      await tester.pumpAndSettle();
      await tester.tapAt(Offset(curlRect.right - 20, curlRect.center.dy));
      await tester.pumpAndSettle();

      final manualFirstWord = _firstVisibleWord(tester);
      final manualText = _allVisibleText(tester);
      expect(manualText, isNot(page0Text));

      // Trigger geometry-only re-pagination (text scale change) during hold:
      // must keep the manual word visible and must NOT snap back to word 0.
      scaleNotifier.value = 1.5;
      await tester.pumpAndSettle();
      expect(_allVisibleText(tester), contains(manualFirstWord));
      expect(_allVisibleText(tester), isNot(page0Text));

      scaleNotifier.value = 1.0;
      await tester.pumpAndSettle();
      expect(_firstVisibleWord(tester), manualFirstWord);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final scale in const [1.0, 2.0]) {
    testWidgets(
      'no-audio book preserves exact 46 px footer height and higher page capacity at textScale=$scale',
      (tester) async {
        final storage = _TempStorage();
        final noAudio = _makeBook(id: 'no-audio-$scale', withAudio: false);
        final withAudio = _makeBook(id: 'with-audio-$scale', withAudio: true);
        storage
          ..seed(noAudio)
          ..seed(withAudio);
        final store = LibraryStore(storage: storage);
        await store.load();
        final player = _FakePlayer()..setPlaying(true);
        addTearDown(() async {
          await player.dispose();
          store.dispose();
          storage.cleanUp();
        });

        tester.view.physicalSize = const Size(412, 915);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        Widget wrap(Widget child) => MaterialApp(
          theme: buildTheme(Brightness.light),
          builder: (context, c) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: c!,
          ),
          home: child,
        );

        await tester.pumpWidget(
          wrap(
            ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              key: ValueKey('no-audio-$scale'),
              store: store,
              book: noAudio,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final noAudioCurlBottom = tester.getRect(find.byType(CurlPageView)).bottom;
        final noAudioPages = tester
            .widget<CurlPageView>(find.byType(CurlPageView))
            .pageCount;
        expect(915.0 - noAudioCurlBottom, closeTo(46.0, 0.5));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(
          wrap(
            ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              key: ValueKey('with-audio-$scale'),
              store: store,
              book: withAudio,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final withAudioPages = tester
            .widget<CurlPageView>(find.byType(CurlPageView))
            .pageCount;
        expect(withAudioPages, greaterThan(noAudioPages));
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final vp in const [
    (name: 'phone-landscape', size: Size(915, 412), platform: TargetPlatform.android),
    (name: 'short-window', size: Size(667, 320), platform: TargetPlatform.linux),
  ]) {
    for (final scale in const [1.0, 2.0]) {
      testWidgets(
        '${vp.name} textScale=$scale keeps floating control accessible with zero text intersection or overflow',
        (tester) async {
          final storage = _TempStorage();
          // Start on a body prose page so normal paginated lines are tested
          // directly alongside the clipped page viewport invariant.
          final book = _makeBook(withAudio: true, wordIndex: 200);
          storage.seed(book);
          final store = LibraryStore(storage: storage);
          await store.load();
          final player = _FakePlayer()..setPlaying(true);
          addTearDown(() async {
            await player.dispose();
            store.dispose();
            storage.cleanUp();
          });

          tester.view.physicalSize = vp.size;
          tester.view.devicePixelRatio = 1.0;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);

          await tester.pumpWidget(
            MaterialApp(
              theme: buildTheme(Brightness.light).copyWith(platform: vp.platform),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(scale)),
                child: child!,
              ),
              home: ReaderScreen(
                // Written for the immersive start before brief 40 C1.
                openImmersive: true,
                store: store,
                book: book,
                player: player,
                pageTurnMode: PageTurnMode.none,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final pillFinder = find.byKey(
            const ValueKey<String>('reader-floating-audio-pill'),
          );
          expect(pillFinder, findsOneWidget);
          final controlRect = tester.getRect(pillFinder);
          final pageScrollRect = tester.getRect(
            find
                .descendant(
                  of: find.byType(CurlPageView),
                  matching: find.byType(SingleChildScrollView),
                )
                .first,
          );
          expect(pageScrollRect.bottom, lessThanOrEqualTo(controlRect.top));
          for (final lineRect in _laidOutTextLineRectsInside(
            tester,
            find.byType(CurlPageView),
          )) {
            expect(lineRect.overlaps(controlRect), isFalse);
            expect(lineRect.bottom, lessThanOrEqualTo(controlRect.top));
          }
          expect(tester.takeException(), isNull);

          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets(
    'spread at scaled text keeps both columns above floating control and preserves word anchor across full-chrome toggle',
    (tester) async {
      const savedWord = 550;
      final storage = _TempStorage();
      final book = _makeBook(
        withAudio: true,
        wordIndex: savedWord,
        markerWordIndex: savedWord,
      );
      storage.seed(book);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer()..setPlaying(true);
      addTearDown(() async {
        await player.dispose();
        store.dispose();
        storage.cleanUp();
      });

      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(
            Brightness.light,
          ).copyWith(platform: TargetPlatform.linux),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(1.5)),
            child: child!,
          ),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: book,
            player: player,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final curlFinder = find.byType(CurlPageView);
      expect(tester.widget<CurlPageView>(curlFinder).spread, isTrue);
      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));

      final controlRect = tester.getRect(
        find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
      );
      final lineRects = _laidOutTextLineRectsInside(tester, curlFinder);
      expect(lineRects.any((r) => r.right <= 960), isTrue);
      expect(lineRects.any((r) => r.left >= 960), isTrue);
      for (final line in lineRects) {
        expect(line.overlaps(controlRect), isFalse);
        expect(line.bottom, lessThanOrEqualTo(controlRect.top));
      }

      // Toggle full chrome shown then hidden: preserves spread anchor.
      final curlRect = tester.getRect(curlFinder);
      await tester.tapAt(Offset(curlRect.center.dx, curlRect.top + 8));
      await tester.pumpAndSettle();
      expect(find.byType(ReaderHeader), findsOneWidget);
      expect(find.byType(ReaderAudioBar), findsOneWidget);
      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));

      final curlRectShown = tester.getRect(curlFinder);
      await tester.tapAt(
        Offset(
          curlRectShown.center.dx,
          curlRectShown.top + curlRectShown.height * 0.4,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ReaderHeader), findsNothing);
      expect(_allVisibleText(tester), contains('anchorMarker$savedWord'));
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'floating switch-to-audio bar announces Play this audiobook once in semantics',
    (tester) async {
      final semantics = tester.ensureSemantics();

      final storage = _TempStorage();
      final audioFileA = File('${storage._dir.path}/sem-a.m4b')
        ..writeAsBytesSync(const [0, 1, 2, 3]);
      final audioFileB = File('${storage._dir.path}/sem-b.m4b')
        ..writeAsBytesSync(const [4, 5, 6, 7]);
      final bookA = _makeBook(
        id: 'sem-a',
        title: 'Alpha Book',
        withAudio: true,
      ).copyWith(audioPath: audioFileA.path);
      final bookB = _makeBook(
        id: 'sem-b',
        title: 'Beta Book',
        withAudio: true,
      ).copyWith(audioPath: audioFileB.path);
      storage
        ..seed(bookA)
        ..seed(bookB);
      final store = LibraryStore(storage: storage);
      await store.load();
      final player = _FakePlayer();
      final coordinator = AudioCoordinator(player: player, store: store);
      await coordinator.switchToBook(bookA, autoPlay: true);
      addTearDown(() async {
        await coordinator.unload();
        await player.dispose();
        store.dispose();
        storage.cleanUp();
      });

      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light),
          home: ReaderScreen(
            // Written for the immersive start before brief 40 C1.
            openImmersive: true,
            store: store,
            book: bookB,
            audioCoordinator: coordinator,
            pageTurnMode: PageTurnMode.none,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final switchSemantics = tester.getSemantics(
        find.bySemanticsLabel('Play this audiobook'),
      );
      expect(switchSemantics.label, 'Play this audiobook');
      expect(switchSemantics.value, '“Alpha Book” is playing');
      expect(switchSemantics.childrenCount, 0);
      expect(
        switchSemantics.getSemanticsData().hasAction(SemanticsAction.tap),
        isTrue,
      );

      // Invoking SemanticsAction.tap switches playback onto Book B cleanly.
      tester.semantics.tap(find.semantics.byLabel('Play this audiobook'));
      await tester.pumpAndSettle();
      expect(coordinator.loadedBookId, 'sem-b');
      expect(find.bySemanticsLabel('Play this audiobook'), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('reader-floating-audio-pill')),
        findsOneWidget,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await coordinator.unload();
      semantics.dispose();
    },
  );
}
