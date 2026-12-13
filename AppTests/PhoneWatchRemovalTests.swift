#if targetEnvironment(simulator)
import InkAndEchoCore
import SwiftData
import XCTest
@testable import InkAndEcho

@MainActor
final class PhoneWatchRemovalTests: XCTestCase {
    func testOfflineCancellationAndRemovalReceiptLeavePhoneCopyIntact() throws {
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
        XCTAssertNil(phone.offlineReply(.init()).removals)
        XCTAssertEqual(phone.transfers.snapshot(for: book.id), snapshot)
        phone.transfers.setRemovalPending(true, for: copy)
        XCTAssertEqual(phone.offlineReply(.init()).removals, [copy])
        let receipt = WatchOfflineEvent.removed(audio: identity, transferID: snapshot.id)
        let reply = phone.offlineReply(.init(removalReceipt: receipt))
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
}
#endif
