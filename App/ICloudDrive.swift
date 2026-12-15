import CryptoKit
import Foundation

enum CloudIssue: LocalizedError {
    case accountChanged, unavailable, pending, invalid, changed, busy

    var errorDescription: String? {
        switch self {
        case .accountChanged: "The iCloud account changed or signed out. Sync is off. Check the account before turning it on again."
        case .unavailable: "iCloud Drive is unavailable. Check your Apple Account and iCloud Drive settings."
        case .pending: "Waiting for iCloud Drive to download files."
        case .invalid: "A library file is missing, damaged, or from an incompatible version of Echoleaf."
        case .changed: "A book changed during sync. Echoleaf will try again."
        case .busy: "Waiting for the book to close or playback or another library task to finish."
        }
    }
}

/// The local stat cache is never copied to iCloud. Replacing an attachment
/// changes its inode even for same-size files with preserved timestamps.
struct CloudFingerprint: Codable, Equatable, Sendable {
    let inode: UInt64
    let size: Int64
    let modified, created: Date

    init(_ url: URL) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date,
              let created = attributes[.creationDate] as? Date else { throw CloudIssue.invalid }
        self.inode = inode.uint64Value
        self.size = size.int64Value
        self.modified = modified
        self.created = created
    }
}

extension CloudAsset {
    init(data: Data) {
        self.init(digest: Self.hex(SHA256.hash(data: data)), size: Int64(data.count))
    }

    private static func hex(_ hash: SHA256.Digest) -> String {
        hash.map { String(format: "%02x", $0) }.joined()
    }

    /// Stream the whole file with bounded memory. Never publish or install
    /// a partial transfer, including after cancellation or a source change.
    static func stream(from source: URL, to target: URL? = nil) throws -> Self {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output: FileHandle?
        if let target {
            try Data().write(to: target, options: .withoutOverwriting)
            output = try FileHandle(forWritingTo: target)
        } else { output = nil }
        defer { try? output?.close() }
        var hash = SHA256()
        var size: Int64 = 0
        while true {
            try Task.checkCancellation()
            let more = try autoreleasepool {
                guard let block = try input.read(upToCount: 1024 * 1024), !block.isEmpty else { return false }
                hash.update(data: block)
                size += Int64(block.count)
                try output?.write(contentsOf: block)
                return true
            }
            if !more { break }
        }
        try output?.close()
        return Self(digest: hex(hash.finalize()), size: size)
    }
}

/// File coordination callbacks run synchronously before coordinate returns.
/// The result of one call is never shared with another operation.
private final class AccessResult<T>: @unchecked Sendable {
    var result: Result<T, Error>?
}

struct CloudDrive: Sendable {
    static let folder = "Echoleaf-v1"
    let root: URL
    let ubiquitous: Bool
    let authorized: @Sendable () -> Bool

    func check() throws {
        try Task.checkCancellation()
        guard authorized() else { throw CloudIssue.accountChanged }
    }

    /// Each device owns its own small manifests. Discovery takes the union
    /// of the metadata query and the directory listing, including the hidden
    /// .name.icloud form used by file providers for evicted items.
    struct Index: Sendable {
        var names: Set<String>
        var uploading = false
        var error: String?

        static func name(_ raw: String) -> String {
            raw.hasPrefix(".") && raw.hasSuffix(".icloud") ? String(raw.dropFirst().dropLast(7)) : raw
        }
    }

    func index(discovered: Set<String>) throws -> Index {
        try check()
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var index = Index(names: discovered)
        for item in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            let name = Index.name(item.lastPathComponent)
            guard ["echo", "gone", "asset"].contains((name as NSString).pathExtension) else { continue }
            index.names.insert(name)
            guard ubiquitous else { continue }
            if let values = try? item.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey, .ubiquitousItemUploadingErrorKey]) {
                if values.ubiquitousItemIsUploaded == false { index.uploading = true }
                if let error = values.ubiquitousItemUploadingError { index.error = error.localizedDescription }
            }
        }
        return index
    }

    private func coordinate<T>(_ url: URL, write: NSFileCoordinator.WritingOptions? = nil,
                               _ body: @Sendable (URL) throws -> T) throws -> T {
        try check()
        guard ubiquitous else { return try body(url) }
        let result = AccessResult<T>()
        var error: NSError?
        let coordinator = NSFileCoordinator()
        if let write {
            coordinator.coordinate(writingItemAt: url, options: write, error: &error) { @Sendable target in
                result.result = Result { try check(); return try body(target) }
            }
        } else {
            coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &error) { @Sendable source in
                result.result = Result { try check(); return try body(source) }
            }
        }
        if let error { throw error }
        guard let value = result.result else { throw CloudIssue.unavailable }
        return try value.get()
    }

    private func exists(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.path) ||
            fm.fileExists(atPath: root.appendingPathComponent(".\(url.lastPathComponent).icloud").path)
    }

    func request(_ names: Set<String>) throws {
        try check()
        var pending = false
        for name in names {
            let url = root.appendingPathComponent(name)
            if ubiquitous {
                let values = try? url.resourceValues(forKeys: [
                    .ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey
                ])
                if values?.ubiquitousItemDownloadingStatus == .notDownloaded ||
                    values?.ubiquitousItemDownloadingStatus == .downloaded ||
                    values?.ubiquitousItemDownloadingError != nil ||
                    !FileManager.default.fileExists(atPath: url.path) {
                    try check()
                    do { try FileManager.default.startDownloadingUbiquitousItem(at: url) }
                    catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {}
                    if let error = values?.ubiquitousItemDownloadingError { throw error }
                    pending = true
                }
            } else if !FileManager.default.fileExists(atPath: url.path) {
                pending = true
            }
        }
        if pending { throw CloudIssue.pending }
    }

    func read<T: Codable & Sendable>(_ name: String, merge: @Sendable (T, T) throws -> T,
                                     validate: @Sendable (T) -> Bool) throws -> T {
        let url = root.appendingPathComponent(name)
        @Sendable func decode(_ file: URL) throws -> T {
            guard try CloudFingerprint(file).size <= 64 * 1024 * 1024 else { throw CloudIssue.invalid }
            let result = try JSONDecoder().decode(T.self, from: Data(contentsOf: file))
            guard validate(result) else { throw CloudIssue.invalid }
            return result
        }
        // Normally the only writer is this installation. A restored device
        // or an interrupted provider move can still produce file versions.
        guard ubiquitous, try url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey])
            .ubiquitousItemHasUnresolvedConflicts == true else {
            return try coordinate(url, decode)
        }
        return try coordinate(url, write: .forMerging) { target in
            let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: target) ?? []
            var result = try decode(target)
            for version in conflicts { result = try merge(result, decode(version.url)) }
            try check()
            try JSONEncoder().encode(result).write(to: target, options: .atomic)
            for version in conflicts { version.isResolved = true }
            return result
        }
    }

    func publish<T: Encodable>(_ value: T, as name: String) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= 64 * 1024 * 1024 else { throw CloudIssue.invalid }
        try coordinate(root.appendingPathComponent(name), write: .forReplacing) { url in
            try data.write(to: url, options: .atomic)
        }
    }

    func remove(_ name: String) throws {
        let url = root.appendingPathComponent(name)
        guard exists(url) else { return }
        try coordinate(url, write: .forDeleting) { target in
            try FileManager.default.removeItem(at: target)
        }
    }

    static func name(_ asset: CloudAsset, for id: UUID) -> String {
        "\(id.uuidString)_\(asset.digest).asset"
    }

    /// Stage on the local volume, then move the complete file into the
    /// container. Never move the library's own copy into iCloud.
    func upload(_ asset: CloudAsset, for id: UUID, from source: URL) throws {
        try check()
        let url = root.appendingPathComponent(Self.name(asset, for: id))
        if exists(url) {
            if !ubiquitous || (try? url.resourceValues(forKeys: [.ubiquitousItemHasUnresolvedConflictsKey])
                .ubiquitousItemHasUnresolvedConflicts) != true { return }
            try coordinate(url, write: .forMerging) { target in
                guard try CloudAsset.stream(from: target) == asset else { throw CloudIssue.invalid }
                try check()
                NSFileVersion.unresolvedConflictVersionsOfItem(at: target)?.forEach { $0.isResolved = true }
            }
            return
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard try CloudAsset.stream(from: source, to: temp) == asset else { throw CloudIssue.changed }
        try coordinate(url, write: []) { target in
            if !exists(target) { try FileManager.default.moveItem(at: temp, to: target) }
        }
    }

    func download(_ asset: CloudAsset, for id: UUID, to destination: URL) throws {
        try coordinate(root.appendingPathComponent(Self.name(asset, for: id))) { url in
            guard try CloudFingerprint(url).size == asset.size,
                  try CloudAsset.stream(from: url, to: destination) == asset else { throw CloudIssue.invalid }
        }
    }
}
