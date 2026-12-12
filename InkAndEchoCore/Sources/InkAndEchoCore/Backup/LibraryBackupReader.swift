import Foundation

/// An opened, validated library backup. Opening checks the whole archive
/// (names, duplicates, symlinks, counts, sizes) and the manifest before
/// anything is written. Each book's parts are then read on demand, so one
/// damaged book never stops the others.
public final class LibraryBackupReader {
    public let manifest: LibraryBackupManifest
    private let archive: LibraryBackupArchiveReader

    public init(url: URL) throws {
        let archive = try LibraryBackupArchiveReader(url: url)
        let manifestData: Data
        do {
            manifestData = try archive.data("manifest.json", limit: LibraryBackup.Limits.manifest)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw LibraryBackupError.notValid
        }
        let manifest = try LibraryBackupManifest.decode(manifestData)
        try Self.checkLimits(archive.records, manifest: manifest)
        self.archive = archive
        self.manifest = manifest
    }

    /// Section 9: entry counts by manifest key, the 256 MiB total of the
    /// manifest, settings and state files, and media Stored at the size the
    /// manifest gives. Any failure refuses the whole archive.
    static func checkLimits(_ records: [String: ZipCentralRecord], manifest: LibraryBackupManifest) throws {
        let keys = Set(manifest.books.map(\.key))
        var perBook: [String: Int] = [:]
        var unknown = 0
        var dataTotal: UInt64 = 0
        for (name, record) in records {
            let parts = name.split(separator: "/", maxSplits: 2, omittingEmptySubsequences: false)
            let isState = parts.count == 3 && parts[0] == "library" && parts[2] == "state.json"
            if name == "manifest.json" || name == "settings.json" || isState {
                let (sum, overflow) = dataTotal.addingReportingOverflow(record.uncompressedSize)
                guard !overflow else { throw LibraryBackupError.notValid }
                dataTotal = sum
            }
            if parts.first == "files", record.method != 0 || record.compressedSize != record.uncompressedSize {
                throw LibraryBackupError.notValid
            }
            if name == "manifest.json" || name == "settings.json" { continue }
            if parts.count >= 3, parts[0] == "library" || parts[0] == "files", keys.contains(String(parts[1])) {
                perBook[String(parts[1]), default: 0] += 1
            } else {
                unknown += 1
            }
        }
        guard unknown <= LibraryBackup.Limits.unknownEntries,
              perBook.values.allSatisfy({ $0 <= LibraryBackup.Limits.entriesPerBook }),
              dataTotal < UInt64(LibraryBackup.Limits.dataTotal) else {
            throw LibraryBackupError.notValid
        }
        for book in manifest.books {
            let references = [book.files?.ebook].compactMap { $0 } + (book.files?.audio ?? [])
            for file in references {
                if let record = records[file.path], record.uncompressedSize != UInt64(file.bytes) {
                    throw LibraryBackupError.notValid
                }
            }
        }
    }

    /// Nil when the backup carries no settings. Throws a plain reason when
    /// they are there but cannot be read.
    public func settings() throws(LibraryBackupSkipped) -> LibraryBackupSettingsFile? {
        guard manifest.settingsIncluded else { return nil }
        do {
            return try LibraryBackupSettingsFile.decode(archive.data("settings.json", limit: LibraryBackup.Limits.settings))
        } catch {
            throw LibraryBackupSkipped(title: "Settings", reason: "they could not be read from the backup")
        }
    }

    public func state(for book: LibraryBackupBook) throws(LibraryBackupSkipped) -> LibraryBackupState {
        let data: Data
        do {
            data = try archive.data(book.statePath, limit: LibraryBackup.Limits.state)
        } catch LibraryBackupEntryError.missing {
            throw LibraryBackupSkipped(title: book.title, reason: Reason.stateMissing)
        } catch {
            throw LibraryBackupSkipped(title: book.title, reason: Reason.stateDamaged)
        }
        do {
            return try LibraryBackupState.decode(data)
        } catch {
            throw LibraryBackupSkipped(title: book.title, reason: Reason.stateDamaged)
        }
    }

    /// The per-book sync file as written, checked against the manifest's
    /// audio. Nil when the book has none.
    public func sync(for book: LibraryBackupBook) throws(LibraryBackupSkipped) -> (data: Data, backup: SyncBackup)? {
        guard book.hasSync else { return nil }
        let data: Data
        do {
            data = try archive.data(book.syncPath, limit: LibraryBackup.Limits.sync)
        } catch LibraryBackupEntryError.missing {
            throw LibraryBackupSkipped(title: book.title, reason: Reason.syncMissing)
        } catch {
            throw LibraryBackupSkipped(title: book.title, reason: Reason.syncDamaged)
        }
        guard let backup = try? SyncBackup.decode(data) else {
            throw LibraryBackupSkipped(title: book.title, reason: Reason.syncDamaged)
        }
        if let audio = book.audio, audio.sha256 != backup.audio.sha256 || audio.partsSha256 != backup.audio.partsSha256 {
            throw LibraryBackupSkipped(title: book.title, reason: Reason.syncAudioDiffers)
        }
        return (data, backup)
    }

    /// The cover's bytes, when they are a JPEG or PNG.
    public func cover(for book: LibraryBackupBook) -> Data? {
        guard let path = book.coverPath,
              let data = try? archive.data(path, limit: LibraryBackup.Limits.cover),
              LibraryBackupImage.format(of: data) != nil else { return nil }
        return data
    }

    public var hasFiles: Bool { manifest.contents == .dataAndFiles }

    /// Streams the stored ebook to `destination` and checks its digest.
    public func extractEbook(of book: LibraryBackupBook, to destination: URL, progress: (Int64) -> Void = { _ in }) throws {
        guard let file = book.files?.ebook else { throw LibraryBackupSkipped(title: book.title, reason: Reason.filesMissing) }
        try extract(file, title: book.title, limit: LibraryBackup.Limits.ebook, to: destination, progress: progress)
    }

    /// Streams the stored audio to `destination` and checks its digest.
    public func extractAudio(of book: LibraryBackupBook, to destination: URL, progress: (Int64) -> Void = { _ in }) throws {
        guard let file = book.files?.audio.first else { throw LibraryBackupSkipped(title: book.title, reason: Reason.filesMissing) }
        try extract(file, title: book.title, limit: LibraryBackup.Limits.audio, to: destination, progress: progress)
    }

    private func extract(
        _ file: LibraryBackupBook.FileReference, title: String, limit: Int64, to destination: URL,
        progress: (Int64) -> Void
    ) throws {
        let digest: String
        do {
            digest = try archive.extract(file.path, limit: limit, to: destination, progress: progress)
        } catch is CancellationError {
            throw CancellationError()
        } catch LibraryBackupEntryError.missing {
            throw LibraryBackupSkipped(title: title, reason: Reason.filesMissing)
        } catch is LibraryBackupEntryError {
            throw LibraryBackupSkipped(title: title, reason: Reason.filesDamaged)
        } catch {
            // Writing here failed, not the backup.
            if AudiobookFileError.isOutOfStorage(error) { throw LibraryBackupError.notEnoughSpace(needed: file.bytes) }
            throw LibraryBackupSkipped(title: title, reason: Reason.filesNotWritten)
        }
        guard digest == file.sha256 else {
            try? FileManager.default.removeItem(at: destination)
            throw LibraryBackupSkipped(title: title, reason: Reason.filesDamaged)
        }
    }

    /// The reasons a restore gives, word for word.
    public enum Reason {
        public static let stateMissing = "its notes and place are missing from the backup"
        public static let stateDamaged = "its notes and place in the backup are damaged"
        public static let syncMissing = "its sync is missing from the backup"
        public static let syncDamaged = "its sync in the backup is damaged"
        public static let syncAudioDiffers = "its sync does not match its audiobook details"
        public static let filesMissing = "its files are missing from the backup"
        public static let filesDamaged = "its files in the backup are damaged"
        public static let filesNotWritten = "its files could not be saved on this device"
    }
}

/// Image formats a cover may have in a backup.
public enum LibraryBackupImage {
    public static func format(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(8))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "jpg" }
        if bytes == [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] { return "png" }
        return nil
    }
}
