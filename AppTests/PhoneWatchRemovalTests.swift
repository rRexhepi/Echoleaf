#if targetEnvironment(simulator)
import InkAndEchoCore
import SwiftData
import XCTest
@testable import InkAndEcho

@MainActor
final class PhoneWatchRemovalTests: XCTestCase {
    func testOfflineCancellationAndRemovalReceiptLeavePhoneCopyIntact() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let files = ["book.epub", "audio.m4b", "alignment.json"].map { directory.appending(path: $0) }
        for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
        let book = Book(title: "Fixture", author: "Author", ebookFileURL: files[0],
                        audiobookFileURL: files[1], alignmentMapURL: files[2])
        context.insert(book)
        book.progress = ReadingProgress(book: book, currentCFI: "chapter", currentAudioSeconds: 87, firstWordIndex: 33)
        let highlight = Annotation(book: book, cfiStart: "chapter#p2", cfiEnd: "chapter#p2")
        context.insert(highlight)
        try context.save()

        let audio = AudioCoordinator()
        func openSheet() -> PhoneWatchConnectivity {
            let phone = PhoneWatchConnectivity(audio: audio, alignment: AlignmentCoordinator(store: nil),
                                               context: context, directory: directory)
            phone.transfers.sendFromPhone(book)
            return phone
        }
        let identity = WatchAudioIdentity(bookID: book.id, sourceDigest: String(repeating: "a", count: 64))
        let snapshot = WatchTransferSnapshot(id: UUID(), generation: 2, audio: identity,
                                             book: PhoneWatchTransfers.summary(book), phase: .installed)
        let copy = try XCTUnwrap(snapshot.installedMetadata)
        var ledger = try WatchTransferLedger(fileURL: directory.appending(path: "transfers.json"))
        try ledger.begin(snapshot)
        var phone = openSheet()
        XCTAssertFalse(phone.transfers.canSend)
        phone.transfers.setRemovalPending(true, for: copy)
        phone = openSheet()
        XCTAssertEqual(phone.transfers.pendingRemovals, [copy])
        phone.transfers.setRemovalPending(false, for: copy)
        phone = openSheet()
        let cancelled = await phone.offlineReply(.init())
        XCTAssertNil(cancelled.removals)
        XCTAssertEqual(phone.transfers.snapshot(for: book.id), snapshot)
        phone.transfers.setRemovalPending(true, for: copy)
        let pending = await phone.offlineReply(.init())
        XCTAssertEqual(pending.removals, [copy])
        let receipt = WatchOfflineEvent.removed(audio: identity, transferID: snapshot.id)
        let reply = await phone.offlineReply(.init(removalReceipt: receipt))
        XCTAssertEqual(reply.confirmedRemoval, snapshot.id)
        XCTAssertNil(reply.removals)
        phone.transfers.received(receipt)
        XCTAssertTrue(phone.transfers.pendingRemovals.isEmpty)
        XCTAssertEqual(phone.transfers.snapshot(for: book.id)?.phase, .removed)
        XCTAssertEqual(openSheet().transfers.snapshot(for: book.id)?.phase, .removed)
        XCTAssertFalse(context.hasChanges)
        let kept = try XCTUnwrap(context.book(withID: book.id))
        XCTAssertEqual(kept.progress?.currentAudioSeconds, 87)
        XCTAssertEqual(kept.progress?.firstWordIndex, 33)
        XCTAssertEqual(kept.annotations.map(\.id), [highlight.id])
        XCTAssertEqual([kept.ebookFileURL, kept.audiobookFileURL, kept.alignmentMapURL], files)
        for file in files { XCTAssertEqual(try Data(contentsOf: file), Data(file.lastPathComponent.utf8)) }
    }

    func testInteractiveReceiptAppliesAndAcknowledgesFinalPositionBeforeReply() async throws {
        try await checkProgress { phone, copy, position in
            // Also covers a sender that only puts its checkpoint in the batch.
            let receipt = WatchOfflineEvent.removed(audio: copy.audio, transferID: copy.transferID)
            let reply = await phone.offlineReply(.init(positions: [position], removalReceipt: receipt))
            XCTAssertEqual(reply.acknowledgements, [.init(position)])
            XCTAssertEqual(reply.confirmedRemoval, copy.transferID)
        }
    }

    func testReceiptCarriesProgressOutsideInteractiveBatch() async throws {
        try await checkProgress { phone, copy, position in
            let receipt = WatchOfflineEvent.removed(audio: copy.audio, transferID: copy.transferID, finalPosition: position)
            let reply = await phone.offlineReply(.init(removalReceipt: receipt))
            XCTAssertEqual(reply.acknowledgements, [.init(position)])
            XCTAssertEqual(reply.confirmedRemoval, copy.transferID)
        }
    }

    func testDeferredReceiptAppliesProgressBeforeDuplicateInteractiveReceipt() async throws {
        try await checkProgress { phone, copy, position in
            let receipt = WatchOfflineEvent.removed(audio: copy.audio, transferID: copy.transferID, finalPosition: position)
            await phone.receiveDurableEvent(receipt)
            XCTAssertEqual(phone.transfers.snapshot(for: copy.audio.bookID)?.phase, .removed)
            let reply = await phone.offlineReply(.init(removalReceipt: .removed(audio: copy.audio, transferID: copy.transferID)))
            XCTAssertEqual(reply.confirmedRemoval, copy.transferID)
        }
    }

    func testLateCheckpointStillAppliesAfterRemovalAndOlderRetryCannotUndoIt() async throws {
        try await checkProgress { phone, copy, position in
            let receipt = WatchOfflineEvent.removed(audio: copy.audio, transferID: copy.transferID)
            await phone.receiveDurableEvent(receipt)
            XCTAssertTrue(phone.transfers.installedAudio.isEmpty)
            await phone.receiveDurableEvent(.checkpoint(position))
            let older = WatchListeningPosition(
                audio: copy.audio, deviceID: position.deviceID, sessionID: position.sessionID,
                sessionStartedAt: position.sessionStartedAt, sequence: 1, listenedAt: position.sessionStartedAt, seconds: 9
            )
            await phone.receiveDurableEvent(.removed(audio: copy.audio, transferID: copy.transferID, finalPosition: older))
        }
    }

    private func checkProgress(
        _ deliver: (PhoneWatchConnectivity, WatchDownloadMetadata, WatchListeningPosition) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let file = directory.appending(path: "audio.m4b")
        try Data("fixture audio".utf8).write(to: file)
        let book = Book(title: "Fixture", author: "Author", ebookFileURL: directory.appending(path: "book.epub"),
                        audiobookFileURL: file)
        context.insert(book)
        book.progress = ReadingProgress(book: book, currentAudioSeconds: 7, firstWordIndex: 33)
        try context.save()

        let identity = WatchAudioIdentity(bookID: book.id, sourceDigest: try sha256(ofFileAt: file))
        let snapshot = WatchTransferSnapshot(id: UUID(), generation: 1, audio: identity,
                                             book: PhoneWatchTransfers.summary(book), phase: .installed)
        var ledger = try WatchTransferLedger(fileURL: directory.appending(path: "transfers.json"))
        try ledger.begin(snapshot)
        let copy = try XCTUnwrap(snapshot.installedMetadata)
        let phone = PhoneWatchConnectivity(audio: AudioCoordinator(), alignment: AlignmentCoordinator(store: nil),
                                           context: context, directory: directory)
        phone.transfers.setRemovalPending(true, for: copy)
        let position = WatchListeningPosition(audio: identity, deviceID: UUID(), sessionID: UUID(),
                                              sessionStartedAt: .now.addingTimeInterval(-10), sequence: 2,
                                              listenedAt: .now, seconds: 42)
        try await deliver(phone, copy, position)
        XCTAssertTrue(phone.transfers.pendingRemovals.isEmpty)
        XCTAssertEqual(phone.transfers.snapshot(for: book.id)?.phase, .removed)
        let verification = ModelContext(container)
        let saved = try XCTUnwrap(verification.book(withID: book.id)?.progress)
        XCTAssertEqual(saved.currentAudioSeconds, position.seconds)
        XCTAssertEqual(saved.firstWordIndex, 33)
        let listening = try WatchListeningLedger(fileURL: directory.appending(path: "listening.json"))
        XCTAssertEqual(listening.position(for: identity), position)
    }
}
#endif
