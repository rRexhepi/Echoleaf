#if os(iOS) && !targetEnvironment(macCatalyst)
import AVFoundation
import InkAndEchoCore

struct CarPlayChapters: Equatable, Sendable {
    let bookID: UUID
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
        var starts: [String: TimeInterval] = [:]
        for word in map.words where word.startSeconds.isFinite {
            starts[word.segmentId] = min(starts[word.segmentId] ?? .infinity, word.startSeconds)
        }
        let chapters: [AudiobookChapters.Chapter] = ebook.segments.enumerated().compactMap { index, segment in
            guard let start = starts[segment.id] else { return nil }
            return .init(title: chapterTitle(segment.title, index: index), startSeconds: start)
        }
        return playable(chapters)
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
