import Foundation

/// The whole-library backup file (`.echoleaf-backup`), format version 1.
/// The contract is `Tests/InkAndEchoCoreTests/Resources/library-backup/FORMAT.md`.
public enum LibraryBackup {
    public static let format = "echoleaf-library-backup"
    public static let formatVersion = 1
    public static let fileExtension = "echoleaf-backup"
    public static let defaultLibraryName = "Echoleaf Library"
    /// The reason a part over its own limit is left out (section 13).
    public static let tooLargeToInclude = "too large to include"

    /// The device keys this feature keeps. Neither is ever exported.
    public static let lastBackupKey = "inkandecho.backup.lastBackupAt"
    public static let keptSettingsKey = "inkandecho.backup.keptSettings"

    public enum Limits {
        public static let manifest: Int64 = 4 << 20
        public static let settings: Int64 = 1 << 20
        public static let state: Int64 = 16 << 20
        public static let sync: Int64 = 64 << 20
        public static let cover: Int64 = 16 << 20
        public static let ebook: Int64 = 1 << 30
        public static let audio: Int64 = 16 << 30
        public static let books = 5_000
        public static let entriesPerBook = 20
        public static let unknownEntries = 1_000
        /// manifest.json, settings.json and every state.json together.
        public static let dataTotal: Int64 = 256 << 20
    }

    /// `<Library name or "Echoleaf Library"> <YYYY-MM-DD>.echoleaf-backup`, in
    /// the device's own calendar day.
    public static func fileName(libraryName: String? = nil, date: Date, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        let name = libraryName.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        return "\(SyncBackup.fileStem(for: "\(name ?? defaultLibraryName) \(day)")).\(fileExtension)"
    }

    /// `^[a-z0-9][a-z0-9-]{0,63}$`
    public static func isValidKey(_ key: String) -> Bool {
        let bytes = Array(key.utf8)
        guard (1...64).contains(bytes.count) else { return false }
        func allowed(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (97...122).contains(byte) }
        return allowed(bytes[0]) && bytes.dropFirst().allSatisfy { allowed($0) || $0 == 45 }
    }

    // Fixed entry names. Readers never build a path from any other string.
    static func statePath(_ key: String) -> String { "library/\(key)/state.json" }
    static func syncPath(_ key: String) -> String { "library/\(key)/sync.inkecho-sync.json" }
    static func coverPath(_ key: String, extension ext: String) -> String { "library/\(key)/cover.\(ext)" }
    static func ebookPath(_ key: String, extension ext: String) -> String { "files/\(key)/book.\(ext)" }
    static func audioPath(_ key: String, extension ext: String) -> String { "files/\(key)/audio.\(ext)" }

    static func isSHA256(_ value: String) -> Bool { isSHA256Hex(value) }

    static func isAudioExtension(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return (1...8).contains(bytes.count)
            && bytes.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
    }

    static let ebookExtensions: Set<String> = ["epub", "mobi", "pdf"]

    /// JSON as both platforms read it: ISO 8601 UTC with milliseconds.
    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}

public enum LibraryBackupError: LocalizedError, Equatable, Sendable {
    /// Not a zip, no manifest, bad JSON, a wrong `format`, or an unsafe archive.
    case notValid
    case newerVersion
    case notEnoughSpace(needed: Int64)
    case destinationUnavailable
    /// A waiting entry for this book was written by a newer Echoleaf.
    case pendingFromNewerVersion
    /// More than one backup can hold: its readers would refuse it.
    case libraryTooBig

    public var errorDescription: String? {
        switch self {
        case .notValid: "This is not a valid Echoleaf backup."
        case .newerVersion: "This backup was made by a newer Echoleaf. Update the app to restore it."
        case .notEnoughSpace(let needed):
            "There is not enough free space for this. It needs about \(ByteCountFormatter.string(fromByteCount: max(1, needed), countStyle: .file))."
        case .destinationUnavailable: "The backup could not be saved there. Choose another place and try again."
        case .libraryTooBig: "This library has too much data for one backup here. Back up fewer books."
        case .pendingFromNewerVersion: "waiting entry from a newer version kept"
        }
    }
}

// MARK: - manifest.json

public struct LibraryBackupManifest: Sendable {
    public enum Contents: String, Sendable, Codable {
        case data
        case dataAndFiles = "data+files"
    }

    public var formatVersion: Int
    public var createdAt: Date
    public var platform: String
    public var appVersion: String
    public var contents: Contents
    public var settingsIncluded: Bool
    public var dataBytes: Int64
    public var filesBytes: Int64
    public var libraryName: String?
    public var books: [LibraryBackupBook]
    /// Entries that could not be read, with the reason, in manifest order.
    public var malformedBooks: [LibraryBackupSkipped]

    public init(
        createdAt: Date, platform: String, appVersion: String, contents: Contents, settingsIncluded: Bool,
        dataBytes: Int64 = 0, filesBytes: Int64 = 0, books: [LibraryBackupBook]
    ) {
        formatVersion = LibraryBackup.formatVersion
        self.createdAt = createdAt
        self.platform = platform
        self.appVersion = appVersion
        self.contents = contents
        self.settingsIncluded = settingsIncluded
        self.dataBytes = dataBytes
        self.filesBytes = filesBytes
        self.books = books
        malformedBooks = []
    }

    /// Reads the manifest in the order the format sets: the newer-version
    /// check first, then `format`, then the rest. One bad book entry is
    /// skipped with a reason and never fails the whole file.
    public static func decode(_ data: Data) throws -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let top = object as? [String: Any] else { throw LibraryBackupError.notValid }
        // Only a whole number is newer: 2.0 is malformed (section 3).
        if let number = top["formatVersion"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           !CFNumberIsFloatType(number), number.doubleValue > Double(LibraryBackup.formatVersion) {
            throw LibraryBackupError.newerVersion
        }
        guard top["format"] as? String == LibraryBackup.format,
              let version = top["formatVersion"] as? NSNumber,
              CFGetTypeID(version) != CFBooleanGetTypeID(),
              !CFNumberIsFloatType(version),
              version.int64Value >= 1, version.int64Value <= Int64(LibraryBackup.formatVersion) else {
            throw LibraryBackupError.notValid
        }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data),
              let createdAt = WireDate.parse(header.createdAt),
              let contents = Contents(rawValue: header.contents) else {
            throw LibraryBackupError.notValid
        }
        guard header.books.count <= LibraryBackup.Limits.books else { throw LibraryBackupError.notValid }
        var manifest = Self(
            createdAt: createdAt, platform: header.app?.platform ?? "", appVersion: header.app?.version ?? "",
            contents: contents, settingsIncluded: header.settingsIncluded,
            dataBytes: clampedSize(header.sizes?.dataBytes), filesBytes: clampedSize(header.sizes?.filesBytes), books: []
        )
        manifest.formatVersion = Int(version.int64Value)
        manifest.libraryName = header.libraryName
        var keys = Set<String>()
        for element in header.books {
            switch element.result {
            case .success(var book):
                if keys.insert(book.key).inserted {
                    if contents == .data { book.files = nil }
                    manifest.books.append(book)
                } else {
                    manifest.malformedBooks.append(.init(title: book.title, reason: "it appears twice in the backup"))
                }
            case .failure(let skipped):
                manifest.malformedBooks.append(skipped)
            }
        }
        return manifest
    }

    /// A writer's estimate, kept within 0 to 1 PiB so no sum overflows.
    static func clampedSize(_ value: Int64?) -> Int64 {
        max(0, min(value ?? 0, 1 << 50))
    }

    public func encoded() throws -> Data {
        var books: [BookWire] = []
        for book in self.books { books.append(BookWire(book)) }
        let wire = ManifestWire(
            format: LibraryBackup.format, formatVersion: formatVersion, createdAt: WireDate.string(createdAt),
            app: .init(platform: platform, version: appVersion), contents: contents.rawValue,
            settingsIncluded: settingsIncluded, sizes: .init(dataBytes: dataBytes, filesBytes: filesBytes),
            libraryName: libraryName, books: books
        )
        return try LibraryBackup.encoder().encode(wire)
    }

    private struct Header: Decodable {
        struct App: Decodable {
            let platform: String?
            let version: String?
        }
        struct Sizes: Decodable {
            let dataBytes: Int64?
            let filesBytes: Int64?
        }
        let createdAt: String
        let app: App?
        let contents: String
        let settingsIncluded: Bool
        let sizes: Sizes?
        let libraryName: String?
        let books: [BookElement]

        private enum CodingKeys: String, CodingKey {
            case createdAt, app, contents, settingsIncluded, sizes, libraryName, books
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            createdAt = try values.decode(String.self, forKey: .createdAt)
            app = try? values.decodeIfPresent(App.self, forKey: .app)
            contents = try values.decode(String.self, forKey: .contents)
            // Missing means false. Present, it must be a bool.
            settingsIncluded = try values.decodeIfPresent(Bool.self, forKey: .settingsIncluded) ?? false
            sizes = try? values.decodeIfPresent(Sizes.self, forKey: .sizes)
            libraryName = try? values.decodeIfPresent(String.self, forKey: .libraryName)
            books = try values.decode([BookElement].self, forKey: .books)
        }
    }

    private struct BookElement: Decodable {
        let result: Result<LibraryBackupBook, LibraryBackupSkipped>

        init(from decoder: any Decoder) {
            do {
                result = .success(try LibraryBackupBook(from: decoder))
            } catch let skipped as LibraryBackupSkipped {
                result = .failure(skipped)
            } catch {
                let title = (try? decoder.container(keyedBy: LibraryBackupBook.CodingKeys.self))
                    .flatMap { try? $0.decodeIfPresent(String.self, forKey: .title) }
                result = .failure(.init(title: title ?? "A book", reason: "its entry in the backup is damaged"))
            }
        }
    }

    private struct ManifestWire: Encodable {
        struct App: Encodable {
            let platform: String
            let version: String
        }
        struct Sizes: Encodable {
            let dataBytes: Int64
            let filesBytes: Int64
        }
        let format: String
        let formatVersion: Int
        let createdAt: String
        let app: App
        let contents: String
        let settingsIncluded: Bool
        let sizes: Sizes
        let libraryName: String?
        let books: [BookWire]
    }

    private struct BookWire: Encodable {
        struct Fingerprint: Encodable {
            let wordListSha256: String
            let ebookFileSha256: String?
            let ebookSourceSha256: String?
        }
        struct Ebook: Encodable { let `extension`: String }
        struct Audio: Encodable {
            let sha256: String
            let durationSeconds: Double
            let originalFileName: String?
            let partsSha256: [String]?
            let `extension`: String
        }
        struct Path: Encodable { let path: String }
        struct File: Encodable {
            let path: String
            let bytes: Int64
            let sha256: String
        }
        struct Files: Encodable {
            let ebook: File?
            let audio: [File]?
        }
        let key: String
        let title: String
        let author: String
        let addedAt: String?
        let lastReadAt: String?
        let fingerprint: Fingerprint
        let ebook: Ebook
        let audio: Audio?
        let hasSync: Bool
        let cover: Path?
        let files: Files?

        init(_ book: LibraryBackupBook) {
            key = book.key
            title = book.title
            author = book.author
            addedAt = book.addedAt.map(WireDate.string)
            lastReadAt = book.lastReadAt.map(WireDate.string)
            fingerprint = .init(
                wordListSha256: book.wordListSha256, ebookFileSha256: book.ebookFileSha256,
                ebookSourceSha256: book.ebookSourceSha256
            )
            ebook = .init(extension: book.ebookExtension)
            audio = book.audio.map {
                .init(sha256: $0.sha256, durationSeconds: $0.durationSeconds, originalFileName: $0.originalFileName,
                      partsSha256: $0.partsSha256, extension: $0.extension)
            }
            hasSync = book.hasSync
            cover = book.coverExtension.map { .init(path: LibraryBackup.coverPath(book.key, extension: $0)) }
            files = book.files.map { files in
                Files(
                    ebook: files.ebook.map { .init(path: $0.path, bytes: $0.bytes, sha256: $0.sha256) },
                    audio: files.audio.isEmpty ? nil : files.audio.map { .init(path: $0.path, bytes: $0.bytes, sha256: $0.sha256) }
                )
            }
        }

        func encode(to encoder: any Encoder) throws {
            // Optional values are omitted, never written as null.
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(key, forKey: .key)
            try values.encode(title, forKey: .title)
            try values.encode(author, forKey: .author)
            try values.encodeIfPresent(addedAt, forKey: .addedAt)
            try values.encodeIfPresent(lastReadAt, forKey: .lastReadAt)
            try values.encode(fingerprint, forKey: .fingerprint)
            try values.encode(ebook, forKey: .ebook)
            try values.encodeIfPresent(audio, forKey: .audio)
            try values.encode(hasSync, forKey: .hasSync)
            try values.encodeIfPresent(cover, forKey: .cover)
            try values.encodeIfPresent(files, forKey: .files)
        }

        private enum CodingKeys: String, CodingKey {
            case key, title, author, addedAt, lastReadAt, fingerprint, ebook, audio, hasSync, cover, files
        }
    }
}

/// A book a restore could not use, and why, in plain words.
public struct LibraryBackupSkipped: Error, Sendable, Equatable {
    public let title: String
    public let reason: String

    public init(title: String, reason: String) {
        self.title = title
        self.reason = reason
    }
}

// MARK: - Book entry

public struct LibraryBackupBook: Sendable, Equatable {
    public struct Audio: Sendable, Equatable {
        public var sha256: String
        public var durationSeconds: Double
        /// Nil when the backup does not say (show `audiobook.<ext>`).
        public var originalFileName: String?
        public var partsSha256: [String]?
        public var `extension`: String

        public init(sha256: String, durationSeconds: Double, originalFileName: String?, partsSha256: [String]?, extension ext: String) {
            self.sha256 = sha256
            self.durationSeconds = durationSeconds
            self.originalFileName = originalFileName
            self.partsSha256 = partsSha256
            self.extension = ext
        }
    }

    public struct FileReference: Sendable, Equatable {
        public var path: String
        public var bytes: Int64
        public var sha256: String

        public init(path: String, bytes: Int64, sha256: String) {
            self.path = path
            self.bytes = bytes
            self.sha256 = sha256
        }
    }

    public struct Files: Sendable, Equatable {
        public var ebook: FileReference?
        public var audio: [FileReference]

        public init(ebook: FileReference?, audio: [FileReference]) {
            self.ebook = ebook
            self.audio = audio
        }
    }

    public var key: String
    public var title: String
    public var author: String
    public var addedAt: Date?
    public var lastReadAt: Date?
    public var wordListSha256: String
    public var ebookFileSha256: String?
    /// The original file when the stored copy is a conversion (Flutter desktop).
    public var ebookSourceSha256: String?
    public var ebookExtension: String
    public var audio: Audio?
    public var hasSync: Bool
    /// `jpg` or `png`.
    public var coverExtension: String?
    public var files: Files?

    public init(
        key: String, title: String, author: String, addedAt: Date?, lastReadAt: Date?, wordListSha256: String,
        ebookFileSha256: String?, ebookExtension: String, audio: Audio?, hasSync: Bool, coverExtension: String?,
        files: Files? = nil
    ) {
        self.key = key
        self.title = title
        self.author = author
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.wordListSha256 = wordListSha256
        self.ebookFileSha256 = ebookFileSha256
        self.ebookExtension = ebookExtension
        self.audio = audio
        self.hasSync = hasSync
        self.coverExtension = coverExtension
        self.files = files
    }

    public var statePath: String { LibraryBackup.statePath(key) }
    public var syncPath: String { LibraryBackup.syncPath(key) }
    public var coverPath: String? { coverExtension.map { LibraryBackup.coverPath(key, extension: $0) } }

    enum CodingKeys: String, CodingKey {
        case key, title, author, addedAt, lastReadAt, fingerprint, ebook, audio, hasSync, cover, files
    }

    private struct Fingerprint: Decodable {
        let wordListSha256: String
        let ebookFileSha256: String?
        let ebookSourceSha256: String?
    }

    private struct Ebook: Decodable { let `extension`: String }

    private struct AudioWire: Decodable {
        let sha256: String
        let durationSeconds: Double?
        let originalFileName: String?
        let partsSha256: [String]?
        let `extension`: String
    }

    private struct PathWire: Decodable { let path: String }

    private struct FileWire: Decodable {
        let path: String
        let bytes: Int64?
        let sha256: String?
    }

    private struct FilesWire: Decodable {
        let ebook: FileWire?
        let audio: [FileWire]?
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let title = (try? values.decodeIfPresent(String.self, forKey: .title)) ?? "A book"
        func malformed(_ reason: String) -> LibraryBackupSkipped { .init(title: title, reason: reason) }
        // Section 3: key, title and author (a string, maybe empty) are required,
        // hasSync is a bool when present.
        guard let key = try? values.decode(String.self, forKey: .key), LibraryBackup.isValidKey(key),
              (try? values.decode(String.self, forKey: .title)) != nil,
              let author = try? values.decode(String.self, forKey: .author),
              (try? values.decodeIfPresent(Bool.self, forKey: .hasSync)) != nil || !values.contains(.hasSync)
                || (try? values.decodeNil(forKey: .hasSync)) == true else {
            throw malformed("its entry in the backup is damaged")
        }
        guard let fingerprint = try? values.decode(Fingerprint.self, forKey: .fingerprint),
              LibraryBackup.isSHA256(fingerprint.wordListSha256),
              fingerprint.ebookFileSha256.map(LibraryBackup.isSHA256) != false,
              fingerprint.ebookSourceSha256.map(LibraryBackup.isSHA256) != false else {
            throw malformed("its fingerprint in the backup is damaged")
        }
        guard let ebook = try? values.decode(Ebook.self, forKey: .ebook),
              LibraryBackup.ebookExtensions.contains(ebook.extension) else {
            throw malformed("its book format is not one Echoleaf reads")
        }
        var audio: Audio?
        if let wire = try? values.decodeIfPresent(AudioWire.self, forKey: .audio) {
            let duration = wire.durationSeconds ?? 0
            guard LibraryBackup.isSHA256(wire.sha256), LibraryBackup.isAudioExtension(wire.extension),
                  duration.isFinite, duration >= 0,
                  wire.partsSha256.map(AudiobookChapters.areValidPartHashes) != false else {
                throw malformed("its audiobook details in the backup are damaged")
            }
            audio = Audio(
                sha256: wire.sha256, durationSeconds: duration, originalFileName: wire.originalFileName,
                partsSha256: wire.partsSha256, extension: wire.extension
            )
        } else if (try? values.decodeNil(forKey: .audio)) == false {
            throw malformed("its audiobook details in the backup are damaged")
        }
        var coverExtension: String?
        if let cover = try? values.decodeIfPresent(PathWire.self, forKey: .cover) {
            coverExtension = ["jpg", "png"].first { cover.path == LibraryBackup.coverPath(key, extension: $0) }
            guard coverExtension != nil else { throw malformed("its cover in the backup is damaged") }
        } else if (try? values.decodeNil(forKey: .cover)) == false {
            throw malformed("its cover in the backup is damaged")
        }
        var files: Files?
        if let wire = try? values.decodeIfPresent(FilesWire.self, forKey: .files) {
            func reference(_ file: FileWire, expected: String) throws -> FileReference {
                guard file.path == expected, let sha = file.sha256, LibraryBackup.isSHA256(sha),
                      let bytes = file.bytes, bytes >= 0 else {
                    throw malformed("its files in the backup are damaged")
                }
                return FileReference(path: file.path, bytes: bytes, sha256: sha)
            }
            let ebookRef = try wire.ebook.map {
                try reference($0, expected: LibraryBackup.ebookPath(key, extension: ebook.extension))
            }
            var audioRefs: [FileReference] = []
            if let parts = wire.audio, !parts.isEmpty {
                guard let audio else { throw malformed("its files in the backup are damaged") }
                // v1 writes one audio file under the fixed name. Later parts
                // would need names this version does not define.
                guard parts.count == 1 else { throw malformed("its audiobook is split in a way this version cannot restore") }
                audioRefs = [try reference(parts[0], expected: LibraryBackup.audioPath(key, extension: audio.extension))]
            }
            files = Files(ebook: ebookRef, audio: audioRefs)
        } else if (try? values.decodeNil(forKey: .files)) == false {
            throw malformed("its files in the backup are damaged")
        }
        self.init(
            key: key, title: title,
            author: author,
            addedAt: (try? values.decodeIfPresent(String.self, forKey: .addedAt)).flatMap(WireDate.parse),
            lastReadAt: (try? values.decodeIfPresent(String.self, forKey: .lastReadAt)).flatMap(WireDate.parse),
            wordListSha256: fingerprint.wordListSha256, ebookFileSha256: fingerprint.ebookFileSha256,
            ebookExtension: ebook.extension, audio: audio,
            hasSync: (try? values.decodeIfPresent(Bool.self, forKey: .hasSync)) ?? false,
            coverExtension: coverExtension, files: files
        )
        ebookSourceSha256 = fingerprint.ebookSourceSha256
    }
}

// MARK: - state.json

/// A `SharedAnnotation` plus the optional edit time. Only `state.json`
/// carries `updatedAt`. The per-book sync file keeps today's items.
public struct BackupAnnotation: Codable, Sendable, Equatable {
    public var shared: SharedAnnotation
    public var updatedAt: Date?

    public init(_ shared: SharedAnnotation, updatedAt: Date?) {
        self.shared = shared
        self.updatedAt = updatedAt
    }

    /// The time M2 compares: the last edit, or the creation.
    public var editedAt: Date { updatedAt ?? shared.createdAt }

    private enum CodingKeys: String, CodingKey { case updatedAt }

    public init(from decoder: any Decoder) throws {
        shared = try SharedAnnotation(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let raw = try values.decodeIfPresent(String.self, forKey: .updatedAt) {
            guard let date = WireDate.parse(raw) else {
                throw DecodingError.dataCorruptedError(forKey: .updatedAt, in: values, debugDescription: "Not an ISO 8601 date.")
            }
            updatedAt = date
        }
    }

    public func encode(to encoder: any Encoder) throws {
        try shared.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encodeIfPresent(updatedAt.map(WireDate.string), forKey: .updatedAt)
    }
}

public struct LibraryBackupState: Sendable, Equatable {
    public var annotations: [BackupAnnotation]
    /// Items that were present but damaged, and so skipped.
    public var malformedAnnotations: Int
    public var place: SyncBackup.Progress?
    public var chapters: AudiobookChapters?
    public var convertedSource: ConvertedAudiobookSource?
    public var audioOriginalName: String?

    public init(
        annotations: [BackupAnnotation] = [], malformedAnnotations: Int = 0, place: SyncBackup.Progress? = nil,
        chapters: AudiobookChapters? = nil, convertedSource: ConvertedAudiobookSource? = nil,
        audioOriginalName: String? = nil
    ) {
        self.annotations = annotations
        self.malformedAnnotations = malformedAnnotations
        self.place = place
        self.chapters = chapters
        self.convertedSource = convertedSource
        self.audioOriginalName = audioOriginalName
    }

    public static func decode(_ data: Data) throws -> Self {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else {
            throw LibraryBackupSkipped(title: "", reason: "its saved notes and place are damaged")
        }
        return Self(
            annotations: wire.annotations.items, malformedAnnotations: wire.annotations.malformed,
            place: wire.place, chapters: wire.chapters, convertedSource: wire.convertedSource,
            audioOriginalName: wire.audioOriginalName
        )
    }

    public func encoded() throws -> Data {
        try LibraryBackup.encoder().encode(Wire(
            annotations: .init(items: annotations, malformed: 0), place: place, chapters: chapters,
            convertedSource: convertedSource, audioOriginalName: audioOriginalName
        ))
    }

    private struct Items: Codable {
        var items: [BackupAnnotation]
        var malformed: Int

        private struct Element: Decodable {
            let item: BackupAnnotation?
            init(from decoder: any Decoder) { item = try? BackupAnnotation(from: decoder) }
        }

        init(items: [BackupAnnotation], malformed: Int) {
            self.items = items
            self.malformed = malformed
        }

        init(from decoder: any Decoder) throws {
            let elements = try decoder.singleValueContainer().decode([Element].self)
            items = elements.compactMap(\.item)
            malformed = elements.count - items.count
        }

        func encode(to encoder: any Encoder) throws {
            var values = encoder.singleValueContainer()
            try values.encode(items)
        }
    }

    private struct Wire: Codable {
        var annotations: Items
        var place: SyncBackup.Progress?
        var chapters: AudiobookChapters?
        var convertedSource: ConvertedAudiobookSource?
        var audioOriginalName: String?

        private enum CodingKeys: String, CodingKey {
            case stateVersion, annotations, place, chapters, convertedSource, audioOriginalName
        }

        init(
            annotations: Items, place: SyncBackup.Progress?, chapters: AudiobookChapters?,
            convertedSource: ConvertedAudiobookSource?, audioOriginalName: String?
        ) {
            self.annotations = annotations
            self.place = place
            self.chapters = chapters
            self.convertedSource = convertedSource
            self.audioOriginalName = audioOriginalName
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            annotations = (try? values.decodeIfPresent(Items.self, forKey: .annotations)) ?? Items(items: [], malformed: 0)
            place = try? values.decodeIfPresent(PlaceWire.self, forKey: .place)?.progress
            chapters = try? values.decodeIfPresent(AudiobookChapters.self, forKey: .chapters)
            convertedSource = (try? values.decodeIfPresent(ConvertedAudiobookSource.self, forKey: .convertedSource))
                .flatMap { isSHA256Hex($0.sourceSHA256) && isSHA256Hex($0.convertedSHA256) ? $0 : nil }
            audioOriginalName = try? values.decodeIfPresent(String.self, forKey: .audioOriginalName)
        }

        func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(1, forKey: .stateVersion)
            try values.encode(annotations, forKey: .annotations)
            try values.encodeIfPresent(place, forKey: .place)
            try values.encodeIfPresent(chapters, forKey: .chapters)
            try values.encodeIfPresent(convertedSource, forKey: .convertedSource)
            try values.encodeIfPresent(audioOriginalName, forKey: .audioOriginalName)
        }
    }

    /// A place written with or without `audioSeconds` and `percent`.
    private struct PlaceWire: Decodable {
        let progress: SyncBackup.Progress?

        private enum CodingKeys: String, CodingKey { case wordIndex, audioSeconds, percent, updatedAt }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            let word = try values.decode(Int.self, forKey: .wordIndex)
            let audio = try values.decodeIfPresent(Double.self, forKey: .audioSeconds)
            let percent = try values.decodeIfPresent(Int.self, forKey: .percent) ?? 0
            guard word >= 0, (0...100).contains(percent), audio.map({ $0.isFinite && $0 >= 0 }) != false,
                  let date = WireDate.parse(try values.decode(String.self, forKey: .updatedAt)) else {
                progress = nil
                return
            }
            progress = SyncBackup.Progress(wordIndex: word, audioSeconds: audio, percent: percent, updatedAt: date)
        }
    }
}

// MARK: - settings.json

public struct LibraryBackupSettingsFile: Sendable, Equatable {
    /// Canonical keys.
    public var values: [String: JSONValue]
    /// Raw preference keys by family: `apple`, `flutter`.
    public var platform: [String: [String: JSONValue]]

    public init(values: [String: JSONValue] = [:], platform: [String: [String: JSONValue]] = [:]) {
        self.values = values
        self.platform = platform
    }

    private struct Wire: Codable {
        var settingsVersion: Int?
        var values: [String: JSONValue]?
        var platform: [String: [String: JSONValue]]?
    }

    public static func decode(_ data: Data) throws -> Self {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { throw LibraryBackupError.notValid }
        return Self(values: wire.values ?? [:], platform: wire.platform ?? [:])
    }

    public func encoded() throws -> Data {
        try LibraryBackup.encoder().encode(Wire(settingsVersion: 1, values: values, platform: platform))
    }
}
