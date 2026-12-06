import Foundation

public struct WatchDownloadChapter: Codable, Equatable, Sendable {
    public let title: String
    public let start: TimeInterval

    public init(title: String, start: TimeInterval) {
        self.title = title
        self.start = start
    }
}

public struct WatchSentenceCue: Codable, Equatable, Sendable {
    public let start: TimeInterval
    public let end: TimeInterval
    public let text: String

    public init(start: TimeInterval, end: TimeInterval, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct WatchDownloadManifest: Codable, Equatable, Sendable {
    public let transferID: UUID
    public let generation: UInt64
    public let audio: WatchAudioIdentity
    public let book: WatchBookSummary
    public let duration: TimeInterval
    public let audioByteCount: Int64
    public let audioSHA256: String
    public let artwork: Data?
    public let chapters: [WatchDownloadChapter]
    public let sentenceCues: [WatchSentenceCue]
    public let seedPosition: WatchListeningPosition?
    public let sentenceMode: Bool

    private let sentencePrefixEnds: [TimeInterval]

    private enum CodingKeys: String, CodingKey {
        case transferID, generation, audio, book, duration, audioByteCount, audioSHA256
        case artwork, chapters, sentenceCues, seedPosition, sentenceMode
    }

    public init(
        transferID: UUID, generation: UInt64, audio: WatchAudioIdentity, book: WatchBookSummary,
        duration: TimeInterval, audioByteCount: Int64, audioSHA256: String, artwork: Data? = nil,
        chapters: [WatchDownloadChapter] = [], sentenceCues: [WatchSentenceCue] = [],
        seedPosition: WatchListeningPosition? = nil, sentenceMode: Bool = false
    ) {
        self.transferID = transferID
        self.generation = generation
        self.audio = audio
        self.book = book
        self.duration = duration
        self.audioByteCount = audioByteCount
        self.audioSHA256 = audioSHA256
        self.artwork = artwork
        self.chapters = chapters
        self.sentenceCues = sentenceCues
        self.seedPosition = seedPosition
        self.sentenceMode = sentenceMode

        var latestEnd: TimeInterval = 0
        sentencePrefixEnds = sentenceCues.map { cue in
            latestEnd = max(latestEnd, cue.end)
            return latestEnd
        }
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            transferID: try values.decode(UUID.self, forKey: .transferID),
            generation: try values.decode(UInt64.self, forKey: .generation),
            audio: try values.decode(WatchAudioIdentity.self, forKey: .audio),
            book: try values.decode(WatchBookSummary.self, forKey: .book),
            duration: try values.decode(TimeInterval.self, forKey: .duration),
            audioByteCount: try values.decode(Int64.self, forKey: .audioByteCount),
            audioSHA256: try values.decode(String.self, forKey: .audioSHA256),
            artwork: try values.decodeIfPresent(Data.self, forKey: .artwork),
            chapters: try values.decode([WatchDownloadChapter].self, forKey: .chapters),
            sentenceCues: try values.decode([WatchSentenceCue].self, forKey: .sentenceCues),
            seedPosition: try values.decodeIfPresent(WatchListeningPosition.self, forKey: .seedPosition),
            sentenceMode: try values.decode(Bool.self, forKey: .sentenceMode)
        )
    }

    public var metadata: WatchDownloadMetadata {
        .init(transferID: transferID, audio: audio, generation: generation)
    }

    public func validate() throws {
        guard audio.bookID == book.id, audio.isValid, generation > 0,
              duration.isFinite, duration > 0, audioByteCount > 0, WatchAudioIdentity.isSHA256(audioSHA256),
              (artwork?.count ?? 0) <= 1_048_576 else {
            throw WatchDownloadPackage.PackageError.invalidManifest
        }
        if let seedPosition,
           !seedPosition.isValid || seedPosition.audio != audio || seedPosition.seconds > duration {
            throw WatchDownloadPackage.PackageError.invalidManifest
        }
        var previousChapter = -Double.infinity
        for chapter in chapters {
            guard chapter.start >= 0, chapter.start < duration, chapter.start > previousChapter else {
                throw WatchDownloadPackage.PackageError.invalidManifest
            }
            previousChapter = chapter.start
        }
        var previousSentence = -Double.infinity
        for cue in sentenceCues {
            guard cue.start >= 0, cue.start >= previousSentence, cue.end > cue.start,
                  cue.end <= duration, !cue.text.isEmpty else {
                throw WatchDownloadPackage.PackageError.invalidManifest
            }
            previousSentence = cue.start
        }
    }

    public func chapter(at time: TimeInterval) -> WatchDownloadChapter? {
        guard time >= 0, time <= duration else { return nil }
        let index = Self.firstStarting(after: time, in: chapters, start: \.start) - 1
        return index >= 0 ? chapters[index] : nil
    }

    public func nextChapter(after time: TimeInterval) -> WatchDownloadChapter? {
        guard time.isFinite else { return nil }
        let index = Self.firstStarting(after: time, in: chapters, start: \.start)
        return index < chapters.count ? chapters[index] : nil
    }

    public func sentence(at time: TimeInterval) -> WatchSentenceCue? {
        guard time >= 0, time <= duration else { return nil }
        var index = Self.firstStarting(after: time, in: sentenceCues, start: \.start) - 1
        while index >= 0, sentencePrefixEnds[index] > time {
            let cue = sentenceCues[index]
            if cue.end > time { return cue }
            index -= 1
        }
        return nil
    }

    private static func firstStarting<Item>(
        after time: TimeInterval, in items: [Item], start: KeyPath<Item, TimeInterval>
    ) -> Int {
        var lower = 0
        var upper = items.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if items[middle][keyPath: start] <= time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return lower
    }
}
