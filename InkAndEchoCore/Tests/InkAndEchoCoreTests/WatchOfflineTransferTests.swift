import Foundation
import Testing
@testable import InkAndEchoCore

struct WatchOfflineTransferTests {
    private let book = WatchBookSummary(id: UUID(), title: "A book", author: "An author")
    private var audio: WatchAudioIdentity { .init(bookID: book.id, sourceDigest: String(repeating: "a", count: 64)) }
    private var otherAudio: WatchAudioIdentity { .init(bookID: book.id, sourceDigest: String(repeating: "b", count: 64)) }

    @Test func transferWireRoundTripsAndPartAPeersCanStillDecode() throws {
        struct LegacyRequest: Codable, Equatable {
            let command: WatchRemoteCommand?
            let includeLibrary: Bool
            let knownArtworkID: UUID?
        }
        struct LegacyReply: Codable, Equatable {
            let playback: WatchPlayback?
            let artwork: Data?
            let library: [WatchBookSummary]?
            let failure: WatchRemoteFailure?
        }
        let transfer = UUID()
        let date = Date(timeIntervalSince1970: 1_000)
        let position = WatchListeningPosition(audio: audio, deviceID: UUID(), sessionID: UUID(), sessionStartedAt: date,
                                              sequence: 3, listenedAt: date, seconds: 0)
        let ack = WatchListeningAcknowledgement(position)
        for command in [WatchOfflineCommand.send(bookID: book.id, transferID: transfer),
                        .cancel(bookID: book.id, transferID: transfer)] {
            let request = WatchRemoteRequest(command: .startBook(book.id), includeLibrary: true, knownArtworkID: nil,
                                             offline: .init(command: command, positions: [position], acknowledgements: [ack]))
            let data = try WatchRemoteProtocol.encode(request)
            #expect(try WatchRemoteProtocol.decode(WatchRemoteRequest.self, from: data) == request)
            let legacy = try WatchRemoteProtocol.decode(LegacyRequest.self, from: data)
            #expect(legacy.command == request.command)
            let legacyData = try WatchRemoteProtocol.encode(legacy)
            #expect(try WatchRemoteProtocol.decode(WatchRemoteRequest.self, from: legacyData).offline == nil)
        }

        let reply = WatchRemoteReply(playback: nil, library: [book], offline: .init(
            transfers: [snapshot(transfer, 30, audio, .transferring)], positions: [position],
            acknowledgements: [ack], sentenceMode: true
        ))
        let data = try WatchRemoteProtocol.encode(reply)
        #expect(try WatchRemoteProtocol.decode(WatchRemoteReply.self, from: data) == reply)
        let legacy = try WatchRemoteProtocol.decode(LegacyReply.self, from: data)
        #expect(legacy.library == [book])
        let legacyData = try WatchRemoteProtocol.encode(legacy)
        #expect(try WatchRemoteProtocol.decode(WatchRemoteReply.self, from: legacyData).offline == nil)

        let events: [WatchOfflineEvent] = [
            .checkpoint(position), .acknowledgement(ack), .cancel(bookID: book.id, transferID: transfer),
            .installResult(audio: audio, transferID: transfer, result: .installed)
        ]
        for event in events {
            let packet = try WatchRemoteProtocol.encode(event)
            #expect(try WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: packet) == event)
        }
    }

    @Test func metadataUsesCanonicalPropertyListStrings() throws {
        let metadata = WatchDownloadMetadata(transferID: UUID(), audio: audio, generation: UInt64.max)
        let dictionary = metadata.dictionary
        #expect(Set(dictionary.keys) == ["transferID", "bookID", "sourceDigest", "generation"])
        #expect(dictionary["generation"] == "18446744073709551615")
        #expect(WatchDownloadMetadata(dictionary: dictionary) == metadata)
        for invalid: Any in ["0", "0001", "+4", "-1", "18446744073709551616", 1] {
            var malformed: [String: Any] = dictionary
            malformed["generation"] = invalid
            #expect(WatchDownloadMetadata(dictionary: malformed) == nil)
        }
    }

    @Test func bindsDigestOnceAndKeepsProgressAndPhasesMonotonic() throws {
        var ledger = WatchTransferLedger()
        let id = UUID()
        let pending = snapshot(id, 1, nil, .preparing)
        let began = try ledger.begin(pending)
        let bound = try ledger.update(snapshot(id, 1, audio, .transferring, 0.6))
        let duplicate = try ledger.update(snapshot(id, 1, audio, .transferring, 0.6))
        let backwardsPhase = try ledger.update(snapshot(id, 1, audio, .preparing, 0.7))
        let changedSource = try ledger.update(snapshot(id, 1, otherAudio, .transferring, 0.9))
        let lowerProgress = try ledger.update(snapshot(id, 1, audio, .transferring, 0.4))
        #expect(began && bound)
        #expect(!duplicate && !backwardsPhase && !changedSource && !lowerProgress)
        #expect(ledger.snapshot(for: book.id)?.progress == 0.6)
        #expect(ledger.accepts(transferID: id, audio: audio, generation: 1))
        let badlyRouted = try ledger.apply(.installResult(audio: otherAudio, transferID: id, result: .installed))
        let installed = try ledger.apply(.installResult(audio: audio, transferID: id, result: .installed))
        let lateFailure = try ledger.apply(.installResult(audio: audio, transferID: id, result: .failed))
        #expect(!badlyRouted && installed && !lateFailure)
        #expect(ledger.snapshot(for: book.id)?.progress == 1)
        #expect(!ledger.accepts(transferID: id, audio: audio, generation: 1))
    }

    @Test func earlyAndPendingCancelSurviveRestartAndRetryNeedsANewID() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("transfers.json")
        let early = UUID()
        let pending = UUID()
        var ledger = try WatchTransferLedger(fileURL: file)
        let tombstone = try ledger.apply(.cancel(bookID: book.id, transferID: early, sourceDigest: audio.sourceDigest))
        #expect(tombstone)
        let began = try ledger.begin(snapshot(pending, 3, nil, .preparing))
        let cancelled = try ledger.apply(.cancel(bookID: book.id, transferID: pending))
        #expect(began && cancelled)

        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.isCancelled(bookID: book.id, transferID: early, sourceDigest: audio.sourceDigest))
        #expect(!ledger.isCancelled(bookID: book.id, transferID: early, sourceDigest: otherAudio.sourceDigest))
        #expect(ledger.isCancelled(bookID: book.id, transferID: pending))
        let lateFile = try ledger.begin(snapshot(early, 4, audio, .installing))
        let reusedID = try ledger.begin(snapshot(pending, 4, audio, .transferring))
        let retry = UUID()
        let fresh = try ledger.begin(snapshot(retry, 4, audio, .transferring))
        #expect(!lateFile && !reusedID && fresh)
        #expect(ledger.generation(for: book.id) == 4)
    }

    @Test func higherGenerationFencesLatePreviouslyUnseenIDsAcrossRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("transfers.json")
        var ledger = try WatchTransferLedger(fileURL: file)
        let original = UUID()
        let replacement = UUID()
        let first = try ledger.begin(snapshot(original, 2, audio, .transferring))
        let higher = try ledger.begin(snapshot(replacement, 4, otherAudio, .transferring))
        #expect(first && higher)
        ledger = try WatchTransferLedger(fileURL: file)
        let unseen = try ledger.begin(snapshot(UUID(), 3, audio, .installing))
        let wrongID = try ledger.begin(snapshot(UUID(), 4, otherAudio, .installing))
        let oldResult = try ledger.apply(.installResult(audio: audio, transferID: original, result: .installed))
        #expect(!unseen && !wrongID && !oldResult)
        #expect(!ledger.accepts(transferID: original, audio: audio, generation: 2))
        #expect(ledger.accepts(transferID: replacement, audio: otherAudio, generation: 4))
    }

    private func snapshot(
        _ id: UUID, _ generation: UInt64, _ audio: WatchAudioIdentity?, _ phase: WatchTransferPhase, _ progress: Double = 0
    ) -> WatchTransferSnapshot {
        WatchTransferSnapshot(id: id, generation: generation, audio: audio, book: book, phase: phase, progress: progress)
    }
}
