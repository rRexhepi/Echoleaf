#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import InkAndEchoCore

/// The on-disk generation of an attachment. Replacing a file with another at
/// the same URL must invalidate a pending hash, encode, or playback checkpoint.
struct PhoneWatchAudioSource: Codable, Hashable, Sendable {
    struct Signature: Codable, Hashable, Sendable {
        let volume: UInt64
        let inode: UInt64
        let size: UInt64
        let modified: Date
    }

    let url: URL
    let signature: Signature

    init?(_ url: URL) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let volume = attrs[.systemNumber] as? NSNumber,
              let inode = attrs[.systemFileNumber] as? NSNumber,
              let bytes = attrs[.size] as? NSNumber,
              let modified = attrs[.modificationDate] as? Date else { return nil }
        self.url = url
        signature = Signature(volume: volume.uint64Value, inode: inode.uint64Value,
                              size: bytes.uint64Value, modified: modified)
    }

    func isCurrent() -> Bool { PhoneWatchAudioSource(url)?.signature == signature }
}

enum PhoneWatchFileError: LocalizedError {
    case sourceChanged

    var errorDescription: String? {
        "The audiobook changed on iPhone. Choose Send to Watch again."
    }
}

/// Identity hashes are computed once per file generation and reused by package
/// preparation and progress synchronization. Only immutable source data leaves
/// the main actor.
@MainActor
final class PhoneWatchAudioIdentities {
    private struct Entry: Codable {
        let signature: PhoneWatchAudioSource.Signature
        let digest: String
    }

    private let cacheURL: URL
    private var cache: [UUID: Entry]
    private var tasks: [PhoneWatchAudioSource: Task<String, Error>] = [:]

    init(in directory: URL) {
        cacheURL = directory.appendingPathComponent("source-identities.json")
        cache = (try? JSONDecoder().decode([UUID: Entry].self, from: Data(contentsOf: cacheURL))) ?? [:]
    }

    func cached(bookID: UUID, source: PhoneWatchAudioSource) -> WatchAudioIdentity? {
        guard let entry = cache[bookID], entry.signature == source.signature else { return nil }
        return WatchAudioIdentity(bookID: bookID, sourceDigest: entry.digest)
    }

    func resolve(bookID: UUID, source: PhoneWatchAudioSource) async throws -> WatchAudioIdentity {
        if let identity = cached(bookID: bookID, source: source) { return identity }
        let task: Task<String, Error>
        if let running = tasks[source] {
            task = running
        } else {
            task = Task.detached(priority: .utility) {
                guard source.isCurrent() else { throw PhoneWatchFileError.sourceChanged }
                let digest = try sha256(ofFileAt: source.url)
                guard source.isCurrent() else { throw PhoneWatchFileError.sourceChanged }
                return digest
            }
            tasks[source] = task
        }
        defer { tasks[source] = nil }
        let digest = try await task.value
        guard source.isCurrent() else { throw PhoneWatchFileError.sourceChanged }
        cache[bookID] = Entry(signature: source.signature, digest: digest)
        try? JSONEncoder().encode(cache).write(to: cacheURL, options: .atomic)
        try Task.checkCancellation()
        return WatchAudioIdentity(bookID: bookID, sourceDigest: digest)
    }
}
#endif
