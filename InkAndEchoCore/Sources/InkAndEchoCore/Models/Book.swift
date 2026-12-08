import Foundation
import SwiftData

/// Live model — the V3 class, re-exported under its plain name. See
/// SchemaVersions.swift for the versioning rules before changing anything.
public typealias Book = InkAndEchoSchemaV3.Book

public extension Book {
    /// Older stores can contain progress rows that predate a reliable inverse.
    @MainActor
    func savedProgressRows() throws -> [ReadingProgress] {
        guard let modelContext else { return [] }
        let bookID = id
        let descriptor = FetchDescriptor<ReadingProgress>(
            predicate: #Predicate<ReadingProgress> { $0.book?.id == bookID },
            sortBy: [SortDescriptor(\.lastReadAt, order: .reverse)]
        )
        return try modelContext.fetch(descriptor)
    }

    /// Commit the model changes inside the audiobook file transaction. Reset
    /// every audio offset, including legacy duplicates, and keep ebook progress.
    @MainActor
    func commitAudiobookAttachment(at url: URL, duration: TimeInterval, save: () throws -> Void) throws {
        var rows = try savedProgressRows()
        if let progress, !rows.contains(where: { $0 === progress }) { rows.append(progress) }
        let previousPositions = rows.map {
            (row: $0, seconds: $0.currentAudioSeconds, recorded: $0.audioPositionRecorded, imported: $0.audioPositionIsImported)
        }
        let previousAudio = audiobookFileURL
        let previousAlignment = alignmentMapURL
        let previousDuration = totalDurationSeconds

        audiobookFileURL = url
        alignmentMapURL = nil
        totalDurationSeconds = duration
        for row in rows {
            row.currentAudioSeconds = 0
            row.audioPositionRecorded = nil
            row.audioPositionIsImported = nil
        }
        do {
            try save()
        } catch {
            audiobookFileURL = previousAudio
            alignmentMapURL = previousAlignment
            totalDurationSeconds = previousDuration
            for entry in previousPositions {
                entry.row.currentAudioSeconds = entry.seconds
                entry.row.audioPositionRecorded = entry.recorded
                entry.row.audioPositionIsImported = entry.imported
            }
            throw error
        }
    }
}

extension InkAndEchoSchemaV3 {
    @Model
    public final class Book {
        @Attribute(.unique) public var id: UUID
        public var title: String
        public var author: String
        /// Cover bytes live OUTSIDE the store file (V2): full-resolution
        /// covers inlined in SQLite bloated it and materialized on every
        /// library-grid row fetch.
        @Attribute(.externalStorage) public var coverImageData: Data?

        /// On-disk URL of the book file. Stored as `book.<ext>` where `<ext>`
        /// is the format's canonical extension (epub / mobi / pdf). The reader
        /// dispatches to the right `EBookImporter` via `EBookImporterRegistry`
        /// on each open.
        public var ebookFileURL: URL?
        /// On-disk URL of the .m4b (or other audiobook format) file.
        public var audiobookFileURL: URL?
        /// On-disk URL of the cached AlignmentMap JSON for this book.
        public var alignmentMapURL: URL?

        public var totalDurationSeconds: TimeInterval
        public var totalPages: Int
        public var addedAt: Date

        @Relationship(deleteRule: .cascade, inverse: \Annotation.book)
        public var annotations: [Annotation] = []

        @Relationship(deleteRule: .cascade, inverse: \ReadingProgress.book)
        public var progress: ReadingProgress?

        public init(
            id: UUID = UUID(),
            title: String,
            author: String,
            coverImageData: Data? = nil,
            ebookFileURL: URL? = nil,
            audiobookFileURL: URL? = nil,
            alignmentMapURL: URL? = nil,
            totalDurationSeconds: TimeInterval = 0,
            totalPages: Int = 0,
            addedAt: Date = .now
        ) {
            self.id = id
            self.title = title
            self.author = author
            self.coverImageData = coverImageData
            self.ebookFileURL = ebookFileURL
            self.audiobookFileURL = audiobookFileURL
            self.alignmentMapURL = alignmentMapURL
            self.totalDurationSeconds = totalDurationSeconds
            self.totalPages = totalPages
            self.addedAt = addedAt
        }
    }
}
