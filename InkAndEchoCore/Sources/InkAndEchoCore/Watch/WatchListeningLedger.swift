import Foundation

public struct WatchListeningPosition: Codable, Equatable, Sendable {
    public let audio: WatchAudioIdentity
    public let deviceID: UUID
    public let sessionID: UUID
    public let sessionStartedAt: Date
    public let sequence: UInt64
    public let listenedAt: Date
    public let seconds: TimeInterval
    // Scoped to the sender and audio identity. Older checkpoints omit it.
    public let sessionGeneration: UInt64?

    public init(
        audio: WatchAudioIdentity, deviceID: UUID, sessionID: UUID, sessionStartedAt: Date,
        sequence: UInt64, listenedAt: Date, seconds: TimeInterval, sessionGeneration: UInt64? = nil
    ) {
        self.audio = audio
        self.deviceID = deviceID
        self.sessionID = sessionID
        self.sessionStartedAt = sessionStartedAt
        self.sequence = sequence
        self.listenedAt = listenedAt
        self.seconds = seconds
        self.sessionGeneration = sessionGeneration
    }

    public var isValid: Bool {
        audio.isValid && seconds.isFinite && seconds >= 0 && sessionGeneration != 0 &&
            sessionStartedAt.timeIntervalSinceReferenceDate.isFinite &&
            listenedAt.timeIntervalSinceReferenceDate.isFinite && listenedAt >= sessionStartedAt
    }

    fileprivate func sessionPrecedes(_ other: Self) -> Bool {
        if sessionGeneration != other.sessionGeneration {
            return (sessionGeneration ?? 0) < (other.sessionGeneration ?? 0)
        }
        if sessionStartedAt != other.sessionStartedAt { return sessionStartedAt < other.sessionStartedAt }
        return sessionID.uuidString < other.sessionID.uuidString
    }

    fileprivate func precedes(_ other: Self) -> Bool {
        if listenedAt != other.listenedAt { return listenedAt < other.listenedAt }
        if sessionStartedAt != other.sessionStartedAt { return sessionStartedAt < other.sessionStartedAt }
        if deviceID != other.deviceID { return deviceID.uuidString < other.deviceID.uuidString }
        return sessionID.uuidString < other.sessionID.uuidString
    }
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

    private struct PeerCheckpoint: Codable, Sendable {
        // Keep the sender's timestamps for session checks and cap the projected timestamps at receipt.
        let reported: WatchListeningPosition
        let receivedAt: Date

        var position: WatchListeningPosition {
            guard reported.listenedAt > receivedAt else { return reported }
            return WatchListeningPosition(
                audio: reported.audio, deviceID: reported.deviceID, sessionID: reported.sessionID,
                sessionStartedAt: min(reported.sessionStartedAt, receivedAt), sequence: reported.sequence,
                listenedAt: receivedAt, seconds: reported.seconds, sessionGeneration: reported.sessionGeneration
            )
        }
    }

    private struct Entry: Codable, Sendable {
        var local: WatchListeningPosition?
        var pending: WatchListeningAcknowledgement?
        var peers: [UUID: PeerCheckpoint] = [:]

        var position: WatchListeningPosition? {
            peers.values.reduce(local) { latest, checkpoint in
                let position = checkpoint.position
                guard let latest else { return position }
                return latest.precedes(position) ? position : latest
            }
        }
    }

    private struct State: Codable, Sendable {
        let deviceID: UUID
        var entries: [WatchAudioIdentity: Entry] = [:]
    }

    private struct LegacyState: Decodable {
        struct PeerSession: Codable, Hashable {
            let deviceID: UUID
            let sessionID: UUID
        }

        struct LegacyEntry: Decodable {
            let local: WatchListeningPosition?
            let pending: WatchListeningAcknowledgement?
            let peers: [PeerSession: WatchListeningPosition]
        }

        let deviceID: UUID
        let entries: [WatchAudioIdentity: LegacyEntry]

        func migrated(receivedAt: Date) -> State {
            State(deviceID: deviceID, entries: entries.mapValues { entry in
                var peers: [UUID: PeerCheckpoint] = [:]
                for position in entry.peers.values {
                    if let prior = peers[position.deviceID], !prior.reported.sessionPrecedes(position) { continue }
                    peers[position.deviceID] = PeerCheckpoint(reported: position, receivedAt: receivedAt)
                }
                return Entry(local: entry.local, pending: entry.pending, peers: peers)
            })
        }
    }

    private let fileURL: URL?
    private var state: State

    public init() {
        fileURL = nil
        state = State(deviceID: UUID())
    }

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        do {
            if let saved = try WatchLedgerFile.load(State.self, from: fileURL) {
                state = saved
                return
            }
        } catch let error as DecodingError {
            guard let saved = try WatchLedgerFile.load(LegacyState.self, from: fileURL) else { throw error }
            state = saved.migrated(receivedAt: .now)
            try WatchLedgerFile.save(state, to: fileURL)
            return
        }
        state = State(deviceID: UUID())
        try WatchLedgerFile.save(state, to: fileURL)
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

    func pendingPosition(for audio: WatchAudioIdentity) -> WatchListeningPosition? {
        guard let entry = state.entries[audio], entry.pending != nil else { return nil }
        return entry.local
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
        let lastGeneration = entry.local?.sessionGeneration ?? 0
        guard sameSession?.sequence != UInt64.max,
              sameSession?.sessionGeneration != nil || lastGeneration < UInt64.max,
              listenedAt.timeIntervalSinceReferenceDate.isFinite else { throw LedgerError.invalidPosition }
        let position = WatchListeningPosition(
            audio: audio, deviceID: deviceID, sessionID: sessionID, sessionStartedAt: sessionStartedAt,
            sequence: (sameSession?.sequence ?? 0) + 1,
            listenedAt: max(listenedAt, sameSession?.listenedAt ?? sessionStartedAt), seconds: seconds,
            sessionGeneration: sameSession?.sessionGeneration ?? (lastGeneration + 1)
        )
        guard position.isValid else { throw LedgerError.invalidPosition }
        entry.local = position
        entry.pending = WatchListeningAcknowledgement(position)
        try save(entry, for: audio)
        return position
    }

    /// Returns whether the selected position changed. Duplicate or losing valid packets can still be acknowledged.
    @discardableResult
    public mutating func merge(
        _ position: WatchListeningPosition, matching audio: WatchAudioIdentity, receivedAt: Date = .now
    ) throws -> Bool {
        guard position.audio == audio else { throw LedgerError.audioMismatch }
        guard position.isValid, receivedAt.timeIntervalSinceReferenceDate.isFinite else { throw LedgerError.invalidPosition }
        guard position.deviceID != deviceID else { return false }
        var entry = state.entries[audio] ?? Entry()
        if let prior = entry.peers[position.deviceID]?.reported {
            if prior.sessionID == position.sessionID {
                guard position.sequence > prior.sequence else { return false }
                guard prior.sessionStartedAt == position.sessionStartedAt,
                      prior.sessionGeneration == nil || prior.sessionGeneration == position.sessionGeneration else {
                    throw LedgerError.inconsistentSession
                }
            } else {
                guard prior.sessionPrecedes(position) else { return false }
            }
        }
        let previous = entry.position
        entry.peers[position.deviceID] = PeerCheckpoint(reported: position, receivedAt: receivedAt)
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
