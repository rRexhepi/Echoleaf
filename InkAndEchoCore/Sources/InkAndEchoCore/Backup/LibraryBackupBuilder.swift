import Foundation

/// One book as the app hands it to the writer, read under the book's file
/// guard.
public struct LibraryBackupBookSource: Sendable {
    public struct Audio: Sendable {
        public var url: URL
        /// Section 1's audio identity. Nil to have the writer measure it.
        public var sha256: String?
        public var durationSeconds: Double
        public var originalFileName: String
        public var partsSha256: [String]?

        public init(url: URL, sha256: String?, durationSeconds: Double, originalFileName: String, partsSha256: [String]?) {
            self.url = url
            self.sha256 = sha256
            self.durationSeconds = durationSeconds
            self.originalFileName = originalFileName
            self.partsSha256 = partsSha256
        }
    }

    public var key: String
    public var title: String
    public var author: String
    public var addedAt: Date?
    public var lastReadAt: Date?
    public var wordListSha256: String
    public var ebookURL: URL
    public var audio: Audio?
    public var state: LibraryBackupState
    /// Today's per-book sync file, byte for byte, when the book has one.
    public var syncData: Data?
    /// JPEG or PNG bytes.
    public var cover: Data?

    public init(
        key: String, title: String, author: String, addedAt: Date?, lastReadAt: Date?, wordListSha256: String,
        ebookURL: URL, audio: Audio?, state: LibraryBackupState, syncData: Data?, cover: Data?
    ) {
        self.key = key
        self.title = title
        self.author = author
        self.addedAt = addedAt
        self.lastReadAt = lastReadAt
        self.wordListSha256 = wordListSha256
        self.ebookURL = ebookURL
        self.audio = audio
        self.state = state
        self.syncData = syncData
        self.cover = cover
    }
}

/// Writes a backup into a staging file. Nothing reaches the destination
/// until `finish` has written the whole archive; `discard` (or any thrown
/// error followed by `discard`) leaves nothing behind.
public final class LibraryBackupBuilder {
    public let stagingURL: URL
    public let contents: LibraryBackupManifest.Contents
    private let writer: LibraryBackupArchiveWriter
    private var books: [LibraryBackupBook] = []
    private var keys = Set<String>()
    private var dataBytes: Int64 = 0
    private var filesBytes: Int64 = 0
    /// manifest, settings and states so far, against the readers' total.
    private var totalledBytes: Int64 = 0
    let caps: Caps

    /// The readers' limits (section 9). A writer never writes what they refuse.
    struct Caps {
        var books = LibraryBackup.Limits.books
        var dataTotal = LibraryBackup.Limits.dataTotal
        var manifest = LibraryBackup.Limits.manifest
        var settings = LibraryBackup.Limits.settings
        var state = LibraryBackup.Limits.state
        var sync = LibraryBackup.Limits.sync
        var cover = LibraryBackup.Limits.cover
        var ebook = LibraryBackup.Limits.ebook
        var audio = LibraryBackup.Limits.audio
    }

    public convenience init(stagingURL: URL, contents: LibraryBackupManifest.Contents) throws {
        try self.init(stagingURL: stagingURL, contents: contents, caps: Caps())
    }

    init(stagingURL: URL, contents: LibraryBackupManifest.Contents, caps: Caps) throws {
        self.stagingURL = stagingURL
        self.contents = contents
        self.caps = caps
        writer = try LibraryBackupArchiveWriter(url: stagingURL)
    }

    public var bookCount: Int { books.count }

    /// Adds one book. A part a reader would refuse alone (a sync, a cover or
    /// a file over its limit) is left out and named in the returned reasons.
    /// A book whose notes are over the limit throws `LibraryBackupSkipped`.
    /// Past the books limit or the data total the whole backup is refused.
    @discardableResult
    public func add(_ source: LibraryBackupBookSource, progress: (Int64) -> Void = { _ in }) throws -> [String] {
        try Task.checkCancellation()
        guard LibraryBackup.isValidKey(source.key), keys.insert(source.key).inserted,
              LibraryBackup.isSHA256(source.wordListSha256) else { throw LibraryBackupEntryError.damaged }
        let ext = source.ebookURL.pathExtension.lowercased()
        guard LibraryBackup.ebookExtensions.contains(ext) else { throw LibraryBackupEntryError.damaged }
        guard books.count < caps.books else { throw LibraryBackupError.libraryTooBig }
        var omitted: [String] = []

        let state = try source.state.encoded()
        guard Int64(state.count) <= caps.state else {
            throw LibraryBackupSkipped(title: source.title, reason: "its notes are too large for a backup")
        }
        guard totalledBytes + Int64(state.count) < caps.dataTotal else { throw LibraryBackupError.libraryTooBig }
        totalledBytes += Int64(state.count)
        try writer.add(LibraryBackup.statePath(source.key), data: state)
        dataBytes += Int64(state.count)
        var syncData = source.syncData
        if let sync = syncData, Int64(sync.count) > caps.sync {
            syncData = nil
            omitted.append(LibraryBackup.tooLargeToInclude)
        }
        if let sync = syncData {
            try writer.add(LibraryBackup.syncPath(source.key), data: sync)
            dataBytes += Int64(sync.count)
        }
        var coverExtension: String?
        if let cover = source.cover, Int64(cover.count) > caps.cover {
            omitted.append(LibraryBackup.tooLargeToInclude)
        } else if let cover = source.cover, let format = LibraryBackupImage.format(of: cover) {
            try writer.add(LibraryBackup.coverPath(source.key, extension: format), data: cover, compress: false)
            coverExtension = format
            dataBytes += Int64(cover.count)
        }

        let ebookDigest: String
        var files: LibraryBackupBook.Files?
        var audio: LibraryBackupBook.Audio?
        let ebookFits = Self.fileSize(source.ebookURL) <= caps.ebook
        let audioFits = source.audio.map { Self.fileSize($0.url) <= caps.audio } ?? true
        let writesFiles = contents == .dataAndFiles && ebookFits && audioFits
        if contents == .dataAndFiles, !writesFiles {
            omitted.append(LibraryBackup.tooLargeToInclude)
        }
        if writesFiles {
            let stored = try writer.addFile(LibraryBackup.ebookPath(source.key, extension: ext), from: source.ebookURL, progress: progress)
            ebookDigest = stored.sha256
            filesBytes += stored.bytes
            files = .init(ebook: .init(path: LibraryBackup.ebookPath(source.key, extension: ext), bytes: stored.bytes, sha256: stored.sha256), audio: [])
        } else {
            ebookDigest = try sha256(ofFileAt: source.ebookURL)
        }
        if let audioSource = source.audio {
            let audioExt = audioSource.url.pathExtension.lowercased()
            guard LibraryBackup.isAudioExtension(audioExt) else { throw LibraryBackupEntryError.damaged }
            var storedDigest: String?
            if writesFiles {
                let path = LibraryBackup.audioPath(source.key, extension: audioExt)
                let stored = try writer.addFile(path, from: audioSource.url, progress: progress)
                storedDigest = stored.sha256
                filesBytes += stored.bytes
                files?.audio = [.init(path: path, bytes: stored.bytes, sha256: stored.sha256)]
            }
            var identity = audioSource.sha256
            if identity == nil {
                let digest = try storedDigest ?? sha256(ofFileAt: audioSource.url)
                identity = ConvertedAudiobookSource.originalDigest(beside: audioSource.url, matching: digest) ?? digest
            }
            audio = .init(
                sha256: identity ?? "",
                durationSeconds: audioSource.durationSeconds.isFinite ? max(0, audioSource.durationSeconds) : 0,
                originalFileName: audioSource.originalFileName,
                partsSha256: audioSource.partsSha256.flatMap { AudiobookChapters.areValidPartHashes($0) ? $0 : nil },
                extension: audioExt
            )
        }
        books.append(LibraryBackupBook(
            key: source.key, title: source.title, author: source.author, addedAt: source.addedAt,
            lastReadAt: source.lastReadAt, wordListSha256: source.wordListSha256, ebookFileSha256: ebookDigest,
            ebookExtension: ext, audio: audio, hasSync: syncData != nil, coverExtension: coverExtension,
            files: files
        ))
        return omitted
    }

    private static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    /// Writes the settings and the manifest. The staged file is complete
    /// when this returns.
    public func finish(
        settings: LibraryBackupSettingsFile?, createdAt: Date, platform: String, appVersion: String
    ) throws -> URL {
        try Task.checkCancellation()
        let settingsData = try settings?.encoded()
        let manifest = LibraryBackupManifest(
            createdAt: createdAt, platform: platform, appVersion: appVersion, contents: contents,
            settingsIncluded: settings != nil, dataBytes: dataBytes + Int64(settingsData?.count ?? 0),
            filesBytes: filesBytes, books: books
        )
        let manifestData = try manifest.encoded()
        let total = totalledBytes + Int64(settingsData?.count ?? 0) + Int64(manifestData.count)
        guard Int64(settingsData?.count ?? 0) <= caps.settings, Int64(manifestData.count) <= caps.manifest,
              total < caps.dataTotal else { throw LibraryBackupError.libraryTooBig }
        if let settingsData { try writer.add("settings.json", data: settingsData) }
        try writer.add("manifest.json", data: manifestData)
        return stagingURL
    }

    public func discard() {
        try? FileManager.default.removeItem(at: stagingURL)
    }

    /// Copies the finished staging file to the destination without ever
    /// leaving a partial file there: it is written beside the destination
    /// under a temporary name, then renamed over it.
    public static func publish(_ staged: URL, to destination: URL) throws {
        let fileManager = FileManager.default
        let directory = destination.deletingLastPathComponent()
        let temporary = directory.appendingPathComponent(".\(UUID().uuidString).partial")
        do {
            try fileManager.copyItem(at: staged, to: temporary)
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            if AudiobookFileError.isOutOfStorage(error) {
                let size = ((try? fileManager.attributesOfItem(atPath: staged.path))?[.size] as? NSNumber)?.int64Value ?? 0
                throw LibraryBackupError.notEnoughSpace(needed: size)
            }
            throw LibraryBackupError.destinationUnavailable
        }
    }

    /// Free space a backup of `bytes` needs: plus 5 percent and 64 MiB,
    /// counted twice when a temporary copy is made first.
    /// Saturates at `Int64.max` instead of overflowing.
    public static func requiredSpace(for bytes: Int64, temporaryCopy: Bool) -> Int64 {
        let bytes = max(0, bytes)
        let (withMargin, overflow1) = bytes.addingReportingOverflow(bytes / 20)
        let (single, overflow2) = withMargin.addingReportingOverflow(64 << 20)
        guard !overflow1, !overflow2 else { return .max }
        guard temporaryCopy else { return single }
        let (double, overflow3) = single.multipliedReportingOverflow(by: 2)
        return overflow3 ? .max : double
    }
}
