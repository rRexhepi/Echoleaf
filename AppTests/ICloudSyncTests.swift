import XCTest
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
}
