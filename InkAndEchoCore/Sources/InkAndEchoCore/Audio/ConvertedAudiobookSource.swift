import Foundation

/// Associates the original single-file audiobook with its local conversion.
/// The converted hash binds the sidecar to the exact audio on disk.
public struct ConvertedAudiobookSource: Codable, Sendable, Equatable {
    public let sourceSHA256: String
    public let convertedSHA256: String

    public init(sourceSHA256: String, convertedSHA256: String) {
        self.sourceSHA256 = sourceSHA256
        self.convertedSHA256 = convertedSHA256
    }

    public static func sidecar(in directory: URL) -> URL {
        directory.appendingPathComponent("audio-source.json")
    }

    public func write(to url: URL) throws {
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    static func originalDigest(beside url: URL, matching digest: String) -> String? {
        let sidecar = sidecar(in: url.deletingLastPathComponent())
        guard let data = try? Data(contentsOf: sidecar),
              let source = try? JSONDecoder().decode(Self.self, from: data),
              source.convertedSHA256 == digest, isSHA256Hex(source.sourceSHA256) else { return nil }
        return source.sourceSHA256
    }
}
