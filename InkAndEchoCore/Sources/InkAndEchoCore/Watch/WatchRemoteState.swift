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

/// Only exchanged in live messages. A Watch can request a specific value
/// using the token from a recent reply, never a blind toggle.
public struct WatchICloudSyncSetting: Codable, Equatable, Sendable {
    public let isEnabled: Bool
    fileprivate let token: UUID

    public func requesting(_ enabled: Bool) -> Self {
        Self(isEnabled: enabled, token: token)
    }
}

/// The phone owns both the setting and the clock. Accept the latest snapshot
/// and its predecessor because a command can overtake one in-flight refresh.
public struct WatchICloudSyncGate: Sendable {
    // Allow for reply transit, one overlapping refresh and the command itself.
    static let snapshotLifetime: Duration = .seconds(30)
    public let connectionID = UUID()
    private var recent: [(setting: WatchICloudSyncSetting, deadline: ContinuousClock.Instant)] = []

    public init() {}

    /// A reply that was suspended across a reconnect cannot mint a new token.
    public mutating func snapshot(for connection: UUID?, enabled: Bool) -> WatchICloudSyncSetting? {
        guard connection == connectionID else { return nil }
        return snapshot(enabled: enabled)
    }

    mutating func snapshot(
        enabled: Bool, now: ContinuousClock.Instant = .now
    ) -> WatchICloudSyncSetting {
        if recent.last?.setting.isEnabled != enabled { recent.removeAll() }
        if recent.count == 2 { recent.removeFirst() }
        let setting = WatchICloudSyncSetting(isEnabled: enabled, token: UUID())
        recent.append((setting, now + Self.snapshotLifetime))
        return setting
    }

    public mutating func accept(
        _ change: WatchICloudSyncSetting, current: Bool, now: ContinuousClock.Instant = .now
    ) -> Bool {
        guard let issued = recent.first(where: { $0.setting.token == change.token }) else { return false }
        recent.removeAll()
        return now < issued.deadline && issued.setting.isEnabled == current && change.isEnabled != current
    }
}

public struct WatchRemoteRequest: Codable, Equatable, Sendable {
    public let command: WatchRemoteCommand?
    public let includeLibrary: Bool
    public let knownArtworkID: UUID?
    public let offline: WatchOfflineRequest?
    public let setICloudSync: WatchICloudSyncSetting?

    public init(
        command: WatchRemoteCommand?, includeLibrary: Bool, knownArtworkID: UUID?,
        offline: WatchOfflineRequest? = nil, setICloudSync: WatchICloudSyncSetting? = nil
    ) {
        self.command = command
        self.includeLibrary = includeLibrary
        self.knownArtworkID = knownArtworkID
        self.offline = offline
        self.setICloudSync = setICloudSync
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

    public static func display(sentenceMode: Bool, timingState: WatchReadAlong?) -> WatchReadAlong {
        guard sentenceMode else { return .sentenceModeRequired }
        let state = timingState ?? .preparing
        guard case .sentence(let text) = state, text.count > 2_000 else { return state }
        return .sentence(String(text.prefix(2_000)) + "…")
    }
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
    case incompatibleVersion
}

public enum WatchRemoteProtocol {
    public static let version = 1

    public enum ProtocolError: Error {
        case incompatibleVersion
    }

    private struct Header: Decodable {
        let version: Int
    }

    private struct Envelope<Message: Codable>: Codable {
        let version: Int
        let message: Message
    }

    public static func encode<Message: Codable>(_ message: Message) throws -> Data {
        try PropertyListEncoder().encode(Envelope(version: version, message: message))
    }

    public static func decode<Message: Codable>(_ type: Message.Type, from data: Data) throws -> Message {
        let decoder = PropertyListDecoder()
        let header: Header
        do {
            header = try decoder.decode(Header.self, from: data)
        } catch DecodingError.keyNotFound {
            throw ProtocolError.incompatibleVersion
        }
        guard header.version == version else { throw ProtocolError.incompatibleVersion }
        return try decoder.decode(Envelope<Message>.self, from: data).message
    }
}

/// One request at a time, with commands allowed to supersede a refresh.
/// A fresh snapshot is required before using controls after a missed reply.
public struct WatchRequestState: Sendable {
    public enum Status: Equatable, Sendable {
        case connecting
        case connected
        case stale
        case disconnected
        case incompatible
    }

    public enum Kind: Equatable, Sendable {
        case refresh
        case command

        public var timeout: Duration { self == .command ? .seconds(15) : .seconds(7) }
    }

    public enum Result: Sendable {
        case received
        case missed(isReachable: Bool)
        case incompatible
    }

    public private(set) var status: Status = .connecting
    public private(set) var activeID: UUID?
    private var activeKind: Kind?
    private var missedRefreshes = 0
    private var removalAttempts: Int?
    private var predatesRemovalWake = false
    private let activationDeadline: ContinuousClock.Instant

    public init(now: ContinuousClock.Instant = .now) {
        activationDeadline = now + Kind.refresh.timeout
    }

    /// Until WCSession activates there is no request to time out. Use the same
    /// time limit as a refresh, then show the phone as offline while polls continue.
    public func shouldWaitForActivation(isInactive: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        !isInactive && status == .connecting && now < activationDeadline
    }

    public var canSendCommand: Bool { status == .connected && activeKind != .command }

    // A wake is only a hint. Ignore authorizations from an older poll, even
    // if it happens to finish just after the hint arrives.
    mutating func requestRemovalCheck() {
        removalAttempts = 0
        predatesRemovalWake = activeID != nil
    }

    // Allow one automatic retry. Later foreground polls can still settle the
    // hint, and a new connection gets its own bounded opportunity.
    var shouldCheckRemovals: Bool {
        guard let removalAttempts else { return false }
        return activeID == nil && removalAttempts < 2 && status != .incompatible
    }

    mutating func acceptRemovalReply(for id: UUID) -> Bool {
        guard activeID == id, !predatesRemovalWake else { return false }
        removalAttempts = nil
        return true
    }

    public mutating func begin(_ kind: Kind, id: UUID) -> Bool {
        guard kind == .command ? canSendCommand : activeID == nil else { return false }
        activeID = id
        activeKind = kind
        predatesRemovalWake = false
        if let removalAttempts { self.removalAttempts = removalAttempts + 1 }
        return true
    }

    public mutating func complete(_ id: UUID, result: Result) -> Kind? {
        guard activeID == id, let kind = activeKind else { return nil }
        activeID = nil
        activeKind = nil
        switch result {
        case .received:
            status = .connected
            missedRefreshes = 0
        case .incompatible:
            status = .incompatible
            missedRefreshes = 0
        case .missed(isReachable: false):
            if removalAttempts != nil { removalAttempts = 0 }
            status = .disconnected
        case .missed(isReachable: true):
            if kind == .refresh { missedRefreshes += 1 }
            if missedRefreshes >= 2 {
                status = .disconnected
            } else if status == .connected {
                status = .stale
            }
        }
        return kind
    }

    /// Returns whether a previously sent command has an unknown result.
    public mutating func loseReachability() -> Bool {
        if let activeID { return complete(activeID, result: .missed(isReachable: false)) == .command }
        if removalAttempts != nil { removalAttempts = 0 }
        status = .disconnected
        return false
    }
}

public struct WatchRemoteReply: Codable, Equatable, Sendable {
    public let playback: WatchPlayback?
    public let artwork: Data?
    public let library: [WatchBookSummary]?
    public let failure: WatchRemoteFailure?
    public let offline: WatchOfflineReply?
    public let iCloudSync: WatchICloudSyncSetting?

    public init(
        playback: WatchPlayback?, artwork: Data? = nil,
        library: [WatchBookSummary]? = nil, failure: WatchRemoteFailure? = nil,
        offline: WatchOfflineReply? = nil, iCloudSync: WatchICloudSyncSetting? = nil
    ) {
        self.playback = playback
        self.artwork = artwork
        self.library = library
        self.failure = failure
        self.offline = offline
        self.iCloudSync = iCloudSync
    }
}
