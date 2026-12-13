import Foundation

/// A backup book's data kept until its ebook or its audio arrives (section 8).
public struct PendingBackupEntry: Codable, Sendable, Equatable {
    public enum Stage: String, Codable, Sendable {
        case waitingForEbook
        case waitingForAudio
    }

    public struct Fingerprint: Codable, Sendable, Equatable {
        public var wordListSha256: String
        public var ebookFileSha256: String?
        /// The original file a Flutter desktop conversion came from.
        public var ebookSourceSha256: String?

        public init(wordListSha256: String, ebookFileSha256: String?, ebookSourceSha256: String? = nil) {
            self.wordListSha256 = wordListSha256
            self.ebookFileSha256 = ebookFileSha256
            self.ebookSourceSha256 = ebookSourceSha256
        }

        /// Whether an ebook with this file hash is the one this entry waits for.
        func matches(wordListSha256 other: String, ebookFileSha256 file: String?) -> Bool {
            wordListSha256 == other || (file != nil && (ebookFileSha256 == file || ebookSourceSha256 == file))
        }
    }

    public var receivedAt: Date
    public var backupCreatedAt: Date
    public var stage: Stage
    public var bookId: String?
    public var title: String
    public var fingerprint: Fingerprint
    public var placesChoice: LibraryBackupMerge.PlacesChoice
    public var reason: String?

    public init(
        receivedAt: Date, backupCreatedAt: Date, stage: Stage, bookId: String?, title: String,
        fingerprint: Fingerprint, placesChoice: LibraryBackupMerge.PlacesChoice, reason: String?
    ) {
        self.receivedAt = receivedAt
        self.backupCreatedAt = backupCreatedAt
        self.stage = stage
        self.bookId = bookId
        self.title = title
        self.fingerprint = fingerprint
        self.placesChoice = placesChoice
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case pendingVersion, receivedAt, backupCreatedAt, stage, bookId, title, fingerprint, placesChoice, reason
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard let received = WireDate.parse(try values.decode(String.self, forKey: .receivedAt)),
              let created = WireDate.parse(try values.decode(String.self, forKey: .backupCreatedAt)) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Bad date."))
        }
        receivedAt = received
        backupCreatedAt = created
        stage = try values.decode(Stage.self, forKey: .stage)
        bookId = try values.decodeIfPresent(String.self, forKey: .bookId)
        title = try values.decode(String.self, forKey: .title)
        fingerprint = try values.decode(Fingerprint.self, forKey: .fingerprint)
        placesChoice = (try? values.decodeIfPresent(LibraryBackupMerge.PlacesChoice.self, forKey: .placesChoice)) ?? .keepMine
        reason = try values.decodeIfPresent(String.self, forKey: .reason)
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(1, forKey: .pendingVersion)
        try values.encode(WireDate.string(receivedAt), forKey: .receivedAt)
        try values.encode(WireDate.string(backupCreatedAt), forKey: .backupCreatedAt)
        try values.encode(stage, forKey: .stage)
        try values.encode(bookId, forKey: .bookId)
        try values.encode(title, forKey: .title)
        try values.encode(fingerprint, forKey: .fingerprint)
        try values.encode(placesChoice, forKey: .placesChoice)
        try values.encode(reason, forKey: .reason)
    }
}

/// One stored entry and where it lives.
public struct PendingBackupItem: Sendable, Equatable {
    public let folder: URL
    public let entry: PendingBackupEntry

    public var stateURL: URL { folder.appendingPathComponent("state.json") }
    public var syncURL: URL { folder.appendingPathComponent("sync.inkecho-sync.json") }

    public func state() -> LibraryBackupState {
        (try? Data(contentsOf: stateURL)).flatMap { try? LibraryBackupState.decode($0) } ?? LibraryBackupState()
    }

    /// Whether a `state.json` is there that this build cannot read.
    public var hasUnreadableState: Bool {
        guard let data = try? Data(contentsOf: stateURL) else {
            return FileManager.default.fileExists(atPath: stateURL.path)
        }
        return (try? LibraryBackupState.decode(data)) == nil
    }

    /// Only a confirmed absence permits replacing or removing this entry.
    /// A failed lookup can also make fileExists return false.
    public func syncData() throws -> Data? {
        do { return try Data(contentsOf: syncURL) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    public func cover() -> Data? {
        for ext in ["jpg", "png"] {
            if let data = try? Data(contentsOf: folder.appendingPathComponent("cover.\(ext)")) { return data }
        }
        return nil
    }
}

/// Pending entries under `PendingBackup/<folder>/`, each written through a
/// staging folder and a rename. Only `pending.json`, `state.json`, the sync
/// file and a cover are ever written there.
public struct PendingBackupStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `Application Support/InkAndEcho/PendingBackup`.
    public static var device: PendingBackupStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PendingBackupStore(root: support.appendingPathComponent("InkAndEcho/PendingBackup", isDirectory: true))
    }

    /// The folder name, or nil when the id or hash is not safe as one.
    public static func folderName(for entry: PendingBackupEntry) -> String? {
        switch entry.stage {
        case .waitingForEbook:
            return LibraryBackup.isSHA256(entry.fingerprint.wordListSha256) ? entry.fingerprint.wordListSha256 : nil
        case .waitingForAudio:
            guard let id = entry.bookId?.lowercased(), isSafeBookID(id) else { return nil }
            return "book-\(id)"
        }
    }

    static func isSafeBookID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        return (1...64).contains(bytes.count)
            && bytes.allSatisfy { (48...57).contains($0) || (97...122).contains($0) || $0 == 45 }
    }

    public func all() -> [PendingBackupItem] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        )) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("pending.json")),
                  let entry = try? JSONDecoder().decode(PendingBackupEntry.self, from: data),
                  Self.folderName(for: entry) == folder.lastPathComponent else { return nil }
            return PendingBackupItem(folder: folder, entry: entry)
        }
        .sorted { ($0.entry.backupCreatedAt, $0.entry.title) < ($1.entry.backupCreatedAt, $1.entry.title) }
    }

    /// Entries waiting for this ebook, oldest backup first.
    public func waitingForEbook(wordListSha256: String, ebookFileSha256: String?) -> [PendingBackupItem] {
        all().filter {
            $0.entry.stage == .waitingForEbook
                && $0.entry.fingerprint.matches(wordListSha256: wordListSha256, ebookFileSha256: ebookFileSha256)
        }
    }

    /// Syncs waiting for the audio of a book with this text, whatever its id.
    public func waitingForAudio(wordListSha256: String, ebookFileSha256: String?) -> [PendingBackupItem] {
        all().filter {
            $0.entry.stage == .waitingForAudio
                && $0.entry.fingerprint.matches(wordListSha256: wordListSha256, ebookFileSha256: ebookFileSha256)
        }
    }

    public func waitingForAudio(bookID: String) -> PendingBackupItem? {
        let id = bookID.lowercased()
        guard Self.isSafeBookID(id) else { return nil }
        return all().first { $0.entry.stage == .waitingForAudio && $0.folder.lastPathComponent == "book-\(id)" }
    }

    /// Writes or merges an entry. A second backup for the same folder merges
    /// by the restore rules, and the existing sync file stays unless there
    /// is none.
    @discardableResult
    public func save(
        _ entry: PendingBackupEntry, state: LibraryBackupState?, syncData: Data?, cover: Data?
    ) throws -> PendingBackupItem {
        guard let name = Self.folderName(for: entry) else { throw LibraryBackupError.notValid }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let destination = root.appendingPathComponent(name, isDirectory: true)
        let existing = all().first { $0.folder.lastPathComponent == name }
        // A folder this build cannot read (a later version's entry) is never
        // replaced: its data would be lost.
        if existing == nil, fileManager.fileExists(atPath: destination.path) {
            throw LibraryBackupError.pendingFromNewerVersion
        }
        // The same for a state this build cannot read: merging into an empty
        // one would replace what is stored.
        if existing?.hasUnreadableState == true {
            throw LibraryBackupError.pendingFromNewerVersion
        }
        let keptSync: Data?
        do { keptSync = try existing?.syncData() ?? syncData }
        catch { throw LibraryBackupError.pendingFromNewerVersion }

        var entry = entry
        var mergedState = state
        if let existing {
            if let state {
                mergedState = LibraryBackupMerge.combine(existing.state(), with: state)
            } else if fileManager.fileExists(atPath: existing.stateURL.path) {
                mergedState = existing.state()
            }
            if existing.entry.backupCreatedAt > entry.backupCreatedAt {
                entry.backupCreatedAt = existing.entry.backupCreatedAt
                entry.placesChoice = existing.entry.placesChoice
            }
            // Section 8: the existing file hash stays when there is one.
            entry.fingerprint.ebookFileSha256 = existing.entry.fingerprint.ebookFileSha256 ?? entry.fingerprint.ebookFileSha256
            entry.fingerprint.ebookSourceSha256 = existing.entry.fingerprint.ebookSourceSha256 ?? entry.fingerprint.ebookSourceSha256
        }

        let staging = root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: staging) }
        try LibraryBackup.encoder().encode(entry).write(to: staging.appendingPathComponent("pending.json"))
        if let mergedState {
            try mergedState.encoded().write(to: staging.appendingPathComponent("state.json"))
        }
        if let keptSync {
            try keptSync.write(to: staging.appendingPathComponent("sync.inkecho-sync.json"))
        }
        if let image = existing?.cover() ?? cover, let ext = LibraryBackupImage.format(of: image) {
            try image.write(to: staging.appendingPathComponent("cover.\(ext)"))
        }
        if fileManager.fileExists(atPath: destination.path) {
            let old = root.appendingPathComponent(".old-\(UUID().uuidString)", isDirectory: true)
            try fileManager.moveItem(at: destination, to: old)
            do {
                try fileManager.moveItem(at: staging, to: destination)
            } catch {
                try? fileManager.moveItem(at: old, to: destination)
                throw error
            }
            try? fileManager.removeItem(at: old)
        } else {
            try fileManager.moveItem(at: staging, to: destination)
        }
        return PendingBackupItem(folder: destination, entry: entry)
    }

    /// Forget deletes the entry and nothing else.
    public func remove(_ item: PendingBackupItem) {
        guard item.folder.deletingLastPathComponent().standardizedFileURL == root.standardizedFileURL else { return }
        try? FileManager.default.removeItem(at: item.folder)
    }

    public func removeAll() {
        for item in all() { remove(item) }
    }

    /// After applying the state, move a matching sync or retire the entry.
    /// A read failure leaves the original folder intact for a later attempt.
    public func finishImport(_ item: PendingBackupItem, bookID: String, wordListSha256: String) throws {
        guard let data = try item.syncData(), item.entry.fingerprint.wordListSha256 == wordListSha256 else {
            remove(item)
            return
        }
        _ = try waitForAudio(item, bookID: bookID, reason: nil, syncData: data)
    }

    /// A sync waiting for a removed book follows the next copy.
    @discardableResult
    public func waitForAudio(_ item: PendingBackupItem, bookID: String, reason: String?) throws -> PendingBackupItem {
        try waitForAudio(item, bookID: bookID, reason: reason, syncData: item.syncData())
    }

    private func waitForAudio(
        _ item: PendingBackupItem, bookID: String, reason: String?, syncData: Data?
    ) throws -> PendingBackupItem {
        var entry = item.entry
        entry.stage = .waitingForAudio
        entry.bookId = bookID.lowercased()
        entry.reason = reason
        let saved = try save(entry, state: nil, syncData: syncData, cover: nil)
        if saved.folder != item.folder { remove(item) }
        return saved
    }
}
