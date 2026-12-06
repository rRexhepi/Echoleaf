#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import InkAndEchoCore

struct CarPlayChapters: Equatable, Sendable {
    let bookID: UUID
    let audioFileRevision: Int
    let audioURL: URL
    let ebookURL: URL?
    let alignmentURL: URL?
    let duration: TimeInterval

    func load() async -> [AudiobookChapters.Chapter] {
        let sidecar = AudiobookChapters.sidecar(in: audioURL.deletingLastPathComponent())
        if let stitched = try? AudiobookChapters.load(from: sidecar) {
            let chapters = playable(stitched.chapters)
            if !chapters.isEmpty { return chapters }
        }

        // An ordinary single-file M4B can have its own titled chapters.
        let asset = AVURLAsset(url: audioURL)
        let locales = (try? await asset.load(.availableChapterLocales)) ?? []
        let languages = Locale.preferredLanguages + locales.map(\.identifier)
        if !locales.isEmpty,
           let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: languages) {
            var embedded: [AudiobookChapters.Chapter] = []
            for (index, group) in groups.enumerated() {
                let metadata = group.items.first { $0.commonKey == .commonKeyTitle }
                let title = try? await metadata?.load(.stringValue)
                embedded.append(.init(title: chapterTitle(title, index: index), startSeconds: group.timeRange.start.seconds))
            }
            let chapters = playable(embedded)
            if !chapters.isEmpty { return chapters }
        }

        // If the audio has no own markers, use the synced ebook's chapter titles and times.
        guard !Task.isCancelled, let alignmentURL, let ebookURL,
              let map = try? AlignmentService.decodeAlignmentMap(at: alignmentURL),
              let importer = EBookImporterRegistry.importer(for: ebookURL),
              let ebook = try? await importer.importBook(from: ebookURL) else { return [] }
        let anchors = Dictionary(grouping: map.words.filter { $0.startSeconds.isFinite && $0.startSeconds >= 0 }, by: \.segmentId)
        var chapters: [AudiobookChapters.Chapter] = []
        var previousStart = -Double.infinity
        for segment in ebook.segments {
            guard let words = anchors[segment.id], let start = alignedStart(words),
                  start > previousStart, start < duration else { continue }
            chapters.append(.init(title: chapterTitle(segment.title, index: chapters.count), startSeconds: start))
            previousStart = start
        }
        return chapters
    }

    private func alignedStart(_ words: [WordAnchor]) -> TimeInterval? {
        // Read the opening anchors in text order. A lone early match can
        // land in the preceding chapter, even when nearby words align well.
        let reliable = words.filter { $0.confidence >= Float(AlignmentMap.roughMatchThreshold) }
        let opening = Array((reliable.isEmpty ? words : reliable).sorted { $0.wordIndex < $1.wordIndex }.prefix(3))
        guard let first = opening.first else { return nil }
        guard opening.count >= 2 else { return first.startSeconds }
        let second = opening[1]
        if first.startSeconds > second.startSeconds { return second.startSeconds }
        guard opening.count == 3 else { return first.startSeconds }
        let third = opening[2]
        let secondsPerWord = (third.startSeconds - second.startSeconds) / Double(max(1, third.wordIndex - second.wordIndex))
        let expectedGap = secondsPerWord * Double(max(1, second.wordIndex - first.wordIndex))
        if secondsPerWord > 0, second.startSeconds - first.startSeconds > max(8, 4 * expectedGap) {
            return second.startSeconds
        }
        return first.startSeconds
    }

    private func playable(_ candidates: [AudiobookChapters.Chapter]) -> [AudiobookChapters.Chapter] {
        var starts: Set<TimeInterval> = []
        return candidates.filter { $0.startSeconds.isFinite && $0.startSeconds >= 0 && $0.startSeconds < duration }
            .sorted { $0.startSeconds < $1.startSeconds }
            .filter { starts.insert($0.startSeconds).inserted }
    }

    private func chapterTitle(_ title: String?, index: Int) -> String {
        guard let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else {
            return "Chapter \(index + 1)"
        }
        return title
    }
}
#endif
