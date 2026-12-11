import Foundation
import InkAndEchoCore

/// Exports a sync from stored book files and saved progress.
@MainActor
enum SyncBackupExporter {
    private struct SavedPlace: Sendable {
        let segmentID: String
        let segmentWord: Int
        let visibleBookWord: Int?
        let audioSeconds: Double?
        let updatedAt: Date
    }

    static func storedSegments(for book: Book) async throws -> [TextSegment] {
        guard let url = book.resolvedEbookURL else { throw ImportServiceError.missingEbook }
        guard let importer = EBookImporterRegistry.importer(for: url) else { throw ImporterError.unsupportedFormat }
        return try await importer.importBook(from: url).segments
    }

    static func data(for book: Book) async throws -> Data {
        let segments = try await storedSegments(for: book)
        return try await data(for: book, input: AlignmentInput(segments: segments))
    }

    static func data(for book: Book, input: AlignmentInput) async throws -> Data {
        guard let audioURL = book.resolvedAudiobookURL else { throw AlignmentServiceError.missingFiles }
        guard let mapURL = book.resolvedAlignmentMapURL else { throw AlignmentServiceError.missingAlignment }
        let annotations = Annotation.shared(book.annotations, segments: input.segments)
        let savedPlace: SavedPlace? = book.consolidatedProgress().flatMap {
            guard let updatedAt = $0.savedPositionDate else { return nil }
            return SavedPlace(
                segmentID: $0.currentCFI, segmentWord: $0.firstWordIndex, visibleBookWord: $0.bookWordIndex,
                audioSeconds: $0.savedAudioSeconds, updatedAt: updatedAt
            )
        }
        return try await Self.encodeBackup(
            app: .current, audioURL: audioURL,
            duration: book.totalDurationSeconds, mapURL: mapURL, title: book.title, author: book.author,
            input: input, savedPlace: savedPlace, annotations: annotations
        )
    }

    nonisolated private static func encodeBackup(
        app: SyncBackup.App, audioURL: URL, duration: Double, mapURL: URL,
        title: String, author: String, input: AlignmentInput, savedPlace: SavedPlace?,
        annotations: [SharedAnnotation]
    ) async throws -> Data {
        let map = try AlignmentService.decodeAlignmentMap(at: mapURL)
        let chaptersURL = AudiobookChapters.sidecar(in: audioURL.deletingLastPathComponent())
        let chapters = try? AudiobookChapters.load(from: chaptersURL)
        let progress = savedPlace.flatMap { place -> SyncBackup.Progress? in
            var total = 0
            var anchor: Int?
            for segment in input.segments {
                let count = tokenizeWords(segment.text).count
                if segment.id == place.segmentID, place.segmentWord >= 0 {
                    anchor = total + min(place.segmentWord, count)
                }
                total += count
            }
            guard let word = place.visibleBookWord ?? anchor,
                  let percent = ReadingProgress.percent(position: word, total: total) else { return nil }
            return SyncBackup.Progress(
                wordIndex: min(word, total), audioSeconds: place.audioSeconds, percent: percent, updatedAt: place.updatedAt
            )
        }
        let backup = try SyncBackup.make(
            app: app, audioURL: audioURL, durationSeconds: duration,
            originalFileName: AudiobookSourceName.read(beside: audioURL),
            partsSha256: chapters?.validatedPartsSha256,
            alignment: map, title: title, author: author, input: input, progress: progress,
            annotations: annotations
        )
        return try backup.encoded()
    }
}
