import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ink_and_echo/alignment/aligner.dart';
import 'package:ink_and_echo/alignment/alignment_types.dart';
import 'package:ink_and_echo/import/ebook_importer.dart';
import 'package:ink_and_echo/reader/read_along_tracker.dart';

List<AudioWord> _narrate(
  String text, {
  double wordSec = 0.4,
  double gapSec = 0.1,
  double startAt = 0.0,
}) {
  final out = <AudioWord>[];
  var t = startAt;
  for (final w in tokenizeWords(text)) {
    out.add(
      AudioWord(
        text: w,
        startSeconds: t,
        endSeconds: t + wordSec,
        confidence: 0.95,
      ),
    );
    t += wordSec + gapSec;
  }
  return out;
}

WordAnchor _w(
  String seg,
  int idx,
  double start, {
  double? end,
  int audioIndex = -1,
}) => WordAnchor(
  segmentId: seg,
  wordIndex: idx,
  startSeconds: start,
  endSeconds: end ?? start + 0.4,
  audioIndex: audioIndex,
  confidence: 1.0,
);

AlignmentMap _map({
  List<WordAnchor> words = const [],
  List<SentenceAnchor> sentences = const [],
  List<double> audioWordStarts = const [],
  String model = 'sherpa-onnx-whisper-base.en-int8',
}) => AlignmentMap(
  words: words,
  sentences: sentences,
  audioWordStarts: audioWordStarts,
  createdAt: DateTime.utc(2026),
  modelIdentifier: model,
);

void main() {
  test('ReadAlongMode.parse parses known values and defaults to sentence', () {
    expect(ReadAlongMode.parse(null), ReadAlongMode.sentence);
    expect(ReadAlongMode.parse('unknown'), ReadAlongMode.sentence);
    expect(ReadAlongMode.parse('off'), ReadAlongMode.off);
    expect(ReadAlongMode.parse('word'), ReadAlongMode.word);
    expect(ReadAlongMode.parse('sentence'), ReadAlongMode.sentence);
  });

  group('Defensive sanitization', () {
    test('returns null for off, pre-roll, negative/non-finite positions and filters bad anchors', () {
      const seg = TextSegment(id: 'ch1', text: 'One two three four.');
      final tracker = ReadAlongTracker(
        _map(
          words: [
            _w('ch1', 0, double.nan),
            _w('ch1', 1, -2.0),
            _w('ch1', 2, double.infinity),
            _w('missing', 0, 1.0),
            _w('ch1', 99, 2.0),
            _w('ch1', 1, 5.0, end: 4.0),
          ],
          sentences: const [
            SentenceAnchor(
              segmentId: 'ch1',
              sentenceIndex: 0,
              startSeconds: double.nan,
              endSeconds: 5.0,
            ),
            SentenceAnchor(
              segmentId: 'ch1',
              sentenceIndex: 0,
              startSeconds: 5.0,
              endSeconds: 5.5,
            ),
          ],
          audioWordStarts: const [double.nan, -1.0, 5.0],
        ),
        segments: const [seg],
      );

      for (final pos in [4.9, -1.0, double.nan, double.infinity]) {
        expect(
          tracker.highlightAt(
            positionSeconds: pos,
            playbackRate: 1.0,
            mode: ReadAlongMode.word,
          ),
          isNull,
        );
      }
      expect(
        tracker.highlightAt(
          positionSeconds: 5.2,
          playbackRate: 1.0,
          mode: ReadAlongMode.off,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 5.2,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 1,
          startWordIndex: 1,
          endWordIndex: 1,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 5.2,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 1,
          startWordIndex: 0,
          endWordIndex: 3,
        ),
      );
    });
  });

  group('Word interpolation, head/tail bounds, and abridged cuts', () {
    test('interpolates linearly without audioWordStarts and follows audioWordStarts across pauses', () {
      const seg = TextSegment(id: 'ch1', text: 'w0 w1 w2 w3 w4 w5 w6 w7');

      final linear = ReadAlongTracker(
        _map(words: [_w('ch1', 2, 10.0), _w('ch1', 7, 15.0)]),
        segments: const [seg],
      );
      for (var s = 0; s <= 5; s++) {
        expect(
          linear.highlightAt(
            positionSeconds: 10.0 + s,
            playbackRate: 1.0,
            mode: ReadAlongMode.word,
          ),
          ReadAlongHighlight(
            segmentId: 'ch1',
            wordIndex: 2 + s,
            startWordIndex: 2 + s,
            endWordIndex: 2 + s,
          ),
        );
      }
      // Parks on last real anchor when audioWordStarts is absent.
      expect(
        linear.highlightAt(
          positionSeconds: 30.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        7,
      );

      // Pacing with an 8-second pause between audio words 2 and 3.
      final paced = ReadAlongTracker(
        _map(
          words: [
            _w('ch1', 0, 10.0, audioIndex: 0),
            _w('ch1', 4, 20.0, audioIndex: 4),
          ],
          audioWordStarts: const [10.0, 10.5, 11.0, 19.0, 20.0],
        ),
        segments: const [seg],
      );
      expect(
        paced.highlightAt(
          positionSeconds: 11.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        2,
      );
      expect(
        paced.highlightAt(
          positionSeconds: 19.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        3,
      );
    });

    test('walks bounded head and tail 1:1 via audioWordStarts while avoiding pre-roll silences', () {
      const seg = TextSegment(id: 'ch1', text: 'w0 w1 w2 w3 w4 w5');
      // Intro word at 2.0s followed by a 7.0s silence (> 3s max head gap),
      // then continuous narration of w1 (9.0s), w2 (9.5s), anchor w3 (10.0s),
      // w4 (10.5s), w5 (11.0s), plus outro words at 11.5s and 12.0s.
      final tracker = ReadAlongTracker(
        _map(
          words: [_w('ch1', 3, 10.0, audioIndex: 3)],
          audioWordStarts: const [2.0, 9.0, 9.5, 10.0, 10.5, 11.0, 11.5, 12.0],
        ),
        segments: const [seg],
      );

      // Intro pre-roll across >3s silence returns null.
      expect(
        tracker.highlightAt(
          positionSeconds: 5.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        isNull,
      );
      // Continuous opening words before anchor 0 resolve 1:1.
      expect(
        tracker.highlightAt(
          positionSeconds: 9.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        1,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 9.6,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        2,
      );
      // Tail walks 1:1 and clamps at segment's last word (5).
      expect(
        tracker.highlightAt(
          positionSeconds: 10.6,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        4,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 15.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        5,
      );
    });

    test('detects moderate abridged cut relative to median pace and advances 1:1 on audioWordStarts', () {
      final seg = TextSegment(
        id: 'ch1',
        text: List.generate(200, (i) => 'word$i').join(' '),
      );
      // Establish 0.4 s/word median pace across three normal intervals, then a
      // moderate cut: 110 book words crossed in 12s (30 spoken words + 80 cut
      // words -> 0.109 s/word < 0.4 / 3).
      final audioStarts = <double>[
        for (var i = 0; i <= 30; i++) i * 0.4, // 0.0 .. 12.0
        for (var i = 1; i <= 30; i++) 12.0 + i * 0.4, // 12.4 .. 24.0
        for (var i = 1; i <= 10; i++) 24.0 + i * 0.4, // 24.4 .. 28.0
      ];
      final tracker = ReadAlongTracker(
        _map(
          words: [
            _w('ch1', 0, 0.0, audioIndex: 0),
            _w('ch1', 10, 4.0, audioIndex: 10),
            _w('ch1', 20, 8.0, audioIndex: 20),
            _w('ch1', 30, 12.0, audioIndex: 30),
            // Cut: book 30 -> 140 (110 words) across audio 30 -> 60 (12s).
            _w('ch1', 140, 24.0, audioIndex: 60),
            _w('ch1', 150, 28.0, audioIndex: 70),
          ],
          audioWordStarts: audioStarts,
        ),
        segments: [seg],
      );

      // 4 seconds into the cut (10 spoken words): advances 1:1 to word 40
      // rather than sprinting to word ~66 or freezing at word 30.
      expect(
        tracker.highlightAt(
          positionSeconds: 16.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        40,
      );
      // Jumps cleanly to word 140 once playback crosses the cut.
      expect(
        tracker.highlightAt(
          positionSeconds: 24.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        140,
      );

      // When audioWordStarts[next.audioIndex] is up to 0.5s earlier than
      // next.startSeconds, hold the last bounded audio word (59) instead of
      // jumping back to prev (30) before next activates at 24.3s.
      final shiftedNext = ReadAlongTracker(
        _map(
          words: [
            _w('ch1', 0, 0.0, audioIndex: 0),
            _w('ch1', 10, 4.0, audioIndex: 10),
            _w('ch1', 20, 8.0, audioIndex: 20),
            _w('ch1', 30, 12.0, audioIndex: 30),
            _w('ch1', 140, 24.3, audioIndex: 60), // audioWordStarts[60] == 24.0
            _w('ch1', 150, 28.0, audioIndex: 70),
          ],
          audioWordStarts: audioStarts,
        ),
        segments: [seg],
      );
      expect(
        shiftedNext.highlightAt(
          positionSeconds: 24.15,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        59,
      );
      expect(
        shiftedNext.highlightAt(
          positionSeconds: 24.3,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        140,
      );

      // Without audioWordStarts, falls back to holding prev until next.
      final noStarts = ReadAlongTracker(
        _map(
          words: [
            _w('ch1', 0, 0.0),
            _w('ch1', 10, 4.0),
            _w('ch1', 20, 8.0),
            _w('ch1', 30, 12.0),
            _w('ch1', 140, 24.0),
          ],
        ),
        segments: [seg],
      );
      expect(
        noStarts.highlightAt(
          positionSeconds: 16.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        30,
      );
    });
  });

  group('Sentence anchors: native Dart and imported Apple/ICU maps', () {
    test('uses Dart sentence anchors (even with Apple modelId), covers unanchored sentences, and keeps follow aligned with underline', () {
      const text =
          'The chronometer chimed softly. '
          'He ran. '
          'Pemberton entered the conservatory quickly.';
      const seg = TextSegment(id: 'ch1', text: text);
      final raw = const Aligner().align(
        audio: _narrate(text, startAt: 2.0),
        segments: const [seg],
        // Simulates Dart alignment rebuilt from a cached Apple transcript.
        transcriptModelIdentifier: 'openai_whisper-base.en',
      );
      final ranges = sentenceWordRanges(text);
      expect(ranges.length, 3);
      expect(raw.sentences.any((s) => s.sentenceIndex == 1), isFalse);

      final tracker = ReadAlongTracker(raw, segments: const [seg]);

      final s0 = tracker.highlightAt(
        positionSeconds: 2.5,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((s0.startWordIndex, s0.endWordIndex), (ranges[0].start, ranges[0].end - 1));

      // Unanchored sentence 1 ("He ran.") resolves via interpolated word.
      final s1 = tracker.highlightAt(
        positionSeconds: 4.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((s1.startWordIndex, s1.endWordIndex), (ranges[1].start, ranges[1].end - 1));

      // Same-segment timed-span disagreement: sentence 0 (0..3) is still open
      // until 12.8s, while interpolated word moves to word 4 (sentence 1, 4..5)
      // at 12.6s. Follow stays on word 4 and the underline switches to word 4's
      // display sentence so follow never turns to a page without an underline.
      final disputed = ReadAlongTracker(
        _map(
          words: [
            _w('ch1', 0, 10.0, end: 10.4),
            _w('ch1', 3, 12.0, end: 12.8),
            _w('ch1', 5, 13.0, end: 13.4),
          ],
          sentences: const [
            SentenceAnchor(
              segmentId: 'ch1',
              sentenceIndex: 0,
              startSeconds: 10.0,
              endSeconds: 12.8,
            ),
          ],
        ),
        segments: const [seg],
      );
      final insideSpan = disputed.highlightAt(
        positionSeconds: 12.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect(insideSpan, const ReadAlongHighlight(
        segmentId: 'ch1',
        wordIndex: 3,
        startWordIndex: 0,
        endWordIndex: 3,
      ));

      final pastSpanWord = disputed.highlightAt(
        positionSeconds: 12.6,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect(pastSpanWord, const ReadAlongHighlight(
        segmentId: 'ch1',
        wordIndex: 4,
        startWordIndex: 4,
        endWordIndex: 5,
      ));
    });

    test('supports sentence-only maps without word anchors', () {
      const seg = TextSegment(
        id: 'ch1',
        text: 'First sentence here. Second sentence follows.',
      );
      final tracker = ReadAlongTracker(
        _map(
          sentences: const [
            SentenceAnchor(
              segmentId: 'ch1',
              sentenceIndex: 0,
              startSeconds: 5.0,
              endSeconds: 8.0,
            ),
            SentenceAnchor(
              segmentId: 'ch1',
              sentenceIndex: 1,
              startSeconds: 10.0,
              endSeconds: 14.0,
            ),
          ],
        ),
        segments: const [seg],
      );

      expect(
        tracker.highlightAt(
          positionSeconds: 4.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 6.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 0,
          startWordIndex: 0,
          endWordIndex: 2,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 9.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 0,
          startWordIndex: 0,
          endWordIndex: 2,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 12.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 3,
          startWordIndex: 3,
          endWordIndex: 5,
        ),
      );
    });

    test('handles imported ICU sentence anchors: unambiguous maps, straddling falls back to word sentence, unmatched never indexes', () {
      // Dart sentences: 0 = 0..3, 1 = 4..7, 2 = 8..11
      const seg = TextSegment(
        id: 'story_0',
        text: 'One two three four. Five six seven eight. Nine ten eleven twelve.',
      );
      final tracker = ReadAlongTracker(
        _map(
          model: 'openai_whisper-base.en',
          words: [
            _w('story_0', 1, 10.0, end: 10.5, audioIndex: 0),
            _w('story_0', 3, 14.0, end: 14.5, audioIndex: 2),
            _w('story_0', 5, 18.0, end: 18.5, audioIndex: 4),
            _w('story_0', 6, 20.0, end: 20.5, audioIndex: 5),
          ],
          sentences: const [
            // Unambiguous ICU anchor (wrong index 2) enclosing only word 1 (Dart sentence 0).
            SentenceAnchor(
              segmentId: 'story_0',
              sentenceIndex: 2,
              startSeconds: 10.0,
              endSeconds: 10.5,
            ),
            // Unmatched ICU anchor whose index 2 is in-bounds: must NOT pick Dart sentence 2.
            SentenceAnchor(
              segmentId: 'story_0',
              sentenceIndex: 2,
              startSeconds: 11.5,
              endSeconds: 12.0,
            ),
            // Straddling ICU anchor crossing word 3 (Dart sentence 0) and words 5, 6 (Dart sentence 1):
            // must fall back to interpolated word's Dart sentence rather than sticking on sentence 1.
            SentenceAnchor(
              segmentId: 'story_0',
              sentenceIndex: 99,
              startSeconds: 14.0,
              endSeconds: 20.5,
            ),
          ],
          audioWordStarts: const [10.0, 12.0, 14.0, 16.0, 18.0, 20.0],
        ),
        segments: const [seg],
      );

      // Unambiguous imported anchor resolves to Dart sentence 0.
      expect(
        tracker.highlightAt(
          positionSeconds: 10.2,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'story_0',
          wordIndex: 1,
          startWordIndex: 0,
          endWordIndex: 3,
        ),
      );
      // Unmatched imported anchor falls back to interpolated word (sentence 0), never sentence 2.
      final unmatched = tracker.highlightAt(
        positionSeconds: 11.8,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((unmatched.startWordIndex, unmatched.endWordIndex), (0, 3));

      // Inside straddling ICU interval: at 14.2s word 3 -> Dart sentence 0;
      // at 18.2s word 5 -> Dart sentence 1.
      final straddleFirst = tracker.highlightAt(
        positionSeconds: 14.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((straddleFirst.startWordIndex, straddleFirst.endWordIndex), (0, 3));
      expect(straddleFirst.wordIndex, 3);

      final straddleSecond = tracker.highlightAt(
        positionSeconds: 18.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((straddleSecond.startWordIndex, straddleSecond.endWordIndex), (4, 7));
      expect(straddleSecond.wordIndex, 5);
    });

    test('maps bundled Apple demo book (The Selfish Giant) with head coverage and monotonic ranges', () async {
      final epub = File('../App/DemoBook/demo-book.epub');
      final alignFile = File('../App/DemoBook/demo-alignment.json');
      expect(epub.existsSync(), isTrue);
      expect(alignFile.existsSync(), isTrue);

      final book = await EPUBImporter().importBook(epub);
      final map = AlignmentMap.fromJsonString(alignFile.readAsStringSync());
      final seg = book.segments.single;
      final wordCount = tokenizeWords(seg.text).length;
      final dartRanges = sentenceWordRanges(seg.text);

      expect(seg.id, 'story_0');
      expect(map.sentences.length, greaterThan(dartRanges.length));

      final tracker = ReadAlongTracker(map, segments: book.segments);

      // LibriVox intro pre-roll returns null, while opening words 0..3
      // ("The Selfish Giant by", 17.74s..18.68s) are covered by bounded head walk.
      expect(
        tracker.highlightAt(
          positionSeconds: 5.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 18.2,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        1,
      );

      var prevWord = -1;
      var prevSentenceStart = -1;
      final seenSentences = <int>{};
      for (var t = 18.0; t <= 600.0; t += 1.0) {
        final h = tracker.highlightAt(
          positionSeconds: t,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        )!;
        expect(h.segmentId, 'story_0');
        expect(h.startWordIndex, greaterThanOrEqualTo(0));
        expect(h.endWordIndex, lessThan(wordCount));
        expect(h.wordIndex, inInclusiveRange(h.startWordIndex, h.endWordIndex), reason: 't=$t');
        expect(h.wordIndex, greaterThanOrEqualTo(prevWord), reason: 't=$t');
        expect(h.startWordIndex, greaterThanOrEqualTo(prevSentenceStart), reason: 't=$t');
        prevWord = h.wordIndex;
        prevSentenceStart = h.startWordIndex;
        seenSentences.add(h.startWordIndex);
      }

      // Paragraph-bounded opening ranges:
      //   0..2  = "The Selfish Giant" (title)
      //   3..5  = "by Oscar Wilde" (byline)
      //   6..24 = "Every afternoon, as they were coming from school, the
      //            children used to go and play in the Giant’s garden."
      final title = tracker.highlightAt(
        positionSeconds: 18.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((title.startWordIndex, title.endWordIndex), (0, 2));

      final byline = tracker.highlightAt(
        positionSeconds: 20.0,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((byline.startWordIndex, byline.endWordIndex), (3, 5));

      // Regression: at 00:27 only the first prose sentence (6..24) is
      // underlined, never the title or byline above it.
      final at27 = tracker.highlightAt(
        positionSeconds: 27.0,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((at27.startWordIndex, at27.endWordIndex), (6, 24));
      expect(at27.wordIndex, inInclusiveRange(6, 24));

      final last = tracker.highlightAt(
        positionSeconds: 593.0,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((last.startWordIndex, last.endWordIndex), (dartRanges.last.start, dartRanges.last.end - 1));
      expect(seenSentences.length, greaterThan(80));
    });

    test('constrains Dart-native sentence spans to active paragraph without breaking soft wraps', () {
      // Heading (0..1) and byline (2..4) lack terminal punctuation; chapter-wide
      // sentenceWordRanges merges 0..10 into sentenceIndex 0, while prose has a
      // soft-wrapped single newline inside the first sentence (5..10) and a
      // second sentence (11..14) in the same paragraph.
      const text =
          'Chapter One\n\n'
          'by Aurelia Vance\n\n'
          'The chronometer chimed\nsoftly at midnight. '
          'Pemberton waited inside the hall.';
      const seg = TextSegment(id: 'ch1', text: text);
      final map = const Aligner().align(
        audio: _narrate(text, wordSec: 0.4, gapSec: 0.1, startAt: 1.0),
        segments: const [seg],
      );
      // Verify chapter-wide AlignMap sentenceIndex 0 still spans across the
      // unpunctuated headings (preserving schema/semantics for older maps).
      expect(sentenceWordRanges(text).first.start, 0);
      expect(sentenceWordRanges(text).first.end, 11);
      expect(map.sentences.first.sentenceIndex, 0);

      final tracker = ReadAlongTracker(map, segments: const [seg]);

      // Heading "Chapter One" (words 0..1 at 1.0s..1.9s) underlines only 0..1.
      final heading = tracker.highlightAt(
        positionSeconds: 1.1,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((heading.startWordIndex, heading.endWordIndex), (0, 1));

      // Byline "by Aurelia Vance" (words 2..4 at 2.0s..3.4s) underlines only 2..4.
      final byline = tracker.highlightAt(
        positionSeconds: 2.6,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((byline.startWordIndex, byline.endWordIndex), (2, 4));

      // Soft-wrapped prose sentence "The chronometer chimed\nsoftly at midnight."
      // (words 5..10 at 3.5s..6.4s) stays intact as one range 5..10.
      final wrapped = tracker.highlightAt(
        positionSeconds: 4.1,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((wrapped.startWordIndex, wrapped.endWordIndex), (5, 10));

      // Second sentence in the same paragraph (words 11..15 at 6.5s..8.9s).
      final second = tracker.highlightAt(
        positionSeconds: 6.6,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect((second.startWordIndex, second.endWordIndex), (11, 15));
    });
  });

  group('Cross-chapter seeking and playback-rate latency scaling', () {
    test('seeks across chapters, skips empty segments, and scales output latency by rate', () {
      const segments = [
        TextSegment(id: 'ch1', text: 'One two three four.'),
        TextSegment(id: 'img', text: '   '),
        TextSegment(id: 'ch2', text: 'Five six seven eight.'),
      ];
      final tracker = ReadAlongTracker(
        _map(
          words: [
            _w('ch1', 0, 10.0),
            _w('ch1', 2, 12.0),
            _w('ch2', 2, 16.0),
          ],
          sentences: const [
            SentenceAnchor(
              segmentId: 'ch1',
              sentenceIndex: 0,
              startSeconds: 10.0,
              endSeconds: 13.5,
            ),
            SentenceAnchor(
              segmentId: 'ch2',
              sentenceIndex: 0,
              startSeconds: 14.0,
              endSeconds: 17.5,
            ),
          ],
        ),
        segments: segments,
      );

      // Forward seek across empty segment into ch2:0 (14.1s), then back to ch1:3 (13.1s) and pre-roll (2s).
      expect(
        tracker.highlightAt(
          positionSeconds: 14.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch2',
          wordIndex: 0,
          startWordIndex: 0,
          endWordIndex: 0,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 13.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 3,
          startWordIndex: 0,
          endWordIndex: 3,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 2.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        isNull,
      );

      // At position 15.0s with 1.0s output latency, effective time is 15 - rate:
      //   0.75x -> 14.25s (ch2:0, sentence ch2 0..3)
      //   1.0x  -> 14.0s  (ch2:0, sentence ch2 0..3)
      //   1.5x  -> 13.5s  (ch1:3, sentence ch1 0..3)
      //   2.0x  -> 13.0s  (ch1:3, sentence ch1 0..3)
      expect(
        tracker.highlightAt(
          positionSeconds: 15.0,
          playbackRate: 0.75,
          mode: ReadAlongMode.sentence,
          outputLatencySeconds: 1.0,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch2',
          wordIndex: 0,
          startWordIndex: 0,
          endWordIndex: 3,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 15.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
          outputLatencySeconds: 1.0,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch2',
          wordIndex: 0,
          startWordIndex: 0,
          endWordIndex: 3,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 15.0,
          playbackRate: 1.5,
          mode: ReadAlongMode.sentence,
          outputLatencySeconds: 1.0,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 3,
          startWordIndex: 0,
          endWordIndex: 3,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 15.0,
          playbackRate: 2.0,
          mode: ReadAlongMode.word,
          outputLatencySeconds: 1.0,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 3,
          startWordIndex: 3,
          endWordIndex: 3,
        ),
      );

      // Invalid rate / negative or non-finite latency degrade safely.
      expect(
        tracker.highlightAt(
          positionSeconds: 14.1,
          playbackRate: 0,
          mode: ReadAlongMode.word,
          outputLatencySeconds: -5.0,
        )?.segmentId,
        'ch2',
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 14.1,
          playbackRate: double.nan,
          mode: ReadAlongMode.word,
          outputLatencySeconds: double.infinity,
        )?.segmentId,
        'ch2',
      );
    });
  });
}
