import Foundation
import SwiftData
import XCTest
import InkAndEchoCore
@testable import InkAndEcho

/// The app half of a library backup: SwiftData, the import and attach
/// hooks and the restore, against two separate libraries.
@MainActor
final class LibraryBackupAppTests: XCTestCase {
    private let alignment = AlignmentCoordinator(store: nil)
    private var directory: URL!
    private var containers: [ModelContainer] = []
    private var suites: [String] = []
    private var pending: PendingBackupStore!
    private var savedStore: PendingBackupStore!
    private var savedNotify: ((String) -> Void)?
    private var notices: [String] = []
    private var importedBooks: [(Book, ModelContext)] = []

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("backup-app-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        pending = PendingBackupStore(root: directory.appendingPathComponent("PendingBackup"))
        savedStore = LibraryBackupPending.store
        savedNotify = LibraryBackupPending.notify
        LibraryBackupPending.store = pending
        LibraryBackupPending.notify = { [weak self] title in self?.notices.append(title) }
    }

    override func tearDown() async throws {
        for (book, context) in importedBooks where book.modelContext != nil {
            try? ImportService(modelContext: context).deleteBook(book)
        }
        LibraryBackupPending.store = savedStore
        LibraryBackupPending.notify = savedNotify
        for name in suites { UserDefaults().removePersistentDomain(forName: name) }
        containers = []
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - Helpers

    private func library() throws -> ModelContext {
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let store = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("\(UUID().uuidString).store"))
        let container = try ModelContainer(for: schema, configurations: [store])
        containers.append(container)
        return container.mainContext
    }

    private func defaults() -> UserDefaults {
        let name = "backup-app-\(UUID().uuidString)"
        suites.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func service(_ context: ModelContext, defaults: UserDefaults? = nil) -> LibraryBackupService {
        LibraryBackupService(modelContext: context, alignment: alignment, defaults: defaults ?? self.defaults(), pending: pending)
    }

    private func demo(_ name: String, _ ext: String) throws -> URL {
        try XCTUnwrap(Bundle.main.url(forResource: name, withExtension: ext))
    }

    private func fixture(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: nil, subdirectory: "library-backup"))
    }

    /// The demo book in its own folder, with or without its audio and map.
    private func demoBook(in context: ModelContext, name: String, audio: Bool = true, aligned: Bool = false,
                          audioContents: Data? = nil) throws -> Book {
        let folder = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ebook = folder.appendingPathComponent("book.epub")
        try FileManager.default.copyItem(at: demo("demo-book", "epub"), to: ebook)
        var audioURL: URL?
        if audio {
            let url = folder.appendingPathComponent("audiobook.m4b")
            if let audioContents { try audioContents.write(to: url) } else { try FileManager.default.copyItem(at: demo("demo-book", "m4b"), to: url) }
            audioURL = url
        }
        let book = Book(title: "The Selfish Giant", author: "Oscar Wilde", ebookFileURL: ebook, audiobookFileURL: audioURL,
                        totalDurationSeconds: audio ? 60 : 0)
        context.insert(book)
        if aligned {
            let map = folder.appendingPathComponent("alignment.json")
            try FileManager.default.copyItem(at: demo("demo-alignment", "json"), to: map)
            book.alignmentMapURL = map
        }
        try context.save()
        return book
    }

    private func segments(of book: Book) async throws -> [TextSegment] {
        let url = try XCTUnwrap(book.resolvedEbookURL)
        return try await XCTUnwrap(EBookImporterRegistry.importer(for: url)).importBook(from: url).segments
    }

    /// A note, a highlight and a place a few words into a chapter.
    private func annotate(_ book: Book, in context: ModelContext, word: Int) async throws -> (segmentID: String, bookWord: Int) {
        let segments = try await segments(of: book)
        let counts = segments.map { tokenizeWords($0.text).count }
        let chapter = try XCTUnwrap(counts.firstIndex { $0 >= 20 })
        let bookWord = counts.prefix(chapter).reduce(0, +) + word
        let segmentID = segments[chapter].id
        let progress = ReadingProgress(book: book)
        progress.recordReadingPosition(
            segmentID: segmentID, page: 0, word: word, visibleBookWord: bookWord, wordCount: counts.reduce(0, +),
            opening: false, at: Date(timeIntervalSince1970: 1_800_000_000)
        )
        context.insert(progress)
        book.progress = progress
        let locator = Annotation.locator(segmentID: segmentID, paragraphIndex: 0)
        let note = Annotation(cfiStart: locator, cfiEnd: locator, kind: .note, note: "first")
        note.editNote("edited", at: Date(timeIntervalSince1970: 1_800_000_500))
        let mark = Annotation(cfiStart: locator, cfiEnd: locator, kind: .bookmark)
        for row in [note, mark] {
            context.insert(row)
            book.annotations.append(row)
        }
        try context.save()
        return (segmentID, bookWord)
    }

    private func backUp(_ context: ModelContext, defaults: UserDefaults, includeFiles: Bool = false) async throws -> URL {
        let result = try await service(context, defaults: defaults).makeBackup(includeFiles: includeFiles) { _ in }
        let kept = directory.appendingPathComponent(UUID().uuidString + ".echoleaf-backup")
        try FileManager.default.copyItem(at: result.stagedURL, to: kept)
        LibraryBackupService.discard(result)
        return kept
    }

    // MARK: - Tests

    func testCustomThemeReadsTheFixturesBookmarkAndIgnoresLaterSections() throws {
        let expected = try JSONSerialization.jsonObject(with: Data(contentsOf: fixture("expected.json"))) as? [String: Any]
        let dataOnly = try XCTUnwrap(expected?["data-only.echoleaf-backup"] as? [String: Any])
        let string = try XCTUnwrap(dataOnly["customColorsString"] as? String)
        let want = try XCTUnwrap(dataOnly["customColorsParsesAs"] as? [String: String])
        let theme = try XCTUnwrap(ReaderCustomTheme(hex: string))
        XCTAssertEqual(String(format: "%06X", theme.page), want["page"])
        XCTAssertEqual(String(format: "%06X", theme.text), want["text"])
        XCTAssertEqual(theme.accent.map { String(format: "%06X", $0) }, want["accent"])
        XCTAssertEqual(theme.bookmarkTip.rawValue, want["bookmarkTip"])
        XCTAssertNil(theme.bookmarkColor, "accent means the bookmark matches the accent")
        XCTAssertEqual(want["bookmarkColor"], "accent")
        XCTAssertEqual(theme.bookmarkFinish.rawValue, want["bookmarkFinish"])
        XCTAssertTrue(LibraryBackupService.canApplyCustomColors(string))
    }

    func testRoundTripBetweenTwoLibrariesKeepsNotesPlaceSyncAndSettings() async throws {
        let first = try library()
        let firstDefaults = defaults()
        firstDefaults.set("atkinson", forKey: "inkandecho.reader.font")
        firstDefaults.set("plum", forKey: "inkandecho.defaultHighlightColor")
        firstDefaults.set("F4EFE6:1F1A14:B05A2A/leaf/accent/gilt/futurefield", forKey: "inkandecho.reader.customColors")
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 7)
        let backup = try await backUp(first, defaults: firstDefaults)
        if let out = ProcessInfo.processInfo.environment["ECHOLEAF_ROUNDTRIP_OUT"] {
            try? FileManager.default.removeItem(atPath: out)
            try FileManager.default.copyItem(at: backup, to: URL(fileURLWithPath: out))
        }

        let second = try library()
        let secondDefaults = defaults()
        let copy = try demoBook(in: second, name: "copy")
        let restoring = service(second, defaults: secondDefaults)
        let preview = try await restoring.preview(backup) { _ in }
        XCTAssertEqual(preview.books, 1)
        XCTAssertEqual(preview.alreadyHere, 1)
        XCTAssertEqual(preview.needFiles, 0)
        XCTAssertTrue(preview.settingsIncluded)
        XCTAssertEqual(preview.placesDiffer, 0)
        let report = try await restoring.restore(preview, restoreSettings: true, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertEqual(report.waiting, 0)
        XCTAssertEqual(report.settings, true)

        XCTAssertEqual(Set(copy.annotations.map(\.kind)), [.note, .bookmark])
        let note = try XCTUnwrap(copy.annotations.first { $0.kind == .note })
        XCTAssertEqual(note.note, "edited")
        XCTAssertEqual(note.updatedAt, Date(timeIntervalSince1970: 1_800_000_500))
        XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord)
        XCTAssertEqual(copy.progress?.currentCFI, place.segmentID)
        XCTAssertEqual(copy.progress?.positionUpdatedAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNotNil(copy.resolvedAlignmentMapURL, "the sync was restored")
        XCTAssertEqual(secondDefaults.string(forKey: "inkandecho.reader.font"), "atkinson")
        XCTAssertEqual(secondDefaults.string(forKey: "inkandecho.defaultHighlightColor"), "plum")
        XCTAssertEqual(secondDefaults.string(forKey: "inkandecho.reader.customColors"),
                       "F4EFE6:1F1A14:B05A2A/leaf/accent/gilt/futurefield")

        // Restoring again changes nothing and adds no duplicates.
        let again = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                restoreSettings: false, placesChoice: .useBackup) { _ in }
        XCTAssertEqual(again.restored, 1)
        XCTAssertEqual(again.keptLocalSync, [copy.title])
        XCTAssertEqual(again.settings, false)
        XCTAssertEqual(copy.annotations.count, 2)
    }

    func testPlacesChoiceDecidesOnlyWhereBothDiffer() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original")
        let place = try await annotate(original, in: first, word: 9)
        let backup = try await backUp(first, defaults: defaults())

        for choice in LibraryBackupMerge.PlacesChoice.allCases {
            let second = try library()
            let copy = try demoBook(in: second, name: "copy-\(choice.rawValue)")
            let mine = try await annotate(copy, in: second, word: 2)
            let restoring = service(second)
            let preview = try await restoring.preview(backup) { _ in }
            XCTAssertEqual(preview.placesDiffer, 1)
            _ = try await restoring.restore(preview, restoreSettings: false, placesChoice: choice) { _ in }
            XCTAssertEqual(copy.progress?.bookWordIndex, choice == .useBackup ? place.bookWord : mine.bookWord, "\(choice)")
        }
    }

    func testDataOnlyBookWaitsAndIsRestoredOnImportThenItsSyncOnAudioAttach() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 5)
        let backup = try await backUp(first, defaults: defaults())

        let second = try library()
        let restoring = service(second)
        let preview = try await restoring.preview(backup) { _ in }
        XCTAssertEqual(preview.alreadyHere, 0)
        XCTAssertEqual(preview.needFiles, 1)
        let report = try await restoring.restore(preview, restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 0)
        XCTAssertEqual(report.waiting, 1)
        XCTAssertEqual(pending.all().map(\.entry.stage), [.waitingForEbook])

        // Importing the book by the normal path applies the entry.
        let source = directory.appendingPathComponent("incoming.epub")
        try FileManager.default.copyItem(at: demo("demo-book", "epub"), to: source)
        let imported = try await ImportService(modelContext: second).importBook(from: source)
        importedBooks.append((imported, second))
        XCTAssertEqual(notices, [imported.title])
        XCTAssertEqual(LibraryBackupPending.notice(for: imported.title), "Restored from your library backup: \(imported.title)")
        XCTAssertEqual(Set(imported.annotations.map(\.kind)), [.note, .bookmark])
        XCTAssertEqual(imported.progress?.bookWordIndex, place.bookWord)
        XCTAssertEqual(pending.all().map(\.entry.stage), [.waitingForAudio], "its sync waits for the audio")

        // Audio that is not the backup's recording leaves it waiting.
        let wrong = directory.appendingPathComponent("wrong.m4a")
        try FileManager.default.copyItem(at: demo("demo-book", "m4b"), to: wrong)
        let handle = try FileHandle(forWritingTo: wrong)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: 64))
        try handle.close()
        try await ImportService(modelContext: second).attachAudiobook([wrong], to: imported) { _ in }
        let none = await LibraryBackupPending.afterAudioAttach(to: imported, context: second, alignment: alignment)
        XCTAssertNil(none)
        XCTAssertEqual(pending.all().count, 1)

        // The matching recording applies the sync and clears the entry.
        let right = directory.appendingPathComponent("right.m4b")
        try FileManager.default.copyItem(at: demo("demo-book", "m4b"), to: right)
        try await ImportService(modelContext: second).attachAudiobook([right], to: imported) { _ in }
        let map = await LibraryBackupPending.afterAudioAttach(to: imported, context: second, alignment: alignment)
        XCTAssertNotNil(map)
        XCTAssertNotNil(imported.resolvedAlignmentMapURL)
        XCTAssertTrue(pending.all().isEmpty)
    }

    func testAudioThatDoesNotVerifyKeepsTheSyncWaiting() async throws {
        let first = try library()
        _ = try demoBook(in: first, name: "original", aligned: true)
        let backup = try await backUp(first, defaults: defaults())

        let second = try library()
        let copy = try demoBook(in: second, name: "copy", audioContents: Data("another recording".utf8))
        let restoring = service(second)
        let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1)
        XCTAssertEqual(report.waiting, 1)
        XCTAssertNil(copy.alignmentMapURL)
        let item = try XCTUnwrap(pending.waitingForAudio(bookID: copy.id.uuidString))
        XCTAssertEqual(item.entry.reason, "waiting for the matching audio")
    }

    func testWithFilesFixtureImportsTheBookItsAudioAndSidecars() async throws {
        let context = try library()
        let restoring = service(context)
        let preview = try await restoring.preview(fixture("with-files.echoleaf-backup")) { _ in }
        XCTAssertEqual(preview.needFiles, 0)
        XCTAssertFalse(preview.settingsIncluded)
        let report = try await restoring.restore(preview, restoreSettings: true, placesChoice: .keepMine) { _ in }
        let book = try XCTUnwrap(try context.fetch(FetchDescriptor<Book>()).first)
        importedBooks.append((book, context))
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertNil(report.settings)
        XCTAssertEqual(book.title, "Tiny Files Book")
        XCTAssertEqual(book.addedAt, WireDate.parse("2026-12-03T09:00:00.000Z"))
        XCTAssertEqual(book.annotations.map(\.color), [.rose])
        XCTAssertEqual(book.progress?.bookWordIndex, 3)
        XCTAssertNotNil(book.coverImageData)
        let audio = try XCTUnwrap(book.resolvedAudiobookURL)
        let folder = audio.deletingLastPathComponent()
        let converted = try JSONDecoder().decode(
            ConvertedAudiobookSource.self, from: Data(contentsOf: ConvertedAudiobookSource.sidecar(in: folder))
        )
        XCTAssertEqual(converted.convertedSHA256, try sha256(ofFileAt: audio))
        XCTAssertEqual(try String(contentsOf: AudiobookSourceName.sidecar(in: folder), encoding: .utf8), "tiny.ogg")
    }

    func testEdgeCasesRestoreTheGoodBookAndNameTheSkippedOne() async throws {
        let context = try library()
        let restoring = service(context)
        let report = try await restoring.restore(try await restoring.preview(fixture("edge-cases.echoleaf-backup")) { _ in },
                                                 restoreSettings: true, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.waiting, 1, "Edge A waits for its book")
        XCTAssertEqual(report.skipped.map(\.title), ["Edge B"])
        XCTAssertEqual(report.skipped.first?.reason, LibraryBackupReader.Reason.stateMissing)
        let state = try XCTUnwrap(pending.all().first).state()
        XCTAssertEqual(state.annotations.map(\.shared.id), ["EDGE-OK-1"])
    }

    func testDataOnlyFixtureWaitsForBothBooksAndRestoresItsSettings() async throws {
        let context = try library()
        let settings = defaults()
        let restoring = service(context, defaults: settings)
        let preview = try await restoring.preview(fixture("data-only.echoleaf-backup")) { _ in }
        XCTAssertEqual(preview.summaryLines.first, "2 books in this backup.")
        let report = try await restoring.restore(preview, restoreSettings: true, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.waiting, 2)
        XCTAssertEqual(report.settings, true)
        XCTAssertEqual(settings.string(forKey: "inkandecho.reader.font"), "newYork")
        XCTAssertEqual(settings.string(forKey: "inkandecho.reader.twoPages"), "Auto")
        XCTAssertTrue(report.lines.contains("2 books are waiting for their files."))
    }

    func testCancelledBackupLeavesNoFile() async throws {
        let context = try library()
        _ = try demoBook(in: context, name: "original", aligned: true)
        let before = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("LibraryBackup-") })
        let backup = service(context)
        let task = Task { @MainActor in try await backup.makeBackup(includeFiles: true) { _ in } }
        task.cancel()
        do {
            let result = try await task.value
            LibraryBackupService.discard(result)
            XCTFail("a cancelled backup finished")
        } catch {
            XCTAssertTrue(error is CancellationError, "\(error)")
        }
        let after = Set(try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
            .filter { $0.hasPrefix("LibraryBackup-") })
        XCTAssertEqual(after, before)
    }
}
