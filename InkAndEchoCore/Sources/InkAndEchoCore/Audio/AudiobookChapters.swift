import Foundation

/// Part boundaries recorded when a multi-file audiobook is stitched into one
/// file at attach time. Sits beside the audio as `chapters.json` — future
/// scrubber ticks / chapter labels read it. Sync backups use the source
/// digests to identify attachments produced by different stitchers.
public struct AudiobookChapters: Codable, Sendable, Equatable {
    public struct Chapter: Codable, Sendable, Equatable {
        /// Source-part title (metadata title tag, else filename stem).
        public let title: String
        /// Cumulative offset of this part's start in the stitched file.
        public let startSeconds: Double

        public init(title: String, startSeconds: Double) {
            self.title = title
            self.startSeconds = startSeconds
        }
    }

    public let chapters: [Chapter]
    /// SHA-256 digests of the original files in playback order.
    public let partsSha256: [String]?

    /// Source digests cover every chapter of a stitched audiobook.
    public var validatedPartsSha256: [String]? {
        guard let partsSha256, partsSha256.count == chapters.count, Self.areValidPartHashes(partsSha256) else { return nil }
        return partsSha256
    }

    static func areValidPartHashes(_ parts: [String]) -> Bool {
        parts.count >= 2 && parts.allSatisfy(isSHA256Hex)
    }

    public init(chapters: [Chapter], partsSha256: [String]? = nil) {
        self.chapters = chapters
        self.partsSha256 = partsSha256
    }

    public static func sidecar(in bookDirectory: URL) -> URL {
        bookDirectory.appendingPathComponent("chapters.json")
    }

    public func write(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public static func load(from url: URL) throws -> AudiobookChapters {
        try JSONDecoder().decode(AudiobookChapters.self, from: Data(contentsOf: url))
    }
}
