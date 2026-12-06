import Foundation
import Testing
@testable import InkAndEchoCore

struct ReadAlongTimingTests {
    @Test func audibleTimeFollowsDenseWordsAcrossSentencesAndChapters() {
        let map = AlignmentMap(words: [], sentences: [], wordTimes: [
            SegmentWordTimes(segmentId: "two", wordIndices: [0], starts: [9]),
            SegmentWordTimes(segmentId: "one", wordIndices: [0, 1, 2, 3], starts: [2, 3, 5, 6])
        ], createdAt: .now, modelIdentifier: "test")
        let words = ReadAlongTiming.denseWords(in: map)
        let sentences = ReadAlongText.sentences(in: "First sentence. Second sentence.")
        #expect(ReadAlongTiming.word(at: 1, in: words) == nil)
        #expect(ReadAlongTiming.word(at: 4.99, in: words).flatMap {
            ReadAlongText.sentence(containing: $0.wordIndex, in: sentences)?.text
        } == "First sentence.")
        #expect(ReadAlongTiming.word(at: 5, in: words).flatMap {
            ReadAlongText.sentence(containing: $0.wordIndex, in: sentences)?.text
        } == "Second sentence.")
        #expect(ReadAlongTiming.word(at: 9, in: words)?.segmentId == "two")
    }

    @Test func paragraphBoundariesPreserveChapterWordIndices() {
        let sentences = ReadAlongText.sentences(in: "First sentence.\n\nSecond\nsentence. A third sentence.")
        #expect(sentences.map(\.wordRange) == [0..<2, 2..<4, 4..<7])
        #expect(ReadAlongText.sentence(containing: 3, in: sentences)?.text == "Second sentence.")
        #expect(ReadAlongText.sentence(containing: 7, in: sentences) == nil)
    }

    @Test func sentenceRangesUseTheAlignersWordSeparators() {
        let sentences = ReadAlongText.sentences(in: "First\u{200B}sentence. Second sentence.")
        #expect(sentences.map(\.wordRange) == [0..<2, 2..<4])
        #expect(sentences.map(\.text) == ["First sentence.", "Second sentence."])
    }
}
