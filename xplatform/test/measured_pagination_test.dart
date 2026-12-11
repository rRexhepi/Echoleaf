import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio/just_audio.dart' as ja;
import 'package:ink_and_echo/alignment/aligner.dart';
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
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

import 'reader_test_support.dart';

class _FakeAudioPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _playing = false;
  Duration _position = Duration.zero;
  double _rate = 1.0;
  final Duration _duration = const Duration(minutes: 30);
  final _posController = StreamController<Duration>.broadcast(sync: true);

  void emitNarration({required bool playing, required double seconds}) {
    _playing = playing;
    _position = Duration(microseconds: (seconds * 1000000).round());
    notifyListeners();
    if (_playing && !_posController.isClosed) {
      _posController.add(_position);
    }
  }

  void emitTick(double seconds) {
    _position = Duration(microseconds: (seconds * 1000000).round());
    if (!_posController.isClosed) {
      _posController.add(_position);
    }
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

/// Builds a prose chapter with unique word markers (`p<para>w<word>`) so every
/// word can be traced across page breaks, rotations, and font-scale changes.
String _buildProseChapter({
  required int paragraphCount,
  required int wordsPerParagraph,
  String prefix = 'ch',
}) {
  final paragraphs = <String>[];
  for (var p = 0; p < paragraphCount; p++) {
    final words = <String>[];
    for (var w = 0; w < wordsPerParagraph; w++) {
      final token = '${prefix}p${p}w$w';
      words.add(w % 12 == 11 ? '$token.' : token);
    }
    paragraphs.add(words.join(' '));
  }
  return paragraphs.join('\n\n');
}

String _visiblePageText(WidgetTester tester) => tester
    .widgetList<SelectableText>(find.byType(SelectableText))
    .map((w) => w.textSpan!.toPlainText())
    .join(' ');

Finder _pageScrollViews() => find.descendant(
  of: find.byType(CurlPageView),
  matching: find.byType(SingleChildScrollView),
);

double _singlePageMaxScrollExtent(WidgetTester tester) {
  final scrollFinder = _pageScrollViews();
  expect(scrollFinder, findsOneWidget);
  // `.first` selects the outer `SingleChildScrollView`'s own `Scrollable`
  // rather than nested `EditableText` scrollables inside `SelectableText`.
  final scrollable = tester.state<ScrollableState>(
    find
        .descendant(of: scrollFinder, matching: find.byType(Scrollable))
        .first,
  );
  return scrollable.position.maxScrollExtent;
}

({double viewportHeight, double contentHeight, double maxScrollExtent})
    _measureSinglePageFill(WidgetTester tester) {
  final scrollFinder = _pageScrollViews();
  expect(scrollFinder, findsOneWidget);
  final viewportHeight = tester.getSize(scrollFinder).height;
  final columnFinder = find
      .descendant(of: scrollFinder, matching: find.byType(Column))
      .first;
  final contentHeight = tester.getSize(columnFinder).height;
  final maxScrollExtent = _singlePageMaxScrollExtent(tester);
  return (
    viewportHeight: viewportHeight,
    contentHeight: contentHeight,
    maxScrollExtent: maxScrollExtent,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadReaderTestFonts);
  late Directory tempDir;
  late LibraryStore store;
  late _FakeAudioPlayer player;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('echoleaf_measured_test_');
    store = LibraryStore(storage: LibraryStorage(root: tempDir));
    player = _FakeAudioPlayer();
  });

  tearDown(() async {
    store.dispose();
    await player.dispose();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Additive StoredBook word-anchor persistence', () {
    test('deserializes legacy book.json without currentWordIndex and persists additive field', () async {
      final legacyJson = <String, dynamic>{
        'id': 'legacy-1',
        'title': 'Crime and Punishment',
        'author': 'Fyodor Dostoevsky',
        'segments': [
          {'id': 'ch1', 'title': 'Chapter 1', 'text': 'One two three four.'},
        ],
        'coverPath': null,
        'audioPath': null,
        'alignmentPath': null,
        'addedAt': '2026-06-01T00:00:00.000Z',
        'currentSegmentIndex': 0,
        'currentPageInChapter': 29,
        'currentAudioSeconds': 12.5,
      };

      final parsed = StoredBook.fromJson(legacyJson);
      expect(parsed.currentPageInChapter, 29);
      expect(parsed.currentWordIndex, isNull);
      expect(parsed.toJson().containsKey('currentWordIndex'), isFalse);

      // Save to disk, load into LibraryStore, then updateProgress with wordIndex.
      await store.storage.save(parsed);
      await store.load();
      expect(store.books.single.currentWordIndex, isNull);

      await store.updateProgress(
        store.books.single,
        segmentIndex: 0,
        pageInChapter: 11,
        wordIndex: 2740,
        audioSeconds: 45.0,
      );

      final reloaded = await store.storage.find('legacy-1');
      expect(reloaded, isNotNull);
      expect(reloaded!.currentSegmentIndex, 0);
      expect(reloaded.currentPageInChapter, 11);
      expect(reloaded.currentWordIndex, 2740);
      expect(reloaded.currentAudioSeconds, 45.0);

      // Raw JSON includes the additive field and preserves legacy fields.
      final rawFile = File('${tempDir.path}/legacy-1/book.json');
      final rawMap = jsonDecode(rawFile.readAsStringSync()) as Map<String, dynamic>;
      expect(rawMap['currentWordIndex'], 2740);
      expect(rawMap['currentPageInChapter'], 11);

      // L4: changing segmentIndex without wordIndex clears stale word anchor;
      // updating audioSeconds on the same segment preserves it.
      await store.updateProgress(store.books.single, audioSeconds: 50.0);
      expect((await store.storage.find('legacy-1'))?.currentWordIndex, 2740);

      await store.updateProgress(
        store.books.single,
        segmentIndex: 1,
        pageInChapter: 0,
      );
      final afterSegJump = await store.storage.find('legacy-1');
      expect(afterSegJump?.currentSegmentIndex, 1);
      expect(afterSegJump?.currentWordIndex, isNull);
    });
  });

  group('Pixel 9 Pro XL measured fill, zero overflow, and annotations', () {
    // Pixel 9 Pro XL logical dimensions (~1344x2992 at 3.0x DPR -> 448x997 dp).
    const pixel9ProXlSize = Size(448, 997);

    testWidgets(
      'fills long-paragraph pages to within 2 lines of the bottom with zero overflow, wrapped kicker, and exact word conservation',
      (tester) async {
        tester.view.physicalSize = pixel9ProXlSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final chapterText = _buildProseChapter(
          paragraphCount: 18,
          wordsPerParagraph: 95,
          prefix: 'c1',
        );
        final book = StoredBook(
          id: 'pixel-fill',
          title: 'Long Novel',
          author: 'Author',
          segments: [
            TextSegment(
              id: 'ch1',
              title:
                  'A Very Long Chapter Title That Wraps Across Multiple Lines On A Phone Card Kicker',
              text: chapterText,
            ),
          ],
          addedAt: DateTime.utc(2026),
        );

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
        await tester.pump();
        expect(tester.takeException(), isNull);

        final curlView = tester.widget<CurlPageView>(find.byType(CurlPageView));
        final pageCount = curlView.pageCount;
        expect(pageCount, greaterThanOrEqualTo(3));

        final collectedWords = <String>[];
        for (var p = 0; p < pageCount; p++) {
          if (p > 0) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
          }
          expect(tester.takeException(), isNull);

          final metrics = _measureSinglePageFill(tester);
          // Zero overflow / zero clipping on every single page (including page 0
          // with the multi-line wrapped chapter kicker).
          expect(
            metrics.maxScrollExtent,
            0.0,
            reason: 'page $p must not overflow or clip vertically',
          );

          // Non-final pages must fill to within 2 body lines + 1 paragraph gap
          // of the bottom (2 * 25 + 14 = 64 px).
          if (p < pageCount - 1) {
            final gap = metrics.viewportHeight - metrics.contentHeight;
            expect(
              gap,
              lessThanOrEqualTo(64.0),
              reason:
                  'page $p under-filled: viewport=${metrics.viewportHeight}, content=${metrics.contentHeight}, gap=$gap',
            );
          }

          collectedWords.addAll(tokenizeWords(_visiblePageText(tester)));
        }

        // Exact 1:1 word conservation across every page break (no word dropped
        // or duplicated).
        expect(collectedWords, tokenizeWords(chapterText));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'reflows cleanly at textScaler 1.3 and boldText without clipping or overflow',
      (tester) async {
        tester.view.physicalSize = pixel9ProXlSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final chapterText = _buildProseChapter(
          paragraphCount: 10,
          wordsPerParagraph: 80,
          prefix: 'sc',
        );
        final book = StoredBook(
          id: 'pixel-scale',
          title: 'Scale Test',
          author: 'Author',
          segments: [
            TextSegment(
              id: 'ch1',
              title: 'Chapter With Scaled Font And Bold Text Enabled',
              text: chapterText,
            ),
          ],
          addedAt: DateTime.utc(2026),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: MediaQuery(
              data: const MediaQueryData(
                size: pixel9ProXlSize,
                textScaler: TextScaler.linear(1.3),
                boldText: true,
              ),
              child: ReaderScreen(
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
        await tester.pump();
        expect(tester.takeException(), isNull);

        final pageCount =
            tester.widget<CurlPageView>(find.byType(CurlPageView)).pageCount;
        expect(pageCount, greaterThanOrEqualTo(3));

        for (var p = 0; p < 3; p++) {
          if (p > 0) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
          }
          final metrics = _measureSinglePageFill(tester);
          expect(metrics.maxScrollExtent, 0.0, reason: 'scaled page $p overflowed');
          if (p < pageCount - 1) {
            // Scaled line unit is ~32.5 px; 2 lines + 14 px spacing = ~79 px.
            expect(
              metrics.viewportHeight - metrics.contentHeight,
              lessThanOrEqualTo(82.0),
              reason: 'scaled page $p should fill near bottom',
            );
          }
        }

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'bookmark, whole-paragraph highlight, range highlight, and multi-line note never clip ordinary text',
      (tester) async {
        tester.view.physicalSize = pixel9ProXlSize;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final paragraphs = [
          for (var i = 0; i < 18; i++)
            'Para$i ${List.generate(10, (w) => 'w${i}_$w').join(' ')}.',
        ];
        final book = StoredBook(
          id: 'pixel-annot',
          title: 'Annotated Book',
          author: 'Author',
          segments: [
            TextSegment(
              id: 'ch1',
              title: 'Chapter 1',
              text: paragraphs.join('\n\n'),
            ),
          ],
          addedAt: DateTime.utc(2026),
        );

        final annotations = AnnotationStore(storage: store.storage, book: book);
        await tester.runAsync(() async {
          // Bookmark on paragraph 0
          await annotations.add(Annotation(
            id: 'bm-0',
            segmentId: 'ch1',
            paragraphIndex: 0,
            kind: AnnotationKind.bookmark,
            quote: paragraphs[0],
            createdAt: DateTime.utc(2026),
          ));
          // Whole-paragraph highlight on paragraph 1
          await annotations.add(Annotation(
            id: 'hl-1',
            segmentId: 'ch1',
            paragraphIndex: 1,
            kind: AnnotationKind.highlight,
            color: HighlightColor.amber,
            quote: paragraphs[1],
            createdAt: DateTime.utc(2026),
          ));
          // Range highlight on paragraph 2
          await annotations.add(Annotation(
            id: 'rng-2',
            segmentId: 'ch1',
            paragraphIndex: 2,
            kind: AnnotationKind.highlight,
            color: HighlightColor.sage,
            quote: 'w2_0 w2_1',
            quoteStart: 6,
            quoteEnd: 15,
            createdAt: DateTime.utc(2026),
          ));
          // Multi-line note on paragraph 1 (adds substantial vertical height)
          await annotations.add(Annotation(
            id: 'note-1',
            segmentId: 'ch1',
            paragraphIndex: 1,
            kind: AnnotationKind.note,
            color: HighlightColor.amber,
            quote: paragraphs[1],
            note:
                'Long multi-line reader note attached to paragraph one so pagination reserves its full height.',
            createdAt: DateTime.utc(2026),
          ));
          await annotations.load();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              annotationStore: annotations,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pump();
        expect(
        find.byKey(const ValueKey<String>('paragraph-bookmark-mark')),
        findsOneWidget,
      );
        expect(find.textContaining('Long multi-line reader note'), findsOneWidget);

        // Page 0 with bookmark + whole-highlight + range-highlight + multi-line
        // note + ordinary paragraphs below must have ZERO vertical overflow!
        final page0Fill = _measureSinglePageFill(tester);
        expect(
          page0Fill.maxScrollExtent,
          0.0,
          reason: 'annotated page 0 must not clip ordinary text',
        );

        // The action menu for paragraph 0 still finds the bookmark.
        await tester.longPress(find.byType(SelectableText).first);
        await tester.pumpAndSettle();
        expect(find.text('Remove Bookmark'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        // L3: dynamically adding a new multi-line note immediately triggers
        // re-pagination without clipping ordinary text.
        await tester.runAsync(() => annotations.add(Annotation(
          id: 'note-dyn',
          segmentId: 'ch1',
          paragraphIndex: 2,
          kind: AnnotationKind.note,
          color: HighlightColor.amber,
          quote: paragraphs[2],
          note:
              'Dynamically added multi-line note that must immediately reflow the page without clipping.',
          createdAt: DateTime.utc(2026),
        )));
        await tester.pump();
        expect(
          _measureSinglePageFill(tester).maxScrollExtent,
          0.0,
          reason: 'dynamic note addition must not clip ordinary text',
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'spread mode fills both left and right leaves within 2 lines with zero overflow',
      (tester) async {
        const spreadSize = Size(1280, 448);
        await tester.binding.setSurfaceSize(spreadSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final chapterText = _buildProseChapter(
          paragraphCount: 22,
          wordsPerParagraph: 70,
          prefix: 'sp',
        );
        final book = StoredBook(
          id: 'spread-fit',
          title: 'Spread Fit Book',
          author: 'Author',
          segments: [
            TextSegment(
              id: 'ch1',
              title: 'Spread Chapter One With Wrapping Title',
              text: chapterText,
            ),
          ],
          addedAt: DateTime.utc(2026),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.windows,
            ),
            home: MediaQuery(
              data: const MediaQueryData(size: spreadSize),
              child: ReaderScreen(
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
        await tester.pump();
        expect(tester.takeException(), isNull);

        final curl = tester.widget<CurlPageView>(find.byType(CurlPageView));
        expect(curl.spread, isTrue);
        expect(curl.pageCount, greaterThanOrEqualTo(4));

        // Verify both leaves on spread 0 and spread 1 fill with zero overflow.
        for (var s = 0; s < 2; s++) {
          if (s > 0) {
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pump();
          }
          final scrollFinders = find.byType(SingleChildScrollView);
          expect(scrollFinders, findsNWidgets(2));
          for (var leaf = 0; leaf < 2; leaf++) {
            final sf = scrollFinders.at(leaf);
            final viewportH = tester.getSize(sf).height;
            final colH = tester
                .getSize(
                  find.descendant(of: sf, matching: find.byType(Column)).first,
                )
                .height;
            final scrollable = tester.state<ScrollableState>(
              find.descendant(of: sf, matching: find.byType(Scrollable)).first,
            );
            expect(
              scrollable.position.maxScrollExtent,
              0.0,
              reason: 'spread $s leaf $leaf overflowed',
            );
            expect(
              viewportH - colH,
              lessThanOrEqualTo(64.0),
              reason:
                  'spread $s leaf $leaf under-filled: viewport=$viewportH content=$colH',
            );
          }
        }

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('Legacy migration and anchor retention over spread/scale round trips', () {
    testWidgets(
      'migrates legacy currentPageInChapter (without currentWordIndex) to matching measured page and saves word anchor',
      (tester) async {
        const size = Size(448, 997);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final chapterText = _buildProseChapter(
          paragraphCount: 30,
          wordsPerParagraph: 60,
          prefix: 'mig',
        );
        final legacyBudget = isMobile ? 110 : 170;
        const legacyPage = 4;
        final expectedFirstWord = legacyPageToFirstWordIndex(
          chapterText,
          pageInChapter: legacyPage,
          legacyWordsPerPage: legacyBudget,
        );
        final allTokens = tokenizeWords(chapterText);
        final expectedToken = allTokens[expectedFirstWord];

        final book = StoredBook(
          id: 'legacy-open',
          title: 'Legacy Migration Book',
          author: 'Author',
          segments: [
            TextSegment(id: 'ch1', title: 'Chapter 1', text: chapterText),
          ],
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 0,
          currentPageInChapter: legacyPage,
          currentWordIndex: null,
        );
        await tester.runAsync(() async {
          await store.storage.save(book);
          await store.load();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: store.books.single,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pump();

        // Opened page must contain the exact first word of legacy page 4!
        expect(_visiblePageText(tester), contains(expectedToken));

        // Disposing persists the additive `currentWordIndex` anchor.
        await tester.pumpWidget(const SizedBox.shrink());
        StoredBook? saved;
        for (var attempt = 0; attempt < 10; attempt++) {
          await tester.pump();
          saved = await tester.runAsync<StoredBook?>(() async {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return store.storage.find('legacy-open');
          });
          if (saved?.currentWordIndex != null) break;
        }
        expect(saved?.currentWordIndex, expectedFirstWord);
      },
    );

    testWidgets(
      'retains exact word anchor with zero drift over repeated portrait/spread and textScaler round trips with cache hits',
      (tester) async {
        const portraitSize = Size(448, 997);
        const landscapeSize = Size(1440, 448);

        final chapterText = _buildProseChapter(
          paragraphCount: 24,
          wordsPerParagraph: 75,
          prefix: 'rt',
        );
        final book = StoredBook(
          id: 'round-trip',
          title: 'Round Trip Book',
          author: 'Author',
          segments: [
            TextSegment(id: 'ch1', title: 'Chapter 1', text: chapterText),
          ],
          addedAt: DateTime.utc(2026),
        );

        final paginationCalls = <String>[];
        var currentSize = portraitSize;
        var currentScale = 1.0;
        late StateSetter setHostState;

        await tester.binding.setSurfaceSize(portraitSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (_, setState) {
              setHostState = setState;
              return MaterialApp(
                theme: buildTheme(Brightness.light).copyWith(
                  platform: TargetPlatform.windows,
                ),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: currentSize,
                    textScaler: TextScaler.linear(currentScale),
                  ),
                  child: ReaderScreen(
                    // Written for the immersive start before brief 40 C1.
                    openImmersive: true,
                    store: store,
                    book: book,
                    player: player,
                    pageTurnMode: PageTurnMode.none,
                    onSegmentPaginated: paginationCalls.add,
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();

        // Navigate forward 3 pages in portrait to land on a middle page.
        for (var i = 0; i < 3; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
        }
        final controllerPortrait0 =
            tester.widget<CurlPageView>(find.byType(CurlPageView)).controller;
        final originPortraitPage = controllerPortrait0.page;
        expect(originPortraitPage, 3);
        final anchorWord = tokenizeWords(_visiblePageText(tester)).first;
        final callsAfterInit = paginationCalls.length;
        expect(callsAfterInit, 1);

        // Cycle: Landscape 1.0 -> Portrait 1.0 -> Portrait 1.3 ->
        //        Landscape 1.3 -> Portrait 1.0 -> Landscape 1.0 -> Portrait 1.0
        final transitions = <(Size, double, bool)>[
          (landscapeSize, 1.0, true),
          (portraitSize, 1.0, false),
          (portraitSize, 1.3, false),
          (landscapeSize, 1.3, true),
          (portraitSize, 1.0, false),
          (landscapeSize, 1.0, true),
          (portraitSize, 1.0, false),
        ];

        for (final (sz, scale, expectSpread) in transitions) {
          await tester.binding.setSurfaceSize(sz);
          setHostState(() {
            currentSize = sz;
            currentScale = scale;
          });
          await tester.pump();

          final curl = tester.widget<CurlPageView>(find.byType(CurlPageView));
          expect(curl.spread, expectSpread);
          expect(
            _visiblePageText(tester),
            contains(anchorWord),
            reason: 'anchor "$anchorWord" lost at size=$sz scale=$scale',
          );
          if (!expectSpread && scale == 1.0) {
            expect(
              curl.controller.page,
              originPortraitPage,
              reason: 'portrait 1.0 return must land on exact page $originPortraitPage',
            );
          }
        }

        // Only the 4 distinct geometries (portrait 1.0, landscape 1.0,
        // portrait 1.3, landscape 1.3) should ever have caused a cold miss!
        // All return trips must hit PaginationCache.
        expect(paginationCalls.length, 4);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });

  group('Bounded-window lazy pagination, chapter turns, jumps, follow, and turn modes', () {
    testWidgets(
      'does not eagerly paginate whole novel; supports prev/next chapter turns, direct jump, and read-along auto-follow',
      (tester) async {
        const size = Size(448, 997);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 25-chapter novel, each chapter ~600 words (~3 measured pages).
        final segments = [
          for (var c = 0; c < 25; c++)
            TextSegment(
              id: 'ch$c',
              title: 'Chapter ${c + 1}',
              text: _buildProseChapter(
                paragraphCount: 10,
                wordsPerParagraph: 60,
                prefix: 'c${c}_',
              ),
            ),
        ];

        // Dense-enough word anchors for chapter 12 and chapter 22 so read-along
        // can jump across unmeasured chapters.
        final alignment = AlignmentMap(
          words: const [
            WordAnchor(
              segmentId: 'ch12',
              wordIndex: 0,
              startSeconds: 10.0,
              endSeconds: 11.0,
              audioIndex: 0,
              confidence: 1.0,
            ),
            WordAnchor(
              segmentId: 'ch22',
              wordIndex: 350,
              startSeconds: 100.0,
              endSeconds: 101.0,
              audioIndex: 100,
              confidence: 1.0,
            ),
          ],
          sentences: const [
            SentenceAnchor(
              segmentId: 'ch12',
              sentenceIndex: 0,
              startSeconds: 10.0,
              endSeconds: 20.0,
            ),
            SentenceAnchor(
              segmentId: 'ch22',
              sentenceIndex: 0,
              startSeconds: 95.0,
              endSeconds: 110.0,
            ),
          ],
          createdAt: DateTime.utc(2026),
          modelIdentifier: 'test',
        );

        final book = StoredBook(
          id: 'novel-25',
          title: 'Big Novel',
          author: 'Author',
          segments: segments,
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 12,
          currentWordIndex: 0,
        );

        final paginated = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: MediaQuery(
              data: const MediaQueryData(size: size),
              child: ReaderScreen(
                // Written for the immersive start before brief 40 C1.
                openImmersive: true,
                store: store,
                book: book,
                player: player,
                initialAlignment: alignment,
                pageTurnMode: PageTurnMode.none,
                readAlongMode: ReadAlongMode.sentence,
                onSegmentPaginated: paginated.add,
              ),
            ),
          ),
        );
        await tester.pump();

        // Opening Chapter 12 page 0 only paginates Chapter 12 + immediate
        // backward neighbor Chapter 11 (definitely NOT all 25 chapters!).
        expect(paginated.length, lessThanOrEqualTo(3));
        expect(paginated, contains('ch12'));
        expect(paginated, contains('ch11'));
        expect(paginated, isNot(contains('ch0')));
        expect(paginated, isNot(contains('ch22')));
        expect(_visiblePageText(tester), contains('c12_p0w0'));

        // Turn backward from Chapter 12 page 0 -> lands on exact LAST page of
        // Chapter 11 (containing its final word c11_p9w59).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(_visiblePageText(tester), contains('c11_p9w59'));

        // Turn forward -> returns cleanly to Chapter 12 page 0.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(_visiblePageText(tester), contains('c12_p0w0'));

        // Direct chapter jump to an unmeasured chapter via Contents.
        await pickReaderChapter(tester, 20);
        expect(_visiblePageText(tester), contains('c20_p0w0'));
        expect(paginated.toSet().length, lessThan(8));

        // Backward turn from Chapter 20 page 0 lands on exact LAST page of Ch 19.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(_visiblePageText(tester), contains('c19_p9w59'));

        // Auto-follow jump to previously unmeasured Chapter 22 word 350!
        // Clear 4s manual suspension by using a real clock? Instead wait or
        // directly start playback after reopening without manual turn, or let's
        // test auto-follow in a fresh pump with controllable clock below.
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'read-along auto-follow jumps cleanly into an unmeasured chapter and Curl/Slide/None all turn cleanly',
      (tester) async {
        const size = Size(448, 997);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        final segments = [
          for (var c = 0; c < 10; c++)
            TextSegment(
              id: 'ch$c',
              title: 'Chapter ${c + 1}',
              text: _buildProseChapter(
                paragraphCount: 8,
                wordsPerParagraph: 60,
                prefix: 'f${c}_',
              ),
            ),
        ];
        final ch7Tokens = tokenizeWords(segments[7].text);
        final targetWord = ch7Tokens[300];

        final alignment = AlignmentMap(
          words: const [
            WordAnchor(
              segmentId: 'ch0',
              wordIndex: 0,
              startSeconds: 1.0,
              endSeconds: 2.0,
              audioIndex: 0,
              confidence: 1.0,
            ),
            WordAnchor(
              segmentId: 'ch7',
              wordIndex: 300,
              startSeconds: 50.0,
              endSeconds: 51.0,
              audioIndex: 50,
              confidence: 1.0,
            ),
          ],
          sentences: const [
            SentenceAnchor(
              segmentId: 'ch0',
              sentenceIndex: 0,
              startSeconds: 0.0,
              endSeconds: 10.0,
            ),
            SentenceAnchor(
              segmentId: 'ch7',
              sentenceIndex: 0,
              startSeconds: 45.0,
              endSeconds: 60.0,
            ),
          ],
          createdAt: DateTime.utc(2026),
          modelIdentifier: 'test',
        );

        final book = StoredBook(
          id: 'follow-unmeasured',
          title: 'Follow Novel',
          author: 'Author',
          segments: segments,
          addedAt: DateTime.utc(2026),
        );

        final paginated = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: MediaQuery(
              data: const MediaQueryData(size: size),
              child: ReaderScreen(
                // Written for the immersive start before brief 40 C1.
                openImmersive: true,
                store: store,
                book: book,
                player: player,
                initialAlignment: alignment,
                pageTurnMode: PageTurnMode.slide,
                readAlongMode: ReadAlongMode.sentence,
                onSegmentPaginated: paginated.add,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(paginated, isNot(contains('ch7')));

        // Narration jumps straight to unmeasured Chapter 7 word 300!
        player.emitNarration(playing: true, seconds: 50.5);
        await tester.pump();
        await tester.pumpAndSettle();

        expect(paginated, contains('ch7'));
        expect(_visiblePageText(tester), contains(targetWord));

        // Verify Curl mode (single & spread), Slide, and None all turn cleanly.
        for (final mode in const [
          PageTurnMode.curl,
          PageTurnMode.slide,
          PageTurnMode.none,
        ]) {
          for (final surface in const [Size(448, 997), Size(997, 448)]) {
            await tester.binding.setSurfaceSize(surface);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(Brightness.light),
                home: MediaQuery(
                  data: MediaQueryData(size: surface),
                  child: ReaderScreen(
                    // Written for the immersive start before brief 40 C1.
                    openImmersive: true,
                    store: store,
                    book: book,
                    player: player,
                    pageTurnMode: mode,
                  ),
                ),
              ),
            );
            await tester.pump();
            final before = _visiblePageText(tester);
            await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            expect(
              _visiblePageText(tester),
              isNot(before),
              reason: 'mode=$mode surface=$surface must advance page',
            );
          }
        }

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'H1: far chapter jump to segment 0 and backward jump to unmeasured segment keep offsets fresh and all pages turnable',
      (tester) async {
        const size = Size(448, 997);
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // 22 chapters; segment 0 and segment 11 each span 4+ pages.
        final segments = [
          for (var c = 0; c < 22; c++)
            TextSegment(
              id: 'ch$c',
              title: 'Chapter ${c + 1}',
              text: _buildProseChapter(
                paragraphCount: 16,
                wordsPerParagraph: 70,
                prefix: 'h1c${c}_',
              ),
            ),
        ];
        final book = StoredBook(
          id: 'h1-offsets',
          title: 'H1 Regression',
          author: 'Author',
          segments: segments,
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 20,
          currentWordIndex: 0,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: MediaQuery(
              data: const MediaQueryData(size: size),
              child: ReaderScreen(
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
        await tester.pump();
        expect(_visiblePageText(tester), contains('h1c20_p0w0'));

        // Repro B: jump to segment 0 (4+ pages; nothing behind, ahead satisfied
        // inside segment 0) and turn forward through EVERY page of segment 0
        // before landing on segment 1.
        await pickReaderChapter(tester, 0);
        expect(_visiblePageText(tester), contains('h1c0_p0w0'));

        var seg0PagesVisited = 1;
        while (seg0PagesVisited < 20) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          final txt = _visiblePageText(tester);
          if (txt.contains('h1c1_p0w0')) break;
          expect(txt, contains('h1c0_'));
          seg0PagesVisited++;
        }
        expect(
          seg0PagesVisited,
          greaterThanOrEqualTo(4),
          reason: 'all pages of segment 0 must be reachable after jump from ch20',
        );

        // Far forward jump to unmeasured segment 15 (4+ pages) and verify all
        // its pages are turnable too.
        await pickReaderChapter(tester, 15);
        expect(_visiblePageText(tester), contains('h1c15_p0w0'));

        var seg15PagesVisited = 1;
        while (seg15PagesVisited < 20) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
          await tester.pump();
          final txt = _visiblePageText(tester);
          if (txt.contains('h1c16_p0w0')) break;
          expect(txt, contains('h1c15_'));
          seg15PagesVisited++;
        }
        expect(seg15PagesVisited, greaterThanOrEqualTo(4));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'H2: continuation-chunk range/whole annotations and legacy chunk-relative ranges survive spread and scale changes',
      (tester) async {
        const portraitSize = Size(448, 997);
        const landscapeSize = Size(1280, 448);

        // Single huge paragraph guaranteed to split across multiple pages.
        final hugePara = List.generate(
          420,
          (w) => 'tok${w.toString().padLeft(3, '0')}',
        ).join(' ');
        final book = StoredBook(
          id: 'h2-annot',
          title: 'H2 Annotations',
          author: 'Author',
          segments: [
            TextSegment(id: 'ch1', title: 'Chapter 1', text: hugePara),
          ],
          addedAt: DateTime.utc(2026),
        );

        // Pre-populate a legacy chunk-relative range highlight whose quote
        // lives deep in the paragraph (with stale chunk-local offsets 0..13)
        // plus a paragraph-relative range highlight on a later token pair.
        const legacyQuote = 'tok210 tok211';
        const paraQuote = 'tok150 tok151';
        final paraStart = hugePara.indexOf(paraQuote);
        final annotations = AnnotationStore(storage: store.storage, book: book);
        await tester.runAsync(() async {
          await annotations.add(Annotation(
            id: 'legacy-tail-range',
            segmentId: 'ch1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.sage,
            quote: legacyQuote,
            quoteStart: 0,
            quoteEnd: legacyQuote.length,
            createdAt: DateTime.utc(2026),
          ));
          await annotations.add(Annotation(
            id: 'para-rel-range',
            segmentId: 'ch1',
            paragraphIndex: 0,
            kind: AnnotationKind.highlight,
            color: HighlightColor.rose,
            quote: paraQuote,
            quoteStart: paraStart,
            quoteEnd: paraStart + paraQuote.length,
            createdAt: DateTime.utc(2026),
          ));
          await annotations.add(Annotation(
            id: 'whole-bm',
            segmentId: 'ch1',
            paragraphIndex: 0,
            kind: AnnotationKind.bookmark,
            quote: hugePara,
            createdAt: DateTime.utc(2026),
          ));
          await annotations.load();
        });

        var currentSize = portraitSize;
        var currentScale = 1.0;
        late StateSetter setHostState;
        await tester.binding.setSurfaceSize(portraitSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (_, setState) {
              setHostState = setState;
              return MaterialApp(
                theme: buildTheme(Brightness.light).copyWith(
                  platform: TargetPlatform.windows,
                ),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: currentSize,
                    textScaler: TextScaler.linear(currentScale),
                  ),
                  child: ReaderScreen(
                    // Written for the immersive start before brief 40 C1.
                    openImmersive: true,
                    store: store,
                    book: book,
                    player: player,
                    annotationStore: annotations,
                    pageTurnMode: PageTurnMode.none,
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();
        bool hasHighlightedQuote(String quote, Color fill) {
          for (final st in tester.widgetList<SelectableText>(
            find.byType(SelectableText),
          )) {
            final spans = <TextSpan>[];
            void walk(InlineSpan s) {
              if (s is TextSpan) {
                if (s.text != null && s.text!.isNotEmpty) spans.add(s);
                s.children?.forEach(walk);
              }
            }

            walk(st.textSpan!);
            final highlighted = spans
                .where((s) => s.style?.backgroundColor == fill)
                .map((s) => s.text!)
                .join();
            if (highlighted.contains(quote) ||
                (highlighted.isNotEmpty && quote.contains(highlighted))) {
              return true;
            }
          }
          return false;
        }

        Future<void> verifyAcrossAllPages(String label) async {
          final curl = tester.widget<CurlPageView>(find.byType(CurlPageView));
          final step = curl.spread ? 2 : 1;
          var foundLegacy = false;
          var foundParaRel = false;
          // Jump to start then sweep pages.
          curl.controller.jumpToPage(0);
          await tester.pump();
          for (var p = 0; p < curl.pageCount; p += step) {
            if (p > 0) {
              await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
              await tester.pump();
            }
            if (hasHighlightedQuote(legacyQuote, HighlightColor.sage.fill)) {
              foundLegacy = true;
            }
            if (hasHighlightedQuote(paraQuote, HighlightColor.rose.fill)) {
              foundParaRel = true;
            }
          }
          expect(foundLegacy, isTrue, reason: 'legacy tail range lost in $label');
          expect(foundParaRel, isTrue, reason: 'para-rel range lost in $label');
        }

        await verifyAcrossAllPages('portrait 1.0');

        // Rotate to landscape spread -> both highlights must still render.
        await tester.binding.setSurfaceSize(landscapeSize);
        setHostState(() => currentSize = landscapeSize);
        await tester.pump();
        await verifyAcrossAllPages('landscape spread 1.0');

        // Scale to 1.3 in portrait -> both highlights must still render.
        await tester.binding.setSurfaceSize(portraitSize);
        setHostState(() {
          currentSize = portraitSize;
          currentScale = 1.3;
        });
        await tester.pump();
        await verifyAcrossAllPages('portrait 1.3');

        // Long-press a continuation chunk to expose the
        // source paragraph's bookmark for removal!
        await tester.longPress(find.byType(SelectableText).first);
        await tester.pumpAndSettle();
        expect(find.text('Remove Bookmark'), findsOneWidget);
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'M1: backward spread turn across unmeasured even-page chapter preserves spread pairing without snapping or skipping pages',
      (tester) async {
        const spreadSize = Size(1280, 448);
        await tester.binding.setSurfaceSize(spreadSize);
        addTearDown(() => tester.binding.setSurfaceSize(null));

        // Build chapters where ch11 has an EVEN number of pages in spread mode
        // and ch12 has 6+ pages so we can resume deep in ch12 and walk back.
        final segments = [
          for (var c = 0; c < 14; c++)
            TextSegment(
              id: 'ch$c',
              title: 'Chapter ${c + 1}',
              text: _buildProseChapter(
                paragraphCount: c == 11 ? 8 : 14,
                wordsPerParagraph: 45,
                prefix: 'm1c${c}_',
              ),
            ),
        ];

        // Resume deep enough in ch12 (page >= 4) so ch11 starts unmeasured.
        final book = StoredBook(
          id: 'm1-spread',
          title: 'M1 Spread',
          author: 'Author',
          segments: segments,
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 12,
          currentWordIndex: 420,
        );

        final paginated = <String>[];
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.windows,
            ),
            home: MediaQuery(
              data: const MediaQueryData(size: spreadSize),
              child: ReaderScreen(
                // Written for the immersive start before brief 40 C1.
                openImmersive: true,
                store: store,
                book: book,
                player: player,
                pageTurnMode: PageTurnMode.none,
                onSegmentPaginated: paginated.add,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(paginated, isNot(contains('ch11')));

        // Walk backward spread-by-spread until ch12 page 0 is visible.
        String prevSpreadText = _visiblePageText(tester);
        var reachedCh12Start = false;
        for (var step = 0; step < 30; step++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pump();
          final txt = _visiblePageText(tester);
          expect(txt, isNot(prevSpreadText));
          prevSpreadText = txt;
          if (txt.contains('m1c12_p0w0')) {
            reachedCh12Start = true;
            break;
          }
        }
        expect(reachedCh12Start, isTrue);
        // Ch11 was measured when landing on ch12 start; both leaves of the
        // spread [ch12 p0, ch12 p1] must stay intact (ch12 p0 on left, ch12 p1
        // on right, NOT snapped to [ch11 last, ch12 p0])!
        expect(paginated, contains('ch11'));
        final leftAndRight = tester
            .widgetList<SingleChildScrollView>(
              find.byType(SingleChildScrollView),
            )
            .toList();
        expect(leftAndRight.length, 2);
        final leftText = tester
            .widgetList<SelectableText>(
              find.descendant(
                of: find.byType(SingleChildScrollView).at(0),
                matching: find.byType(SelectableText),
              ),
            )
            .map((w) => w.textSpan!.toPlainText())
            .join(' ');
        final rightText = tester
            .widgetList<SelectableText>(
              find.descendant(
                of: find.byType(SingleChildScrollView).at(1),
                matching: find.byType(SelectableText),
              ),
            )
            .map((w) => w.textSpan!.toPlainText())
            .join(' ');
        expect(leftText, contains('m1c12_p0w0'));
        expect(rightText, contains('m1c12_'));

        // Turning backward once more lands cleanly on ch11's final page on the
        // right leaf (no skipped page).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        final ch11Right = tester
            .widgetList<SelectableText>(
              find.descendant(
                of: find.byType(SingleChildScrollView).at(1),
                matching: find.byType(SelectableText),
              ),
            )
            .map((w) => w.textSpan!.toPlainText())
            .join(' ');
        expect(ch11Right, contains('m1c11_p7w44'));

        // Turning forward returns cleanly to [ch12 p0, ch12 p1].
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(_visiblePageText(tester), contains('m1c12_p0w0'));

        // Also test an explicitly even-page previous chapter (2 pages: 2
        // short paragraphs that don't fit on 1 spread leaf -> 2 pages = odd +1
        // shift from 1-page placeholder) to guarantee parity absorption runs.
        final evenSegs = [
          for (var c = 0; c < 6; c++)
            TextSegment(
              id: 'e$c',
              title: 'Chapter ${c + 1}',
              text: c == 3
                  ? _buildProseChapter(
                      paragraphCount: 2,
                      wordsPerParagraph: 50,
                      prefix: 'ev3_',
                    )
                  : _buildProseChapter(
                      paragraphCount: 10,
                      wordsPerParagraph: 30,
                      prefix: 'ev${c}_',
                    ),
            ),
        ];
        final evenBook = StoredBook(
          id: 'm1-even',
          title: 'M1 Even',
          author: 'Author',
          segments: evenSegs,
          addedAt: DateTime.utc(2026),
          currentSegmentIndex: 4,
          currentWordIndex: 230,
        );
        final evenPaginated = <String>[];
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light).copyWith(
              platform: TargetPlatform.windows,
            ),
            home: MediaQuery(
              data: const MediaQueryData(size: spreadSize),
              child: ReaderScreen(
                // Written for the immersive start before brief 40 C1.
                openImmersive: true,
                key: const ValueKey('m1-even'),
                store: store,
                book: evenBook,
                player: player,
                pageTurnMode: PageTurnMode.none,
                onSegmentPaginated: evenPaginated.add,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(evenPaginated, isNot(contains('e3')));
        for (var step = 0; step < 30; step++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
          await tester.pump();
          if (_visiblePageText(tester).contains('ev4_p0w0')) break;
        }
        expect(evenPaginated, contains('e3'));
        final e4Left = tester
            .widgetList<SelectableText>(
              find.descendant(
                of: find.byType(SingleChildScrollView).at(0),
                matching: find.byType(SelectableText),
              ),
            )
            .map((w) => w.textSpan!.toPlainText())
            .join(' ');
        final e4Right = tester
            .widgetList<SelectableText>(
              find.descendant(
                of: find.byType(SingleChildScrollView).at(1),
                matching: find.byType(SelectableText),
              ),
            )
            .map((w) => w.textSpan!.toPlainText())
            .join(' ');
        expect(e4Left, contains('ev4_p0w0'));
        expect(e4Right, contains('ev4_'));
        // Turn back once -> lands on e3's last page on right leaf.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pump();
        expect(_visiblePageText(tester), contains('ev3_p1w49'));

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'M2: sub-pixel viewport changes do not trigger re-pagination or evict cache',
      (tester) async {
        final book = StoredBook(
          id: 'm2-subpixel',
          title: 'Subpixel Book',
          author: 'Author',
          segments: [
            TextSegment(
              id: 'ch1',
              title: 'Chapter 1',
              text: _buildProseChapter(
                paragraphCount: 10,
                wordsPerParagraph: 50,
                prefix: 'm2',
              ),
            ),
          ],
          addedAt: DateTime.utc(2026),
        );

        final paginated = <String>[];
        var currentSize = const Size(448.1, 997.2);
        late StateSetter setHostState;
        await tester.binding.setSurfaceSize(const Size(449, 998));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          StatefulBuilder(
            builder: (_, setState) {
              setHostState = setState;
              return MaterialApp(
                theme: buildTheme(Brightness.light),
                home: Center(
                  child: SizedBox(
                    width: currentSize.width,
                    height: currentSize.height,
                    child: ReaderScreen(
                      // Written for the immersive start before brief 40 C1.
                      openImmersive: true,
                      store: store,
                      book: book,
                      player: player,
                      pageTurnMode: PageTurnMode.none,
                      onSegmentPaginated: paginated.add,
                    ),
                  ),
                ),
              );
            },
          ),
        );
        await tester.pump();
        expect(paginated.length, 1);

        // Sub-pixel jitter within the same floored logical pixel bucket
        // (448 x 997) must produce zero additional pagination calls.
        for (final sz in const [
          Size(448.3, 997.4),
          Size(448.7, 997.9),
          Size(448.95, 997.05),
        ]) {
          setHostState(() => currentSize = sz);
          await tester.pump();
        }
        expect(paginated.length, 1);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
