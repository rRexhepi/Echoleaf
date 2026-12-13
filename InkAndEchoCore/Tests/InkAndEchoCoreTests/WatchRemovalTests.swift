import Foundation
import Testing
@testable import InkAndEchoCore

struct WatchRemovalTests {
    private let book = WatchBookSummary(id: UUID(), title: "A book", author: "An author")
    private let transfer = UUID()
    private var audio: WatchAudioIdentity { .init(bookID: book.id, sourceDigest: String(repeating: "a", count: 64)) }
    private var copy: WatchDownloadMetadata { .init(transferID: transfer, audio: audio, generation: 1) }
    private var root: URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    @Test func liveReplyRoundTripsExactRemoval() throws {
        let hint = try WatchRemoteProtocol.encode(WatchOfflineEvent.checkRemovals)
        #expect(try WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: hint) == .checkRemovals)
        let reply = WatchOfflineReply(removals: [copy], confirmedRemoval: UUID())
        #expect(try WatchRemoteProtocol.decode(WatchOfflineReply.self, from: WatchRemoteProtocol.encode(reply)) == reply)
        let request = WatchOfflineRequest(removalReceipt: .removed(audio: audio, transferID: transfer))
        #expect(try WatchRemoteProtocol.decode(WatchOfflineRequest.self, from: WatchRemoteProtocol.encode(request)) == request)
    }

    @Test func offlineRemovalSurvivesRestartAndUnrelatedWrites() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "transfers.json")
        let installed = WatchTransferSnapshot(id: transfer, generation: 1, audio: audio, book: book, phase: .installed)
        var ledger = try WatchTransferLedger(fileURL: file)
        try ledger.begin(installed)
        #expect(try ledger.setRemovalPending(true, for: copy))
        let other = WatchBookSummary(id: UUID(), title: "Another", author: "")
        try ledger.begin(.init(id: UUID(), generation: 1, audio: nil, book: other, phase: .preparing))
        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.pendingRemovals == [copy])
        #expect(ledger.installedAudio == [audio])
        #expect(try ledger.setRemovalPending(false, for: copy))
        ledger = try WatchTransferLedger(fileURL: file)
        // The wake-up enqueued before cancellation may still be delivered.
        #expect(try !ledger.apply(.checkRemovals))
        #expect(ledger.pendingRemovals.isEmpty)
        #expect(ledger.snapshot(for: book.id) == installed)
        #expect(try ledger.setRemovalPending(true, for: copy))
        #expect(try ledger.apply(.removed(audio: audio, transferID: transfer)))
        ledger = try WatchTransferLedger(fileURL: file)
        #expect(ledger.pendingRemovals.isEmpty)
        #expect(ledger.installedAudio.isEmpty)
        #expect(ledger.snapshot(for: book.id)?.phase == .removed)
        #expect(try !ledger.setRemovalPending(true, for: copy))
    }

    @Test func resendAndSourceChangeInvalidateOldRemovalEvenWithIdenticalAudio() throws {
        var ledger = WatchTransferLedger()
        try ledger.begin(.init(id: transfer, generation: 1, audio: audio, book: book, phase: .installed))
        #expect(try !ledger.setRemovalPending(true, for: .init(transferID: transfer, audio: audio, generation: 2)))
        #expect(try ledger.setRemovalPending(true, for: copy))
        let replacement = WatchTransferSnapshot(id: UUID(), generation: 2, audio: audio, book: book, phase: .installed)
        try ledger.begin(replacement)
        #expect(ledger.pendingRemovals.isEmpty)
        #expect(try !ledger.setRemovalPending(true, for: copy))
        #expect(try !ledger.apply(.removed(audio: audio, transferID: transfer)))
        #expect(ledger.snapshot(for: book.id) == replacement)
        let newCopy = try #require(replacement.installedMetadata)
        #expect(try ledger.setRemovalPending(true, for: newCopy))
        #expect(try !ledger.setRemovalPending(false, for: copy))
        #expect(ledger.pendingRemovals == [newCopy])
        try ledger.sourceChanged(for: book.id)
        #expect(ledger.pendingRemovals.isEmpty)
    }

    @MainActor @Test func checkpointPrecedesEvenTheRecoverableDeletionIntent() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = try installed(in: directory)
        let download = try #require(downloads.books.first)
        let receiver = directory.appending(path: "Receiver.json")
        let before = try Data(contentsOf: receiver)
        var sentBeforeDeletion = false
        downloads.eventsReady = {
            if FileManager.default.fileExists(atPath: download.audioURL.path),
               let ledger = try? WatchListeningLedger(fileURL: directory.appending(path: "Positions.json")) {
                sentBeforeDeletion = ledger.pendingPositions.map(\.seconds) == [37]
            }
        }
        downloads.willRemove = { [unowned downloads] item in
            #expect(FileManager.default.fileExists(atPath: item.audioURL.path))
            #expect((try? Data(contentsOf: receiver)) == before)
            let date = Date.now
            return downloads.record(item.manifest.audio, sessionID: UUID(), startedAt: date, listenedAt: date, seconds: 37)
        }
        downloads.removeFromPhone(copy)
        #expect(sentBeforeDeletion)
        #expect(!FileManager.default.fileExists(atPath: download.audioURL.path))
        let reopened = WatchDownloads(root: directory)
        reopened.open()
        #expect(reopened.books.isEmpty)
        #expect(reopened.pendingPositions.map(\.seconds) == [37])
        #expect(reopened.deferredEvents == [.removed(audio: audio, transferID: transfer)])
        let pending = try #require(reopened.pendingPositions.first)
        reopened.acknowledge(.init(pending))
        #expect(reopened.pendingPositions.isEmpty)
        reopened.confirmDelivery(.removed(audio: audio, transferID: transfer))
        reopened.removeFromPhone(copy)
        #expect(reopened.deferredEvents == [.removed(audio: audio, transferID: transfer)])
    }

    @MainActor @Test func failedPositionWriteKeepsFileEvenAfterRelaunch() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = try installed(in: directory)
        let download = try #require(downloads.books.first)
        let file = directory.appending(path: "Positions.json")
        let original = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        downloads.willRemove = { [unowned downloads] item in
            let now = Date.now
            return downloads.record(item.manifest.audio, sessionID: UUID(), startedAt: now, listenedAt: now, seconds: 42)
        }
        downloads.removeFromPhone(copy)
        #expect(downloads.errorMessage != nil)
        #expect(downloads.books == [download])
        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
        let reopened = WatchDownloads(root: directory)
        reopened.open()
        #expect(reopened.books == [download])
        #expect(FileManager.default.fileExists(atPath: download.audioURL.path))
        #expect(!reopened.deferredEvents.contains(.removed(audio: audio, transferID: transfer)))
    }

    @MainActor @Test func staleRemovalDoesNotStopOrDeleteReplacement() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = try installed(in: directory)
        downloads.willRemove = { _ in Issue.record("A stale removal stopped playback"); return true }
        downloads.removeFromPhone(.init(transferID: UUID(), audio: audio, generation: 1))
        downloads.removeFromPhone(.init(transferID: transfer, audio: audio, generation: 2))
        let other = WatchAudioIdentity(bookID: book.id, sourceDigest: String(repeating: "b", count: 64))
        downloads.removeFromPhone(.init(transferID: transfer, audio: other, generation: 1))
        #expect(downloads.books.map(\.manifest.metadata) == [copy])
    }

    @MainActor private func installed(in directory: URL) throws -> WatchDownloads {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appending(path: "source.m4a")
        let package = directory.appending(path: "fixture.watchbook")
        try Data("fixture".utf8).write(to: source)
        let checked = try WatchDownloadPackage.inspectAudio(at: source)
        let manifest = WatchDownloadManifest(
            transferID: transfer, generation: 1, audio: audio, book: book, duration: 60,
            audioByteCount: checked.byteCount, audioSHA256: checked.sha256
        )
        try WatchDownloadPackage.write(manifest: manifest, audioURL: source, to: package)
        let staged = try WatchDownloadPackage.stage(from: package, in: directory.appending(path: "Installed"))
        _ = try WatchDownloadPackage.commit(staged)
        let downloads = WatchDownloads(root: directory)
        downloads.open()
        return downloads
    }
}
