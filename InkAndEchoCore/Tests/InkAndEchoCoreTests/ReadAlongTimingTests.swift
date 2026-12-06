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

    @Test func sentenceRangesMatchThePreviousReaderForTypicalProse() {
        let prose = "Mr. Grey said, “Wait… really?”  She nodded — her cafe\u{0301} was closed. “Let’s go,” he said."
        let words: [Substring] = prose.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let centers = words.map {
            prose.index($0.startIndex, offsetBy: $0.count / 2)
        }
        var legacy: [Range<Int>] = []
        prose.enumerateSubstrings(in: prose.startIndex..<prose.endIndex, options: .bySentences) { _, range, _, _ in
            let words = centers.indices.filter { range.contains(centers[$0]) }
            if let first = words.first, let last = words.last { legacy.append(first..<(last + 1)) }
        }
        let ranges = ReadAlongText.sentenceWordRanges(in: prose).map { $0.start..<$0.end }
        #expect(ranges == legacy)
        #expect(ranges.flatMap { Array($0) } == Array(tokenizeWords(prose).indices))
    }

    @Test func narratedEbookChapterTakesPriorityOverAudioMarkers() {
        let segment = TextSegment(id: "one", title: "The Garden", text: "")
        let aligned = ReadAlongTiming.Chapter(title: ReadAlongText.chapterLabel(for: segment, index: 0), end: 14)
        let fileChapters = [
            AudiobookChapters.Chapter(title: "Intro", startSeconds: 0),
            AudiobookChapters.Chapter(title: "File part", startSeconds: 8)
        ]
        let words = [DenseWord(start: 4, segmentId: segment.id, wordIndex: 0)]
        let chapters = [segment.id: aligned]
        #expect(ReadAlongTiming.chapter(
            at: 9, duration: 20, words: words, ebookChapters: chapters, audioChapters: fileChapters
        ) == .init(title: "Chapter 1 · The Garden", end: 14))
        #expect(ReadAlongTiming.chapter(
            at: 2, duration: 20, words: words, ebookChapters: chapters, audioChapters: fileChapters
        ) == .init(title: "Intro", end: 8))
        #expect(ReadAlongTiming.chapter(
            at: 9, duration: 20, words: [], ebookChapters: [:], audioChapters: fileChapters
        ) == .init(title: "File part", end: 20))
    }
}
