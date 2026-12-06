import Foundation

// Also compiled directly into the watch app, which doesn't link InkAndEchoCore.

public enum AudiobookControls {
    public static let skipSeconds = 15
    public static let rates: [Float] = [0.5, 0.75, 1, 1.25, 1.5, 2]
    public static let sleepMinutes = [15, 30, 45, 60]
}

public enum WatchTransport: Codable, Equatable, Sendable {
    case play
    case pause
    case skipBack
    case skipForward
    case rate(Float)
    case sleepMinutes(Int)
    case sleepEndOfChapter
    case cancelSleep
}

public enum WatchRemoteCommand: Codable, Equatable, Sendable {
    case transport(bookID: UUID, action: WatchTransport)
    case startBook(UUID)
}

public struct WatchRemoteRequest: Codable, Equatable, Sendable {
    public let command: WatchRemoteCommand?
    public let includeLibrary: Bool
    public let knownArtworkID: UUID?

    public init(command: WatchRemoteCommand?, includeLibrary: Bool, knownArtworkID: UUID?) {
        self.command = command
        self.includeLibrary = includeLibrary
        self.knownArtworkID = knownArtworkID
    }
}

public struct WatchBookSummary: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let author: String

    public init(id: UUID, title: String, author: String) {
        self.id = id
        self.title = title
        self.author = author
    }
}

public enum WatchReadAlong: Codable, Equatable, Sendable {
    case sentenceModeRequired
    case alignmentRequired
    case preparing
    case waitingForNarration
    case sentence(String)
}

public struct WatchPlayback: Codable, Equatable, Sendable {
    public let book: WatchBookSummary
    public let artworkID: UUID?
    public let chapter: String?
    public let position: TimeInterval
    public let duration: TimeInterval
    public let isPlaying: Bool
    public let rate: Float
    public let sleepRemaining: TimeInterval?
    public let sleepAtChapterEnd: Bool
    public let canSleepAtChapterEnd: Bool
    public let readAlong: WatchReadAlong

    public init(
        book: WatchBookSummary, artworkID: UUID?, chapter: String?, position: TimeInterval,
        duration: TimeInterval, isPlaying: Bool, rate: Float, sleepRemaining: TimeInterval?,
        sleepAtChapterEnd: Bool, canSleepAtChapterEnd: Bool, readAlong: WatchReadAlong
    ) {
        self.book = book
        self.artworkID = artworkID
        self.chapter = chapter
        self.position = position
        self.duration = duration
        self.isPlaying = isPlaying
        self.rate = rate
        self.sleepRemaining = sleepRemaining
        self.sleepAtChapterEnd = sleepAtChapterEnd
        self.canSleepAtChapterEnd = canSleepAtChapterEnd
        self.readAlong = readAlong
    }

    public var progress: Double {
        guard position.isFinite, duration.isFinite, duration > 0 else { return 0 }
        return min(1, max(0, position / duration))
    }
}

public enum WatchRemoteFailure: String, Codable, Equatable, Sendable {
    case bookUnavailable
    case playbackChanged
    case cannotPlay
    case chapterUnavailable
    case invalidCommand
    case libraryUnavailable
}

public struct WatchRemoteReply: Codable, Equatable, Sendable {
    public let playback: WatchPlayback?
    public let artwork: Data?
    public let library: [WatchBookSummary]?
    public let failure: WatchRemoteFailure?

    public init(
        playback: WatchPlayback?, artwork: Data? = nil,
        library: [WatchBookSummary]? = nil, failure: WatchRemoteFailure? = nil
    ) {
        self.playback = playback
        self.artwork = artwork
        self.library = library
        self.failure = failure
    }
}
