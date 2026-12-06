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
        device: UUID, session: UUID, sequence: UInt64, listenedAfter: TimeInterval, seconds: TimeInterval
    ) -> WatchListeningPosition {
        WatchListeningPosition(audio: audio, deviceID: device, sessionID: session, sessionStartedAt: start,
                               sequence: sequence, listenedAt: start.addingTimeInterval(listenedAfter), seconds: seconds)
    }
}
