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

    struct Chapter: Sendable {
        let title: String
        let end: TimeInterval?
    }

    private var audioChapters: [AudiobookChapters.Chapter] = []
    private var ebookChapters: [String: Chapter] = [:]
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
            timeline.ebookChapters[segment.id] = Chapter(
                title: ReadAlongText.chapterTitle(for: segment, index: index),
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

    func chapter(at time: TimeInterval, duration: TimeInterval) -> Chapter? {
        if let index = audioChapters.lastIndex(where: { $0.startSeconds <= time }) {
            let end = audioChapters.indices.contains(index + 1) ? audioChapters[index + 1].startSeconds : duration
            return Chapter(title: audioChapters[index].title, end: end)
        }
        guard let word = ReadAlongTiming.word(at: time, in: denseWords) else { return nil }
        return ebookChapters[word.segmentId]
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
}
#endif
