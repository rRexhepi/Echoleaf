import Foundation
import SwiftData

// MARK: - Versioned schema spine
//
// V1 is the schema exactly as shipped in 0.2.0 (build 11), frozen below —
// these nested classes are never instantiated by app code; they exist so
// SwiftData can identify an on-disk V1 store and run the migration plan.
// The live model classes are the V4 ones (declared in Book.swift /
// ReadingProgress.swift / Annotation.swift as extensions of
// `InkAndEchoSchemaV4`, re-exported through `public typealias`).
//
// Rules for future model changes:
//   1. NEVER edit a frozen version's classes. Copy the latest version's
//      classes into a new `InkAndEchoSchemaV<N+1>`, point the typealiases
//      at it, and add a stage to `InkAndEchoMigrationPlan`.
//   2. Keep changes lightweight (added properties need defaults) unless
//      you write a custom stage with willMigrate/didMigrate.
//   3. `InkAndEchoApp.makeContainer()` is the only container constructor;
//      it carries the recovery path for failed migrations.

public enum InkAndEchoSchemaV1: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(1, 0, 0) }
    public static var models: [any PersistentModel.Type] {
        [Book.self, Annotation.self, ReadingProgress.self]
    }

    @Model
    public final class Book {
        @Attribute(.unique) public var id: UUID
        public var title: String
        public var author: String
        public var coverImageData: Data?
        public var ebookFileURL: URL?
        public var audiobookFileURL: URL?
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

    @Model
    public final class ReadingProgress {
        @Attribute(.unique) public var id: UUID
        public var book: Book?
        public var currentCFI: String
        public var currentAudioSeconds: TimeInterval
        public var currentPageIndex: Int = 0
        public var lastReadAt: Date

        public init(
            id: UUID = UUID(),
            book: Book? = nil,
            currentCFI: String = "",
            currentAudioSeconds: TimeInterval = 0,
            currentPageIndex: Int = 0,
            lastReadAt: Date = .now
        ) {
            self.id = id
            self.book = book
            self.currentCFI = currentCFI
            self.currentAudioSeconds = currentAudioSeconds
            self.currentPageIndex = currentPageIndex
            self.lastReadAt = lastReadAt
        }
    }

    @Model
    public final class Annotation {
        @Attribute(.unique) public var id: UUID
        public var book: Book?
        public var cfiStart: String
        public var cfiEnd: String
        public var colorRaw: String
        public var kindRaw: String
        public var note: String
        public var createdAt: Date

        public init(
            id: UUID = UUID(),
            book: Book? = nil,
            cfiStart: String,
            cfiEnd: String,
            kindRaw: String,
            colorRaw: String,
            note: String = "",
            createdAt: Date = .now
        ) {
            self.id = id
            self.book = book
            self.cfiStart = cfiStart
            self.cfiEnd = cfiEnd
            self.kindRaw = kindRaw
            self.colorRaw = colorRaw
            self.note = note
            self.createdAt = createdAt
        }
    }
}

/// V2 — frozen. Changes from V1, both lightweight:
///   - `Book.coverImageData` gains `.externalStorage` (covers were inlined
///     in the store, bloating it and materializing on every library row).
///   - `ReadingProgress.firstWordIndex` added (chapter-global word the saved
///     page starts at, so restore survives pagination-budget changes;
///     -1 = unknown, fall back to the raw page index).
public enum InkAndEchoSchemaV2: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(2, 0, 0) }
    public static var models: [any PersistentModel.Type] {
        [Book.self, Annotation.self, ReadingProgress.self]
    }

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

    @Model
    public final class ReadingProgress {
        @Attribute(.unique) public var id: UUID
        public var book: Book?
        /// Last visible position in the ebook, expressed as an EPUB CFI.
        public var currentCFI: String
        /// Last audio position in seconds. Stays in sync with currentCFI through
        /// the AlignmentMap so resuming on either side picks up the other side.
        public var currentAudioSeconds: TimeInterval
        /// Page index inside the chapter at last view. In spread mode this is
        /// the left-page index; the reader rounds it to the spread on restore.
        /// Defaulted so existing rows migrate to 0 transparently.
        public var currentPageIndex: Int = 0
        /// Chapter-global index of the first word on the saved page (V2).
        /// Page indices are only meaningful at the pagination budget they
        /// were computed under; this is the budget-independent anchor the
        /// reader restores from. -1 = unknown (pre-V2 row or scroll mode):
        /// fall back to `currentPageIndex` as-is.
        public var firstWordIndex: Int = -1
        public var lastReadAt: Date

        public init(
            id: UUID = UUID(),
            book: Book? = nil,
            currentCFI: String = "",
            currentAudioSeconds: TimeInterval = 0,
            currentPageIndex: Int = 0,
            firstWordIndex: Int = -1,
            lastReadAt: Date = .now
        ) {
            self.id = id
            self.book = book
            self.currentCFI = currentCFI
            self.currentAudioSeconds = currentAudioSeconds
            self.currentPageIndex = currentPageIndex
            self.firstWordIndex = firstWordIndex
            self.lastReadAt = lastReadAt
        }
    }

    @Model
    public final class Annotation {
        @Attribute(.unique) public var id: UUID
        public var book: Book?
        /// Anchor of the highlight start. Stored as `"<segmentID>#p<paragraphIndex>"`
        /// for paragraph-level annotations; full EPUB CFI is reserved for v2 when
        /// real text-range selection lands.
        public var cfiStart: String
        public var cfiEnd: String
        public var colorRaw: String
        public var kindRaw: String
        public var note: String
        public var createdAt: Date

        public var color: AnnotationColor {
            get { AnnotationColor(rawValue: colorRaw) ?? .amber }
            set { colorRaw = newValue.rawValue }
        }

        public var kind: AnnotationKind {
            get { AnnotationKind(rawValue: kindRaw) ?? .highlight }
            set { kindRaw = newValue.rawValue }
        }

        public init(
            id: UUID = UUID(),
            book: Book? = nil,
            cfiStart: String,
            cfiEnd: String,
            kind: AnnotationKind = .highlight,
            color: AnnotationColor = .amber,
            note: String = "",
            createdAt: Date = .now
        ) {
            self.id = id
            self.book = book
            self.cfiStart = cfiStart
            self.cfiEnd = cfiEnd
            self.kindRaw = kind.rawValue
            self.colorRaw = color.rawValue
            self.note = note
            self.createdAt = createdAt
        }
    }
}

/// V3 — frozen. Adds portable reading progress while keeping the existing
/// local anchors: `ReadingProgress.bookWordIndex`, `bookWordCount`,
/// `positionUpdatedAt`, `audioPositionRecorded`, `audioPositionIsImported`,
/// and `Annotation.sharedID`, `quoteStart`, `quoteEnd`.
public enum InkAndEchoSchemaV3: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(3, 0, 0) }
    public static var models: [any PersistentModel.Type] {
        [Book.self, Annotation.self, ReadingProgress.self]
    }

    @Model
    public final class Book {
        @Attribute(.unique) public var id: UUID
        public var title: String
        public var author: String
        @Attribute(.externalStorage) public var coverImageData: Data?
        public var ebookFileURL: URL?
        public var audiobookFileURL: URL?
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

    @Model
    public final class ReadingProgress {
        @Attribute(.unique) public var id: UUID
        public var book: Book?
        public var currentCFI: String
        public var currentAudioSeconds: TimeInterval
        public var currentPageIndex: Int = 0
        public var firstWordIndex: Int = -1
        public var lastReadAt: Date
        public var bookWordIndex: Int?
        public var bookWordCount: Int?
        public var positionUpdatedAt: Date?
        public var audioPositionRecorded: Bool?
        public var audioPositionIsImported: Bool?

        public init(
            id: UUID = UUID(),
            book: Book? = nil,
            currentCFI: String = "",
            currentAudioSeconds: TimeInterval = 0,
            currentPageIndex: Int = 0,
            firstWordIndex: Int = -1,
            lastReadAt: Date = .now
        ) {
            self.id = id
            self.book = book
            self.currentCFI = currentCFI
            self.currentAudioSeconds = currentAudioSeconds
            self.currentPageIndex = currentPageIndex
            self.firstWordIndex = firstWordIndex
            self.lastReadAt = lastReadAt
        }
    }

    @Model
    public final class Annotation {
        @Attribute(.unique) public var id: UUID
        public var book: Book?
        public var cfiStart: String
        public var cfiEnd: String
        public var colorRaw: String
        public var kindRaw: String
        public var note: String
        public var createdAt: Date
        public var sharedID: String?
        public var quoteStart: Int?
        public var quoteEnd: Int?

        public init(
            id: UUID = UUID(),
            book: Book? = nil,
            cfiStart: String,
            cfiEnd: String,
            kindRaw: String,
            colorRaw: String,
            note: String = "",
            createdAt: Date = .now
        ) {
            self.id = id
            self.book = book
            self.cfiStart = cfiStart
            self.cfiEnd = cfiEnd
            self.kindRaw = kindRaw
            self.colorRaw = colorRaw
            self.note = note
            self.createdAt = createdAt
        }
    }
}

/// V4 adds `Annotation.updatedAt`, the time of the last note or colour edit
/// (nil for items never edited since this field existed). Lightweight.
public enum InkAndEchoSchemaV4: VersionedSchema {
    public static var versionIdentifier: Schema.Version { Schema.Version(4, 0, 0) }
    public static var models: [any PersistentModel.Type] {
        [Book.self, Annotation.self, ReadingProgress.self]
    }
}

public enum InkAndEchoMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [InkAndEchoSchemaV1.self, InkAndEchoSchemaV2.self, InkAndEchoSchemaV3.self, InkAndEchoSchemaV4.self]
    }

    public static var stages: [MigrationStage] {
        [
            .lightweight(
                fromVersion: InkAndEchoSchemaV1.self,
                toVersion: InkAndEchoSchemaV2.self
            ),
            .lightweight(
                fromVersion: InkAndEchoSchemaV2.self,
                toVersion: InkAndEchoSchemaV3.self
            ),
            .lightweight(
                fromVersion: InkAndEchoSchemaV3.self,
                toVersion: InkAndEchoSchemaV4.self
            ),
        ]
    }
}
