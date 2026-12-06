#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import Foundation
import InkAndEchoCore

/// Metadata is prepared once for the loaded audiobook on demand, off the
/// main actor. The watch uses the same dense-word clock as the reader.
struct PhoneWatchTimeline: Sendable {
    struct Source: Equatable, Sendable {
        let audioFileRevision: Int
        let audioURL: URL
        let ebookURL: URL?
        let alignmentURL: URL?
        let alignmentModifiedAt: Date?
    }

    private var audioChapters: [AudiobookChapters.Chapter] = []
    private var ebookChapters: [String: ReadAlongTiming.Chapter] = [:]
    private var sentences: [String: [ReadAlongText.Sentence]] = [:]
    private var denseWords: [DenseWord] = []

    static func load(_ source: Source) async -> PhoneWatchTimeline {
        async let audioChapters = loadAudioChapters(from: source.audioURL)
        var timeline = await loadAlignment(from: source)
        timeline.audioChapters = await audioChapters
        return timeline
    }

    private static func loadAlignment(from source: Source) async -> PhoneWatchTimeline {
        var timeline = PhoneWatchTimeline()
        guard let mapURL = source.alignmentURL, let ebookURL = source.ebookURL,
              let map = await AlignmentService.loadAlignmentMap(at: mapURL), !map.wordTimes.isEmpty,
              let importer = EBookImporterRegistry.importer(for: ebookURL),
              let imported = try? await importer.importBook(from: ebookURL) else { return timeline }

        var ends: [String: TimeInterval] = [:]
        for anchor in map.words {
            ends[anchor.segmentId] = max(ends[anchor.segmentId, default: 0], anchor.endSeconds)
        }
        for (index, segment) in imported.segments.enumerated() {
            guard !Task.isCancelled else { return PhoneWatchTimeline() }
            timeline.ebookChapters[segment.id] = ReadAlongTiming.Chapter(
                title: ReadAlongText.chapterLabel(for: segment, index: index),
                end: ends[segment.id]
            )
            timeline.sentences[segment.id] = ReadAlongText.sentences(in: segment.text)
        }
        timeline.denseWords = ReadAlongTiming.denseWords(in: map)
        return timeline
    }

    private static func loadAudioChapters(from url: URL) async -> [AudiobookChapters.Chapter] {
        let sidecar = AudiobookChapters.sidecar(in: url.deletingLastPathComponent())
        if let stored = try? AudiobookChapters.load(from: sidecar), !stored.chapters.isEmpty {
            return stored.chapters.sorted { $0.startSeconds < $1.startSeconds }
        }

        let asset = AVURLAsset(url: url)
        guard let groups = try? await asset.loadChapterMetadataGroups(
            bestMatchingPreferredLanguages: Locale.preferredLanguages
        ) else { return [] }
        var chapters: [AudiobookChapters.Chapter] = []
        for (index, group) in groups.enumerated() {
            let start = group.timeRange.start.seconds
            guard start.isFinite, start >= 0 else { continue }
            let titleItem = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first
            let title = try? await titleItem?.load(.stringValue)
            chapters.append(.init(title: title ?? "Chapter \(index + 1)", startSeconds: start))
        }
        return chapters.sorted { $0.startSeconds < $1.startSeconds }
    }

    func chapter(at time: TimeInterval, duration: TimeInterval) -> ReadAlongTiming.Chapter? {
        ReadAlongTiming.chapter(
            at: time, duration: duration, words: denseWords,
            ebookChapters: ebookChapters, audioChapters: audioChapters
        )
    }

    func readAlong(at time: TimeInterval) -> WatchReadAlong {
        guard !denseWords.isEmpty else { return .alignmentRequired }
        guard let word = ReadAlongTiming.word(at: time, in: denseWords),
              let segmentSentences = sentences[word.segmentId],
              let sentence = ReadAlongText.sentence(containing: word.wordIndex, in: segmentSentences) else {
            return .waitingForNarration
        }
        return .sentence(sentence.text)
    }

    func downloadChapters(duration: TimeInterval) -> [WatchDownloadChapter] {
        var chapters: [WatchDownloadChapter] = []
        var activeSegment: String?
        for word in denseWords where word.start.isFinite && word.start >= 0 && word.start < duration {
            guard word.segmentId != activeSegment, let aligned = ebookChapters[word.segmentId] else { continue }
            activeSegment = word.segmentId
            if let last = chapters.last, word.start <= last.start { continue }
            chapters.append(WatchDownloadChapter(title: aligned.title, start: word.start))
        }
        let alignedStart = chapters.first?.start ?? duration
        var fileChapters: [WatchDownloadChapter] = []
        for chapter in audioChapters where chapter.startSeconds.isFinite &&
            chapter.startSeconds >= 0 && chapter.startSeconds < alignedStart {
            if let last = fileChapters.last, chapter.startSeconds <= last.start { continue }
            fileChapters.append(WatchDownloadChapter(title: chapter.title, start: chapter.startSeconds))
        }
        return fileChapters + chapters
    }

    func downloadSentences(duration: TimeInterval) throws -> [WatchSentenceCue] {
        var cues: [WatchSentenceCue] = []
        var activeSegment: String?
        var activeSentence: ReadAlongText.Sentence?
        var start: TimeInterval = 0

        for word in denseWords where word.start.isFinite && word.start >= 0 && word.start < duration {
            if word.segmentId == activeSegment, activeSentence?.wordRange.contains(word.wordIndex) == true { continue }
            try Task.checkCancellation()
            if let activeSentence, word.start > start {
                cues.append(WatchSentenceCue(start: start, end: word.start, text: activeSentence.text))
            }
            activeSegment = word.segmentId
            activeSentence = sentences[word.segmentId].flatMap {
                ReadAlongText.sentence(containing: word.wordIndex, in: $0)
            }
            start = word.start
        }
        if let activeSentence, duration > start {
            cues.append(WatchSentenceCue(start: start, end: duration, text: activeSentence.text))
        }
        return cues
    }
}
#endif
