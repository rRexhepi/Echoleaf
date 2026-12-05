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
  final words = tokenizeWords(text);
  final out = <AudioWord>[];
  var t = startAt;
  for (final w in words) {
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

void main() {
  group('ReadAlongMode.parse', () {
    test('defaults to sentence when unset or unrecognized', () {
      expect(ReadAlongMode.parse(null), ReadAlongMode.sentence);
      expect(ReadAlongMode.parse(''), ReadAlongMode.sentence);
      expect(ReadAlongMode.parse('unknown'), ReadAlongMode.sentence);
    });

    test('parses off, word, and sentence', () {
      expect(ReadAlongMode.parse('off'), ReadAlongMode.off);
      expect(ReadAlongMode.parse('word'), ReadAlongMode.word);
      expect(ReadAlongMode.parse('sentence'), ReadAlongMode.sentence);
    });
  });

  group('ReadAlongTracker defensive handling', () {
    test('returns null in off mode, pre-roll, negative, or non-finite time', () {
      const seg = TextSegment(
        id: 'ch1',
        text: 'Alpha beta gamma delta epsilon.',
      );
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 1,
            startSeconds: 10.0,
            endSeconds: 10.4,
            audioIndex: 0,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 4,
            startSeconds: 13.0,
            endSeconds: 13.4,
            audioIndex: 3,
            confidence: 1.0,
          ),
        ],
        sentences: const [
          SentenceAnchor(
            segmentId: 'ch1',
            sentenceIndex: 0,
            startSeconds: 10.0,
            endSeconds: 13.4,
          ),
        ],
        audioWordStarts: const [10.0, 11.0, 12.0, 13.0],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: const [seg]);

      expect(
        tracker.highlightAt(
          positionSeconds: 11.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.off,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 9.99,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 9.99,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: -1.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: double.nan,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        isNull,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: double.infinity,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        isNull,
      );
    });

    test('filters non-finite, negative, out-of-bounds, and unknown anchors', () {
      const seg = TextSegment(id: 'ch1', text: 'One two three four.');
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 0,
            startSeconds: double.nan,
            endSeconds: 1.0,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 1,
            startSeconds: -2.0,
            endSeconds: 1.0,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 2,
            startSeconds: double.infinity,
            endSeconds: double.infinity,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'missing',
            wordIndex: 0,
            startSeconds: 1.0,
            endSeconds: 1.5,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 99,
            startSeconds: 2.0,
            endSeconds: 2.5,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 1,
            startSeconds: 5.0,
            endSeconds: 4.0, // inverted end sanitized to 5.0
            confidence: 1.0,
          ),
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
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: const [seg]);

      expect(
        tracker.highlightAt(
          positionSeconds: 4.9,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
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

  group('Word mode interpolation', () {
    test('interpolates linearly between real anchors when audioWordStarts is empty', () {
      const seg = TextSegment(
        id: 'ch1',
        text: 'w0 w1 w2 w3 w4 w5 w6 w7 w8 w9 w10',
      );
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 2,
            startSeconds: 10.0,
            endSeconds: 10.5,
            audioIndex: -1,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 7,
            startSeconds: 15.0,
            endSeconds: 15.5,
            audioIndex: -1,
            confidence: 1.0,
          ),
        ],
        sentences: const [],
        audioWordStarts: const [],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: const [seg]);

      // 5 words over 5 seconds -> 1 word per second (2..6 before 15.0, 7 at 15.0).
      for (var step = 0; step <= 5; step++) {
        final h = tracker.highlightAt(
          positionSeconds: 10.0 + step,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        );
        expect(
          h,
          ReadAlongHighlight(
            segmentId: 'ch1',
            wordIndex: 2 + step,
            startWordIndex: 2 + step,
            endWordIndex: 2 + step,
          ),
        );
      }
      // Tail parks on the last real anchor without unbounded extrapolation.
      expect(
        tracker.highlightAt(
          positionSeconds: 40.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 7,
          startWordIndex: 7,
          endWordIndex: 7,
        ),
      );
    });

    test('uses audioWordStarts pacing across pauses between anchors', () {
      const seg = TextSegment(
        id: 'ch1',
        text: 'w0 w1 w2 w3 w4 w5 w6 w7 w8 w9 w10',
      );
      // Narrator says audio words 0..2 rapidly (10..11s), pauses 8s, then
      // speaks audio words 3..4 (19..20s).
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 0,
            startSeconds: 10.0,
            endSeconds: 10.4,
            audioIndex: 0,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 4,
            startSeconds: 20.0,
            endSeconds: 20.4,
            audioIndex: 4,
            confidence: 1.0,
          ),
        ],
        sentences: const [],
        audioWordStarts: const [10.0, 10.5, 11.0, 19.0, 20.0],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: const [seg]);

      // At 11.0s (audioIndex 2), we are already at word 2 (linear time would
      // wrongly still be at word 0!).
      expect(
        tracker.highlightAt(
          positionSeconds: 11.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        2,
      );
      // At 19.0s (audioIndex 3), we advance to word 3.
      expect(
        tracker.highlightAt(
          positionSeconds: 19.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        3,
      );
    });

    test('advances tail words via audioWordStarts and clamps to segment end', () {
      const seg = TextSegment(id: 'ch1', text: 'w0 w1 w2 w3 w4 w5');
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 3,
            startSeconds: 3.0,
            endSeconds: 3.5,
            audioIndex: 3,
            confidence: 1.0,
          ),
        ],
        sentences: const [],
        // Extra trailing audio words (outro) past the 6-word segment.
        audioWordStarts: const [0.0, 1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: const [seg]);

      expect(
        tracker.highlightAt(
          positionSeconds: 4.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        4,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 9.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        5, // clamped to last word in segment (wordCount - 1)
      );
    });

    test('guards against abridged cuts instead of sprinting through skipped words', () {
      final words = List.generate(120, (i) => 'word$i').join(' ');
      final seg = TextSegment(id: 'ch1', text: words);
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 5,
            startSeconds: 10.0,
            endSeconds: 10.4,
            confidence: 1.0,
          ),
          // 100 book words crossed in 1 second -> abridged cut.
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 105,
            startSeconds: 11.0,
            endSeconds: 11.4,
            confidence: 1.0,
          ),
        ],
        sentences: const [],
        audioWordStarts: const [],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: [seg]);

      expect(
        tracker.highlightAt(
          positionSeconds: 10.5,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        5,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 11.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        )?.wordIndex,
        105,
      );
    });
  });

  group('Sentence mode, Dart maps, and Apple-imported maps', () {
    test('uses direct sentence index for Dart-produced maps and covers unanchored sentences', () {
      const text =
          'The chronometer chimed softly. '
          'He ran. '
          'Pemberton entered the conservatory quickly.';
      const seg = TextSegment(id: 'ch1', text: text);
      final audio = _narrate(text, wordSec: 0.4, gapSec: 0.1, startAt: 2.0);
      final map = const Aligner().align(audio: audio, segments: const [seg]);
      final ranges = sentenceWordRanges(text);

      // Confirm sentence 1 ("He ran.") has no anchors of its own (all short words).
      expect(ranges.length, 3);
      expect(map.sentences.any((s) => s.sentenceIndex == 1), isFalse);

      final tracker = ReadAlongTracker(map, segments: const [seg]);

      // Sentence 0: words 0..3
      final s0 = tracker.highlightAt(
        positionSeconds: 2.5,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      );
      expect(s0, isNotNull);
      expect(s0!.segmentId, 'ch1');
      expect(s0.startWordIndex, ranges[0].start);
      expect(s0.endWordIndex, ranges[0].end - 1);
      expect(s0.wordIndex, inInclusiveRange(s0.startWordIndex, s0.endWordIndex));

      // Sentence 1 ("He ran.", words 4..5 at 4.0s..4.9s): unanchored gap resolves
      // to sentence 1 via interpolated word!
      final s1 = tracker.highlightAt(
        positionSeconds: 4.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      );
      expect(s1, isNotNull);
      expect(s1!.startWordIndex, ranges[1].start);
      expect(s1.endWordIndex, ranges[1].end - 1);
      expect(s1.wordIndex, inInclusiveRange(s1.startWordIndex, s1.endWordIndex));

      // Sentence 2: words 6..10
      final s2 = tracker.highlightAt(
        positionSeconds: 6.5,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      );
      expect(s2, isNotNull);
      expect(s2!.startWordIndex, ranges[2].start);
      expect(s2.endWordIndex, ranges[2].end - 1);
      expect(s2.wordIndex, inInclusiveRange(s2.startWordIndex, s2.endWordIndex));
    });

    test('supports sentence-only maps without word anchors', () {
      const seg = TextSegment(
        id: 'ch1',
        text: 'First sentence here. Second sentence follows.',
      );
      final map = AlignmentMap(
        words: const [],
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
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: const [seg]);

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
      // Holds previous sentence in gap and after tail.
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

    test('maps imported Apple sentence anchors via timed words and never selects unrelated Dart sentence by index', () {
      // Three Dart sentences:
      //   0: words 0..3 ("One two three four.")
      //   1: words 4..7 ("Five six seven eight.")
      //   2: words 8..11 ("Nine ten eleven twelve.")
      const seg = TextSegment(
        id: 'story_0',
        text: 'One two three four. Five six seven eight. Nine ten eleven twelve.',
      );
      final appleMap = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'story_0',
            wordIndex: 1, // inside Dart sentence 0
            startSeconds: 10.0,
            endSeconds: 10.5,
            audioIndex: 0,
            confidence: 0.99,
          ),
          WordAnchor(
            segmentId: 'story_0',
            wordIndex: 6, // inside Dart sentence 1
            startSeconds: 20.0,
            endSeconds: 20.5,
            audioIndex: 5,
            confidence: 0.99,
          ),
        ],
        sentences: const [
          // Apple ICU sentenceIndex 2 (would wrongly point at Dart sentence 2
          // if looked up by index!) actually encloses word 1 (Dart sentence 0).
          SentenceAnchor(
            segmentId: 'story_0',
            sentenceIndex: 2,
            startSeconds: 10.0,
            endSeconds: 10.5,
          ),
          // Unmatched imported anchor: no word anchor lies in [15.0, 15.5],
          // yet its sentenceIndex (2) is in-bounds for Dart sentences. It MUST
          // NOT select Dart sentence 2 ("Nine ten eleven twelve.").
          SentenceAnchor(
            segmentId: 'story_0',
            sentenceIndex: 2,
            startSeconds: 15.0,
            endSeconds: 15.5,
          ),
          // Out-of-bounds Apple ICU sentenceIndex 99 encloses word 6 (Dart
          // sentence 1).
          SentenceAnchor(
            segmentId: 'story_0',
            sentenceIndex: 99,
            startSeconds: 20.0,
            endSeconds: 20.5,
          ),
        ],
        audioWordStarts: const [10.0, 12.0, 14.0, 16.0, 18.0, 20.0],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'openai_whisper-base.en',
      );
      final tracker = ReadAlongTracker(appleMap, segments: const [seg]);

      // At 10.2s: resolves to Dart sentence 0 (words 0..3), NOT sentence 2.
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

      // At 15.2s (inside the unmatched imported anchor): falls back to
      // interpolated word (~3 in Dart sentence 0), NEVER unrelated sentence 2!
      final atUnmatched = tracker.highlightAt(
        positionSeconds: 15.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      );
      expect(atUnmatched, isNotNull);
      expect(atUnmatched!.startWordIndex, 0);
      expect(atUnmatched.endWordIndex, 3);

      // At 20.2s: resolves to Dart sentence 1 (words 4..7).
      expect(
        tracker.highlightAt(
          positionSeconds: 20.2,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'story_0',
          wordIndex: 6,
          startWordIndex: 4,
          endWordIndex: 7,
        ),
      );
    });

    test('maps bundled Apple demo book (The Selfish Giant) monotonically without index drift', () async {
      final epub = File('../App/DemoBook/demo-book.epub');
      final alignFile = File('../App/DemoBook/demo-alignment.json');
      expect(epub.existsSync(), isTrue);
      expect(alignFile.existsSync(), isTrue);

      final book = await EPUBImporter().importBook(epub);
      final map = AlignmentMap.fromJsonString(alignFile.readAsStringSync());
      final seg = book.segments.single;
      final wordCount = tokenizeWords(seg.text).length;
      final dartRanges = sentenceWordRanges(seg.text);

      // Verify the fixture still exercises the Apple/Dart sentence mismatch.
      expect(seg.id, 'story_0');
      expect(map.sentences.length, greaterThan(dartRanges.length));

      final tracker = ReadAlongTracker(map, segments: book.segments);

      // Pre-roll before first anchor at 19.48s.
      expect(
        tracker.highlightAt(
          positionSeconds: 5.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        isNull,
      );

      // Walk the full narration in 1-second steps: sentence and word indices
      // must remain valid, in-bounds, and monotonically non-decreasing.
      var prevWord = -1;
      var prevSentenceStart = -1;
      final seenSentences = <int>{};
      for (var t = 20.0; t <= 600.0; t += 1.0) {
        final h = tracker.highlightAt(
          positionSeconds: t,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        );
        expect(h, isNotNull, reason: 't=$t');
        expect(h!.segmentId, 'story_0');
        expect(h.startWordIndex, greaterThanOrEqualTo(0));
        expect(h.endWordIndex, lessThan(wordCount));
        expect(
          h.wordIndex,
          inInclusiveRange(h.startWordIndex, h.endWordIndex),
          reason: 't=$t',
        );
        expect(h.wordIndex, greaterThanOrEqualTo(prevWord), reason: 't=$t');
        expect(
          h.startWordIndex,
          greaterThanOrEqualTo(prevSentenceStart),
          reason: 't=$t',
        );
        prevWord = h.wordIndex;
        prevSentenceStart = h.startWordIndex;
        seenSentences.add(h.startWordIndex);
      }

      // Opening sentence starts at 0, closing sentence reaches the end.
      final first = tracker.highlightAt(
        positionSeconds: 20.0,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect(first.startWordIndex, dartRanges.first.start);
      expect(first.endWordIndex, dartRanges.first.end - 1);

      final last = tracker.highlightAt(
        positionSeconds: 593.0,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      )!;
      expect(last.startWordIndex, dartRanges.last.start);
      expect(last.endWordIndex, dartRanges.last.end - 1);
      expect(seenSentences.length, greaterThan(80));
    });
  });

  group('Seeking, playback rate changes, and latency compensation', () {
    const seg = TextSegment(
      id: 'ch1',
      text: 'Alpha beta gamma delta. Epsilon zeta eta theta. Iota kappa lambda mu.',
    );
    final map = AlignmentMap(
      words: const [
        WordAnchor(
          segmentId: 'ch1',
          wordIndex: 0,
          startSeconds: 10.0,
          endSeconds: 10.5,
          confidence: 1.0,
        ),
        WordAnchor(
          segmentId: 'ch1',
          wordIndex: 4,
          startSeconds: 14.0,
          endSeconds: 14.5,
          confidence: 1.0,
        ),
        WordAnchor(
          segmentId: 'ch1',
          wordIndex: 8,
          startSeconds: 18.0,
          endSeconds: 18.5,
          confidence: 1.0,
        ),
        WordAnchor(
          segmentId: 'ch1',
          wordIndex: 11,
          startSeconds: 21.0,
          endSeconds: 21.5,
          confidence: 1.0,
        ),
      ],
      sentences: const [
        SentenceAnchor(
          segmentId: 'ch1',
          sentenceIndex: 0,
          startSeconds: 10.0,
          endSeconds: 13.5,
        ),
        SentenceAnchor(
          segmentId: 'ch1',
          sentenceIndex: 1,
          startSeconds: 14.0,
          endSeconds: 17.5,
        ),
        SentenceAnchor(
          segmentId: 'ch1',
          sentenceIndex: 2,
          startSeconds: 18.0,
          endSeconds: 21.5,
        ),
      ],
      createdAt: DateTime.utc(2026),
      modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
    );
    final tracker = ReadAlongTracker(map, segments: const [seg]);

    test('arbitrary forward and backward seeks are stateless and deterministic', () {
      for (final mode in [ReadAlongMode.word, ReadAlongMode.sentence]) {
        final at11 = tracker.highlightAt(
          positionSeconds: 11.2,
          playbackRate: 1.0,
          mode: mode,
        );
        final at19 = tracker.highlightAt(
          positionSeconds: 19.2,
          playbackRate: 1.0,
          mode: mode,
        );
        // Seek backward into pre-roll, then back to 11.2 and 19.2.
        expect(
          tracker.highlightAt(
            positionSeconds: 2.0,
            playbackRate: 1.0,
            mode: mode,
          ),
          isNull,
        );
        expect(
          tracker.highlightAt(
            positionSeconds: 11.2,
            playbackRate: 1.0,
            mode: mode,
          ),
          at11,
        );
        expect(
          tracker.highlightAt(
            positionSeconds: 19.2,
            playbackRate: 1.0,
            mode: mode,
          ),
          at19,
        );
      }
    });

    test('stays accurate across 0.75x, 1x, 1.5x, and 2x rates with and without latency', () {
      const rates = [0.75, 1.0, 1.5, 2.0];

      // With zero output latency, source audio position is independent of rate.
      final baselineWord = tracker.highlightAt(
        positionSeconds: 15.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.word,
      );
      final baselineSentence = tracker.highlightAt(
        positionSeconds: 15.2,
        playbackRate: 1.0,
        mode: ReadAlongMode.sentence,
      );
      for (final rate in rates) {
        expect(
          tracker.highlightAt(
            positionSeconds: 15.2,
            playbackRate: rate,
            mode: ReadAlongMode.word,
          ),
          baselineWord,
        );
        expect(
          tracker.highlightAt(
            positionSeconds: 15.2,
            playbackRate: rate,
            mode: ReadAlongMode.sentence,
          ),
          baselineSentence,
        );
      }

      // With 1.0s output latency, effective time is position - latency * rate:
      // At position 15.0s:
      //   0.75x -> 14.25s (word 4, sentence 1)
      //   1.0x  -> 14.0s  (word 4, sentence 1)
      //   1.5x  -> 13.5s  (word 3, sentence 0)
      //   2.0x  -> 13.0s  (word 3, sentence 0)
      expect(
        tracker.highlightAt(
          positionSeconds: 15.0,
          playbackRate: 0.75,
          mode: ReadAlongMode.sentence,
          outputLatencySeconds: 1.0,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 4,
          startWordIndex: 4,
          endWordIndex: 7,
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

      // Invalid rate / negative latency degrade safely.
      expect(
        tracker.highlightAt(
          positionSeconds: 15.2,
          playbackRate: 0,
          mode: ReadAlongMode.word,
          outputLatencySeconds: -5.0,
        ),
        baselineWord,
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 15.2,
          playbackRate: double.nan,
          mode: ReadAlongMode.word,
          outputLatencySeconds: double.infinity,
        ),
        baselineWord,
      );
    });
  });

  group('Cross-chapter and segment-optional behavior', () {
    test('interpolates across chapter boundaries and skips empty segments', () {
      const segments = [
        TextSegment(id: 'ch1', text: 'One two three four.'),
        TextSegment(id: 'img', text: '   '),
        TextSegment(id: 'ch2', text: 'Five six seven eight.'),
      ];
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 2, // global 2
            startSeconds: 10.0,
            endSeconds: 10.5,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch2',
            wordIndex: 2, // global 6 (4 words in ch1 + 2 in ch2)
            startSeconds: 14.0,
            endSeconds: 14.5,
            confidence: 1.0,
          ),
        ],
        sentences: const [],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map, segments: segments);

      // 4 words across 4 seconds:
      // 10.0 -> ch1:2, 11.0 -> ch1:3, 12.0 -> ch2:0, 13.0 -> ch2:1, 14.0 -> ch2:2
      expect(
        tracker.highlightAt(
          positionSeconds: 11.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 3,
          startWordIndex: 3,
          endWordIndex: 3,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 12.1,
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
          positionSeconds: 12.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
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
          positionSeconds: 13.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch2',
          wordIndex: 1,
          startWordIndex: 1,
          endWordIndex: 1,
        ),
      );
    });

    test('works defensively when constructed with AlignmentMap only (no segments)', () {
      final map = AlignmentMap(
        words: const [
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 2,
            startSeconds: 10.0,
            endSeconds: 10.5,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch1',
            wordIndex: 6,
            startSeconds: 14.0,
            endSeconds: 14.5,
            confidence: 1.0,
          ),
          WordAnchor(
            segmentId: 'ch2',
            wordIndex: 1,
            startSeconds: 20.0,
            endSeconds: 20.5,
            confidence: 1.0,
          ),
        ],
        sentences: const [
          SentenceAnchor(
            segmentId: 'ch1',
            sentenceIndex: 0,
            startSeconds: 10.0,
            endSeconds: 14.5,
          ),
        ],
        createdAt: DateTime.utc(2026),
        modelIdentifier: 'sherpa-onnx-whisper-base.en-int8',
      );
      final tracker = ReadAlongTracker(map);

      // Same-segment word interpolation still works.
      expect(
        tracker.highlightAt(
          positionSeconds: 12.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 4,
          startWordIndex: 4,
          endWordIndex: 4,
        ),
      );
      // Sentence mode falls back to anchor span inside sentence interval.
      expect(
        tracker.highlightAt(
          positionSeconds: 12.1,
          playbackRate: 1.0,
          mode: ReadAlongMode.sentence,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 4,
          startWordIndex: 2,
          endWordIndex: 6,
        ),
      );
      // Cross-chapter without segment word counts stays pinned to ch1:6 until 20.0.
      expect(
        tracker.highlightAt(
          positionSeconds: 17.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch1',
          wordIndex: 6,
          startWordIndex: 6,
          endWordIndex: 6,
        ),
      );
      expect(
        tracker.highlightAt(
          positionSeconds: 20.0,
          playbackRate: 1.0,
          mode: ReadAlongMode.word,
        ),
        const ReadAlongHighlight(
          segmentId: 'ch2',
          wordIndex: 1,
          startWordIndex: 1,
          endWordIndex: 1,
        ),
      );
    });
  });
}
