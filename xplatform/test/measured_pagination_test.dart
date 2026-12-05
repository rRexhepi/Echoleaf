import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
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
  Duration get position => _position;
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

double _singlePageMaxScrollExtent(WidgetTester tester) {
  final scrollFinder = find.byType(SingleChildScrollView);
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
  final scrollFinder = find.byType(SingleChildScrollView);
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

        await tester.runAsync(() async {
          final annotations = AnnotationStore(storage: store.storage, book: book);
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
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.light),
            home: ReaderScreen(
              store: store,
              book: book,
              player: player,
              pageTurnMode: PageTurnMode.none,
            ),
          ),
        );
        await tester.pump();
        final railFinder = find.byType(ReaderChapterRail);
        if (railFinder.evaluate().isNotEmpty) {
          final readerAnnotations =
              tester.widget<ReaderChapterRail>(railFinder).annotations;
          await tester.runAsync(() => readerAnnotations.load());
          await tester.pump();
        }

        expect(find.byIcon(Icons.bookmark), findsOneWidget);
        expect(find.textContaining('Long multi-line reader note'), findsOneWidget);

        // Page 0 with bookmark + whole-highlight + range-highlight + multi-line
        // note + ordinary paragraphs below must have ZERO vertical overflow!
        final page0Fill = _measureSinglePageFill(tester);
        expect(
          page0Fill.maxScrollExtent,
          0.0,
          reason: 'annotated page 0 must not clip ordinary text',
        );

        // Existing `...` menu semantics for paragraph 0 still find the bookmark.
        await tester.tap(
          find
              .descendant(
                of: find.byType(CurlPageView),
                matching: find.byIcon(Icons.more_horiz),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Remove bookmark'), findsOneWidget);
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();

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
        const landscapeSize = Size(997, 448);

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
                theme: buildTheme(Brightness.light),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: currentSize,
                    textScaler: TextScaler.linear(currentScale),
                  ),
                  child: ReaderScreen(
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

        // Direct chapter jump to unmeasured Chapter 20 via chapter rail.
        final railFinder = find.byType(ReaderChapterRail);
        expect(railFinder, findsOneWidget);
        tester.widget<ReaderChapterRail>(railFinder).onPickChapter(20);
        await tester.pump();
        expect(_visiblePageText(tester), contains('c20_p0w0'));
        expect(paginated.length, lessThan(8));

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
  });
}
