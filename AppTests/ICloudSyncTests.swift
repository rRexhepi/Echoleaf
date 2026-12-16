import XCTest
import UIKit
import Foundation
import SwiftData
import InkAndEchoCore
@testable import InkAndEcho

@MainActor
final class ICloudSyncTests: XCTestCase {
    private var root: URL!
    private var stores: [ModelContainer] = []
    private var suites: [String] = []

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CloudTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        stores = []
        for name in suites { UserDefaults.standard.removePersistentDomain(forName: name) }
        try FileManager.default.removeItem(at: root)
    }

    private struct Device {
        let engine: ICloudEngine
        let repo: CloudRepository

        @MainActor func sync(file: StaticString = #filePath, line: UInt = #line) async throws {
            let report = try await engine.run(repo)
            XCTAssertNil(report.error, file: file, line: line)
            XCTAssertFalse(report.waiting || report.deferred, file: file, line: line)
        }
    }

    private func device() throws -> Device {
        let writer = UUID()
        let suite = writer.uuidString
        suites.append(suite)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let local = root.appendingPathComponent(suite)
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let store = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        stores.append(store)
        let engine = ICloudEngine(context: store.mainContext, books: local.appendingPathComponent("Books"),
                                  defaults: defaults, alignment: AlignmentCoordinator(store: nil),
                                  audio: AudioCoordinator(playbackDefaults: defaults))
        let drive = CloudDrive(root: root.appendingPathComponent("Cloud"), ubiquitous: false, authorized: { true })
        return Device(engine: engine, repo: CloudRepository(drive: drive, ledger: local.appendingPathComponent("ledger"),
                                                           writer: writer))
    }

    private func seed(_ device: Device) throws -> Book {
        let context = device.engine.context
        let id = UUID()
        let directory = device.engine.books.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for file in ["book.epub", "audiobook.m4b", "alignment.json"] + CloudBook.Media.sidecars {
            let data = file == "audiobook.m4b" ? Data(repeating: 17, count: 2_500_000) : Data(file.utf8)
            try data.write(to: directory.appendingPathComponent(file))
        }
        let book = Book(id: id, title: "River", author: "Lee", coverImageData: Data([1, 2, 3]),
                        ebookFileURL: directory.appendingPathComponent("book.epub"),
                        audiobookFileURL: directory.appendingPathComponent("audiobook.m4b"),
                        alignmentMapURL: directory.appendingPathComponent("alignment.json"),
                        totalDurationSeconds: 123, totalPages: 88)
        context.insert(book)
        let progress = ReadingProgress(book: book, currentCFI: "chapter", currentAudioSeconds: 42, currentPageIndex: 2,
                                       firstWordIndex: 23, lastReadAt: .now.addingTimeInterval(-200))
        progress.bookWordIndex = 58
        progress.bookWordCount = 112
        progress.audioPositionRecorded = true
        progress.positionUpdatedAt = progress.lastReadAt
        context.insert(progress)
        book.progress = progress
        let annotation = Annotation(book: book, cfiStart: "chapter#p1", cfiEnd: "chapter#p2", kind: .note, note: "Text")
        annotation.quoteStart = 11
        annotation.quoteEnd = 22
        annotation.sharedID = "from-import"
        context.insert(annotation)
        try context.save()
        return book
    }

    func testRestoreEverythingAndEditWithoutCopyingAudioAgain() async throws {
        let first = try device(), second = try device()
        let book = try seed(first)
        first.engine.defaults.set(22.0, forKey: ReaderSettingsMigration.sizeKey)
        first.engine.defaults.set("dark", forKey: ReaderSettingsMigration.themeKey)
        first.engine.defaults.set("title", forKey: "inkandecho.librarySort")
        first.engine.defaults.set(true, forKey: "irrelevant")
        second.engine.defaults.set("paper", forKey: ReaderSettingsMigration.themeKey)
        try await first.sync()
        let audio = try XCTUnwrap(book.resolvedAudiobookURL)
        let asset = try CloudAsset.stream(from: audio)
        let cloudAudio = first.repo.drive.root.appendingPathComponent(CloudDrive.name(asset, for: book.id))
        let fingerprint = try CloudFingerprint(cloudAudio)
        try await second.sync()
        let copy = try XCTUnwrap(second.engine.context.book(withID: book.id))
        XCTAssertEqual(copy.title, "River")
        XCTAssertEqual(copy.author, "Lee")
        XCTAssertEqual(copy.coverImageData, book.coverImageData)
        XCTAssertEqual(copy.totalPages, 88)
        XCTAssertEqual(copy.totalDurationSeconds, 123)
        XCTAssertEqual(copy.progress?.savedAudioSeconds, 42)
        XCTAssertEqual(copy.progress?.audioPositionIsImported, true)
        XCTAssertEqual(copy.progress?.bookWordIndex, 58)
        XCTAssertEqual(copy.progress?.firstWordIndex, 23)
        XCTAssertEqual(copy.annotations.first?.sharedID, "from-import")
        XCTAssertEqual(copy.annotations.first?.quoteStart, 11)
        XCTAssertEqual(copy.annotations.first?.note, "Text")
        XCTAssertEqual(second.engine.defaults.double(forKey: ReaderSettingsMigration.sizeKey), 22)
        XCTAssertEqual(second.engine.defaults.string(forKey: ReaderSettingsMigration.themeKey), "dark")
        XCTAssertEqual(second.engine.defaults.string(forKey: "inkandecho.librarySort"), "title")
        XCTAssertNil(second.engine.defaults.object(forKey: "irrelevant"))
        let files = try CloudSnapshot(copy).sources
        XCTAssertEqual(files.count, 6)
        for (name, source) in try CloudSnapshot(book).sources {
            let target = try XCTUnwrap(files[name])
            XCTAssertNotEqual(target, source)
            XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: target))
        }
        copy.progress?.currentAudioSeconds = 77
        copy.progress?.positionUpdatedAt = .now
        try second.engine.context.save()
        try await second.sync()
        try await first.sync()
        XCTAssertEqual(book.progress?.savedAudioSeconds, 77)
        XCTAssertEqual(try CloudFingerprint(cloudAudio), fingerprint)
        XCTAssertEqual(try first.repo.drive.index(discovered: []).names.filter { $0.hasSuffix(".asset") }.count, 7)
    }

    func testConcurrentIndependentEditsAndDeletionsConverge() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        try await a.sync()
        try await b.sync()
        let copy = try XCTUnwrap(b.engine.context.book(withID: book.id))
        let note = try XCTUnwrap(book.annotations.first)
        note.editNote("New note")
        book.progress?.currentAudioSeconds = 76
        book.progress?.positionUpdatedAt = .now
        copy.progress?.firstWordIndex = 89
        copy.progress?.positionUpdatedAt = .now
        b.engine.context.insert(Annotation(book: copy, cfiStart: "x", cfiEnd: "x", kind: .bookmark))
        try a.engine.context.save()
        try b.engine.context.save()
        try await a.sync()
        try await b.sync()
        try await a.sync()
        XCTAssertEqual(book.progress?.firstWordIndex, 89)
        XCTAssertEqual(copy.progress?.currentAudioSeconds, 76)
        XCTAssertEqual(book.annotations.count, 2)
        XCTAssertEqual(copy.annotations.first(where: { $0.id == note.id })?.note, "New note")
        a.engine.context.delete(note)
        try a.engine.context.save()
        try await a.sync()
        try await b.sync()
        XCTAssertEqual(copy.annotations.count, 1)
        XCTAssertEqual(copy.annotations.first?.kind, .bookmark)
    }

    func testMissingDatabaseRestoresButExplicitDeletionWinsAndWaitsForReader() async throws {
        let a = try device(), b = try device()
        let initial = try seed(a)
        let id = initial.id
        try await a.sync()
        try await b.sync()
        a.engine.context.delete(initial)
        try a.engine.context.save()
        try await a.sync()
        let restored = try XCTUnwrap(a.engine.context.book(withID: id))
        a.engine.context.delete(restored)
        try a.engine.context.save()
        a.engine.removed(id, writer: a.repo.writer)
        try await a.sync()
        b.engine.readers[UUID()] = id
        let busy = try await b.engine.run(b.repo)
        XCTAssertTrue(busy.deferred)
        XCTAssertNotNil(b.engine.context.book(withID: id))
        b.engine.readers = [:]
        try await b.sync()
        XCTAssertNil(b.engine.context.book(withID: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: b.engine.books.appendingPathComponent(id.uuidString).path))
        try await b.sync()
        try await a.sync()
        XCTAssertNil(a.engine.context.book(withID: id))
        XCTAssertEqual(try b.repo.drive.index(discovered: []).names.filter { $0.contains(id.uuidString) }, [id.uuidString + ".gone"])
    }

    func testDamagedAndEvictedMediaNeverInstallPartialBooks() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        try await a.sync()
        let audio = try XCTUnwrap(book.resolvedAudiobookURL)
        let name = CloudDrive.name(try CloudAsset.stream(from: audio), for: book.id)
        let remote = a.repo.drive.root.appendingPathComponent(name)
        let placeholder = a.repo.drive.root.appendingPathComponent(".\(name).icloud")
        try FileManager.default.moveItem(at: remote, to: placeholder)
        let waiting = try await b.engine.run(b.repo)
        XCTAssertTrue(waiting.waiting)
        XCTAssertNil(b.engine.context.book(withID: book.id))
        try Data([4, 5, 6]).write(to: remote)
        let damaged = try await b.engine.run(b.repo)
        XCTAssertNotNil(damaged.error)
        XCTAssertNil(b.engine.context.book(withID: book.id))
        try FileManager.default.removeItem(at: remote)
        try FileManager.default.moveItem(at: placeholder, to: remote)
        try await b.sync()
        XCTAssertNotNil(b.engine.context.book(withID: book.id))
    }

    func testOptInIsBoundToTheLocalInstallationAndCurrentAccount() throws {
        let device = try device()
        let storage = root.appendingPathComponent("Consent")
        let defaults = device.engine.defaults
        func controller(_ account: String?, at directory: URL? = nil) -> ICloudSync {
            ICloudSync(defaults: defaults, storage: directory ?? storage, identity: { account as NSString? }, locate: { nil })
        }
        let sync = controller("first")
        XCTAssertFalse(sync.isEnabled)
        sync.setEnabled(true)
        XCTAssertTrue(sync.isEnabled)
        XCTAssertTrue(controller("first").isEnabled)
        XCTAssertFalse(controller("other").isEnabled)
        XCTAssertFalse(controller("first").isEnabled)
        controller("first").setEnabled(true)
        XCTAssertFalse(controller(nil).isEnabled)
        let unavailable = controller(nil)
        unavailable.setEnabled(true)
        XCTAssertFalse(unavailable.isEnabled)
        XCTAssertNotNil(unavailable.message)
        controller("first").setEnabled(true)
        XCTAssertFalse(controller("first", at: root.appendingPathComponent("New device")).isEnabled)
        sync.setEnabled(false)
        XCTAssertFalse(sync.isEnabled)
    }

    func testRevokeDuringTransferLeavesLocalAndCloudIntact() async throws {
        let a = try device()
        let book = try seed(a)
        try await a.sync()
        let drive = a.repo.drive
        let before = try drive.index(discovered: []).names
        let blocked = CloudDrive(root: drive.root, ubiquitous: false, authorized: { false })
        let denied = CloudRepository(drive: blocked, ledger: a.repo.ledger, writer: a.repo.writer)
        book.title = "Local edit"
        try a.engine.context.save()
        do {
            _ = try await a.engine.run(denied)
            XCTFail("Expected an account change")
        } catch CloudIssue.accountChanged {}
        let cancelled = Task { @MainActor in try await a.engine.run(a.repo) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try drive.index(discovered: []).names, before)
        XCTAssertEqual(book.title, "Local edit")
        XCTAssertNotNil(book.resolvedAudiobookURL)
        let b = try device()
        try await b.sync()
        XCTAssertEqual(b.engine.context.book(withID: book.id)?.title, "River")
    }

    func testOpenReaderCanUploadButDefersIncomingAndRetainsUnrelatedEdits() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        try await a.sync()
        try await b.sync()
        let copy = try XCTUnwrap(b.engine.context.book(withID: book.id))
        book.title = "New title"
        try a.engine.context.save()
        try await a.sync()
        let window = UUID()
        b.engine.readers[window] = book.id
        copy.annotations.first?.editNote("From reader")
        try b.engine.context.save()
        let report = try await b.engine.run(b.repo)
        XCTAssertTrue(report.deferred)
        XCTAssertEqual(copy.title, "River")
        try await a.sync()
        XCTAssertEqual(book.annotations.first?.note, "From reader")
        b.engine.readers[window] = nil
        try await b.sync()
        XCTAssertEqual(copy.title, "New title")
        XCTAssertEqual(copy.annotations.first?.note, "From reader")
        let before = try b.repo.drive.index(discovered: []).names
        let files = try before.map { try CloudFingerprint(b.repo.drive.root.appendingPathComponent($0)) }
        try await b.sync()
        try await a.sync()
        XCTAssertEqual(try b.repo.drive.index(discovered: []).names, before)
        XCTAssertEqual(try before.map { try CloudFingerprint(b.repo.drive.root.appendingPathComponent($0)) }, files)
    }

    func testSameTimeConflictOrderAndUnsafeMediaNames() throws {
        let time = Date()
        let left = CloudField("left", at: time)
        let right = CloudField("right", at: time)
        XCTAssertEqual(left.merged(right), right.merged(left))
        XCTAssertEqual(left.merged(left), left)
        XCTAssertEqual(CloudField("left", at: time.addingTimeInterval(10), previous: left), left)
        let file = CloudAsset(data: Data("abc".utf8))
        let invalid = CloudBook.Media(ebook: "epub", duration: 0, files: ["book.epub": file, "../store": file])
        XCTAssertFalse(invalid.isValid)
        XCTAssertFalse(CloudAsset(digest: "../outside", size: 12).isValid)
        XCTAssertEqual(CloudDrive.Index.name(".a.echo.icloud"), "a.echo")
    }

    func testReattachingAudioResetsPositionsAndRemovesObsoleteSidecars() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        try await a.sync()
        try await b.sync()
        let copy = try XCTUnwrap(b.engine.context.book(withID: book.id))
        let folder = try XCTUnwrap(book.resolvedEbookURL).deletingLastPathComponent()
        let new = folder.appendingPathComponent("audiobook.mp3")
        try Data([11, 12, 13]).write(to: new)
        try book.commitAudiobookAttachment(at: new, duration: 654, save: a.engine.context.save)
        for name in CloudBook.Media.sidecars + ["alignment.json", "audiobook.m4b"] {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        copy.progress?.currentAudioSeconds = 56
        copy.progress?.positionUpdatedAt = Date().addingTimeInterval(100)
        try b.engine.context.save()
        try await a.sync()
        try await b.sync()
        XCTAssertNil(copy.progress?.savedAudioSeconds)
        XCTAssertEqual(copy.progress?.firstWordIndex, 23)
        XCTAssertEqual(copy.totalDurationSeconds, 654)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.resolvedAudiobookURL)), Data([11, 12, 13]))
        XCTAssertNil(copy.alignmentMapURL)
        let local = try XCTUnwrap(copy.resolvedEbookURL).deletingLastPathComponent()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: local.path).sorted(), ["audiobook.mp3", "book.epub"])
    }

    func testFirstListeningAndReadingOnDifferentDevicesKeepBothPlaces() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        let old = try XCTUnwrap(book.progress)
        book.progress = nil
        a.engine.context.delete(old)
        try a.engine.context.save()
        try await a.sync()
        try await b.sync()
        let copy = try XCTUnwrap(b.engine.context.book(withID: book.id))
        let audio = ReadingProgress(book: book, currentAudioSeconds: 73, lastReadAt: Date().addingTimeInterval(-50))
        audio.audioPositionRecorded = true
        a.engine.context.insert(audio)
        book.progress = audio
        let text = ReadingProgress(book: copy, currentCFI: "chapter2", firstWordIndex: 36)
        b.engine.context.insert(text)
        copy.progress = text
        try a.engine.context.save()
        try b.engine.context.save()
        try await b.sync()
        try await a.sync()
        try await b.sync()
        XCTAssertEqual(copy.progress?.savedAudioSeconds, 73)
        XCTAssertEqual(book.progress?.firstWordIndex, 36)
        XCTAssertEqual(book.progress?.currentCFI, "chapter2")
    }

    func testAlignmentAndFileOperationsHoldIncomingWork() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        try await a.sync()
        try await b.sync()
        let copy = try XCTUnwrap(b.engine.context.book(withID: book.id))
        let before = try CloudFingerprint(XCTUnwrap(copy.resolvedAudiobookURL))
        XCTAssertTrue(b.engine.alignment.beginBookFileOperation(for: book.id))
        try Data("newmap".utf8).write(to: XCTUnwrap(book.resolvedAlignmentMapURL), options: .atomic)
        try await a.sync()
        let report = try await b.engine.run(b.repo)
        XCTAssertTrue(report.deferred)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.resolvedAlignmentMapURL)), Data("alignment.json".utf8))
        b.engine.alignment.endBookFileOperation(for: book.id)
        try await b.sync()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.resolvedAlignmentMapURL)), Data("newmap".utf8))
        XCTAssertEqual(try CloudFingerprint(XCTUnwrap(copy.resolvedAudiobookURL)), before)
    }

    func testEditingSettingsDuringDeferredRestorePreservesTheLaterEdit() async throws {
        let a = try device(), b = try device()
        let theme = ReaderSettingsMigration.themeKey
        let size = ReaderSettingsMigration.sizeKey
        a.engine.defaults.set("dark", forKey: theme)
        a.engine.defaults.set(24.0, forKey: size)
        try await a.sync()
        b.engine.defaults.set("paper", forKey: theme)
        let window = UUID()
        b.engine.readers[window] = UUID()
        let waiting = try await b.engine.run(b.repo)
        XCTAssertTrue(waiting.deferred)
        XCTAssertEqual(b.engine.defaults.string(forKey: theme), "paper")
        b.engine.defaults.set("sepia", forKey: theme)
        b.engine.readers[window] = nil
        try await b.sync()
        try await a.sync()
        XCTAssertEqual(a.engine.defaults.string(forKey: theme), "sepia")
        XCTAssertEqual(b.engine.defaults.double(forKey: size), 24)
    }

    func testSignOutWhileEnabledPreventsAutomaticResume() throws {
        let device = try device()
        let account = Identity()
        let controller = ICloudSync(defaults: device.engine.defaults, storage: root.appendingPathComponent("Consent"),
                                    identity: { account.current }, locate: { nil })
        controller.setEnabled(true)
        XCTAssertTrue(controller.isEnabled)
        account.replace(nil)
        controller.syncNow()
        XCTAssertFalse(controller.isEnabled)
        account.replace("other")
        controller.syncNow()
        XCTAssertFalse(controller.isEnabled)
        controller.setEnabled(true)
        XCTAssertTrue(controller.isEnabled)
        account.replace("third")
        controller.syncNow()
        XCTAssertFalse(controller.isEnabled)
    }

    private final class Identity: @unchecked Sendable {
        private let lock = NSLock()
        private var account: String? = "first"
        var current: NSObject? { lock.withLock { account as NSString? } }
        func replace(_ value: String?) { lock.withLock { account = value } }
    }

    func testSwitchOffDuringContainerLookupDoesNotStartBackup() async throws {
        let device = try device()
        let book = try seed(device)
        let entered = expectation(description: "Container lookup began")
        let release = DispatchSemaphore(value: 0)
        let container = root.appendingPathComponent("TestContainer")
        let controller = ICloudSync(
            defaults: device.engine.defaults, storage: root.appendingPathComponent("Consent"),
            identity: { "first" as NSString }, locate: {
                entered.fulfill()
                _ = release.wait(timeout: .now() + 5)
                return container
            }
        )
        controller.connect(context: device.engine.context, alignment: device.engine.alignment, audio: device.engine.audio)
        controller.setEnabled(true)
        await fulfillment(of: [entered], timeout: 3)
        controller.setEnabled(false)
        release.signal()
        for _ in 0..<100 where controller.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(controller.isEnabled)
        XCTAssertFalse(controller.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: container.path))
        XCTAssertNotNil(book.resolvedAudiobookURL)
        XCTAssertNotNil(device.engine.context.book(withID: book.id))
    }

    func testDataIdentitySurvivesRelaunchAndReusesWriter() throws {
        let defaults = try device().engine.defaults
        let storage = root.appendingPathComponent("Consent")
        let grant = storage.appendingPathComponent("account.json")
        func launch(_ byte: UInt8) -> ICloudSync {
            ICloudSync(defaults: defaults, storage: storage, identity: {
                NSData(data: Data(repeating: byte, count: 20))
            }, locate: { nil })
        }
        launch(0x41).setEnabled(true)
        let initial = try Data(contentsOf: grant)
        let relaunched = launch(0x41)
        XCTAssertTrue(relaunched.isEnabled)
        relaunched.setEnabled(false)
        relaunched.setEnabled(true)
        XCTAssertTrue(relaunched.isEnabled)
        XCTAssertEqual(try Data(contentsOf: grant), initial)
        let switched = launch(0x42)
        XCTAssertFalse(switched.isEnabled)
        switched.setEnabled(true)
        XCTAssertNotEqual(try Data(contentsOf: grant), initial)
    }

    func testStringClusterIdentitySurvivesRelaunch() throws {
        let defaults = try device().engine.defaults
        let storage = root.appendingPathComponent("Consent")
        func launch() -> ICloudSync {
            ICloudSync(defaults: defaults, storage: storage, identity: {
                NSString(string: String(repeating: "apple", count: 20))
            }, locate: { nil })
        }
        launch().setEnabled(true)
        XCTAssertTrue(launch().isEnabled)
    }

    func testSharedUUIDBootstrapsPreferRicherCopyInEitherOrderThenRespectEdits() async throws {
        for richFirst in [true, false] {
            let a = try device(), b = try device()
            let rich = try seed(a)
            let directory = b.engine.books.appendingPathComponent(rich.id.uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let ebook = directory.appendingPathComponent("book.epub")
            try Data("book.epub".utf8).write(to: ebook)
            let sparse = Book(id: rich.id, title: "River", author: "", ebookFileURL: ebook, addedAt: rich.addedAt)
            b.engine.context.insert(sparse)
            try b.engine.context.save()
            let left = try CloudSnapshot(rich).observe(previous: nil, now: .now).record
            let right = try CloudSnapshot(sparse).observe(previous: nil, now: .now).record
            XCTAssertEqual(left.merged(right), right.merged(left))
            let order = richFirst ? [a, b, a] : [b, a, b]
            for device in order { try await device.sync() }
            XCTAssertEqual(sparse.coverImageData, Data([1, 2, 3]))
            XCTAssertEqual(sparse.author, "Lee")
            XCTAssertNotNil(sparse.resolvedAlignmentMapURL)
            XCTAssertNotNil(sparse.resolvedAudiobookURL)
            XCTAssertNotNil(rich.resolvedAudiobookURL)
            sparse.title = "Updated"
            sparse.coverImageData = nil
            sparse.alignmentMapURL = nil
            try b.engine.context.save()
            try await b.sync()
            // A third, stale copy has no ledger and still has the cover and map.
            try FileManager.default.removeItem(at: a.repo.ledger.appendingPathComponent(rich.id.uuidString))
            try await a.sync()
            XCTAssertEqual(rich.title, "Updated")
            XCTAssertNil(rich.coverImageData)
            XCTAssertNil(rich.resolvedAlignmentMapURL)
        }
    }

    func testConflictFoldAcceptsOnlyVersionsUnderstoodByThisBuild() throws {
        struct Value: Codable { var n: Int }
        let drive = try device().repo.drive
        let files = try [#"{"n":1}"#, "bad", #"{"n":2}"#, #"{"n":3,"future":true}"#].map { raw in
            let url = root.appendingPathComponent(UUID().uuidString)
            try Data(raw.utf8).write(to: url)
            return url
        }
        func fold(_ conflicts: [URL]) throws -> (Value, [Int]) {
            try drive.fold(files[0], conflicts: conflicts, decode: {
                try JSONDecoder().decode(Value.self, from: Data(contentsOf: $0))
            }, merge: { Value(n: $0.n + $1.n) })
        }
        XCTAssertEqual(try fold([]).1, [])
        let (result, used) = try fold(Array(files.dropFirst()))
        XCTAssertEqual(used, [1])
        XCTAssertEqual(result.n, 3)
    }

    func testDownloadsAreAllRequestedAndMissingDeletesAreIdempotent() throws {
        let drive = CloudDrive(root: root, ubiquitous: true, authorized: { true })
        var requested: [String] = []
        XCTAssertThrowsError(try drive.request(["first", "last"], start: {
            requested.append($0.lastPathComponent)
            if requested.count == 1 { throw CocoaError(.fileReadNoPermission) }
        })) { XCTAssertEqual(($0 as? CocoaError)?.code, .fileReadNoPermission) }
        XCTAssertEqual(requested, ["first", "last"])
        let local = CloudDrive(root: root, ubiquitous: false, authorized: { true })
        try Data().write(to: root.appendingPathComponent(".retired.asset.icloud"))
        try local.remove("retired.asset")
    }

    func testEvictedCoverDoesNotStageAnotherCopy() async throws {
        let a = try device()
        let book = try seed(a)
        try await a.sync()
        let name = CloudDrive.name(CloudAsset(data: try XCTUnwrap(book.coverImageData)), for: book.id)
        let cloud = a.repo.drive.root
        try FileManager.default.moveItem(at: cloud.appendingPathComponent(name),
                                         to: cloud.appendingPathComponent(".\(name).icloud"))
        let sentinel = a.repo.ledger.appendingPathComponent("cover.tmp")
        try Data([5]).write(to: sentinel)
        try await a.sync()
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([5]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloud.appendingPathComponent(name).path))
    }

    func testBackgroundBlocksRestartUntilForegroundAndCancelsCoordination() async throws {
        let device = try device()
        let entered = expectation(description: "Foreground request")
        let sync = ICloudSync(defaults: device.engine.defaults, storage: root.appendingPathComponent("Consent"),
                              identity: { "account" as NSString }, locate: { entered.fulfill(); return nil })
        sync.setBackgrounded(true)
        sync.connect(context: device.engine.context, alignment: device.engine.alignment, audio: device.engine.audio)
        sync.setEnabled(true)
        sync.syncNow()
        XCTAssertFalse(sync.isRunning)
        sync.setBackgrounded(false)
        await fulfillment(of: [entered], timeout: 3)
        sync.setEnabled(false)
        let access = CloudCoordination()
        access.cancel()
        XCTAssertThrowsError(try access.begin(NSFileCoordinator())) { XCTAssertTrue($0 is CancellationError) }
    }

    func testPreferenceResetsPropagateAndNeverRemoveUnrelatedDefaults() async throws {
        let a = try device(), b = try device()
        let size = ReaderSettingsMigration.sizeKey
        let sort = "inkandecho.librarySort"
        a.engine.defaults.set(23.0, forKey: size)
        a.engine.defaults.set("title", forKey: sort)
        try await a.sync()
        try await b.sync()
        a.engine.defaults.removeObject(forKey: size)
        a.engine.defaults.removeObject(forKey: sort)
        try await a.sync()
        try await b.sync()
        try await a.sync()
        XCTAssertNil(b.engine.defaults.object(forKey: size))
        XCTAssertNil(b.engine.defaults.object(forKey: sort))
        XCTAssertNil(a.engine.defaults.object(forKey: size))
        b.engine.defaults.set(true, forKey: "inkandecho.iCloud.enabled")
        LibraryBackupSettings.resetSynced([], apple: ["inkandecho.iCloud.enabled"], in: b.engine.defaults)
        XCTAssertTrue(b.engine.defaults.bool(forKey: "inkandecho.iCloud.enabled"))
    }

    func testUnsupportedPreferenceDoesNotWriteBackOrReapplyEveryPass() async throws {
        let a = try device(), b = try device()
        let key = "inkandecho.librarySort"
        b.engine.defaults.set("title", forKey: key)
        _ = try a.repo.list([])
        let future = CloudSettings(values: ["future": .init(.string("unknown"), at: .now)],
                                   apple: [key: .init(.string("futureSort"), at: .now)])
        try a.repo.drive.publish(future, as: "settings_\(a.repo.writer.uuidString).echo")
        try await b.sync()
        XCTAssertEqual(b.engine.defaults.string(forKey: key), "title")
        let ledger = b.repo.ledger.appendingPathComponent("preferences")
        let before = try CloudFingerprint(ledger)
        try await b.sync()
        XCTAssertEqual(try CloudFingerprint(ledger), before)
        XCTAssertEqual(try b.repo.drive.index(discovered: []).names.count, 1)
    }

    func testInterruptedSettingsApplyDoesNotRestampAnOldCloudValue() async throws {
        let a = try device(), b = try device()
        let size = ReaderSettingsMigration.sizeKey
        a.engine.defaults.set(24.0, forKey: size)
        try await a.sync()
        let names = try b.repo.list([]).settings
        let empty = LibraryBackupSettingsFile()
        let (local, first, _) = try b.repo.settings(empty, names: names)
        try b.repo.save(CloudPreferences(local, observed: empty, pending: first), "preferences")
        b.engine.defaults.set(24.0, forKey: size)
        a.engine.defaults.set(27.0, forKey: size)
        try await a.sync()
        try await b.sync()
        XCTAssertEqual(b.engine.defaults.double(forKey: size), 27)
    }

    func testDisabledLaunchRecoversOriginalsAfterInterruptedInstall() throws {
        let device = try device()
        let book = try seed(device)
        let directory = try XCTUnwrap(book.resolvedEbookURL).deletingLastPathComponent()
        let storage = device.engine.books.deletingLastPathComponent().appendingPathComponent("Drive")
        let ledger = storage.appendingPathComponent(device.repo.writer.uuidString)
        let stage = CloudJournal.stage(in: ledger)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        try Data([99]).write(to: stage.appendingPathComponent("book.epub"))
        let journal = CloudJournal(id: book.id, retire: ["book.epub", "alignment.json"], replacements: ["book.epub"])
        try journal.install(in: directory, stage: stage)
        XCTAssertNil(book.resolvedAlignmentMapURL)
        let controller = ICloudSync(defaults: device.engine.defaults, storage: storage, identity: { nil }, locate: { nil })
        XCTAssertFalse(controller.isEnabled)
        controller.connect(context: device.engine.context, alignment: device.engine.alignment, audio: device.engine.audio)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(book.resolvedEbookURL)), Data("book.epub".utf8))
        XCTAssertNotNil(book.resolvedAlignmentMapURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.path))
    }

    func testJournalRecognizesCommittedSwiftDataBeforeNewerCloudEdit() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        try await a.sync()
        try await b.sync()
        let copy = try XCTUnwrap(b.engine.context.book(withID: book.id))
        book.title = "First cloud title"
        try a.engine.context.save()
        try await a.sync()
        let listing = try b.repo.list([])
        let change = try b.repo.prepare(book.id, snapshot: CloudSnapshot(copy),
                                        names: listing.groups[book.id] ?? [], deferInstall: false)
        let install = try XCTUnwrap(change.install)
        let journal = CloudJournal(id: book.id, retire: [], replacements: [])
        try journal.install(in: b.engine.books.appendingPathComponent(book.id.uuidString), stage: install.stage)
        copy.title = "First cloud title"
        try journal.prepare(CloudObservation(record: install.record, stats: CloudSnapshot(copy).fingerprints()),
                            stage: install.stage)
        try b.engine.context.save()
        // Simulate a process kill just after the save, before journal.finish.
        book.title = "Later cloud title"
        try a.engine.context.save()
        try await a.sync()
        try await b.sync()
        XCTAssertEqual(copy.title, "Later cloud title")
        XCTAssertFalse(FileManager.default.fileExists(atPath: install.stage.path))
    }

    func testRollbackAttemptsEveryOriginalAndRetainsFailuresForRetry() throws {
        let device = try device()
        let book = try seed(device)
        let directory = try XCTUnwrap(book.resolvedEbookURL).deletingLastPathComponent()
        let stage = CloudJournal.stage(in: device.repo.ledger)
        let journal = CloudJournal(id: book.id, retire: ["alignment.json", "book.epub"], replacements: [])
        try journal.install(in: directory, stage: stage)
        let collision = directory.appendingPathComponent("alignment.json")
        try Data([0]).write(to: collision)
        XCTAssertThrowsError(try journal.rollback(in: directory, stage: stage))
        XCTAssertNotNil(book.resolvedEbookURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stage.appendingPathComponent("previous/alignment.json").path))
        try FileManager.default.removeItem(at: collision)
        try CloudJournal.recover(ledger: device.repo.ledger, books: device.engine.books, context: device.engine.context)
        XCTAssertEqual(try Data(contentsOf: collision), Data("alignment.json".utf8))
        XCTAssertNotNil(book.resolvedEbookURL)
    }

    func testReplacementRetiresOnlyTheBooksOwnLegacyFile() async throws {
        let a = try device(), b = try device()
        let book = try seed(a)
        try await a.sync()
        try await b.sync()
        let copy = try XCTUnwrap(b.engine.context.book(withID: book.id))
        let previous = try XCTUnwrap(copy.resolvedAudiobookURL)
        let legacy = previous.deletingLastPathComponent().appendingPathComponent("Narration 01.m4b")
        try FileManager.default.moveItem(at: previous, to: legacy)
        copy.audiobookFileURL = legacy
        try b.engine.context.save()
        try Data([7, 8, 9]).write(to: XCTUnwrap(book.resolvedAudiobookURL), options: .atomic)
        try await a.sync()
        try await b.sync()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(copy.resolvedAudiobookURL)), Data([7, 8, 9]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testExplicitRemovalCleansUpOrphanAfterRowIsGone() async throws {
        let a = try device(), b = try device()
        let id = UUID()
        _ = try a.repo.list([])
        try a.repo.drive.publish(id, as: id.uuidString + ".gone")
        let orphan = b.engine.books.appendingPathComponent(id.uuidString)
        try FileManager.default.createDirectory(at: orphan, withIntermediateDirectories: true)
        try Data([1]).write(to: orphan.appendingPathComponent("book.epub"))
        try await b.sync()
        XCTAssertFalse(FileManager.default.fileExists(atPath: orphan.path))
    }

    func testNewSidecarDuringHashingRetriesWholeObservation() throws {
        let a = try device()
        let book = try seed(a)
        let sidecar = try XCTUnwrap(book.resolvedAudiobookURL).deletingLastPathComponent().appendingPathComponent("chapters.json")
        try FileManager.default.removeItem(at: sidecar)
        let snapshot = try CloudSnapshot(book)
        XCTAssertThrowsError(try snapshot.observe(previous: nil, now: .now) { source in
            try Data([4]).write(to: sidecar)
            return try CloudAsset.stream(from: source)
        }) { XCTAssertEqual($0 as? CloudIssue, .changed) }
        let next = try snapshot.observe(previous: nil, now: .now)
        XCTAssertEqual(next.record.media.value.files["chapters.json"], CloudAsset(data: Data([4])))
    }

    func testCloudReadsAndDownloadsRejectSymlinks() throws {
        let drive = try device().repo.drive
        _ = try drive.index(discovered: [])
        let id = UUID()
        let bytes = try JSONEncoder().encode(id)
        let external = root.appendingPathComponent("outside")
        try bytes.write(to: external)
        let asset = CloudAsset(data: bytes)
        let name = CloudDrive.name(asset, for: id)
        try FileManager.default.createSymbolicLink(at: drive.root.appendingPathComponent(name),
                                                   withDestinationURL: external)
        XCTAssertThrowsError(try drive.download(asset, for: id, to: root.appendingPathComponent("copy")))
        XCTAssertThrowsError(try drive.read(name, merge: { (a: UUID, _) in a }, validate: { $0 == id }))
    }

    func testRetrySurfacesPersistentErrorsWithoutSkippingOtherDownloads() throws {
        let drive = CloudDrive(root: root, ubiquitous: true, authorized: { true })
        var attempted: [String] = []
        var reads = 0
        let failure = CocoaError(.fileReadNoPermission)
        for persists in [false, true] {
            attempted = []
            reads = 0
            XCTAssertThrowsError(try drive.request(["a", "b"], state: { url in
                if url.lastPathComponent == "a" {
                    reads += 1
                    return .init(pending: true, error: persists || reads == 1 ? failure : nil)
                }
                return .init(pending: true, error: nil)
            }, start: { attempted.append($0.lastPathComponent) })) { error in
                if persists { XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission) }
                else { XCTAssertEqual(error as? CloudIssue, .pending) }
            }
            XCTAssertEqual(attempted, ["a", "b"])
            XCTAssertEqual(reads, 2)
        }
    }

    func testMaterializationReadsOnlyOutstandingNonlocalConflicts() throws {
        struct Version: CloudVersion {
            let url: URL
            var hasLocalContents = false
            var isConflict = true
            var isResolved = false
        }
        let drive = CloudDrive(root: root, ubiquitous: true, authorized: { true })
        let missing = root.appendingPathComponent("not-a-download")
        let conflict = root.appendingPathComponent("version")
        try Data([7]).write(to: conflict)
        try drive.materialize([Version(url: missing, isConflict: false),
                               Version(url: missing, isResolved: true),
                               Version(url: missing, hasLocalContents: true),
                               Version(url: conflict)])
        XCTAssertThrowsError(try drive.materialize([Version(url: missing)])) {
            XCTAssertEqual($0 as? CloudIssue, .pending)
        }
        try Data([8]).write(to: missing)
        try drive.materialize([Version(url: missing)])
    }

    func testConflictWithEvictedPrimaryIsReportedWithoutDownloading() throws {
        let drive = CloudDrive(root: root, ubiquitous: true, authorized: { true })
        let asset = CloudAsset(data: Data([1]))
        let url = root.appendingPathComponent("evicted.asset")
        for status in [URLUbiquitousItemDownloadingStatus.notDownloaded, .downloaded, nil] {
            let issue = try XCTUnwrap(drive.resolveConflict(asset, at: url, status: status))
            XCTAssertEqual(issue, .assetConflict)
            var report = ICloudEngine.Report()
            try report.record(issue)
            XCTAssertEqual(report.error, issue.localizedDescription)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        }
    }

    func testInterruptedAppearancePinIsNotANewThemeEdit() async throws {
        let a = try device(), untouched = try device(), edited = try device()
        a.engine.defaults.set("dark", forKey: AppAppearancePreference.storageKey)
        try await a.sync()
        for b in [untouched, edited] {
            let defaults = b.engine.defaults
            let initial = LibraryBackupSettingsFile()
            let (local, incoming, _) = try b.repo.settings(initial, names: b.repo.list([]).settings)
            let file = incoming.changes(from: local).file
            let pin = LibraryBackupSettings.themePin(for: file, in: defaults)
            XCTAssertEqual(pin, "paper")
            try b.repo.save(CloudPreferences(local, observed: initial, pending: incoming, themePin: pin), "preferences")
            LibraryBackupSettings.apply(file, to: defaults, canApplyCustomColors: { _ in false })
            XCTAssertEqual(defaults.string(forKey: ReaderSettingsMigration.themeKey), "paper")
        }
        a.engine.defaults.set("sepia", forKey: ReaderSettingsMigration.themeKey)
        try await a.sync()
        edited.engine.defaults.set("sage", forKey: ReaderSettingsMigration.themeKey)
        try await untouched.sync()
        try await edited.sync()
        XCTAssertEqual(untouched.engine.defaults.string(forKey: ReaderSettingsMigration.themeKey), "sepia")
        XCTAssertEqual(edited.engine.defaults.string(forKey: ReaderSettingsMigration.themeKey), "sage")
    }

    func testInterruptedResetRecognizesLaunchMigrationWithoutRestamping() async throws {
        let a = try device(), b = try device()
        let defaults = b.engine.defaults
        let theme = ReaderSettingsMigration.themeKey, size = ReaderSettingsMigration.sizeKey
        a.engine.defaults.set("black", forKey: theme)
        a.engine.defaults.set(24.0, forKey: size)
        try await a.sync()
        try await b.sync()
        a.engine.defaults.removeObject(forKey: theme)
        a.engine.defaults.removeObject(forKey: size)
        try await a.sync()
        let initial = LibraryBackupSettings.export(from: defaults, canApplyCustomColors: { _ in false })
        let (local, incoming, _) = try b.repo.settings(initial, names: b.repo.list([]).settings)
        try b.repo.save(CloudPreferences(local, observed: initial, pending: incoming), "preferences")
        LibraryBackupSettings.resetSynced(["reader.theme", "reader.size"], apple: [], in: defaults)
        defaults.set(3, forKey: ReaderSettingsMigration.legacySizeStepKey)
        b.engine.launchSettings = ReaderPreferences.migrate(in: defaults)
        XCTAssertEqual(b.engine.launchSettings, ["reader.theme": .string("system"), "reader.size": .number(17)])
        a.engine.defaults.set("sepia", forKey: theme)
        a.engine.defaults.set(29.0, forKey: size)
        try await a.sync()
        try await b.sync()
        XCTAssertEqual(defaults.string(forKey: theme), "sepia")
        XCTAssertEqual(defaults.double(forKey: size), 29)
    }

    func testPauseAndReaderExitShortenCheckpointTimerWithoutPostponingIt() async throws {
        let device = try device()
        let sync = ICloudSync(defaults: device.engine.defaults, storage: root.appendingPathComponent("Consent"),
                              identity: { "account" as NSString }, locate: { nil })
        sync.setEnabled(true)
        defer { sync.setEnabled(false) }
        sync.changed(playing: true)
        let long = try XCTUnwrap(sync.scheduledFor)
        XCTAssertGreaterThan(long, .now + .seconds(25))
        sync.changed(playing: true)
        XCTAssertEqual(sync.scheduledFor, long)
        sync.reading(nil, window: UUID())
        let short = try XCTUnwrap(sync.scheduledFor)
        XCTAssertLessThanOrEqual(short, .now + .seconds(4))
        sync.reading(nil, window: UUID())
        sync.changed(playing: true)
        XCTAssertEqual(sync.scheduledFor, short)

        sync.connect(context: device.engine.context, alignment: device.engine.alignment, audio: device.engine.audio)
        for _ in 0..<100 where sync.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(sync.isRunning)
        sync.changed(playing: true)
        XCTAssertGreaterThan(try XCTUnwrap(sync.scheduledFor), .now + .seconds(25))
        device.engine.audio.engine.onPlayingChanged?(false)
        XCTAssertLessThanOrEqual(try XCTUnwrap(sync.scheduledFor), .now + .seconds(4))
    }

    func testQueuedBackgroundFlushRequiresAssertionExpiresSynchronouslyAndRetriesOnResume() async throws {
        let device = try device()
        var expirations: [ICloudSync.BackgroundTask.Expiration] = []
        var ended: [Int] = []
        var granted = true
        let task = ICloudSync.BackgroundTask(begin: { expire in
            expirations.append(expire)
            return granted ? .init(rawValue: expirations.count) : .invalid
        }, end: { ended.append($0.rawValue) })
        let sync = ICloudSync(defaults: device.engine.defaults, storage: root.appendingPathComponent("Consent"),
                              backgroundTask: task, identity: { "account" as NSString }, locate: { nil })
        sync.connect(context: device.engine.context, alignment: device.engine.alignment, audio: device.engine.audio)
        sync.setEnabled(true)
        defer { sync.setEnabled(false) }
        for _ in 0..<100 where sync.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(ended, [1])
        sync.changed(playing: true)
        sync.setBackgrounded(true)
        XCTAssertTrue(sync.isRunning)
        XCTAssertNil(sync.scheduledFor)
        XCTAssertEqual(expirations.count, 2)
        expirations.first?() // A late expiration must not cancel the new pass.
        XCTAssertEqual(ended, [1])
        expirations.last?()
        XCTAssertEqual(ended, [1, 2])
        for _ in 0..<100 where sync.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        sync.setBackgrounded(true)
        sync.changed(playing: false)
        sync.syncNow()
        XCTAssertFalse(sync.isRunning)
        XCTAssertNil(sync.scheduledFor)
        XCTAssertEqual(expirations.count, 2)
        XCTAssertEqual(ended, [1, 2])
        sync.setBackgrounded(false)
        XCTAssertTrue(sync.isRunning)
        for _ in 0..<100 where sync.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(ended, [1, 2, 3])
        granted = false
        sync.changed(playing: false)
        sync.setBackgrounded(true)
        XCTAssertEqual(expirations.count, 4)
        XCTAssertFalse(sync.isRunning)
        XCTAssertNil(sync.scheduledFor)
        sync.setBackgrounded(false)
        XCTAssertTrue(sync.isRunning)
    }

    func testBackgroundFlushRunsOnceAndEndsItsAssertionOnCompletion() async throws {
        let device = try device()
        let lookups = expectation(description: "Initial lookup and one background lookup")
        lookups.expectedFulfillmentCount = 2
        lookups.assertForOverFulfill = true
        var ended = 0
        let task = ICloudSync.BackgroundTask(begin: { _ in .init(rawValue: 7) }, end: { _ in ended += 1 })
        let sync = ICloudSync(defaults: device.engine.defaults, storage: root.appendingPathComponent("Consent"),
                              backgroundTask: task, identity: { "account" as NSString },
                              locate: { lookups.fulfill(); return nil })
        sync.connect(context: device.engine.context, alignment: device.engine.alignment, audio: device.engine.audio)
        sync.setEnabled(true)
        defer { sync.setEnabled(false) }
        for _ in 0..<100 where sync.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        sync.changed(playing: false)
        sync.setBackgrounded(true)
        await fulfillment(of: [lookups], timeout: 3)
        for _ in 0..<100 where sync.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        sync.setBackgrounded(true)
        XCTAssertEqual(ended, 2)
        XCTAssertNil(sync.scheduledFor)
        XCTAssertFalse(sync.isRunning)
    }
}
