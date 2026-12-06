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
            .installResult(audio: audio, transferID: transfer, result: .installed),
            .removed(audio: audio, transferID: transfer)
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

    @Test func backgroundExpirationPersistsGuidanceAndPermitsFreshRetry() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("transfers.json")
        var ledger = try WatchTransferLedger(fileURL: file)
        let id = UUID()
        #expect(try ledger.begin(snapshot(id, 1, audio, .preparing)))
        #expect(try ledger.update(snapshot(id, 1, audio, .failed, 0.2)))
        // Earlier ledgers and the Watch's local failed states lack a reason.
        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.snapshot(for: book.id)?.problem == nil)
        #expect(try ledger.update(snapshot(id, 1, audio, .failed, 0.2, problem: .openIPhone)))

        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.snapshot(for: book.id)?.problem == .openIPhone)
        #expect(try !ledger.update(snapshot(id, 1, audio, .failed, 0.2)))
        #expect(try !ledger.apply(.installResult(audio: audio, transferID: id, result: .installed)))
        #expect(try !ledger.begin(snapshot(id, 2, nil, .preparing)))
        #expect(try ledger.begin(snapshot(UUID(), 2, nil, .preparing)))
        #expect(ledger.snapshot(for: book.id)?.problem == nil)
    }

    @Test func removalFencesLateReceiptsAndDoesNotChangeOtherTransfers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("transfers.json")
        var ledger = try WatchTransferLedger(fileURL: file)
        let id = UUID()
        #expect(try ledger.begin(snapshot(id, 1, audio, .transferring, 0.5)))
        #expect(try !ledger.apply(.removed(audio: otherAudio, transferID: id)))
        #expect(try !ledger.apply(.removed(audio: audio, transferID: UUID())))
        #expect(try ledger.apply(.removed(audio: audio, transferID: id)))

        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.snapshot(for: book.id)?.phase == .removed)
        #expect(try !ledger.apply(.installResult(audio: audio, transferID: id, result: .installed)))
        #expect(try ledger.begin(snapshot(UUID(), 2, audio, .installed)))
        #expect(try !ledger.apply(.removed(audio: audio, transferID: id)))
        #expect(ledger.snapshot(for: book.id)?.phase == .installed)
    }

    @Test func onlyAnInterruptedHandoffCanRecoverViaLateDelivery() throws {
        var ledger = WatchTransferLedger()
        let id = UUID()
        #expect(try ledger.begin(snapshot(id, 1, audio, .transferring, 0.6)))
        #expect(try ledger.update(snapshot(id, 1, audio, .failed, 0.6, problem: .transferInterrupted)))
        #expect(try !ledger.update(snapshot(id, 1, audio, .transferring, 0.8)))
        #expect(try ledger.update(snapshot(id, 1, audio, .installing, 0.95)))
        #expect(ledger.snapshot(for: book.id)?.problem == nil)
        #expect(try !ledger.update(snapshot(id, 1, audio, .transferring, 0.96)))
        #expect(try ledger.apply(.installResult(audio: audio, transferID: id, result: .installed)))
        #expect(try ledger.update(snapshot(id, 1, audio, .sourceChanged)))
        #expect(try !ledger.apply(.installResult(audio: audio, transferID: id, result: .installed)))
        #expect(try ledger.apply(.removed(audio: audio, transferID: id)))
        #expect(ledger.snapshot(for: book.id)?.phase == .removed)
    }

    @Test func installedCopySurvivesPreparingFailedAndCancelledResends() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("transfers.json")
        var ledger = try WatchTransferLedger(fileURL: file)
        let original = UUID()
        let retry = UUID()
        #expect(try ledger.begin(snapshot(original, 1, audio, .installing)))
        #expect(try ledger.apply(.installResult(audio: audio, transferID: original, result: .installed)))
        #expect(try ledger.begin(snapshot(retry, 2, nil, .preparing)))
        #expect(ledger.installedAudio == [audio])
        #expect(try ledger.update(snapshot(retry, 2, otherAudio, .failed)))
        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.installedAudio == [audio])

        let third = UUID()
        #expect(try ledger.begin(snapshot(third, 3, otherAudio, .transferring)))
        #expect(try ledger.apply(.cancel(bookID: book.id, transferID: third)))
        #expect(ledger.installedAudio == [audio])
    }

    @Test func exactRemovalDuringResendKeepsNewJobAndRejectsOldReceipt() throws {
        var ledger = WatchTransferLedger()
        let original = UUID()
        let retry = UUID()
        #expect(try ledger.begin(snapshot(original, 1, audio, .installed)))
        let newJob = snapshot(retry, 2, audio, .transferring)
        #expect(try ledger.begin(newJob))
        #expect(try !ledger.apply(.removed(audio: otherAudio, transferID: original)))
        #expect(try ledger.apply(.removed(audio: audio, transferID: original)))
        #expect(ledger.snapshot(for: book.id) == newJob)
        #expect(try !ledger.apply(.installResult(audio: audio, transferID: original, result: .installed)))
        #expect(ledger.installedAudio.isEmpty)
        #expect(try ledger.apply(.installResult(audio: audio, transferID: retry, result: .installed)))
        #expect(try !ledger.apply(.removed(audio: audio, transferID: original)))
        #expect(ledger.installedAudio == [audio])
    }

    @Test func replacementRetiresInstalledCopyEvenWhenLatestSendFailed() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("transfers.json")
        var ledger = try WatchTransferLedger(fileURL: file)
        let original = UUID()
        #expect(try ledger.begin(snapshot(original, 1, audio, .installed)))
        let failed = snapshot(UUID(), 2, audio, .failed)
        #expect(try ledger.begin(failed))
        #expect(try ledger.sourceChanged(for: book.id))
        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.snapshot(for: book.id) == failed)
        #expect(ledger.installedAudio.isEmpty)

        let replacement = UUID()
        #expect(try ledger.begin(snapshot(replacement, 3, otherAudio, .installed)))
        #expect(try !ledger.apply(.removed(audio: audio, transferID: original)))
        #expect(ledger.installedAudio == [otherAudio])
        #expect(try ledger.sourceChanged(for: book.id))
        #expect(ledger.snapshot(for: book.id)?.phase == .sourceChanged)
        #expect(ledger.installedAudio.isEmpty)
    }

    @Test func legacyInstalledSnapshotSeedsInstalledCopyOnFirstOpen() throws {
        struct LegacyLedger: Encodable {
            let latest: [UUID: WatchTransferSnapshot]
            let seen: Set<UUID>
            let cancelled: [UUID: String] = [:]
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("transfers.json")
        let original = UUID()
        let legacy = LegacyLedger(latest: [book.id: snapshot(original, 1, audio, .installed)], seen: [original])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(legacy).write(to: file)

        var ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.installedAudio == [audio])
        #expect(try ledger.begin(snapshot(UUID(), 2, nil, .preparing)))
        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.installedAudio == [audio])
        #expect(try ledger.apply(.removed(audio: audio, transferID: original)))
        #expect(ledger.installedAudio.isEmpty)
    }

    private func snapshot(
        _ id: UUID, _ generation: UInt64, _ audio: WatchAudioIdentity?, _ phase: WatchTransferPhase,
        _ progress: Double = 0, problem: WatchTransferProblem? = nil
    ) -> WatchTransferSnapshot {
        WatchTransferSnapshot(id: id, generation: generation, audio: audio, book: book, phase: phase, progress: progress,
                              problem: problem)
    }
}
