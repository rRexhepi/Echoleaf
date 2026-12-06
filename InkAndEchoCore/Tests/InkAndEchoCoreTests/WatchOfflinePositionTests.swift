import Foundation
import Testing
@testable import InkAndEchoCore

struct WatchOfflinePositionTests {
    private let start = Date(timeIntervalSince1970: 1_000)
    private let audio = WatchAudioIdentity(bookID: UUID(), sourceDigest: String(repeating: "a", count: 64))

    @Test func reorderedPacketsPreserveAnExplicitSeekToZero() throws {
        var watch = WatchListeningLedger()
        let session = UUID()
        let first = try watch.recordLocal(audio: audio, sessionID: session, sessionStartedAt: start,
                                          listenedAt: start.addingTimeInterval(10), seconds: 100)
        let seek = try watch.recordLocal(audio: audio, sessionID: session, sessionStartedAt: start,
                                         listenedAt: start.addingTimeInterval(9), seconds: 0)
        #expect(seek.sequence == first.sequence + 1)
        #expect(seek.listenedAt == first.listenedAt)

        var phone = WatchListeningLedger()
        let accepted = try phone.merge(seek, matching: audio)
        let stale = try phone.merge(first, matching: audio)
        let duplicate = try phone.merge(seek, matching: audio)
        #expect(accepted)
        #expect(!stale && !duplicate)
        #expect(phone.position(for: audio) == seek)
        #expect(phone.pendingPositions.isEmpty)
    }

    @Test func laterListeningWinsAcrossSessionsAndClocksCanMoveWithinOneSession() throws {
        let session = UUID()
        let device = UUID()
        let olderSequence = peer(device: device, session: session, sequence: 1, listenedAfter: 40, seconds: 400)
        let newerSequence = peer(device: device, session: session, sequence: 2, listenedAfter: 10, seconds: 0)
        let newerListening = peer(device: UUID(), session: UUID(), sequence: 1, listenedAfter: 15, seconds: 9)

        for ordering in [[olderSequence, newerListening, newerSequence],
                         [newerSequence, newerListening, olderSequence],
                         [newerListening, olderSequence, newerSequence]] {
            var ledger = WatchListeningLedger()
            for position in ordering { try ledger.merge(position, matching: audio) }
            #expect(ledger.position(for: audio) == newerListening)
        }
    }

    @Test func simultaneousListeningUsesStableTiesOnBothDevices() throws {
        var phone = WatchListeningLedger()
        var watch = WatchListeningLedger()
        let a = try phone.recordLocal(audio: audio, sessionID: UUID(), sessionStartedAt: start,
                                      listenedAt: start, seconds: 500)
        let b = try watch.recordLocal(audio: audio, sessionID: UUID(), sessionStartedAt: start,
                                       listenedAt: start, seconds: 12)
        try phone.merge(b, matching: audio)
        try watch.merge(a, matching: audio)
        #expect(phone.position(for: audio) == watch.position(for: audio))
        #expect(phone.pendingPositions == [a])
        #expect(watch.pendingPositions == [b])
    }

    @Test func persistsOnlyOnePeerCheckpointPerDeviceAndAudio() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("positions.json")
        var ledger = try WatchListeningLedger(fileURL: file)
        let device = UUID()
        let secondDevice = UUID()
        let secondAudio = WatchAudioIdentity(bookID: audio.bookID, sourceDigest: String(repeating: "b", count: 64))
        let otherPeer = peer(device: secondDevice, session: UUID(), sequence: 3, listenedAfter: 1, seconds: 90)
        let otherAudio = WatchListeningPosition(
            audio: secondAudio, deviceID: device, sessionID: UUID(), sessionStartedAt: start,
            sequence: 1, listenedAt: start, seconds: 80
        )
        try ledger.merge(otherPeer, matching: audio)
        try ledger.merge(otherAudio, matching: secondAudio)
        let sessions = (1...32).map { index in
            peer(device: device, session: UUID(), sequence: 1, startedAfter: Double(index),
                 listenedAfter: Double(index), seconds: Double(index))
        }
        for checkpoint in sessions { try ledger.merge(checkpoint, matching: audio) }
        let latest = try #require(sessions.last)

        let reopened = try WatchListeningLedger(fileURL: file)
        #expect(reopened.position(for: audio) == latest)
        #expect(reopened.position(for: secondAudio) == otherAudio)
        let saved = try JSONDecoder().decode(SavedPeers.self, from: Data(contentsOf: file))
        #expect(saved.entries[audio]?.peers.mapValues(\.reported) == [device: latest, secondDevice: otherPeer])
        #expect(saved.entries[secondAudio]?.peers.mapValues(\.reported) == [device: otherAudio])
    }

    @Test func legacySessionsUseStartOrderEvenWhenOldListeningArrivesLater() throws {
        let device = UUID()
        let retired = UUID()
        let old = peer(device: device, session: retired, sequence: 1, listenedAfter: 12, seconds: 80)
        let delayedSeek = peer(device: device, session: retired, sequence: 2, listenedAfter: 30, seconds: 0)
        let newest = peer(device: device, session: UUID(), sequence: 1, startedAfter: 10, listenedAfter: 11, seconds: 20)

        for ordering in [[old, newest, delayedSeek], [newest, delayedSeek, old]] {
            var ledger = WatchListeningLedger()
            for checkpoint in ordering { try ledger.merge(checkpoint, matching: audio) }
            #expect(ledger.position(for: audio) == newest)
            #expect(try !ledger.merge(delayedSeek, matching: audio))
        }
    }

    @Test func futurePeerTimesStayClampedAcrossReopenAndClockCorrection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let senderFile = root.appendingPathComponent("sender.json")
        let receiverFile = root.appendingPathComponent("receiver.json")
        var sender = try WatchListeningLedger(fileURL: senderFile)
        var receiver = try WatchListeningLedger(fileURL: receiverFile)
        let futureSession = UUID()
        let futureStart = start.addingTimeInterval(86_400)
        let receivedAt = start.addingTimeInterval(20)
        let first = try sender.recordLocal(audio: audio, sessionID: futureSession, sessionStartedAt: futureStart,
                                           listenedAt: futureStart.addingTimeInterval(10), seconds: 70)
        #expect(try receiver.merge(first, matching: audio, receivedAt: receivedAt))
        let clamped = try #require(receiver.position(for: audio))
        #expect(clamped.isValid)
        #expect(clamped.sessionStartedAt == receivedAt && clamped.listenedAt == receivedAt)
        #expect(WatchListeningAcknowledgement(clamped) == WatchListeningAcknowledgement(first))

        receiver = try WatchListeningLedger(fileURL: receiverFile)
        let nextReceipt = receivedAt.addingTimeInterval(1)
        #expect(try !receiver.merge(first, matching: audio, receivedAt: nextReceipt))
        #expect(try !receiver.merge(clamped, matching: audio, receivedAt: nextReceipt))
        #expect(receiver.position(for: audio) == clamped)
        let seek = try sender.recordLocal(audio: audio, sessionID: futureSession, sessionStartedAt: futureStart,
                                          listenedAt: futureStart.addingTimeInterval(9), seconds: 0)
        #expect(try receiver.merge(seek, matching: audio, receivedAt: nextReceipt))
        #expect(receiver.position(for: audio)?.seconds == 0)
        #expect(receiver.position(for: audio)?.listenedAt == nextReceipt)
        let delayed = try sender.recordLocal(audio: audio, sessionID: futureSession, sessionStartedAt: futureStart,
                                             listenedAt: futureStart.addingTimeInterval(12), seconds: 30)

        let localTime = receivedAt.addingTimeInterval(2)
        let local = try receiver.recordLocal(audio: audio, sessionID: UUID(), sessionStartedAt: localTime,
                                              listenedAt: localTime, seconds: 50)
        #expect(receiver.position(for: audio) == local)
        sender = try WatchListeningLedger(fileURL: senderFile)
        let correctedTime = receivedAt.addingTimeInterval(3)
        let corrected = try sender.recordLocal(audio: audio, sessionID: UUID(), sessionStartedAt: correctedTime,
                                                listenedAt: correctedTime, seconds: 10)
        let packet = try WatchRemoteProtocol.encode(corrected)
        let decoded = try WatchRemoteProtocol.decode(WatchListeningPosition.self, from: packet)
        #expect(try receiver.merge(decoded, matching: audio, receivedAt: correctedTime))
        receiver = try WatchListeningLedger(fileURL: receiverFile)
        #expect(try !receiver.merge(delayed, matching: audio, receivedAt: correctedTime.addingTimeInterval(1)))
        #expect(receiver.position(for: audio) == corrected)
    }

    @Test func reopensAndCompactsLegacyLedgerWithoutLosingPendingAcknowledgements() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("positions.json")
        let local = peer(device: UUID(), session: UUID(), sequence: 4, listenedAfter: 8, seconds: 4)
        let device = UUID()
        let old = peer(device: device, session: UUID(), sequence: 3, listenedAfter: 130, seconds: 80)
        let future = WatchListeningPosition(
            audio: audio, deviceID: device, sessionID: UUID(), sessionStartedAt: start.addingTimeInterval(10),
            sequence: 7, listenedAt: .distantFuture, seconds: 10
        )
        let legacy = LegacyLedger(deviceID: local.deviceID, entries: [audio: .init(
            local: local, pending: .init(local), peers: [.init(old): old, .init(future): future]
        )])
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try JSONEncoder().encode(legacy).write(to: file)

        let beforeOpen = Date.now
        var reopened = try WatchListeningLedger(fileURL: file)
        let selected = try #require(reopened.position(for: audio))
        #expect(reopened.deviceID == local.deviceID)
        #expect(reopened.pendingPositions == [local])
        #expect(selected.isValid)
        #expect(selected.listenedAt >= beforeOpen && selected.listenedAt <= .now)
        #expect(WatchListeningAcknowledgement(selected) == WatchListeningAcknowledgement(future))
        let saved = try JSONDecoder().decode(SavedPeers.self, from: Data(contentsOf: file))
        #expect(saved.entries[audio]?.peers.mapValues(\.reported) == [device: future])

        reopened = try WatchListeningLedger(fileURL: file)
        #expect(reopened.position(for: audio) == selected)
        #expect(try !reopened.merge(future, matching: audio))
        #expect(try reopened.acknowledge(.init(local)))
        #expect(try WatchListeningLedger(fileURL: file).pendingPositions.isEmpty)
    }

    @Test func exactAcknowledgementsAndPeerCheckpointsSurviveAReopen() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("positions.json")
        var ledger = try WatchListeningLedger(fileURL: file)
        let session = UUID()
        let first = try ledger.recordLocal(audio: audio, sessionID: session, sessionStartedAt: start,
                                           listenedAt: start, seconds: 4)
        ledger = try WatchListeningLedger(fileURL: file)
        let second = try ledger.recordLocal(audio: audio, sessionID: session, sessionStartedAt: start,
                                            listenedAt: start.addingTimeInterval(1), seconds: 20)
        let remote = peer(device: UUID(), session: UUID(), sequence: 2, listenedAfter: 10, seconds: 0)
        try ledger.merge(remote, matching: audio)
        ledger = try WatchListeningLedger(fileURL: file)
        #expect(ledger.deviceID == first.deviceID)
        #expect(second.sequence == 2)
        #expect(ledger.position(for: audio) == remote)
        #expect(ledger.pendingPositions == [second])
        let stale = try ledger.acknowledge(.init(first))
        let exact = try ledger.acknowledge(.init(second))
        #expect(!stale && exact)
        ledger = try WatchListeningLedger(fileURL: file)
        #expect(ledger.pendingPositions.isEmpty)
        #expect(ledger.position(for: audio) == remote)
    }

    @Test func rejectsCheckpointsForReplacedAudioOrInvalidSeconds() throws {
        var ledger = WatchListeningLedger()
        let transferred = peer(device: UUID(), session: UUID(), sequence: 2, listenedAfter: 10, seconds: 0)
        let replacement = WatchAudioIdentity(bookID: audio.bookID, sourceDigest: String(repeating: "b", count: 64))
        #expect(throws: WatchListeningLedger.LedgerError.audioMismatch) {
            try ledger.merge(transferred, matching: replacement)
        }
        let invalid = peer(device: UUID(), session: UUID(), sequence: 2, listenedAfter: 10, seconds: .infinity)
        #expect(throws: WatchListeningLedger.LedgerError.invalidPosition) {
            try ledger.merge(invalid, matching: audio)
        }
        #expect(ledger.position(for: audio) == nil)
        #expect(ledger.position(for: replacement) == nil)
    }

    @Test func failedDurableWriteDoesNotAdvanceInMemorySequence() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = root.appendingPathComponent("state")
        let file = folder.appendingPathComponent("positions.json")
        defer { try? FileManager.default.removeItem(at: root) }
        var ledger = try WatchListeningLedger(fileURL: file)
        let session = UUID()
        let first = try ledger.recordLocal(audio: audio, sessionID: session, sessionStartedAt: start,
                                           listenedAt: start, seconds: 10)
        let saved = root.appendingPathComponent("saved")
        try FileManager.default.moveItem(at: folder, to: saved)
        try Data().write(to: folder)
        #expect(throws: (any Error).self) {
            try ledger.recordLocal(audio: audio, sessionID: session, sessionStartedAt: start,
                                   listenedAt: start, seconds: 0)
        }
        #expect(ledger.position(for: audio) == first)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.moveItem(at: saved, to: folder)
        let retry = try ledger.recordLocal(audio: audio, sessionID: session, sessionStartedAt: start,
                                           listenedAt: start, seconds: 0)
        #expect(retry.sequence == first.sequence + 1)
        #expect(try WatchListeningLedger(fileURL: file).position(for: audio) == retry)
    }

    private func peer(
        device: UUID, session: UUID, sequence: UInt64, startedAfter: TimeInterval = 0,
        listenedAfter: TimeInterval, seconds: TimeInterval
    ) -> WatchListeningPosition {
        WatchListeningPosition(
            audio: audio, deviceID: device, sessionID: session, sessionStartedAt: start.addingTimeInterval(startedAfter),
            sequence: sequence, listenedAt: start.addingTimeInterval(listenedAfter), seconds: seconds
        )
    }

    private struct SavedPeers: Decodable {
        struct Entry: Decodable {
            struct Peer: Decodable { let reported: WatchListeningPosition }
            let peers: [UUID: Peer]
        }

        let entries: [WatchAudioIdentity: Entry]
    }

    private struct LegacyLedger: Encodable {
        struct Entry: Encodable {
            struct PeerSession: Encodable, Hashable {
                let deviceID: UUID
                let sessionID: UUID

                init(_ position: WatchListeningPosition) {
                    deviceID = position.deviceID
                    sessionID = position.sessionID
                }
            }

            let local: WatchListeningPosition
            let pending: WatchListeningAcknowledgement
            let peers: [PeerSession: WatchListeningPosition]
        }

        let deviceID: UUID
        let entries: [WatchAudioIdentity: Entry]
    }
}
