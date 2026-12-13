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

    @Test func removalWakeRequiresFreshReplyAndRetriesOnlyOnceUntilReconnect() {
        var state = WatchRequestState()
        let old = UUID()
        #expect(state.begin(.refresh, id: old) == true)
        state.requestRemovalCheck()
        #expect(state.acceptRemovalReply(for: old) == false)
        #expect(state.complete(old, result: .received) == .refresh)
        for _ in 0..<2 {
            let attempt = UUID()
            #expect(state.shouldCheckRemovals)
            #expect(state.begin(.refresh, id: attempt) == true)
            #expect(!state.shouldCheckRemovals)
            #expect(state.complete(attempt, result: .missed(isReachable: true)) == .refresh)
            #expect(state.acceptRemovalReply(for: attempt) == false)
        }
        #expect(!state.shouldCheckRemovals)
        _ = state.loseReachability()
        #expect(state.shouldCheckRemovals)
        let retry = UUID()
        #expect(state.begin(.refresh, id: retry) == true)
        #expect(state.acceptRemovalReply(for: retry) == true)
        #expect(state.complete(retry, result: .received) == .refresh)
        #expect(!state.shouldCheckRemovals)
    }

    @Test func ordinaryPollCanSettleWakeAndSupersededPollCannotAuthorizeDeletion() {
        var state = WatchRequestState()
        state.requestRemovalCheck()
        let poll = UUID()
        #expect(state.begin(.refresh, id: poll) == true)
        #expect(state.complete(poll, result: .received) == .refresh) // No offline payload.
        #expect(state.shouldCheckRemovals)
        let retry = UUID(), command = UUID()
        #expect(state.begin(.refresh, id: retry) == true)
        #expect(state.begin(.command, id: command) == true)
        #expect(state.acceptRemovalReply(for: retry) == false)
        #expect(state.acceptRemovalReply(for: command) == true)
        #expect(state.complete(command, result: .received) == .command)
        #expect(!state.shouldCheckRemovals)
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
        let pending = try #require(reopened.pendingPositions.first)
        let receipt = WatchOfflineEvent.removed(audio: audio, transferID: transfer, finalPosition: pending)
        #expect(reopened.deferredEvents == [receipt])
        let data = try WatchRemoteProtocol.encode(receipt)
        #expect(try WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: data) == receipt)
        reopened.acknowledge(.init(pending))
        #expect(reopened.pendingPositions.isEmpty)
        #expect(reopened.deferredEvents == [.removed(audio: audio, transferID: transfer)])
        reopened.confirmDelivery(receipt)
        #expect(reopened.deferredEvents.isEmpty)
        reopened.removeFromPhone(copy)
        #expect(reopened.deferredEvents == [.removed(audio: audio, transferID: transfer)])
    }

    @MainActor @Test func removalCarriesFinalPositionOutsideBatchUntilExactAcknowledgement() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = try installed(in: directory)
        let date = Date(timeIntervalSince1970: 500)
        let session = UUID()
        #expect(downloads.record(audio, sessionID: session, startedAt: date, listenedAt: date, seconds: 2))
        let earlier = try #require(downloads.pendingPositions.first)
        #expect(downloads.record(audio, sessionID: session, startedAt: date, listenedAt: date, seconds: 20))
        let final = try #require(downloads.pendingPositions.first)
        for _ in 0..<12 {
            let another = WatchAudioIdentity(bookID: UUID(), sourceDigest: audio.sourceDigest)
            #expect(downloads.record(another, sessionID: UUID(), startedAt: date, listenedAt: .now, seconds: 30))
        }
        downloads.willRemove = { _ in true }
        downloads.removeFromPhone(copy)
        downloads.acknowledge(.init(earlier))
        let receipt = try #require(downloads.deferredEvents.first)
        let request = WatchOfflineRequest(positions: Array(downloads.pendingPositions.prefix(12)), removalReceipt: receipt)
        #expect(!request.positions.contains(final))
        #expect(receipt == .removed(audio: audio, transferID: transfer, finalPosition: final))
        let data = try WatchRemoteProtocol.encode(request)
        #expect(try WatchRemoteProtocol.decode(WatchOfflineRequest.self, from: data) == request)
        downloads.confirmDelivery(receipt)
        #expect(downloads.deferredEvents.isEmpty)
        #expect(downloads.pendingPositions.contains(final))
    }

    @MainActor @Test func unreadableListeningLedgerDoesNotSendABareReceipt() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = try installed(in: directory)
        let date = Date.now
        #expect(downloads.record(audio, sessionID: UUID(), startedAt: date, listenedAt: date, seconds: 5))
        downloads.willRemove = { _ in true }
        downloads.removeFromPhone(copy)
        let file = directory.appending(path: "Positions.json")
        let saved = try Data(contentsOf: file)
        try Data("unreadable".utf8).write(to: file)
        let reopened = WatchDownloads(root: directory)
        reopened.open()
        #expect(!reopened.storageReady)
        #expect(reopened.deferredEvents.isEmpty)
        try saved.write(to: file)
        reopened.open()
        #expect(reopened.storageReady)
        #expect(reopened.deferredEvents == downloads.deferredEvents)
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

    #if os(iOS) && !SWIFT_PACKAGE
    @available(iOS 27, *)
    @MainActor @Test func playerKeepsUnsavedSeekUntilCheckpointedStopSucceeds() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = try installed(in: directory)
        let item = try #require(downloads.books.first)
        let player = WatchOfflinePlayer()
        player.load(item, at: 5, play: false)
        player.savePosition = { _, _, _, _, _ in false }
        player.perform(.skipForward)
        #expect(player.stop(requiringCheckpoint: true) == false)
        #expect(player.download == item)
        #expect(!player.wantsPlayback)
        player.savePosition = { audio, session, started, listened, seconds in
            downloads.record(audio, sessionID: session, startedAt: started, listenedAt: listened, seconds: seconds)
        }
        #expect(player.stop(requiringCheckpoint: true) == true)
        #expect(player.download == nil)
        #expect(downloads.pendingPositions.map(\.seconds) == [20])
    }
    #endif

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
        let reopened = WatchDownloads(root: directory)
        reopened.open()
        #expect(reopened.books.map(\.manifest.metadata) == [copy])
    }

    @MainActor @Test func missingCopyAfterResetIsAcknowledgedAndCannotInstallLater() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = WatchDownloads(root: directory)
        let receipt = WatchOfflineEvent.removed(audio: audio, transferID: transfer)
        downloads.removeFromPhone(copy)
        #expect(downloads.deferredEvents.isEmpty)
        downloads.open()
        downloads.removeFromPhone(copy)
        downloads.removeFromPhone(copy)
        #expect(downloads.deferredEvents == [receipt])
        downloads.confirmDelivery(receipt)

        let reopened = WatchDownloads(root: directory)
        reopened.open()
        let late = try WatchDownloads.takeOwnership(of: package(in: directory), metadata: copy, root: directory)
        reopened.receive(late)
        #expect(!reopened.hasInboxWork)
        #expect(reopened.books.isEmpty)
        #expect(reopened.deferredEvents.isEmpty)
        reopened.removeFromPhone(copy)
        #expect(reopened.deferredEvents == [receipt])
    }

    @MainActor @Test func missingListingAloneCannotConfirmAnUnrecoveredDirectory() throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = WatchDownloads(root: directory)
        downloads.open()
        let committed = directory.appending(path: "Installed/\(transfer.uuidString)")
        try FileManager.default.createDirectory(at: committed, withIntermediateDirectories: false)
        downloads.removeFromPhone(copy)
        #expect(downloads.deferredEvents.isEmpty)
        #expect(FileManager.default.fileExists(atPath: committed.path))
    }

    @MainActor @Test func authorizedRemovalDuringStagingCannotPublishTheInboxCopy() async throws {
        let directory = root
        defer { try? FileManager.default.removeItem(at: directory) }
        let downloads = WatchDownloads(root: directory)
        downloads.open()
        let file = try WatchDownloads.takeOwnership(of: package(in: directory), metadata: copy, root: directory)
        downloads.receive(file)
        try #require(downloads.activeInstall == transfer)
        downloads.removeFromPhone(copy)
        for _ in 0..<200 where downloads.hasInboxWork { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!downloads.hasInboxWork)
        #expect(downloads.books.isEmpty)
        #expect(downloads.deferredEvents == [.removed(audio: audio, transferID: transfer)])
    }

    private func package(in directory: URL) throws -> URL {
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
        return package
    }

    @MainActor private func installed(in directory: URL) throws -> WatchDownloads {
        let package = try package(in: directory)
        let staged = try WatchDownloadPackage.stage(from: package, in: directory.appending(path: "Installed"))
        _ = try WatchDownloadPackage.commit(staged)
        let downloads = WatchDownloads(root: directory)
        downloads.open()
        return downloads
    }
}
