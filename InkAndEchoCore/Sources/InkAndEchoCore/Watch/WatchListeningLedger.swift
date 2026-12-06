import Foundation

public struct WatchListeningPosition: Codable, Equatable, Sendable {
    public let audio: WatchAudioIdentity
    public let deviceID: UUID
    public let sessionID: UUID
    public let sessionStartedAt: Date
    public let sequence: UInt64
    public let listenedAt: Date
    public let seconds: TimeInterval

    public init(
        audio: WatchAudioIdentity, deviceID: UUID, sessionID: UUID, sessionStartedAt: Date,
        sequence: UInt64, listenedAt: Date, seconds: TimeInterval
    ) {
        self.audio = audio
        self.deviceID = deviceID
        self.sessionID = sessionID
        self.sessionStartedAt = sessionStartedAt
        self.sequence = sequence
        self.listenedAt = listenedAt
        self.seconds = seconds
    }

    public var isValid: Bool {
        audio.isValid && seconds.isFinite && seconds >= 0 &&
            sessionStartedAt.timeIntervalSinceReferenceDate.isFinite &&
            listenedAt.timeIntervalSinceReferenceDate.isFinite && listenedAt >= sessionStartedAt
    }

    fileprivate var session: WatchListeningSession { .init(deviceID: deviceID, sessionID: sessionID) }

    fileprivate func precedes(_ other: Self) -> Bool {
        if listenedAt != other.listenedAt { return listenedAt < other.listenedAt }
        if sessionStartedAt != other.sessionStartedAt { return sessionStartedAt < other.sessionStartedAt }
        if deviceID != other.deviceID { return deviceID.uuidString < other.deviceID.uuidString }
        return sessionID.uuidString < other.sessionID.uuidString
    }
}

private struct WatchListeningSession: Codable, Hashable, Sendable {
    let deviceID: UUID
    let sessionID: UUID
}

public struct WatchListeningAcknowledgement: Codable, Equatable, Sendable {
    public let audio: WatchAudioIdentity
    public let deviceID: UUID
    public let sessionID: UUID
    public let sequence: UInt64

    public init(_ position: WatchListeningPosition) {
        audio = position.audio
        deviceID = position.deviceID
        sessionID = position.sessionID
        sequence = position.sequence
    }
}

/// Serialize access to one ledger per file. Write each update before projecting it into playback or sending an acknowledgement.
public struct WatchListeningLedger: Sendable {
    public enum LedgerError: Error, Equatable {
        case invalidPosition
        case audioMismatch
        case inconsistentSession
    }

    private struct Entry: Codable, Sendable {
        var local: WatchListeningPosition?
        var pending: WatchListeningAcknowledgement?
        // The newest sequence of each peer session is retained independently of its clock.
        // This keeps out-of-order delivery deterministic even after a wall-clock change.
        var peers: [WatchListeningSession: WatchListeningPosition] = [:]

        var position: WatchListeningPosition? {
            peers.values.reduce(local) { latest, position in
                guard let latest else { return position }
                return latest.precedes(position) ? position : latest
            }
        }
    }

    private struct State: Codable, Sendable {
        let deviceID: UUID
        var entries: [WatchAudioIdentity: Entry] = [:]
    }

    private let fileURL: URL?
    private var state: State

    public init() {
        fileURL = nil
        state = State(deviceID: UUID())
    }

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        if let saved = try WatchLedgerFile.load(State.self, from: fileURL) {
            state = saved
        } else {
            state = State(deviceID: UUID())
            try WatchLedgerFile.save(state, to: fileURL)
        }
    }

    public var deviceID: UUID { state.deviceID }

    public func position(for audio: WatchAudioIdentity) -> WatchListeningPosition? {
        state.entries[audio]?.position
    }

    public var pendingPositions: [WatchListeningPosition] {
        state.entries.values.compactMap { entry in
            entry.pending == nil ? nil : entry.local
        }.sorted { $1.precedes($0) }
    }

    @discardableResult
    public mutating func recordLocal(
        audio: WatchAudioIdentity, sessionID: UUID, sessionStartedAt: Date,
        listenedAt: Date = .now, seconds: TimeInterval
    ) throws -> WatchListeningPosition {
        var entry = state.entries[audio] ?? Entry()
        let sameSession = entry.local.flatMap { $0.sessionID == sessionID ? $0 : nil }
        guard sameSession == nil || sameSession?.sessionStartedAt == sessionStartedAt else {
            throw LedgerError.inconsistentSession
        }
        guard sameSession?.sequence != UInt64.max,
              listenedAt.timeIntervalSinceReferenceDate.isFinite else { throw LedgerError.invalidPosition }
        let position = WatchListeningPosition(
            audio: audio, deviceID: deviceID, sessionID: sessionID, sessionStartedAt: sessionStartedAt,
            sequence: (sameSession?.sequence ?? 0) + 1,
            listenedAt: max(listenedAt, sameSession?.listenedAt ?? sessionStartedAt), seconds: seconds
        )
        guard position.isValid else { throw LedgerError.invalidPosition }
        entry.local = position
        entry.pending = WatchListeningAcknowledgement(position)
        try save(entry, for: audio)
        return position
    }

    /// Returns whether the selected position changed. Duplicate or losing valid packets can still be acknowledged.
    @discardableResult
    public mutating func merge(_ position: WatchListeningPosition, matching audio: WatchAudioIdentity) throws -> Bool {
        guard position.audio == audio else { throw LedgerError.audioMismatch }
        guard position.isValid else { throw LedgerError.invalidPosition }
        guard position.deviceID != deviceID else { return false }
        var entry = state.entries[audio] ?? Entry()
        if let prior = entry.peers[position.session] {
            guard prior.sessionStartedAt == position.sessionStartedAt else { throw LedgerError.inconsistentSession }
            guard position.sequence > prior.sequence else { return false }
        }
        let previous = entry.position
        entry.peers[position.session] = position
        try save(entry, for: audio)
        return previous != entry.position
    }

    @discardableResult
    public mutating func acknowledge(_ acknowledgement: WatchListeningAcknowledgement) throws -> Bool {
        guard var entry = state.entries[acknowledgement.audio], entry.pending == acknowledgement else { return false }
        entry.pending = nil
        try save(entry, for: acknowledgement.audio)
        return true
    }

    private mutating func save(_ entry: Entry, for audio: WatchAudioIdentity) throws {
        var next = state
        next.entries[audio] = entry
        try WatchLedgerFile.save(next, to: fileURL)
        state = next
    }
}
