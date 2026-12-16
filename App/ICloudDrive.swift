import CryptoKit
import Foundation

enum CloudIssue: LocalizedError {
    case accountChanged, unavailable, pending, invalid, changed, busy, assetConflict

    var errorDescription: String? {
        switch self {
        case .accountChanged: "The iCloud account changed or signed out. Sync is off. Check the account before turning it on again."
        case .unavailable: "iCloud Drive is unavailable. Check your Apple Account and iCloud Drive settings."
        case .pending: "Waiting for iCloud Drive to download files."
        case .invalid: "A library file is missing, damaged, or from an incompatible version of Echoleaf."
        case .changed: "A book changed during sync. Echoleaf will try again."
        case .busy: "Waiting for the book to close or playback or another library task to finish."
        case .assetConflict: "An iCloud file has conflicting copies. Echoleaf will check again when the file is available locally."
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

/// Task cancellation alone cannot interrupt a synchronous wait for a
/// presenter to relinquish access. Each run coordinates one file at a time.
final class CloudCoordination: @unchecked Sendable {
    private let lock = NSLock()
    private var current: NSFileCoordinator?
    private var cancelled = false

    func begin(_ coordinator: NSFileCoordinator) throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            current = coordinator
        }
    }

    func end() { lock.withLock { current = nil } }

    func cancel() {
        let coordinator = lock.withLock {
            cancelled = true
            return current
        }
        coordinator?.cancel()
    }
}

protocol CloudVersion {
    var url: URL { get }
    var hasLocalContents: Bool { get }
    var isConflict: Bool { get }
    var isResolved: Bool { get }
}

extension NSFileVersion: CloudVersion {}

struct CloudDrive: Sendable {
    static let folder = "Echoleaf-v1"
    let root: URL
    let ubiquitous: Bool
    let authorized: @Sendable () -> Bool
    var coordination = CloudCoordination()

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
        try coordination.begin(coordinator)
        defer { coordination.end() }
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

    private static func missing(_ error: Error) -> Bool {
        let error = error as NSError
        return (error.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(error.code)) ||
            (error.domain == NSPOSIXErrorDomain && error.code == ENOENT)
    }

    struct Download {
        let pending: Bool
        let error: Error?

        static func state(_ item: URL) -> Download {
            // A URL may cache the failure that prompted a retry.
            var url = item
            url.removeAllCachedResourceValues()
            let values = try? url.resourceValues(forKeys: [
                .ubiquitousItemDownloadingStatusKey, .ubiquitousItemDownloadingErrorKey,
                .ubiquitousItemIsDownloadingKey
            ])
            let missing = !FileManager.default.fileExists(atPath: url.path)
            let stale = values?.ubiquitousItemDownloadingStatus == .downloaded ||
                values?.ubiquitousItemDownloadingStatus == .notDownloaded
            let active = values?.ubiquitousItemIsDownloading == true
            return Download(pending: missing || stale || active,
                            error: active ? nil : values?.ubiquitousItemDownloadingError)
        }
    }

    func request(_ names: Set<String>, state: (URL) -> Download = Download.state, start: (URL) throws -> Void = {
        try FileManager.default.startDownloadingUbiquitousItem(at: $0)
    }) throws {
        try check()
        var pending = false
        var failure: Error?
        for name in names.sorted() {
            let url = root.appendingPathComponent(name)
            if ubiquitous {
                let prior = state(url)
                if prior.pending || prior.error != nil {
                    try check()
                    // Enqueueing can succeed while the provider continues
                    // reporting an error. Do not rethrow the stale snapshot.
                    do {
                        try start(url)
                        if prior.error != nil, let error = state(url).error,
                           failure == nil && !Self.missing(error) { failure = error }
                    } catch { if failure == nil && !Self.missing(error) { failure = error } }
                    pending = true
                }
            } else if !FileManager.default.fileExists(atPath: url.path) {
                pending = true
            }
        }
        try check()
        if let failure { throw failure }
        if pending { throw CloudIssue.pending }
    }

    /// A nonlocal conflict is downloaded by coordinating a read of the
    /// version *before* acquiring the target's merge write. No history scan.
    func materialize(_ versions: [any CloudVersion]) throws {
        var pending = false
        for version in versions where version.isConflict && !version.isResolved && !version.hasLocalContents {
            try check()
            do {
                try coordinate(version.url) { source in
                    _ = try Self.regularFileSize(source)
                    let handle = try FileHandle(forReadingFrom: source)
                    defer { try? handle.close() }
                    _ = try handle.read(upToCount: 1)
                }
            } catch where Self.missing(error) { pending = true }
        }
        if pending { throw CloudIssue.pending }
    }

    /// Re-query while holding the write. A download may still be pending,
    /// or another nonlocal conflict may have appeared since the read.
    private func mergeConflicts<T>(_ url: URL, _ merge: @Sendable (URL, [NSFileVersion]) throws -> T) throws -> T {
        try materialize(NSFileVersion.unresolvedConflictVersionsOfItem(at: url) ?? [])
        return try coordinate(url, write: .forMerging) { target in
            let conflicts = NSFileVersion.unresolvedConflictVersionsOfItem(at: target) ?? []
            guard conflicts.allSatisfy(\.hasLocalContents) else { throw CloudIssue.pending }
            return try merge(target, conflicts)
        }
    }

    /// Only remove the exact versions folded into the committed value. A
    /// provider may report additional versions during or after this write.
    private func retire(_ versions: [NSFileVersion]) throws {
        var failure: Error?
        for version in versions {
            try check()
            version.isResolved = true
            do { try version.remove() }
            catch { if failure == nil && !Self.missing(error) { failure = error } }
        }
        if let failure { throw failure }
    }

    /// Corrupt or newer-format conflicts remain available for recovery.
    /// Check for fields this decoder would silently discard before merging.
    func fold<T: Codable>(_ target: URL, conflicts: [URL], decode: (URL) throws -> T,
                          merge: (T, T) throws -> T) throws -> (T, [Int]) {
        var result = try decode(target)
        func understood(_ value: T, _ url: URL) throws -> Bool {
            let original = try JSONSerialization.jsonObject(with: Data(contentsOf: url), options: .fragmentsAllowed)
            let roundTrip = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)
            return (original as AnyObject).isEqual(roundTrip)
        }
        guard !conflicts.isEmpty, try understood(result, target) else { return (result, []) }
        var used: [Int] = []
        for (index, url) in conflicts.enumerated() {
            try check()
            guard let value = try? decode(url), (try? understood(value, url)) == true else { continue }
            result = try merge(result, value)
            used.append(index)
        }
        return (result, used)
    }

    private static func regularFileSize(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false,
              let size = values.fileSize, size >= 0 else { throw CloudIssue.invalid }
        return Int64(size)
    }

    func read<T: Codable & Sendable>(_ name: String, merge: @Sendable (T, T) throws -> T,
                                     validate: @Sendable (T) -> Bool) throws -> T {
        let url = root.appendingPathComponent(name)
        @Sendable func decode(_ file: URL) throws -> T {
            guard try Self.regularFileSize(file) <= 64 * 1024 * 1024 else { throw CloudIssue.invalid }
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
        return try mergeConflicts(url) { target, conflicts in
            let (result, used) = try fold(target, conflicts: conflicts.map(\.url), decode: decode, merge: merge)
            guard !used.isEmpty else { return result }
            let data = try JSONEncoder().encode(result)
            guard data.count <= 64 * 1024 * 1024 else { throw CloudIssue.invalid }
            try check()
            try data.write(to: target, options: .atomic)
            try retire(used.map { conflicts[$0] })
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
        do {
            try coordinate(url, write: .forDeleting) { target in
                try FileManager.default.removeItem(at: target)
            }
        } catch where Self.missing(error) {} // Another device already retired it.
    }

    static func name(_ asset: CloudAsset, for id: UUID) -> String {
        "\(id.uuidString)_\(asset.digest).asset"
    }

    /// Stage on the local volume, then move the complete file into the
    /// container. Never move the library's own copy into iCloud.
    func upload(_ asset: CloudAsset, for id: UUID, from source: URL) throws -> CloudIssue? {
        try upload(asset, for: id) { try CloudAsset.stream(from: source, to: $0) }
    }

    func upload(_ asset: CloudAsset, for id: UUID, data: Data) throws -> CloudIssue? {
        try upload(asset, for: id) { target in
            try data.write(to: target, options: .withoutOverwriting)
            return CloudAsset(data: data)
        }
    }

    private func upload(_ asset: CloudAsset, for id: UUID, stage: (URL) throws -> CloudAsset) throws -> CloudIssue? {
        try check()
        let url = root.appendingPathComponent(Self.name(asset, for: id))
        if exists(url) {
            guard ubiquitous, let state = try? url.resourceValues(forKeys: [
                .ubiquitousItemHasUnresolvedConflictsKey, .ubiquitousItemDownloadingStatusKey
            ]), state.ubiquitousItemHasUnresolvedConflicts == true else { return nil }
            return try resolveConflict(asset, at: url, status: state.ubiquitousItemDownloadingStatus)
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard try stage(temp) == asset else { throw CloudIssue.changed }
        try coordinate(url, write: []) { target in
            if !exists(target) { try FileManager.default.moveItem(at: temp, to: target) }
        }
        return nil
    }

    func resolveConflict(_ asset: CloudAsset, at url: URL, status: URLUbiquitousItemDownloadingStatus?) throws -> CloudIssue? {
        // Do not fetch a whole evicted audiobook for housekeeping. Keep
        // publishing progress and report the conflict until we can verify it.
        guard status == .current else { return .assetConflict }
        return try mergeConflicts(url) { target, conflicts in
            guard !conflicts.isEmpty else { return nil }
            guard try Self.regularFileSize(target) == asset.size,
                  try CloudAsset.stream(from: target) == asset else { throw CloudIssue.invalid }
            let duplicates = conflicts.filter {
                (try? Self.regularFileSize($0.url)) == asset.size && (try? CloudAsset.stream(from: $0.url)) == asset
            }
            try retire(duplicates)
            return duplicates.count == conflicts.count ? nil : .invalid
        }
    }

    func download(_ asset: CloudAsset, for id: UUID, to destination: URL) throws {
        try coordinate(root.appendingPathComponent(Self.name(asset, for: id))) { url in
            guard try Self.regularFileSize(url) == asset.size,
                  try CloudAsset.stream(from: url, to: destination) == asset else { throw CloudIssue.invalid }
        }
    }
}
