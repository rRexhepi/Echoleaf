import Foundation

public struct WatchAudioIdentity: Codable, Equatable, Hashable, Sendable {
    public let bookID: UUID
    public let sourceDigest: String

    public init(bookID: UUID, sourceDigest: String) {
        self.bookID = bookID
        self.sourceDigest = sourceDigest.lowercased()
    }

    public var isValid: Bool { Self.isSHA256(sourceDigest) }

    static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

public enum WatchOfflineCommand: Codable, Equatable, Sendable {
    case send(bookID: UUID, transferID: UUID)
    case cancel(bookID: UUID, transferID: UUID, sourceDigest: String? = nil)
}

public enum WatchOfflineEvent: Codable, Equatable, Sendable {
    public static let userInfoKey = "watchOfflineEvent"

    case installResult(audio: WatchAudioIdentity, transferID: UUID, result: WatchInstallResult)
    // A queued wake-up may outlive a cancellation. Only a live reply can authorize deletion.
    case checkRemovals
    // Either delivery route can overtake a separate checkpoint. Carry an
    // unacknowledged position with its receipt, including outside a poll's batch.
    case removed(audio: WatchAudioIdentity, transferID: UUID, finalPosition: WatchListeningPosition? = nil)
    case cancel(bookID: UUID, transferID: UUID, sourceDigest: String? = nil)
    case checkpoint(WatchListeningPosition)
    case acknowledgement(WatchListeningAcknowledgement)
}

public enum WatchInstallResult: String, Codable, Equatable, Sendable {
    case installed, failed, cancelled
}

public enum WatchOfflineFailure: String, Codable, Equatable, Sendable {
    case bookUnavailable, transferUnavailable, sourceChanged, cannotPrepare
}

public struct WatchOfflineRequest: Codable, Equatable, Sendable {
    public let command: WatchOfflineCommand?
    public let positions: [WatchListeningPosition]
    public let acknowledgements: [WatchListeningAcknowledgement]
    public let removalReceipt: WatchOfflineEvent?

    public init(
        command: WatchOfflineCommand? = nil,
        positions: [WatchListeningPosition] = [], acknowledgements: [WatchListeningAcknowledgement] = [],
        removalReceipt: WatchOfflineEvent? = nil
    ) {
        self.command = command
        self.positions = positions
        self.acknowledgements = acknowledgements
        self.removalReceipt = removalReceipt
    }
}

public struct WatchOfflineReply: Codable, Equatable, Sendable {
    public let transfers: [WatchTransferSnapshot]
    public let positions: [WatchListeningPosition]
    public let acknowledgements: [WatchListeningAcknowledgement]
    public let failure: WatchOfflineFailure?
    public let sentenceMode: Bool?
    public let removals: [WatchDownloadMetadata]?
    public let confirmedRemoval: UUID?

    public init(
        transfers: [WatchTransferSnapshot] = [], positions: [WatchListeningPosition] = [],
        acknowledgements: [WatchListeningAcknowledgement] = [], failure: WatchOfflineFailure? = nil,
        sentenceMode: Bool? = nil, removals: [WatchDownloadMetadata]? = nil, confirmedRemoval: UUID? = nil
    ) {
        self.transfers = transfers
        self.positions = positions
        self.acknowledgements = acknowledgements
        self.failure = failure
        self.sentenceMode = sentenceMode
        self.removals = removals
        self.confirmedRemoval = confirmedRemoval
    }
}

public struct WatchDownloadMetadata: Codable, Equatable, Sendable {
    public let transferID: UUID
    public let audio: WatchAudioIdentity
    public let generation: UInt64

    public init(transferID: UUID, audio: WatchAudioIdentity, generation: UInt64) {
        self.transferID = transferID
        self.audio = audio
        self.generation = generation
    }

    public init?(dictionary: [String: Any]) {
        guard let transfer = dictionary["transferID"] as? String, let transferID = UUID(uuidString: transfer),
              let book = dictionary["bookID"] as? String, let bookID = UUID(uuidString: book),
              let digest = dictionary["sourceDigest"] as? String, WatchAudioIdentity.isSHA256(digest),
              let encodedGeneration = dictionary["generation"] as? String,
              let generation = UInt64(encodedGeneration), generation > 0,
              String(generation) == encodedGeneration else { return nil }
        self.init(transferID: transferID, audio: .init(bookID: bookID, sourceDigest: digest), generation: generation)
    }

    public var dictionary: [String: String] {
        ["transferID": transferID.uuidString, "bookID": audio.bookID.uuidString,
         "sourceDigest": audio.sourceDigest, "generation": String(generation)]
    }
}

enum WatchLedgerFile {
    static func load<State: Decodable>(_ type: State.Type, from url: URL) throws -> State? {
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    static func save<State: Encodable>(_ state: State, to url: URL?) throws {
        guard let url else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: url, options: .atomic)
    }
}
