import 'dart:async';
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
import 'package:ink_and_echo/reader/curl_page_view.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';
import 'package:ink_and_echo/reader/reader_screen.dart';
import 'package:ink_and_echo/state/library_store.dart';
import 'package:ink_and_echo/theme.dart';

const _kAmberUnderline = Color.fromARGB(255, 199, 151, 63);
const _kWordTintLight = Color.fromARGB(255, 250, 221, 138);
const _kWordTintDark = Color.fromARGB(255, 120, 100, 62);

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

  int get activeReadAlongSubscriptions =>
      readAlongSubCount - readAlongCancelCount;

  @override
  bool get isReady => _ready;
  @override
  bool get isPlaying => _playing;
  @override
  Duration get position => _position;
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

  /// Emits a seek/position update via ChangeNotifier (mirrors player seek).
  void setPosition(Duration pos) {
    _position = pos;
    notifyListeners();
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
    final next = _position + delta;
    _position = next < Duration.zero ? Duration.zero : next;
    notifyListeners();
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
      final lastIdx =
          (r.end - 1).clamp(r.start, segStarts.length - 1);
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

String _plainText(SelectableText widget) =>
    _leafSpans(widget).map((s) => s.text ?? '').join();

List<SelectableText> _visibleParagraphTexts(WidgetTester tester) =>
    tester.widgetList<SelectableText>(find.byType(SelectableText)).toList();

void main() {
  late Directory tempDir;
  late LibraryStore store;
  late _FakeAudioPlayer player;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('echoleaf_read_along_test_');
    store = LibraryStore(storage: LibraryStorage(root: tempDir));
    player = _FakeAudioPlayer();
  });

  tearDown(() async {
    await player.dispose();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  StoredBook makeBook(List<TextSegment> segments, {String id = 'book-1'}) =>
      StoredBook(
        id: id,
        title: 'Echoleaf Test Book',
        author: 'Test Author',
        segments: segments,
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

  testWidgets(
      'default readAlongMode is sentence and renders Apple amber underline',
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

    // Omit readAlongMode to verify default is ReadAlongMode.sentence.
    final screen = ReaderScreen(
      store: store,
      book: book,
      player: player,
      initialAlignment: alignment,
      animationsEnabled: false,
      wordsPerPageOverride: 100,
    );
    expect(screen.readAlongMode, ReadAlongMode.sentence);

    await tester.pumpWidget(wrapReader(screen));
    await tester.pump();

    // Word 1 ("beta") starts at 2.0s inside sentence 0 ("Alpha beta gamma.").
    player.setPosition(const Duration(milliseconds: 2200));
    await tester.pump();

    final texts = _visibleParagraphTexts(tester);
    expect(texts.length, 2);

    final firstSpans = _leafSpans(texts[0]);
    expect(_plainText(texts[0]), 'Alpha beta gamma. Delta epsilon zeta.');
    final underlined = firstSpans
        .where((s) =>
            s.style?.decoration == TextDecoration.underline &&
            s.style?.decorationColor == _kAmberUnderline)
        .map((s) => s.text)
        .join();
    expect(underlined, 'Alpha beta gamma.');

    // Second paragraph stays unhighlighted.
    final secondUnderlined = _leafSpans(texts[1])
        .where((s) => s.style?.decoration == TextDecoration.underline);
    expect(secondUnderlined, isEmpty);
  });

  testWidgets(
      'word mode renders Apple light/dark word tint and off mode clears highlight',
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
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        animationsEnabled: false,
      ),
      brightness: Brightness.light,
    ));
    await tester.pump();

    // Word 2 ("three") starts at 3.0s.
    player.setPosition(const Duration(milliseconds: 3200));
    await tester.pump();

    var spans = _leafSpans(_visibleParagraphTexts(tester).single);
    expect(
      spans
          .where((s) => s.style?.backgroundColor == _kWordTintLight)
          .map((s) => s.text)
          .join(),
      'three',
    );
    expect(
      spans.where((s) => s.style?.decoration == TextDecoration.underline),
      isEmpty,
    );

    // Dark theme word mode.
    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        animationsEnabled: false,
      ),
      brightness: Brightness.dark,
    ));
    await tester.pump();

    spans = _leafSpans(_visibleParagraphTexts(tester).single);
    expect(
      spans
          .where((s) => s.style?.backgroundColor == _kWordTintDark)
          .map((s) => s.text)
          .join(),
      'three',
    );

    // Switch to off -> highlight clears immediately.
    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.off,
        animationsEnabled: false,
      ),
      brightness: Brightness.dark,
    ));
    await tester.pump();

    spans = _leafSpans(_visibleParagraphTexts(tester).single);
    expect(spans.where((s) => s.style?.backgroundColor != null), isEmpty);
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
    // Words:
    // 0:Repeat 1:me. | 2:Middle 3:words. | 4:Repeat 5:me. |
    // 6:Long 7:start 8:one 9:two. | 10:Long 11:tail 12:three 13:four.
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
        wordsPerPageOverride: 10,
      ),
    ));
    await tester.pump();

    // Seek to second "Repeat me." (word 4 -> 5.0s).
    player.setPosition(const Duration(milliseconds: 5200));
    await tester.pump();

    final texts = _visibleParagraphTexts(tester);
    expect(texts.length, 4);
    expect(_plainText(texts[0]), 'Repeat me.');
    expect(_plainText(texts[2]), 'Repeat me.');

    // First "Repeat me." must NOT be underlined; second "Repeat me." MUST be.
    expect(
      _leafSpans(texts[0])
          .where((s) => s.style?.decoration == TextDecoration.underline),
      isEmpty,
    );
    expect(
      _leafSpans(texts[2])
          .where((s) => s.style?.decoration == TextDecoration.underline)
          .map((s) => s.text)
          .join(),
      'Repeat me.',
    );

    // Start playback and advance into the continued paragraph's second chunk
    // on page 2 (word 10 "Long" -> 11.0s).
    player.setPlaying(true);
    await tester.pump();
    player.emitReadAlongTick(const Duration(milliseconds: 11200));
    await tester.pump();

    final page2Texts = _visibleParagraphTexts(tester);
    expect(page2Texts.length, 1);
    expect(_plainText(page2Texts.single), 'Long tail three four.');
    expect(
      _leafSpans(page2Texts.single)
          .where((s) => s.style?.decoration == TextDecoration.underline)
          .map((s) => s.text)
          .join(),
      'Long tail three four.',
    );
  });

  testWidgets(
      'composes read-along highlight cleanly with manual range annotations in sentence and word mode',
      (tester) async {
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'Chapter 1',
        text: 'Alpha beta gamma delta.',
      ),
    ];
    final book = makeBook(segments, id: 'book-annot');
    final alignment = _buildAnchoredAlignment(segments);

    // Pre-populate a manual range highlight on "beta gamma".
    await tester.runAsync(() async {
      final annotations = AnnotationStore(storage: store.storage, book: book);
      await annotations.add(Annotation(
        id: 'a1',
        segmentId: 'ch1',
        paragraphIndex: 0,
        kind: AnnotationKind.highlight,
        color: HighlightColor.sage,
        quote: 'beta gamma',
        quoteStart: 6,
        quoteEnd: 16,
        createdAt: DateTime.utc(2026, 12, 4),
      ));
    });

    // Sentence mode: manual sage background preserved under amber underline.
    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
      ),
    ));
    await tester.pump();
    // Deterministically await the reader's AnnotationStore load in runAsync.
    final railFinder = find.byType(ReaderChapterRail);
    if (railFinder.evaluate().isNotEmpty) {
      final readerAnnotations =
          tester.widget<ReaderChapterRail>(railFinder).annotations;
      await tester.runAsync(() => readerAnnotations.load());
      await tester.pump();
    }

    player.setPosition(const Duration(milliseconds: 2200)); // word 1 "beta"
    await tester.pump();

    final sentenceSpans = _leafSpans(_visibleParagraphTexts(tester).single);
    expect(sentenceSpans.map((s) => s.text).toList(),
        ['Alpha ', 'beta gamma', ' delta.']);
    final overlapSpan = sentenceSpans.firstWhere((s) => s.text == 'beta gamma');
    expect(overlapSpan.style?.backgroundColor, HighlightColor.sage.fill);
    expect(overlapSpan.style?.decoration, TextDecoration.underline);
    expect(overlapSpan.style?.decorationColor, _kAmberUnderline);

    // Word mode: active word "beta" gets Apple word tint (precedence over
    // manual highlight), while " gamma" keeps manual sage highlight.
    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        animationsEnabled: false,
      ),
    ));
    await tester.pump();

    final wordSpans = _leafSpans(_visibleParagraphTexts(tester).single);
    expect(wordSpans.map((s) => s.text).join(), 'Alpha beta gamma delta.');
    final betaSpan = wordSpans.firstWhere((s) => s.text == 'beta');
    expect(betaSpan.style?.backgroundColor, _kWordTintLight);
    final restAnnot = wordSpans.firstWhere((s) => s.text == ' gamma');
    expect(restAnnot.style?.backgroundColor, HighlightColor.sage.fill);
  });

  testWidgets(
      'audio ticks only rebuild affected paragraph rows and never rebuild page or unaffected paragraphs',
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
    // Word offsets:
    // para 0: 0..5 ("First sentence one." = 0..2, "First sentence two." = 3..5)
    // para 1: 6..8
    // para 2: 9..11
    // para 3: 12..14
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
        wordsPerPageOverride: 100,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    await tester.pump();
    expect(player.activeReadAlongSubscriptions, 1);

    // Move to word 0 (sentence 0 of para 0), then snapshot widget instances.
    player.emitReadAlongTick(const Duration(milliseconds: 1100));
    await tester.pump();

    final shell0 = tester.widget<ReaderShell>(find.byType(ReaderShell));
    final scroll0 = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    final texts0 = _visibleParagraphTexts(tester);
    expect(texts0.length, 4);

    // Emit multiple ticks inside the SAME sentence (words 0, 1, 2):
    // paint range is unchanged -> 0 page rebuilds and 0 paragraph rebuilds!
    player.emitReadAlongTick(const Duration(milliseconds: 1500));
    player.emitReadAlongTick(const Duration(milliseconds: 2100));
    player.emitReadAlongTick(const Duration(milliseconds: 3100));
    await tester.pump();

    expect(identical(tester.widget<ReaderShell>(find.byType(ReaderShell)), shell0), isTrue);
    expect(identical(tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)), scroll0), isTrue);
    final textsSameSentence = _visibleParagraphTexts(tester);
    for (var i = 0; i < 4; i++) {
      expect(identical(textsSameSentence[i], texts0[i]), isTrue,
          reason: 'paragraph $i should not rebuild inside the same sentence');
    }

    // Advance to sentence 2 of para 0 (word 3 -> 4.0s): ONLY para 0 rebuilds.
    player.emitReadAlongTick(const Duration(milliseconds: 4200));
    await tester.pump();
    expect(identical(tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)), scroll0), isTrue);
    final textsSent2 = _visibleParagraphTexts(tester);
    expect(identical(textsSent2[0], texts0[0]), isFalse);
    expect(identical(textsSent2[1], texts0[1]), isTrue);
    expect(identical(textsSent2[2], texts0[2]), isTrue);
    expect(identical(textsSent2[3], texts0[3]), isTrue);

    // Advance from para 0 to para 1 (word 6 -> 7.0s): ONLY para 0 & para 1 rebuild.
    player.emitReadAlongTick(const Duration(milliseconds: 7200));
    await tester.pump();
    expect(identical(tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)), scroll0), isTrue);
    final textsPara1 = _visibleParagraphTexts(tester);
    expect(identical(textsPara1[0], textsSent2[0]), isFalse);
    expect(identical(textsPara1[1], textsSent2[1]), isFalse);
    expect(identical(textsPara1[2], textsSent2[2]), isTrue);
    expect(identical(textsPara1[3], textsSent2[3]), isTrue);

    // Pause cancels high-cadence stream subscription.
    player.setPlaying(false);
    await tester.pump();
    expect(player.activeReadAlongSubscriptions, 0);
  });

  testWidgets(
      'follow runs only during playback, respects 4s suspension on manual tap/drag/chapter jump, and resumes when highlight returns to displayed page',
      (tester) async {
    var now = DateTime.utc(2026, 12, 4, 12, 0, 0);
    final segments = const [
      TextSegment(
        id: 'ch1',
        title: 'First Chapter',
        // Page 0: 0..3, Page 1: 4..7, Page 2: 8..11 (with wordsPerPage=4)
        text: 'One two three four.\n\nFive six seven eight.\n\nNine ten eleven twelve.',
      ),
      TextSegment(
        id: 'ch2',
        title: 'Second Chapter',
        // Page 3 (global): 0..3
        text: 'Alpha beta gamma delta.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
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

    // 2. Starting playback follows immediately to page 1.
    player.setPlaying(true);
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);

    // 3. Manual left-edge tap back to page 0 suspends follow for 4 seconds.
    final curlRect = tester.getRect(find.byType(CurlPageView));
    await tester.tapAt(Offset(curlRect.left + 20, curlRect.center.dy));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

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
    // stays suspended while audio is on page 1, then RESUMES EARLY when audio
    // enters page 2, and follows onto chapter 2 within the original 4s window!
    await tester.tapAt(Offset(curlRect.right - 20, curlRect.center.dy));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    // +1s: audio still on page 1 -> stays on page 2 (suspended).
    now = now.add(const Duration(seconds: 1));
    player.emitReadAlongTick(const Duration(milliseconds: 7500));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    // +2s: audio enters page 2 (word 8 -> 9.0s) -> highlight returned to
    // displayed page, clearing suspension early!
    now = now.add(const Duration(seconds: 1));
    player.emitReadAlongTick(const Duration(milliseconds: 9200));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    // +2.5s (still < 4s since manual tap!): audio crosses into Chapter 2
    // (word 12 global -> 13.0s) -> follows immediately to Chapter 2!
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
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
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

    // Begin horizontal drag without committing; audio moves to page 1 mid-drag.
    final center = tester.getCenter(find.byType(CurlPageView));
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(-25, 0));
    await tester.pump();

    player.emitReadAlongTick(const Duration(milliseconds: 5200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // Release (spring-back) -> still suspended within 4s window.
    await gesture.up();
    await tester.pump();

    now = now.add(const Duration(seconds: 2));
    player.emitReadAlongTick(const Duration(milliseconds: 6200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // After 4s expires -> follows to page 1.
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
        // Global page 0 (left of spread 0): 4 words (1s..4s)
        text: 'Chapter one words here.',
      ),
      TextSegment(
        id: 'ch2',
        title: 'Chapter 2',
        // Global page 1 (right of spread 0): 4 words (5s..8s)
        // Global page 2 (left of spread 1): 4 words (9s..12s)
        text: 'Chapter two first page.\n\nChapter two second page.',
      ),
    ];
    final book = makeBook(segments);
    final alignment = _buildAnchoredAlignment(segments);

    // Wide viewport triggers spread mode (width >= 600 && width/height >= 0.8).
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
        wordsPerPageOverride: 4,
      ),
      surfaceSize: const Size(1000, 800),
    ));
    await tester.pump();

    // Both Chapter 1 (left) and Chapter 2 page 0 (right) are visible.
    expect(find.textContaining('Chapter one words here.'), findsOneWidget);
    expect(find.textContaining('Chapter two first page.'), findsOneWidget);
    expect(find.textContaining('Chapter two second page.'), findsNothing);

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200)); // ch1 word 0
    await tester.pump();
    final shellBeforeCross =
        tester.widget<ReaderShell>(find.byType(ReaderShell));

    // Cross chapter boundary into Chapter 2 page 0 (right side of SAME spread):
    // must NOT trigger a page turn or shell rebuild!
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

    final texts = _visibleParagraphTexts(tester);
    final ch2Page0 =
        texts.firstWhere((t) => _plainText(t) == 'Chapter two first page.');
    expect(
      _leafSpans(ch2Page0)
          .where((s) => s.style?.decoration == TextDecoration.underline)
          .map((s) => s.text)
          .join(),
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
    // Word i starts at (1 + i) seconds.
    final alignment = _buildAnchoredAlignment(segments);

    await tester.pumpWidget(wrapReader(
      ReaderScreen(
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.word,
        animationsEnabled: false,
      ),
    ));
    await tester.pump();

    player.setPlaying(true);
    await tester.pump();

    for (final rate in [0.75, 1.0, 1.5, 2.0]) {
      await player.setRate(rate);
      // Playing tick at media position 4.2s -> word3 (starts at 4.0s), NOT 4.2 * rate.
      player.emitReadAlongTick(const Duration(milliseconds: 4200));
      await tester.pump();

      var highlighted = _leafSpans(_visibleParagraphTexts(tester).single)
          .where((s) => s.style?.backgroundColor == _kWordTintLight)
          .map((s) => s.text)
          .join();
      expect(
        highlighted,
        'word3',
        reason: 'at rate=${rate}x, playing media position 4.2s must map to word3',
      );

      // Seeking forward to 7.2s -> word6 (starts at 7.0s), NOT 7.2 * rate.
      await player.seekSeconds(7.2);
      await tester.pump();
      highlighted = _leafSpans(_visibleParagraphTexts(tester).single)
          .where((s) => s.style?.backgroundColor == _kWordTintLight)
          .map((s) => s.text)
          .join();
      expect(
        highlighted,
        'word6',
        reason: 'at rate=${rate}x, seek media position 7.2s must map to word6',
      );

      // Seeking backward to 2.2s -> word1 (starts at 2.0s).
      await player.seekSeconds(2.2);
      await tester.pump();
      highlighted = _leafSpans(_visibleParagraphTexts(tester).single)
          .where((s) => s.style?.backgroundColor == _kWordTintLight)
          .map((s) => s.text)
          .join();
      expect(
        highlighted,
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
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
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

    // Trigger a manual chapter jump back to Chapter 1 via the chapter nav
    // callback (exercises `_goToSegment(0)` without expanding the desktop
    // sidebar's tab bar in the Ahem test font).
    final railFinder = find.byType(ReaderChapterRail);
    if (railFinder.evaluate().isNotEmpty) {
      tester.widget<ReaderChapterRail>(railFinder).onPickChapter(0);
      await tester.pump();
    } else {
      await tester.tap(find.byIcon(Icons.menu_book_outlined));
      await tester.pump();
      await tester.tap(find.text('Chapter 1').last);
      await tester.pump();
    }
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // Within 4s: audio still playing in ch3 -> stays on ch1 (suspended).
    now = now.add(const Duration(seconds: 2));
    player.emitReadAlongTick(const Duration(milliseconds: 14200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // After 4s: follow resumes and jumps back to ch3.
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
        store: store,
        book: book,
        player: player,
        initialAlignment: alignment,
        readAlongMode: ReadAlongMode.sentence,
        animationsEnabled: false,
        wordsPerPageOverride: 4,
      ),
      surfaceSize: const Size(420, 800),
    ));
    await tester.pump();

    player.setPlaying(true);
    player.emitReadAlongTick(const Duration(milliseconds: 1200));
    await tester.pump();
    expect(find.textContaining('One two three four.'), findsOneWidget);

    // Rapid ticks across page 1 -> snaps immediately once without suspending follow.
    player.emitReadAlongTick(const Duration(milliseconds: 5200));
    player.emitReadAlongTick(const Duration(milliseconds: 5400));
    player.emitReadAlongTick(const Duration(milliseconds: 5600));
    await tester.pump();
    expect(find.textContaining('Five six seven eight.'), findsOneWidget);

    // Immediately continues following onto page 2 (not mistakenly treated as manual turn).
    player.emitReadAlongTick(const Duration(milliseconds: 9200));
    await tester.pump();
    expect(find.textContaining('Nine ten eleven twelve.'), findsOneWidget);

    // Direct CurlPageView spread anchor normalization: animateToPage(1) while
    // already on spread (0, 1) is a no-op and does not fire onPageChanged.
    final controller = CurlPageController(initialPage: 0);
    addTearDown(controller.dispose);
    final changed = <int>[];
    await tester.pumpWidget(MaterialApp(
      home: CurlPageView(
        controller: controller,
        pageCount: 4,
        spread: true,
        animationsEnabled: false,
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
}
