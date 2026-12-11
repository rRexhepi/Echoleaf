import 'dart:async';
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
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/page_turn_mode.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/reader/reader_settings.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

import 'reader_test_support.dart';

const _kAmberUnderline = Color(0xFFA67626);
const _kWordTintLight = Color(0xFFEBD39C);
const _kWordTintDark = Color(0xFF5A4622);

class _FakeAudioPlayer extends ChangeNotifier implements InkAndEchoAudioPlayer {
  bool _ready = true;
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(minutes: 10);
  double _rate = 1.0;
  String? _currentPath;
  Duration? _sleepRemaining;
  bool _hasSleepTimer = false;
  final _readAlongTicks = StreamController<Duration>.broadcast(sync: true);
  int readAlongSubCount = 0;
  int readAlongCancelCount = 0;

  /// When true, `seekSeconds` records [lastRequestedSeekSeconds] without
  /// updating `_position` immediately (simulating trailing libmpv/ExoPlayer
  /// position reporting until the seek lands).
  bool deferSeekPositionUpdate = false;
  double? lastRequestedSeekSeconds;

  int get activeReadAlongSubscriptions =>
      readAlongSubCount - readAlongCancelCount;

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

  void setPlaying(bool value) {
    _playing = value;
    notifyListeners();
  }

  /// Emits a read-along position tick directly on the high-cadence stream
  /// without firing ChangeNotifier (mirrors `createReadAlongPositionStream`).
  void emitReadAlongTick(Duration pos) {
    _position = pos;
    if (!_readAlongTicks.isClosed) {
      _readAlongTicks.add(pos);
    }
  }

  /// Simulates a stale 5 Hz ChangeNotifier position event without emitting on
  /// the high-cadence read-along stream.
  void notifyStaleChangeNotifierPosition(Duration pos) {
    _position = pos;
    notifyListeners();
  }

  /// Emits a seek/position update (mirrors `just_audio`: notifies listeners
  /// and emits on `createPositionStream` when playing).
  void setPosition(Duration pos) {
    _position = pos;
    notifyListeners();
    if (_playing && !_readAlongTicks.isClosed) {
      _readAlongTicks.add(pos);
    }
  }

  @override
  Stream<Duration> createReadAlongPositionStream({
    Duration period = const Duration(milliseconds: 40),
  }) {
    late StreamController<Duration> ctrl;
    StreamSubscription<Duration>? forward;
    ctrl = StreamController<Duration>(
      sync: true,
      onListen: () {
        readAlongSubCount++;
        forward = _readAlongTicks.stream.listen(ctrl.add);
      },
      onCancel: () {
        readAlongCancelCount++;
        return forward?.cancel();
      },
    );
    return ctrl.stream;
  }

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
  Future<void> stop() async {
    _playing = false;
    _ready = false;
    _currentPath = null;
    notifyListeners();
  }

  @override
  Future<void> togglePlay() async {
    _playing = !_playing;
    notifyListeners();
  }

  @override
  Future<void> seekSeconds(double seconds) async {
    lastRequestedSeekSeconds = seconds;
    if (deferSeekPositionUpdate) return;
    setPosition(Duration(microseconds: (seconds * 1000000).round()));
  }

  @override
  Future<void> skip(Duration delta) async {
    final next = _position + delta;
    setPosition(next < Duration.zero ? Duration.zero : next);
  }

  @override
  Future<void> setRate(double rate) async {
    _rate = rate;
    notifyListeners();
  }

  @override
  void setSleepTimer(Duration? duration) {
    _sleepRemaining = duration;
    _hasSleepTimer = duration != null && duration > Duration.zero;
    notifyListeners();
  }

  @override
  Future<void> dispose() async {
    await _readAlongTicks.close();
    super.dispose();
  }
}

class _CountingLibraryStore extends LibraryStore {
  int persistProgressCalls = 0;

  _CountingLibraryStore({required super.storage});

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

/// Builds a dense-anchored [AlignmentMap] where every word in every segment
/// starts at `startOffset + globalWordIndex * secondsPerWord`, with matching
/// [SentenceAnchor]s and `audioWordStarts`.
AlignmentMap _buildAnchoredAlignment(
  List<TextSegment> segments, {
  double startOffset = 1.0,
  double secondsPerWord = 1.0,
}) {
  final words = <WordAnchor>[];
  final sentences = <SentenceAnchor>[];
  final audioStarts = <double>[];
  var audioIdx = 0;

  for (final seg in segments) {
    final segTokens = tokenizeWords(seg.text);
    final segStarts = <double>[];
    for (var w = 0; w < segTokens.length; w++) {
      final start = startOffset + audioIdx * secondsPerWord;
      final end = start + secondsPerWord * 0.85;
      segStarts.add(start);
      audioStarts.add(start);
      words.add(WordAnchor(
        segmentId: seg.id,
        wordIndex: w,
        startSeconds: start,
        endSeconds: end,
        audioIndex: audioIdx,
        confidence: 1.0,
      ));
      audioIdx++;
    }
    final sRanges = sentenceWordRanges(seg.text);
    for (var sIdx = 0; sIdx < sRanges.length; sIdx++) {
      final r = sRanges[sIdx];
      if (r.start >= segStarts.length) continue;
      final lastIdx = (r.end - 1).clamp(r.start, segStarts.length - 1);
      sentences.add(SentenceAnchor(
        segmentId: seg.id,
        sentenceIndex: sIdx,
        startSeconds: segStarts[r.start],
        endSeconds: segStarts[lastIdx] + secondsPerWord * 0.85,
      ));
    }
  }

  return AlignmentMap(
    words: words,
    sentences: sentences,
    audioWordStarts: audioStarts,
    createdAt: DateTime.utc(2026, 12, 4),
    modelIdentifier: 'test-model',
  );
}

List<TextSpan> _leafSpans(SelectableText widget) {
  final root = widget.textSpan!;
  final out = <TextSpan>[];
  void visit(InlineSpan span) {
    if (span is TextSpan) {
      if (span.text != null && span.text!.isNotEmpty) {
        out.add(span);
      }
      if (span.children != null) {
        for (final child in span.children!) {
          visit(child);
        }
      }
    }
  }

  visit(root);
  return out;
}

List<SelectableText> _visibleParagraphTexts(WidgetTester tester) =>
    tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();

/// Returns all mounted [ReadAlongLayerPainter]s paired with their row text.
List<({ReadAlongLayerPainter word, ReadAlongLayerPainter sentence})>
    _paragraphPainters(WidgetTester tester) {
  final out = <({ReadAlongLayerPainter word, ReadAlongLayerPainter sentence})>[];
  for (final cp in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    final bg = cp.painter;
    final fg = cp.foregroundPainter;
    if (bg is ReadAlongLayerPainter && fg is ReadAlongLayerPainter) {
      out.add((word: bg, sentence: fg));
    }
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadReaderTestFonts);
  late Directory tempDir;
  late _CountingLibraryStore store;
  late _FakeAudioPlayer player;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('echoleaf_read_along_test_');
    store = _CountingLibraryStore(storage: LibraryStorage(root: tempDir));
    player = _FakeAudioPlayer();
  });

  tearDown(() async {
    activeReaderSettings.value = const ReaderSettings();
    await player.dispose();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  StoredBook makeBook(
    List<TextSegment> segments, {
    String id = 'book-1',
    String? audioPath,
  }) =>
      StoredBook(
        id: id,
        title: 'Echoleaf Test Book',
        author: 'Test Author',
        segments: segments,
        audioPath: audioPath,
        addedAt: DateTime.utc(2026, 12, 4),
      );

  Widget wrapReader(
    Widget reader, {
    Brightness brightness = Brightness.light,
    Size surfaceSize = const Size(420, 800),
  }) =>
      MaterialApp(
        theme: buildTheme(brightness),
        themeAnimationDuration: Duration.zero,
        home: MediaQuery(
          data: MediaQueryData(size: surfaceSize),
          child: reader,
        ),
      );

  testWidgets('chapter time follows the reading position while paused', (
    tester,
  ) async {
    const segments = [
      TextSegment(id: 'ch1', title: 'Chapter 1', text: 'One two three four.'),
    ];
    final alignment = AlignmentMap(
      words: const [
        WordAnchor(
          segmentId: 'ch1',
          wordIndex: 0,
          startSeconds: 0,
          endSeconds: 1,
          confidence: 1,
        ),
        WordAnchor(
          segmentId: 'ch1',
          wordIndex: 3,
          startSeconds: 599,
          endSeconds: 600,
          confidence: 1,
        ),
      ],
      sentences: const [],
      createdAt: DateTime.utc(2026),
      modelIdentifier: 'test',
    );
    await tester.pumpWidget(wrapReader(ReaderScreen(
      // Written for the immersive start before brief 40 C1.
      openImmersive: true,
      store: store,
      book: makeBook(segments),
      player: player,
      initialAlignment: alignment,
      pageTurnMode: PageTurnMode.none,
    )));
    player.setPosition(const Duration(minutes: 8));
    await tester.pump();
    expect(find.text('10 min left in chapter'), findsOneWidget);
    player.setPlaying(true);
    await tester.pump();
    expect(find.text('2 min left in chapter'), findsOneWidget);
  });

  testWidgets(
      'default readAlongMode is sentence and paints the Paper underline',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'Alpha beta gamma. Delta epsilon zeta.\n\nSecond paragraph here.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    final screen = ReaderScreen(
      // Written for the immersive start before brief 40 C1.
      openImmersive: true,
      store: store,
      book: book,
      player: player,
      initialAlignment: alignment,
      pageTurnMode: PageTurnMode.none,
      wordsPerPageOverride: 100,
    );
    expect(screen.readAlongMode, ReadAlongMode.sentence);

    await tester.pumpWidget(wrapReader(screen));
    await tester.pump();

    // Word 1 ("beta") starts at 2.0s inside sentence 0 ("Alpha beta gamma.").
    player.setPosition(const Duration(milliseconds: 2200));
    await tester.pump();

    final painters = _paragraphPainters(tester);
    expect(painters.length, 2);
    expect(painters[0].sentence.activeHighlightedText, 'Alpha beta gamma.');
    expect(painters[0].sentence.activePaintColor, _kAmberUnderline);
    expect(painters[0].word.activeHighlightedText, isNull);

    // Second paragraph stays unhighlighted.
    expect(painters[1].sentence.activeHighlightedText, isNull);
    expect(painters[1].word.activeHighlightedText, isNull);
  });

  testWidgets(
      'word mode paints Paper and Dark word tints and off mode clears highlight',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'One two three four.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    // Light theme word mode.
    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        pageTurnMode: PageTurnMode.none,
      ),
      brightness: Brightness.light,
    ));
    await tester.pump();

    // Word 2 ("three") starts at 3.0s.
    player.setPosition(const Duration(milliseconds: 3200));
    await tester.pump();

    var p = _paragraphPainters(tester).single;
    expect(p.word.activeHighlightedText, 'three');
    expect(p.word.activePaintColor, _kWordTintLight);
    expect(p.sentence.activeHighlightedText, isNull);

    // Dark theme word mode.
    activeReaderSettings.value = const ReaderSettings(theme: ReaderTheme.dark);
    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        pageTurnMode: PageTurnMode.none,
      ),
      brightness: Brightness.dark,
    ));
    await tester.pump();

    p = _paragraphPainters(tester).single;
    expect(p.word.activeHighlightedText, 'three');
    expect(p.word.activePaintColor, _kWordTintDark);

    // Switch to off -> highlight clears immediately.
    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.off,
        pageTurnMode: PageTurnMode.none,
      ),
      brightness: Brightness.dark,
    ));
    await tester.pump();

    p = _paragraphPainters(tester).single;
    expect(p.word.activeHighlightedText, isNull);
    expect(p.sentence.activeHighlightedText, isNull);
  });

  testWidgets(
      'repeated paragraphs highlight only narrated occurrence and split paragraphs follow across pages',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'Repeat me.\n\nMiddle words.\n\nRepeat me.\n\n'
            'Long start one two. Long tail three four.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 10,
      ),
    ));
    await tester.pump();

    // Seek to second "Repeat me." (word 4 -> 5.0s).
    player.setPosition(const Duration(milliseconds: 5200));
    await tester.pump();

    final painters = _paragraphPainters(tester);
    expect(painters.length, 4);
    expect(painters[0].sentence.activeHighlightedText, isNull);
    expect(painters[2].sentence.activeHighlightedText, 'Repeat me.');

    // Start playback and advance into the continued paragraph's second chunk
    // on page 2 (word 10 "Long" -> 11.0s).
    player.setPlaying(true);
    await tester.pump();
    player.emitReadAlongTick(const Duration(milliseconds: 11200));
    await tester.pump();

    final page2Painters = _paragraphPainters(tester);
    expect(page2Painters.length, 1);
    expect(
      page2Painters.single.sentence.activeHighlightedText,
      'Long tail three four.',
    );
  });

  testWidgets(
      'active text selection in the narrated row survives word and sentence ticks and holds off page follow',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'Alpha beta gamma delta.\n\nEpsilon zeta eta theta.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200)); // word 0
    await tester.pump();

    // Create a real non-collapsed text selection in the active paragraph.
    final selectableBefore = _visibleParagraphTexts(tester).single;
    final editableState =
        tester.state<EditableTextState>(find.byType(EditableText).first);
    const activeSelection = TextSelection(baseOffset: 0, extentOffset: 10);
    editableState.userUpdateTextEditingValue(
      editableState.textEditingValue.copyWith(selection: activeSelection),
      SelectionChangedCause.longPress,
    );
    await tester.pump();
    expect(editableState.textEditingValue.selection, activeSelection);

    // Advance across multiple word ticks in the same row: selection MUST stay
    // intact and SelectableText must never rebuild.
    for (final ms in [2200, 3200, 4200]) {
      player.emitReadAlongTick(Duration(milliseconds: ms));
      await tester.pump();
      expect(editableState.textEditingValue.selection, activeSelection);
      expect(
        identical(_visibleParagraphTexts(tester).single, selectableBefore),
        isTrue,
      );
    }
    expect(_paragraphPainters(tester).single.word.activeHighlightedText, 'delta.');

    // Audio advances onto page 2 while selection is still active: follow MUST
    // hold off so the user's selection is not torn away.
    player.emitReadAlongTick(const Duration(milliseconds: 5200));
    await tester.pump();
    expect(find.textContaining('Alpha beta gamma delta.'), findsOneWidget);
    expect(find.textContaining('Epsilon zeta eta theta.'), findsNothing);

    // Collapse selection -> next audio tick resumes page follow onto page 2.
    editableState.userUpdateTextEditingValue(
      editableState.textEditingValue
          .copyWith(selection: const TextSelection.collapsed(offset: 0)),
      SelectionChangedCause.tap,
    );
    await tester.pump();

    player.emitReadAlongTick(const Duration(milliseconds: 6200));
    await tester.pump();
    expect(find.textContaining('Epsilon zeta eta theta.'), findsOneWidget);
  });

  testWidgets(
      'open paragraph action menu holds off automatic page follow until dismissed',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'One two three four.\n\nFive six seven eight.',
      ),
    ];
    final book = makeBook(segments, audioPath: '/books/book-1/audiobook.m4a');
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // Long-press the paragraph to open its action menu.
    await tester.longPress(find.byType(SelectableText).first);
    await tester.pumpAndSettle();
    expect(find.text('Play from Here'), findsOneWidget);

    // Audio advances onto page 2 while menu is open -> must NOT flip page!
    player.emitReadAlongTick(const Duration(milliseconds: 5200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // Dismiss the menu -> next tick follows onto page 2.
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    player.emitReadAlongTick(const Duration(milliseconds: 6200));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);
  });

  testWidgets(
      'preserves manual range annotations and legacy continuation-page annotation keys alongside read-along',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        // Page 0: "Intro here." (2w) + "Long head one two." (4w) = 6w
        // Page 1 (startsContinuation): "Long tail alpha beta." (4w) + "After para." (2w)
        text: 'Intro here.\n\nLong head one two. Long tail alpha beta.\n\nAfter para.',
      ),
    ];
    final book = makeBook(segments, id: 'book-annot');
    final alignment = _buildAnchoredAlignment(segments);

    // Pre-populate:
    // 1) A range highlight on page 0's "head one"
    // 2) A legacy whole-paragraph highlight on page 1's continuation chunk
    //    (legacy `_absoluteParagraphIndex` for page 1, item 0 is 0).
    final annotations = AnnotationStore(storage: store.storage, book: book);
    await tester.runAsync(() async {
      await annotations.add(Annotation(
        id: 'range-1',
        segmentId: 'ch1',
        paragraphIndex: 1,
        kind: AnnotationKind.highlight,
        color: HighlightColor.sage,
        quote: 'head one',
        quoteStart: 5,
        quoteEnd: 13,
        createdAt: DateTime.utc(2026, 12, 4),
      ));
      await annotations.add(Annotation(
        id: 'cont-1',
        segmentId: 'ch1',
        paragraphIndex: 0,
        kind: AnnotationKind.highlight,
        color: HighlightColor.rose,
        quote: 'Long tail alpha beta.',
        createdAt: DateTime.utc(2026, 12, 4),
      ));
      await annotations.load();
    });

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        annotationStore: annotations,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 6,
      ),
    ));
    await tester.pump();
    // On page 0: manual sage range highlight stays intact in SelectableText
    // while amber sentence underline paints independently over it.
    player.setPosition(const Duration(milliseconds: 4200)); // word 3 "head"
    await tester.pump();
    final p0Texts = _visibleParagraphTexts(tester);
    final rangeSpan =
        _leafSpans(p0Texts[1]).firstWhere((s) => s.text == 'head one');
    expect(rangeSpan.style?.backgroundColor, HighlightColor.sage.fill);
    expect(
      _paragraphPainters(tester)[1].sentence.activeHighlightedText,
      'Long head one two.',
    );

    // Advance to page 1 (startsContinuation): read-along highlights the
    // continuation chunk at its exact word offset (word 6 -> 7.0s) AND
    // the legacy saved annotation on that continuation chunk still surfaces in
    // its `...` menu.
    player.setPlaying(true);
    await tester.pump();
    player.emitReadAlongTick(const Duration(milliseconds: 7200));
    await tester.pump();

    expect(
      _paragraphPainters(tester)[0].sentence.activeHighlightedText,
      'Long tail alpha beta.',
    );
    await tester.longPress(find.byType(SelectableText).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Highlight'));
    await tester.pumpAndSettle();
    expect(find.text('Remove Highlight'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
  });

  testWidgets(
      'audio ticks never rebuild SelectableText, page, or shell, and only notify affected row listenable',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'First sentence one. First sentence two.\n\n'
            'Second paragraph text.\n\n'
            'Third paragraph text.\n\n'
            'Fourth paragraph text.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 100,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    await tester.pump();
    expect(player.activeReadAlongSubscriptions, 1);

    player.emitReadAlongTick(const Duration(milliseconds: 1100));
    await tester.pump();

    final shell0 = tester.widget<ReaderShell>(find.byType(ReaderShell));
    final scroll0 = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    final texts0 = _visibleParagraphTexts(tester);
    final painters = _paragraphPainters(tester);
    expect(texts0.length, 4);
    expect(painters.length, 4);

    // Attach direct listener counts to each row's ValueListenable.
    final rowNotifications = List<int>.filled(4, 0);
    for (var i = 0; i < 4; i++) {
      final idx = i;
      void listener() => rowNotifications[idx]++;
      painters[idx].sentence.repaintListenable.addListener(listener);
      addTearDown(
          () => painters[idx].sentence.repaintListenable.removeListener(listener));
    }

    // Multiple ticks inside the SAME sentence (words 0, 1, 2):
    // 0 notifications on ALL rows and 0 widget rebuilds anywhere!
    player.emitReadAlongTick(const Duration(milliseconds: 1500));
    player.emitReadAlongTick(const Duration(milliseconds: 2100));
    player.emitReadAlongTick(const Duration(milliseconds: 3100));
    await tester.pump();
    expect(rowNotifications, [0, 0, 0, 0]);
    expect(identical(tester.widget<ReaderShell>(find.byType(ReaderShell)), shell0), isTrue);
    expect(identical(tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)), scroll0), isTrue);
    for (var i = 0; i < 4; i++) {
      expect(identical(_visibleParagraphTexts(tester)[i], texts0[i]), isTrue);
    }

    // Advance to sentence 2 of para 0 (word 3 -> 4.0s): ONLY row 0 notifies,
    // and SelectableText widgets still do NOT rebuild!
    player.emitReadAlongTick(const Duration(milliseconds: 4200));
    await tester.pump();
    expect(rowNotifications, [1, 0, 0, 0]);
    expect(painters[0].sentence.activeHighlightedText, 'First sentence two.');
    for (var i = 0; i < 4; i++) {
      expect(identical(_visibleParagraphTexts(tester)[i], texts0[i]), isTrue);
    }

    // Advance from para 0 to para 1 (word 6 -> 7.0s): ONLY row 0 & row 1 notify!
    player.emitReadAlongTick(const Duration(milliseconds: 7200));
    await tester.pump();
    expect(rowNotifications, [2, 1, 0, 0]);
    expect(painters[0].sentence.activeHighlightedText, isNull);
    expect(painters[1].sentence.activeHighlightedText, 'Second paragraph text.');

    // Pause cancels high-cadence stream subscription.
    player.setPlaying(false);
    await tester.pump();
    expect(player.activeReadAlongSubscriptions, 0);
  });

  testWidgets(
      'single position producer during active playback ignores stale ChangeNotifier ticks',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'One two three four.\n\nFive six seven eight.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    await tester.pump();

    // High-cadence stream advances to page 2, word 5 ("six", 6.2s).
    player.emitReadAlongTick(const Duration(milliseconds: 6200));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);
    expect(_paragraphPainters(tester).single.word.activeHighlightedText, 'six');

    // A stale 5 Hz ChangeNotifier tick reporting an older position (page 0,
    // 2.2s) MUST be ignored while the high-cadence stream is active.
    player.notifyStaleChangeNotifierPosition(const Duration(milliseconds: 2200));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);
    expect(_paragraphPainters(tester).single.word.activeHighlightedText, 'six');
  });

  testWidgets(
      'play-from-paragraph ignores stale pre-seek ticks until seek lands and then resumes follow',
      (tester) async {
    var now = DateTime.utc(2026, 12, 4, 12, 0, 0);
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        // Page 0: 0..3 (1s..4s), Page 1: 4..7 (5s..8s), Page 2: 8..11 (9s..12s)
        text: 'One two three four.\n\nFive six seven eight.\n\nNine ten eleven twelve.',
      ),
    ];
    final book = makeBook(segments, audioPath: '/books/book-1/audiobook.m4a');
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
        clock: () => now,
      ),
    ));
    await tester.pump();

    // Start playing on page 0 (1.2s).
    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // User manually flips forward to page 1 (follow suspended for 4s).
    final curlRect = tester.getRect(find.byType(CurlPageView));
    await tester.tapAt(Offset(curlRect.right - 20, curlRect.center.dy));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);

    // Simulate a backend whose position lags briefly after seekSeconds().
    player.deferSeekPositionUpdate = true;
    await tester.longPress(find.byType(SelectableText).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Play from Here'));
    await tester.pumpAndSettle();
    expect(player.lastRequestedSeekSeconds, closeTo(5.0, 0.01));

    // Stale pre-seek tick still reporting page 0 (1.5s) MUST NOT yank the
    // reader back to page 0!
    player.emitReadAlongTick(const Duration(milliseconds: 1500));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);

    // Seek lands near 5.0s -> highlight lights up on page 1 AND suspension
    // clears so advancing to page 2 (9.2s) follows immediately (< 4s later).
    player.emitReadAlongTick(const Duration(milliseconds: 5100));
    await tester.pump();
    expect(
      _paragraphPainters(tester).single.sentence.activeHighlightedText,
      'Five six seven eight.',
    );

    now = now.add(const Duration(seconds: 1));
    player.emitReadAlongTick(const Duration(milliseconds: 9200));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);
  });

  testWidgets(
      'follow runs only during playback, respects 4s suspension on manual tap/keyboard, resumes when highlight returns, and avoids persisting per follow jump',
      (tester) async {
    var now = DateTime.utc(2026, 12, 4, 12, 0, 0);
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'First Chapter',
        text: 'One two three four.\n\nFive six seven eight.\n\nNine ten eleven twelve.',
      ),
      TextSegment(
        id: 'ch2',
        title: 'Second Chapter',
        text: 'Alpha beta gamma delta.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
        clock: () => now,
      ),
      surfaceSize: const Size(420, 800),
    ));
    await tester.pump();

    // 1. Paused seek to page 1 (word 4 -> 5.0s) must NOT turn the page.
    player.setPosition(const Duration(milliseconds: 5200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);
    expect(find.textContaining('Five six seven eight.'), findsNothing);

    // 2. Starting playback follows immediately to page 1 WITHOUT triggering an
    // extra storage write (relies on 2s timer + dispose).
    final savesBeforeFollow = store.persistProgressCalls;
    player.setPlaying(true);
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);
    expect(store.persistProgressCalls, savesBeforeFollow);

    // 3. Manual left-edge tap back to page 0 persists immediately and suspends
    // follow for 4 seconds.
    final curlRect = tester.getRect(find.byType(CurlPageView));
    await tester.tapAt(Offset(curlRect.left + 20, curlRect.center.dy));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);
    expect(store.persistProgressCalls, greaterThan(savesBeforeFollow));

    // Still suspended at +2s while audio ticks on page 1.
    now = now.add(const Duration(seconds: 2));
    player.emitReadAlongTick(const Duration(milliseconds: 6200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // After 4s (+4.1s total), follow resumes and turns back to page 1.
    now = now.add(const Duration(milliseconds: 2100));
    player.emitReadAlongTick(const Duration(milliseconds: 7200));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);

    // 4. Manual forward tap to page 2 while audio is still on page 1:
    // stays suspended, then RESUMES EARLY when audio enters page 2, and
    // follows onto chapter 2 within the original 4s window!
    await tester.tapAt(Offset(curlRect.right - 20, curlRect.center.dy));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    now = now.add(const Duration(seconds: 1));
    player.emitReadAlongTick(const Duration(milliseconds: 7500));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    now = now.add(const Duration(seconds: 1));
    player.emitReadAlongTick(const Duration(milliseconds: 9200));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    now = now.add(const Duration(milliseconds: 500));
    player.emitReadAlongTick(const Duration(milliseconds: 13200));
    await tester.pump();
    expect(find.textContaining('Alpha beta gamma delta.'), findsOneWidget);

    // 5. Manual keyboard flip back suspends follow for 4s as well.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    now = now.add(const Duration(seconds: 2));
    player.emitReadAlongTick(const Duration(milliseconds: 14200));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    now = now.add(const Duration(milliseconds: 2100));
    player.emitReadAlongTick(const Duration(milliseconds: 15200));
    await tester.pump();
    expect(find.textContaining('Alpha beta gamma delta.'), findsOneWidget);
  });

  testWidgets(
      'horizontal drag suspends follow during drag and after release',
      (tester) async {
    var now = DateTime.utc(2026, 12, 4, 12, 0, 0);
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'One two three four.\n\nFive six seven eight.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        swipeToFlipEnabled: true,
        wordsPerPageOverride: 4,
        clock: () => now,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    final center = tester.getCenter(find.byType(CurlPageView));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(-25, 0));
    await tester.pump();

    player.emitReadAlongTick(const Duration(milliseconds: 5200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    await gesture.up();
    await tester.pump();

    now = now.add(const Duration(seconds: 2));
    player.emitReadAlongTick(const Duration(milliseconds: 6200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    now = now.add(const Duration(milliseconds: 2100));
    player.emitReadAlongTick(const Duration(milliseconds: 7200));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);
  });

  testWidgets(
      'two-page spread does not spuriously turn across chapter boundary on same spread and turns when crossing to next spread',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'Chapter one words here.',
      ),
      TextSegment(
        id: 'ch2',
        title: 'Chapter 2',
        text: 'Chapter two first page.\n\nChapter two second page.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
      ),
      surfaceSize: const Size(1280, 800),
    ));
    await tester.pump();

    expect(find.textContaining('Chapter one words here.'), findsOneWidget);
    expect(find.textContaining('Chapter two first page.'), findsOneWidget);
    expect(find.textContaining('Chapter two second page.'), findsNothing);

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200)); // ch1 word 0
    await tester.pump();
    final shellBeforeCross =
        tester.widget<ReaderShell>(find.byType(ReaderShell));

    // Cross chapter boundary into Chapter 2 page 0 (right side of SAME spread).
    player.emitReadAlongTick(const Duration(milliseconds: 5200)); // ch2 word 0
    await tester.pump();
    expect(
      identical(
        tester.widget<ReaderShell>(find.byType(ReaderShell)),
        shellBeforeCross,
      ),
      isTrue,
    );
    expect(find.textContaining('Chapter one words here.'), findsOneWidget);
    expect(find.textContaining('Chapter two first page.'), findsOneWidget);

    final painters = _paragraphPainters(tester);
    final ch2Painter = painters.firstWhere(
      (p) => p.sentence.text == 'Chapter two first page.',
    );
    expect(
      ch2Painter.sentence.activeHighlightedText,
      'Chapter two first page.',
    );

    // Advance into Chapter 2 page 1 (global page 2 -> next spread): turns!
    player.emitReadAlongTick(const Duration(milliseconds: 9200)); // ch2 word 4
    await tester.pump();
    expect(find.textContaining('Chapter two second page.'), findsOneWidget);
    expect(find.textContaining('Chapter one words here.'), findsNothing);
  });

  testWidgets(
      'uses actual media position without multiplying by playback rate at 0.75x, 1.5x and 2x across playback and seeks',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'Word0 word1 word2 word3 word4 word5 word6 word7 word8 word9.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        pageTurnMode: PageTurnMode.none,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    await tester.pump();

    for (final rate in [0.75, 1.0, 1.5, 2.0]) {
      await player.setRate(rate);
      player.emitReadAlongTick(const Duration(milliseconds: 4200));
      await tester.pump();
      expect(
        _paragraphPainters(tester).single.word.activeHighlightedText,
        'word3',
        reason: 'at rate=${rate}x, playing media position 4.2s must map to word3',
      );

      await player.seekSeconds(7.2);
      await tester.pump();
      expect(
        _paragraphPainters(tester).single.word.activeHighlightedText,
        'word6',
        reason: 'at rate=${rate}x, seek media position 7.2s must map to word6',
      );

      await player.seekSeconds(2.2);
      await tester.pump();
      expect(
        _paragraphPainters(tester).single.word.activeHighlightedText,
        'word1',
        reason: 'at rate=${rate}x, backward seek 2.2s must map to word1',
      );
    }
  });

  testWidgets(
      'manual chapter jump suspends follow for 4s and multi-page seek jumps cleanly',
      (tester) async {
    var now = DateTime.utc(2026, 12, 4, 12, 0, 0);
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'One two three four.\n\nFive six seven eight.',
      ),
      TextSegment(
        id: 'ch2',
        title: 'Chapter 2',
        text: 'Alpha beta gamma delta.',
      ),
      TextSegment(
        id: 'ch3',
        title: 'Chapter 3',
        text: 'Final chapter words here.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
        clock: () => now,
      ),
      surfaceSize: const Size(420, 800),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200)); // ch1 page 0
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // Multi-page seek directly from ch1 page 0 to ch3 (global page 3, word 12 -> 13s).
    player.setPosition(const Duration(milliseconds: 13200));
    await tester.pump();
    expect(find.textContaining('Final chapter words here.'), findsOneWidget);

    await pickReaderChapter(tester, 0);
    expect(find.textContaining('One two three four.'), findsOneWidget);

    now = now.add(const Duration(seconds: 2));
    player.emitReadAlongTick(const Duration(milliseconds: 14200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    now = now.add(const Duration(milliseconds: 2100));
    player.emitReadAlongTick(const Duration(milliseconds: 15200));
    await tester.pump();
    expect(find.textContaining('Final chapter words here.'), findsOneWidget);
  });

  testWidgets(
      'disabled-animation follow handles rapid sequential page turns and CurlPageController spread anchor normalization',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'One two three four.\n\nFive six seven eight.\n\nNine ten eleven twelve.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 4,
      ),
      surfaceSize: const Size(420, 800),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    player.emitReadAlongTick(const Duration(milliseconds: 5200));
    player.emitReadAlongTick(const Duration(milliseconds: 5400));
    player.emitReadAlongTick(const Duration(milliseconds: 5600));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);

    player.emitReadAlongTick(const Duration(milliseconds: 9200));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    final controller = CurlPageController(initialPage: 0);
    addTearDown(controller.dispose);
    final changed = <int>[];
    await tester.pumpWidget(MaterialApp(
      home: CurlPageView(
        controller: controller,
        pageCount: 4,
        spread: true,
        pageTurnMode: PageTurnMode.none,
        onPageChanged: changed.add,
        pageBuilder: (_, i) => Text('Leaf $i'),
      ),
    ));
    await tester.pump();

    await controller.animateToPage(1);
    await tester.pump();
    expect(changed, isEmpty);
    expect(controller.page, 0);

    await controller.animateToPage(3);
    await tester.pump();
    expect(changed, [2]);
    expect(controller.page, 2);
  });

  testWidgets(
      'selection hold clears on focus loss to another paragraph, manual page turn, and toolbar dismissal so follow resumes',
      (tester) async {
    var now = DateTime.utc(2026, 12, 4, 12, 0, 0);
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        // Page 0: two paragraphs (4w + 4w = 8w); Page 1: 4w
        text: 'First para one two.\n\nSecond para three four.\n\nNext page alpha beta.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 8,
        clock: () => now,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200));
    await tester.pump();

    // 1. Focus and select text in paragraph 0.
    final editables =
        tester.stateList<EditableTextState>(find.byType(EditableText)).toList();
    expect(editables.length, 2);
    editables[0].widget.focusNode.requestFocus();
    await tester.pump();
    editables[0].userUpdateTextEditingValue(
      editables[0]
          .textEditingValue
          .copyWith(selection: const TextSelection(baseOffset: 0, extentOffset: 5)),
      SelectionChangedCause.longPress,
    );
    await tester.pump();

    // While paragraph 0 is selected, advancing to page 1 holds follow.
    player.emitReadAlongTick(const Duration(milliseconds: 9200));
    await tester.pump();
    expect(find.textContaining('First para one two.'), findsOneWidget);

    // Move focus to paragraph 1 WITHOUT calling onSelectionChanged collapse on
    // paragraph 0 -> focus loss must release the hold so follow resumes!
    editables[1].widget.focusNode.requestFocus();
    await tester.pump();

    player.emitReadAlongTick(const Duration(milliseconds: 9500));
    await tester.pump();
    expect(find.textContaining('Next page alpha beta.'), findsOneWidget);

    // 2. Select text on page 1, then manually turn back to page 0.
    final page1Editable =
        tester.state<EditableTextState>(find.byType(EditableText).first);
    page1Editable.widget.focusNode.requestFocus();
    await tester.pump();
    page1Editable.userUpdateTextEditingValue(
      page1Editable
          .textEditingValue
          .copyWith(selection: const TextSelection(baseOffset: 0, extentOffset: 4)),
      SelectionChangedCause.longPress,
    );
    await tester.pump();

    final curlRect = tester.getRect(find.byType(CurlPageView));
    await tester.tapAt(Offset(curlRect.left + 20, curlRect.center.dy));
    await tester.pump();
    expect(find.textContaining('First para one two.'), findsOneWidget);

    // After the 4s manual-turn suspension expires, follow MUST resume (old
    // page's selection must not remain sticky!).
    now = now.add(const Duration(seconds: 5));
    player.emitReadAlongTick(const Duration(milliseconds: 10200));
    await tester.pump();
    expect(find.textContaining('Next page alpha beta.'), findsOneWidget);
  });

  testWidgets(
      'read-along painter mirrors boldText and DefaultTextHeightBehavior, blends word tint over manual highlights, and isolates rows with RepaintBoundary',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'Alpha beta gamma delta.\n\nPlain second paragraph.',
      ),
    ];
    final book = makeBook(segments, id: 'book-bold-overlay');
    final alignment = _buildAnchoredAlignment(segments);

    final annotations = AnnotationStore(storage: store.storage, book: book);
    await tester.runAsync(() async {
      await annotations.add(Annotation(
        id: 'r1',
        segmentId: 'ch1',
        paragraphIndex: 0,
        kind: AnnotationKind.highlight,
        color: HighlightColor.sage,
        quote: 'beta gamma',
        quoteStart: 6,
        quoteEnd: 16,
        createdAt: DateTime.utc(2026, 12, 4),
      ));
      await annotations.load();
    });

    const customHeightBehavior = TextHeightBehavior(
      applyHeightToFirstAscent: false,
      applyHeightToLastDescent: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light),
        themeAnimationDuration: Duration.zero,
        home: MediaQuery(
          data: const MediaQueryData(size: Size(420, 800), boldText: true),
          child: DefaultTextHeightBehavior(
            textHeightBehavior: customHeightBehavior,
            child: ReaderScreen(
              // Written for the immersive start before brief 40 C1.
              openImmersive: true,
              store: store,
              book: book,
              player: player,
              initialAlignment: alignment,
              annotationStore: annotations,
              readAlongMode: ReadAlongMode.word,
              pageTurnMode: PageTurnMode.none,
              wordsPerPageOverride: 100,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // Word 0 ("Alpha") is in paragraph 0 OUTSIDE the manual range highlight
    // "beta gamma": must use background word tint ONLY (no double-tinting
    // foreground overlay).
    player.setPosition(const Duration(milliseconds: 1200));
    await tester.pump();

    final painters = _paragraphPainters(tester);
    expect(painters.length, 2);
    expect(painters[0].word.effectiveStyle.fontWeight, FontWeight.bold);
    expect(painters[0].word.textHeightBehavior, customHeightBehavior);
    expect(painters[0].word.activeHighlightedText, 'Alpha');
    expect(painters[0].sentence.activeHighlightedText, isNull);
    expect(painters[0].sentence.isForegroundWordOverlayActive, isFalse);

    // Word 1 ("beta") is INSIDE the manual range highlight "beta gamma":
    // must paint ONLY via the foreground blend overlay (no background double
    // tint underneath).
    player.setPosition(const Duration(milliseconds: 2200));
    await tester.pump();
    expect(painters[0].word.activeHighlightedText, isNull);
    expect(painters[0].sentence.activeHighlightedText, 'beta');
    expect(painters[0].sentence.isForegroundWordOverlayActive, isTrue);

    // Move to paragraph 1 (no manual range highlights): foreground word
    // overlay stays inactive (pure background Apple word tint).
    player.setPosition(const Duration(milliseconds: 5200));
    await tester.pump();
    expect(painters[1].word.activeHighlightedText, 'Plain');
    expect(painters[1].sentence.isForegroundWordOverlayActive, isFalse);

    // Each read-along CustomPaint is directly isolated inside a row
    // RepaintBoundary.
    final customPaintFinder = find.byWidgetPredicate(
      (w) => w is CustomPaint && w.painter is ReadAlongLayerPainter,
    );
    expect(customPaintFinder, findsNWidgets(2));
    for (final element in customPaintFinder.evaluate()) {
      var foundBoundary = false;
      element.visitAncestorElements((ancestor) {
        if (ancestor.widget is RepaintBoundary) {
          foundBoundary = true;
          return false;
        }
        return false; // Immediate parent must be RepaintBoundary.
      });
      expect(foundBoundary, isTrue);
    }
  });

  testWidgets(
      'consecutive zero-token ZWSP spacer paragraphs use distinct row keys without collisions',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: '\u200B\n\n\u200B\n\nAlpha beta gamma.',
      ),
    ];
    final book = makeBook(segments, id: 'book-zwsp-spacers');
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        pageTurnMode: PageTurnMode.none,
        wordsPerPageOverride: 100,
      ),
    ));
    await tester.pump();
    expect(tester.takeException(), isNull);

    player.setPosition(const Duration(milliseconds: 1200));
    await tester.pump();
    expect(
      _paragraphPainters(tester).single.word.activeHighlightedText,
      'Alpha',
    );
  });

  testWidgets(
      'aborted horizontal drag that springs back keeps an active selection hold intact until focus clears',
      (tester) async {
    var now = DateTime.utc(2026, 12, 4, 12, 0, 0);
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'One two three four.\n\nFive six seven eight.',
      ),
    ];
    final book = makeBook(segments, id: 'book-springback-selection');
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        // Written for the immersive start before brief 40 C1.
        openImmersive: true,
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        pageTurnMode: PageTurnMode.none,
        swipeToFlipEnabled: true,
        wordsPerPageOverride: 4,
        clock: () => now,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200));
    await tester.pump();

    // Establish an active selection on page 0.
    final editable =
        tester.state<EditableTextState>(find.byType(EditableText).first);
    editable.widget.focusNode.requestFocus();
    await tester.pump();
    editable.userUpdateTextEditingValue(
      editable.textEditingValue.copyWith(
        selection: const TextSelection(baseOffset: 0, extentOffset: 3),
      ),
      SelectionChangedCause.longPress,
    );
    await tester.pump();

    // Start a tiny horizontal drag that springs back without leaving page 0.
    final center = tester.getCenter(find.byType(CurlPageView));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(-12, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();

    // Even after the 4s manual-turn suspension expires, the selection is still
    // active on this mounted row so follow must remain held.
    now = now.add(const Duration(seconds: 5));
    player.emitReadAlongTick(const Duration(milliseconds: 5200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // Clearing focus releases the hold and follow immediately advances to page 1.
    editable.widget.focusNode.unfocus();
    await tester.pump();
    player.emitReadAlongTick(const Duration(milliseconds: 5600));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);
  });
}
