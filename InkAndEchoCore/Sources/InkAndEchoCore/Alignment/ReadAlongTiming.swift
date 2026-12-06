import Foundation

public struct DenseWord: Sendable {
    public let start: TimeInterval
    public let segmentId: String
    public let wordIndex: Int
}

public enum ReadAlongTiming {
    public struct Chapter: Equatable, Sendable {
        public let title: String
        public let end: TimeInterval?

        public init(title: String, end: TimeInterval?) {
            self.title = title
            self.end = end
        }
    }

    public static func denseWords(in map: AlignmentMap) -> [DenseWord] {
        map.wordTimes.flatMap { times in
            zip(times.wordIndices, times.starts).map { wordIndex, start in
                DenseWord(start: start, segmentId: times.segmentId, wordIndex: wordIndex)
            }
        }.sorted { $0.start < $1.start }
    }

    /// Latest word at or before the audible playhead, with no active word during pre-roll.
    public static func word(at time: TimeInterval, in words: [DenseWord]) -> DenseWord? {
        guard let first = words.first, time >= first.start else { return nil }
        var lower = 0
        var upper = words.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if words[middle].start <= time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return words[lower - 1]
    }

    /// Use the narrated ebook chapter when alignment identifies one.
    /// File markers can still supply chapters in unaligned audio.
    public static func chapter(
        at time: TimeInterval, duration: TimeInterval, words: [DenseWord],
        ebookChapters: [String: Chapter], audioChapters: [AudiobookChapters.Chapter]
    ) -> Chapter? {
        if let activeWord = word(at: time, in: words), let chapter = ebookChapters[activeWord.segmentId] {
            return chapter
        }
        guard let index = audioChapters.lastIndex(where: { $0.startSeconds <= time }) else { return nil }
        let end = audioChapters.indices.contains(index + 1) ? audioChapters[index + 1].startSeconds : duration
        return Chapter(title: audioChapters[index].title, end: end)
    }
}

public enum ReadAlongText {
    public struct Sentence: Sendable {
        public let wordRange: Range<Int>
        public let text: String
    }

    /// Importers separate paragraphs with blank lines. Collapse internal whitespace so
    /// line breaks within prose don't take up extra space on a reader page.
    public static func paragraphs(in text: String) -> [String] {
        text.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .map { $0.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) }
    }

    /// Sentence ranges in the reader's word-index space, with an exclusive end.
    /// Narration consumers look these up via dense words since sparse sentence
    /// anchors can advance before the narrator finishes speaking.
    public static func sentenceWordRanges(in text: String) -> [(start: Int, end: Int)] {
        var wordCenters: [String.Index] = []
        var wordStart: String.Index?
        var wordLength = 0
        let scalars = text.unicodeScalars
        for index in scalars.indices {
            if wordSeparators.contains(scalars[index]) {
                if let start = wordStart {
                    wordCenters.append(scalars.index(start, offsetBy: wordLength / 2))
                    wordStart = nil
                }
            } else {
                if wordStart == nil {
                    wordStart = index
                    wordLength = 0
                }
                wordLength += 1
            }
        }
        if let start = wordStart {
            wordCenters.append(scalars.index(start, offsetBy: wordLength / 2))
        }

        var ranges: [(start: Int, end: Int)] = []
        var word = 0
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.bySentences, .substringNotRequired]) {
            _, range, _, _ in
            while word < wordCenters.count, wordCenters[word] < range.lowerBound { word += 1 }
            let start = word
            while word < wordCenters.count, wordCenters[word] < range.upperBound { word += 1 }
            if word > start { ranges.append((start, word)) }
        }
        return ranges
    }

    public static func chapterTitle(for segment: TextSegment, index: Int) -> String {
        let title = segment.title?.trimmingCharacters(in: .whitespaces) ?? ""
        if !title.isEmpty { return shortenedTitle(title) }
        let firstLine = segment.text.components(separatedBy: .newlines)
            .first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
        let trimmed = firstLine.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "Chapter \(index + 1)" : shortenedTitle(trimmed)
    }

    public static func chapterLabel(for segment: TextSegment, index: Int) -> String {
        let title = chapterTitle(for: segment, index: index)
        return title.lowercased().hasPrefix("chapter ") ? title : "Chapter \(index + 1) · \(title)"
    }

    /// Extract chapter-global ranges without counting paragraph separators as words.
    public static func sentences(in text: String) -> [Sentence] {
        var sentences: [Sentence] = []
        var paragraphStart = 0
        for paragraph in paragraphs(in: text) {
            let words = tokenizeWords(paragraph)
            for range in sentenceWordRanges(in: paragraph) where range.end <= words.count {
                let start = paragraphStart + range.start
                let end = paragraphStart + range.end
                sentences.append(Sentence(
                    wordRange: start..<end,
                    text: words[range.start..<range.end].joined(separator: " ")
                ))
            }
            paragraphStart += words.count
        }
        return sentences
    }

    public static func sentence(containing wordIndex: Int, in sentences: [Sentence]) -> Sentence? {
        var lower = 0
        var upper = sentences.count
        while lower < upper {
            let middle = (lower + upper) / 2
            let sentence = sentences[middle]
            if wordIndex < sentence.wordRange.lowerBound {
                upper = middle
            } else if wordIndex >= sentence.wordRange.upperBound {
                lower = middle + 1
            } else {
                return sentence
            }
        }
        return nil
    }

    private static func shortenedTitle(_ title: String) -> String {
        title.count > 60 ? String(title.prefix(60)) + "…" : title
    }
}
