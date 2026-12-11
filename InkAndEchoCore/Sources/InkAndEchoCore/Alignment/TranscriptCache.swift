import Foundation
import CryptoKit

/// Disk cache for Whisper transcripts, keyed by sha256(audio) + model.
/// Transcription dominates alignment cost (~30 min for a novel), so
/// re-aligning the same audio — after replacing the EPUB, attaching the
/// file to another book record, or iterating on the matcher — should cost
/// seconds, not another full pass. Lives in Caches on purpose: transcripts
/// are regenerable, so the system may purge them and they're never backed
/// up (App Support would upload multi-MB JSON to every iCloud backup).
struct TranscriptCache: Sendable {
    /// Bump whenever the transcription pipeline changes in a way that makes
    /// previously-cached transcripts wrong — `normalizeWord`,
    /// `isSeamDuplicate`, chunk/overlap sizing. Mismatched versions read as
    /// a miss and the next write replaces them.
    static let version = 1

    let directory: URL

    init(directory: URL? = nil) {
        self.directory = directory ?? FileManager.default
            .urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TranscriptCache", isDirectory: true)
    }

    /// Cache key for an audio file transcribed by `model`. The sha256 is
    /// streamed in 1 MB chunks so a multi-GB audiobook never sits in
    /// memory just to be hashed. nil when the file can't be read — the
    /// caller simply skips the cache.
    func key(forAudioAt url: URL, model: String) -> String? {
        guard Self.isSafeModelIdentifier(model), let digest = try? sha256(ofFileAt: url) else { return nil }
        return Self.key(audioSHA256: digest, model: model)
    }

    static func key(audioSHA256: String, model: String) -> String? {
        guard isSafeModelIdentifier(model) else { return nil }
        return "\(audioSHA256)-\(model)"
    }

    static func isSafeModelIdentifier(_ model: String) -> Bool {
        func isAlphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        let bytes = model.utf8
        guard let first = bytes.first, isAlphanumeric(first) else { return false }
        return bytes.dropFirst().allSatisfy { isAlphanumeric($0) || $0 == 45 || $0 == 46 || $0 == 95 }
    }

    /// Whether any transcript is stored, without hashing anything.
    var hasEntries: Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.contains { $0.hasSuffix(".json") }
    }

    func load(key: String) -> [AudioWord]? {
        guard let data = try? Data(contentsOf: fileURL(key: key)),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.version == Self.version else { return nil }
        return payload.words
    }

    func load(
        forAudioSHA256 digest: String, preferredModel: String, allowOtherModels: Bool = true
    ) -> (model: String, words: [AudioWord])? {
        if let words = nonemptyWords(forAudioSHA256: digest, model: preferredModel) {
            return (preferredModel, words)
        }
        guard allowOtherModels,
              let equivalent = AlignmentChoice.equivalentTranscriptModel(for: preferredModel),
              let words = nonemptyWords(forAudioSHA256: digest, model: equivalent) else { return nil }
        return (equivalent, words)
    }

    private func nonemptyWords(forAudioSHA256 digest: String, model: String) -> [AudioWord]? {
        guard let key = Self.key(audioSHA256: digest, model: model),
              let words = load(key: key), !words.isEmpty else { return nil }
        return words
    }

    /// Best-effort: a failed cache write must never fail the alignment.
    func store(_ words: [AudioWord], key: String) {
        try? write(words, key: key)
    }

    func write(_ words: [AudioWord], key: String) throws {
        let data = try JSONEncoder().encode(Payload(version: Self.version, words: words))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: fileURL(key: key), options: .atomic)
    }

    private func fileURL(key: String) -> URL {
        directory.appendingPathComponent("\(key).json")
    }

    private struct Payload: Codable {
        let version: Int
        let words: [AudioWord]
    }
}

/// Private restart data for an unfinished job. Keep each contiguous clip as
/// its own atomic write so checkpointing a long book is linear in its size.
/// The completed cache above keeps its existing, interoperable format.
struct TranscriptCheckpoint {
    struct Clip: Codable {
        let start: Double
        let end: Double
        let words: [AudioWord]
    }

    let directory: URL

    init(directory: URL, key: String) {
        self.directory = directory.appendingPathComponent("transcript-v\(TranscriptCache.version)-\(key)")
    }

    func load(duration: Double) -> (words: [AudioWord], cursor: Double, count: Int) {
        var words: [AudioWord] = []
        var cursor = 0.0
        var count = 0
        while let data = try? Data(contentsOf: clipURL(count)),
              let clip = try? JSONDecoder().decode(Clip.self, from: data),
              clip.start == cursor, clip.end.isFinite, clip.end > cursor,
              duration <= 0 || clip.end <= duration {
            words.append(contentsOf: clip.words)
            cursor = clip.end
            count += 1
        }
        return (words, cursor, count)
    }

    func store(_ clip: Clip, index: Int) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(clip).write(to: clipURL(index), options: .atomic)
    }

    private func clipURL(_ index: Int) -> URL {
        directory.appendingPathComponent("\(index).json")
    }
}

public func sha256(ofFileAt url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
        try Task.checkCancellation()
        hasher.update(data: chunk)
    }
    return sha256Hex(hasher.finalize())
}

func sha256Hex(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
}

func isSHA256Hex(_ string: String) -> Bool {
    string.utf8.count == 64 && string.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
