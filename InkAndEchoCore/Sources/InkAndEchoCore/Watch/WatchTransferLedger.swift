import Foundation

public enum WatchTransferPhase: String, Codable, Equatable, Sendable {
    case preparing, transferring, installing, installed, failed, cancelled, removed, sourceChanged

    public var isTerminal: Bool {
        switch self {
        case .preparing, .transferring, .installing: false
        case .installed, .failed, .cancelled, .removed, .sourceChanged: true
        }
    }

    fileprivate var order: Int {
        switch self {
        case .preparing: 0
        case .transferring: 1
        case .installing: 2
        case .installed, .failed, .cancelled: 3
        case .removed, .sourceChanged: 4
        }
    }
}

public enum WatchTransferProblem: String, Codable, Equatable, Sendable {
    case openIPhone, transferInterrupted
}

public struct WatchTransferSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let generation: UInt64
    public let audio: WatchAudioIdentity?
    public let book: WatchBookSummary
    public let phase: WatchTransferPhase
    public let progress: Double
    public let problem: WatchTransferProblem?

    public init(
        id: UUID, generation: UInt64, audio: WatchAudioIdentity?, book: WatchBookSummary,
        phase: WatchTransferPhase, progress: Double = 0, problem: WatchTransferProblem? = nil
    ) {
        self.id = id
        self.generation = generation
        self.audio = audio
        self.book = book
        self.phase = phase
        self.progress = phase == .installed ? 1 : progress
        self.problem = problem
    }

    fileprivate var isValid: Bool {
        guard generation > 0, (0...1).contains(progress), problem == nil || phase == .failed else { return false }
        if let audio { return audio.isValid && audio.bookID == book.id }
        return phase == .preparing || phase == .failed || phase == .cancelled
    }

    fileprivate func updated(phase: WatchTransferPhase, progress: Double, problem: WatchTransferProblem? = nil) -> Self {
        Self(id: id, generation: generation, audio: audio, book: book, phase: phase, progress: progress, problem: problem)
    }

    public var installedMetadata: WatchDownloadMetadata? {
        guard phase == .installed, let audio else { return nil }
        return WatchDownloadMetadata(transferID: id, audio: audio, generation: generation)
    }

    fileprivate func canAdvance(to next: Self) -> Bool {
        if phase == .failed && next.phase == .failed {
            return problem == nil && next.problem != nil
        }
        if phase == .failed && problem == .transferInterrupted && (next.phase == .installing || next.phase == .installed) {
            return true
        }
        switch next.phase {
        case .removed:
            // A removal is proof that this exact file existed, even when the
            // removal arrives before its install receipt.
            return phase == .transferring || phase == .installing || phase == .installed || phase == .sourceChanged ||
                (phase == .failed && problem == .transferInterrupted)
        case .sourceChanged:
            return phase == .installed || phase == .installing || (phase == .failed && problem == .transferInterrupted)
        default:
            return !phase.isTerminal && next.phase.order >= phase.order
        }
    }
}

/// Stores each book's latest transfer, installed copy, and cancellation tombstones.
public struct WatchTransferLedger: Sendable {
    private struct Cancellation: Codable, Sendable {
        let bookID: UUID
        let sourceDigest: String?

        func matches(bookID: UUID, sourceDigest: String?) -> Bool {
            guard self.bookID == bookID else { return false }
            guard let expected = self.sourceDigest, let sourceDigest else { return true }
            return expected == sourceDigest
        }
    }

    private struct State: Codable, Sendable {
        var latest: [UUID: WatchTransferSnapshot] = [:]
        var seen: Set<UUID> = []
        var cancelled: [UUID: Cancellation] = [:]
        var installed: [UUID: WatchDownloadMetadata] = [:]
        var removing: Set<UUID> = []

        enum CodingKeys: String, CodingKey { case latest, seen, cancelled, installed, removing }

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            latest = try values.decode([UUID: WatchTransferSnapshot].self, forKey: .latest)
            seen = try values.decode(Set<UUID>.self, forKey: .seen)
            cancelled = try values.decode([UUID: Cancellation].self, forKey: .cancelled)
            installed = try values.decodeIfPresent([UUID: WatchDownloadMetadata].self, forKey: .installed)
                ?? latest.compactMapValues(\.installedMetadata)
            removing = try values.decodeIfPresent(Set<UUID>.self, forKey: .removing) ?? []
        }

        mutating func record(_ snapshot: WatchTransferSnapshot) {
            let bookID = snapshot.book.id
            if let previous = latest[bookID], previous.installedMetadata != snapshot.installedMetadata {
                removing.remove(previous.id)
            }
            latest[bookID] = snapshot
            if let metadata = snapshot.installedMetadata {
                installed[bookID] = metadata
            } else if snapshot.phase == .sourceChanged {
                installed[bookID] = nil
            } else if snapshot.phase == .removed, let audio = snapshot.audio {
                removeInstalled(audio: audio, transferID: snapshot.id)
            }
        }

        @discardableResult
        mutating func removeInstalled(audio: WatchAudioIdentity, transferID: UUID) -> Bool {
            guard let copy = installed[audio.bookID], copy.transferID == transferID, copy.audio == audio else { return false }
            installed[audio.bookID] = nil
            return true
        }
    }

    private let fileURL: URL?
    private var state: State

    public init() {
        fileURL = nil
        state = State()
    }

    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        state = try WatchLedgerFile.load(State.self, from: fileURL) ?? State()
    }

    public var snapshots: [WatchTransferSnapshot] {
        state.latest.values.sorted { $0.book.id.uuidString < $1.book.id.uuidString }
    }

    public var installedAudio: Set<WatchAudioIdentity> {
        Set(state.installed.values.map(\.audio))
    }

    // The installed copy stays eligible for listening sync until its removal receipt.
    // A resend gets a new transfer ID even when its audio digest is unchanged.
    public var pendingRemovals: [WatchDownloadMetadata] {
        guard !state.removing.isEmpty else { return [] }
        return snapshots.compactMap { snapshot in
            guard state.removing.contains(snapshot.id), let copy = snapshot.installedMetadata,
                  state.installed[copy.audio.bookID] == copy else { return nil }
            return copy
        }
    }

    @discardableResult
    public mutating func setRemovalPending(_ pending: Bool, for copy: WatchDownloadMetadata) throws -> Bool {
        let bookID = copy.audio.bookID
        guard state.installed[bookID] == copy, snapshot(for: bookID)?.installedMetadata == copy,
              state.removing.contains(copy.transferID) != pending else { return false }
        var next = state
        if pending { next.removing.insert(copy.transferID) }
        else { next.removing.remove(copy.transferID) }
        try save(next)
        return true
    }

    public func snapshot(for bookID: UUID) -> WatchTransferSnapshot? {
        state.latest[bookID]
    }

    public func generation(for bookID: UUID) -> UInt64 {
        snapshot(for: bookID)?.generation ?? 0
    }

    public func accepts(transferID: UUID, audio: WatchAudioIdentity, generation: UInt64) -> Bool {
        guard let current = snapshot(for: audio.bookID) else { return false }
        return current.id == transferID && current.generation == generation &&
            current.audio == audio && !current.phase.isTerminal
    }

    public func isCancelled(bookID: UUID, transferID: UUID, sourceDigest: String? = nil) -> Bool {
        state.cancelled[transferID]?.matches(bookID: bookID, sourceDigest: sourceDigest) == true
    }

    /// Only a newer generation can displace the current snapshot for a book.
    @discardableResult
    public mutating func begin(_ snapshot: WatchTransferSnapshot) throws -> Bool {
        let bookID = snapshot.book.id
        guard snapshot.isValid, snapshot.generation > generation(for: bookID),
              !state.seen.contains(snapshot.id),
              !isCancelled(bookID: bookID, transferID: snapshot.id, sourceDigest: snapshot.audio?.sourceDigest)
                else { return false }
        var next = state
        next.record(snapshot)
        next.seen.insert(snapshot.id)
        noteCancellation(of: snapshot, in: &next)
        try save(next)
        return true
    }

    @discardableResult
    public mutating func update(_ snapshot: WatchTransferSnapshot) throws -> Bool {
        guard snapshot.isValid, let current = self.snapshot(for: snapshot.book.id),
              current.id == snapshot.id, current.generation == snapshot.generation,
              current.canAdvance(to: snapshot),
              current.audio == nil || current.audio == snapshot.audio else { return false }
        let nextSnapshot = snapshot.updated(phase: snapshot.phase, progress: max(current.progress, snapshot.progress),
                                            problem: snapshot.problem)
        guard nextSnapshot != current else { return false }
        var next = state
        next.record(nextSnapshot)
        noteCancellation(of: nextSnapshot, in: &next)
        try save(next)
        return true
    }

    @discardableResult
    public mutating func sourceChanged(for bookID: UUID) throws -> Bool {
        var next = state
        let retiredCopy = next.installed.removeValue(forKey: bookID) != nil
        if let current = snapshot(for: bookID) {
            let changed = current.updated(phase: .sourceChanged, progress: current.progress)
            if current.canAdvance(to: changed) {
                next.record(changed)
                try save(next)
                return true
            }
        }
        guard retiredCopy else { return false }
        try save(next)
        return true
    }

    @discardableResult
    public mutating func apply(_ event: WatchOfflineEvent) throws -> Bool {
        switch event {
        case .installResult(let audio, let id, let result):
            guard let current = snapshot(for: audio.bookID), current.id == id, current.audio == audio else {
                return false
            }
            let phase: WatchTransferPhase
            switch result {
            case .installed: phase = .installed
            case .failed: phase = .failed
            case .cancelled: phase = .cancelled
            }
            return try update(current.updated(phase: phase, progress: current.progress))
        case .removed(let audio, let id, _):
            if let current = snapshot(for: audio.bookID), current.id == id, current.audio == audio,
               try update(current.updated(phase: .removed, progress: current.progress)) { return true }
            var next = state
            guard next.removeInstalled(audio: audio, transferID: id) else { return false }
            try save(next)
            return true
        case .cancel(let bookID, let id, let digest):
            return try cancel(bookID: bookID, transferID: id, sourceDigest: digest)
        case .checkRemovals, .checkpoint, .acknowledgement:
            return false
        }
    }

    private mutating func cancel(bookID: UUID, transferID: UUID, sourceDigest: String?) throws -> Bool {
        if let sourceDigest, !WatchAudioIdentity.isSHA256(sourceDigest) { return false }
        let cancellation = Cancellation(bookID: bookID, sourceDigest: sourceDigest)
        if let current = snapshot(for: bookID), current.id == transferID {
            guard !current.phase.isTerminal,
                  cancellation.matches(bookID: bookID, sourceDigest: current.audio?.sourceDigest) else { return false }
            var next = state
            next.latest[bookID] = current.updated(phase: .cancelled, progress: current.progress)
            next.cancelled[transferID] = Cancellation(
                bookID: bookID, sourceDigest: current.audio?.sourceDigest ?? sourceDigest
            )
            try save(next)
            return true
        }
        guard !state.seen.contains(transferID), state.cancelled[transferID] == nil else { return false }
        var next = state
        next.cancelled[transferID] = cancellation
        try save(next)
        return true
    }

    private func noteCancellation(of snapshot: WatchTransferSnapshot, in next: inout State) {
        guard snapshot.phase == .cancelled else { return }
        next.cancelled[snapshot.id] = Cancellation(bookID: snapshot.book.id, sourceDigest: snapshot.audio?.sourceDigest)
    }

    private mutating func save(_ next: State) throws {
        try WatchLedgerFile.save(next, to: fileURL)
        state = next
    }
}
