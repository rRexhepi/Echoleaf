import Foundation
import Observation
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
                          audioContents: Data? = nil, audioName: String = "audiobook.m4b") throws -> Book {
        let folder = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ebook = folder.appendingPathComponent("book.epub")
        try FileManager.default.copyItem(at: demo("demo-book", "epub"), to: ebook)
        var audioURL: URL?
        if audio {
            let url = folder.appendingPathComponent(audioName)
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

    private func demoWordList() async throws -> String {
        let segments = try await EBookImporterRegistry.importer(for: demo("demo-book", "epub"))!
            .importBook(from: demo("demo-book", "epub")).segments
        return SyncBackup.wordListSHA256(segments)
    }

    private func waitingEntry(bookID: String, wordList: String) -> PendingBackupEntry {
        PendingBackupEntry(
            receivedAt: .now, backupCreatedAt: .now, stage: .waitingForAudio, bookId: bookID, title: "The Selfish Giant",
            fingerprint: .init(wordListSha256: wordList, ebookFileSha256: nil), placesChoice: .keepMine, reason: nil
        )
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
        XCTAssertEqual(report.waitingForFiles + report.waitingForAudio, 0)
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
        XCTAssertTrue(again.lines.contains("\(copy.title): kept this device's sync"), "\(again.lines)")
        XCTAssertFalse(again.lines.contains { $0.hasPrefix("Settings and themes") }, "switched off: no settings line")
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
        XCTAssertEqual(report.waitingForFiles, 1)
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
        XCTAssertEqual(report.waitingForAudio, 1)
        XCTAssertEqual(report.waitingForFiles, 0)
        XCTAssertTrue(report.lines.contains("1 here waiting for their audio."), "\(report.lines)")
        XCTAssertFalse(report.lines.contains { $0.contains("waiting for their files") })
        XCTAssertNil(copy.alignmentMapURL)
        let item = try XCTUnwrap(pending.waitingForAudio(bookID: copy.id.uuidString))
        XCTAssertEqual(item.entry.reason, "waiting for the matching audio")
    }

    func testTakingAPlaceDropsSecondsForADifferentRecording() async throws {
        for aligned in [false, true] {
            let first = try library()
            let original = try demoBook(in: first, name: "original-\(aligned)", aligned: aligned)
            let place = try await annotate(original, in: first, word: 11)
            original.progress?.currentAudioSeconds = 25
            try first.save()
            let backup = try await backUp(first, defaults: defaults())

            let second = try library()
            let copy = try demoBook(in: second, name: "copy-\(aligned)", audioContents: Data("another recording".utf8))
            let restoring = service(second)
            let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                     restoreSettings: false, placesChoice: .keepMine) { _ in }
            XCTAssertEqual(report.waitingForAudio, aligned ? 1 : 0)
            XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord)
            XCTAssertNil(copy.progress?.savedAudioSeconds, "aligned = \(aligned)")

            let third = try library()
            let matching = try demoBook(in: third, name: "matching-\(aligned)")
            let otherRestore = service(third)
            _ = try await otherRestore.restore(try await otherRestore.preview(backup) { _ in },
                                               restoreSettings: false, placesChoice: .keepMine) { _ in }
            XCTAssertEqual(matching.progress?.savedAudioSeconds, 25, "aligned = \(aligned)")
        }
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
        XCTAssertEqual(report.waitingForFiles, 1, "Edge A waits for its book")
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
        XCTAssertEqual(report.waitingForFiles, 2)
        XCTAssertEqual(report.settings, true)
        XCTAssertEqual(settings.string(forKey: "inkandecho.reader.font"), "newYork")
        XCTAssertEqual(settings.string(forKey: "inkandecho.reader.twoPages"), "Auto")
        XCTAssertTrue(report.lines == ["Restored 0 books.", "2 waiting for their files.", "Settings and themes restored."], "\(report.lines)")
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

    // MARK: - Review round (r41-swift)

    /// Finding 1: a sync that verifies but cannot be published stays waiting.
    func testPendingSyncSurvivesAFailedPublish() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let syncData = try await SyncBackupExporter.data(for: original)
        let second = try library()
        let copy = try demoBook(in: second, name: "copy")
        try pending.save(waitingEntry(bookID: copy.id.uuidString, wordList: try await demoWordList()),
                         state: nil, syncData: syncData, cover: nil)
        let folder = try XCTUnwrap(copy.resolvedEbookURL).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        let failed = await LibraryBackupPending.afterAudioAttach(to: copy, context: second, alignment: alignment)
        XCTAssertNil(failed)
        XCTAssertNotNil(pending.waitingForAudio(bookID: copy.id.uuidString), "a failed write must not delete the waiting sync")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        let applied = await LibraryBackupPending.afterAudioAttach(to: copy, context: second, alignment: alignment)
        XCTAssertNotNil(applied)
        XCTAssertNil(pending.waitingForAudio(bookID: copy.id.uuidString))
    }

    /// Finding 2: the archive's audio cannot be attached, so the sync waits (S2).
    func testFailedArchiveAudioAttachKeepsTheSyncWaiting() async throws {
        let first = try library()
        _ = try demoBook(in: first, name: "original", aligned: true, audioName: "audiobook.xyz")
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)
        let second = try library()
        let copy = try demoBook(in: second, name: "copy", audio: false)
        let restoring = service(second)
        let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1)
        XCTAssertNil(copy.resolvedAudiobookURL)
        XCTAssertEqual(report.waitingForAudio, 1, report.lines.joined(separator: "\n"))
        XCTAssertNotNil(try pending.waitingForAudio(bookID: copy.id.uuidString)?.syncData())
        XCTAssertTrue(report.skipped.contains { $0.reason == "its audiobook could not be restored" })
    }

    /// Finding 5: a sync waiting for a book that was removed follows the book
    /// when it is imported again.
    func testWaitingSyncFollowsABookImportedAgain() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let syncData = try await SyncBackupExporter.data(for: original)
        try pending.save(waitingEntry(bookID: UUID().uuidString, wordList: try await demoWordList()),
                         state: nil, syncData: syncData, cover: nil)
        let second = try library()
        let source = directory.appendingPathComponent("again.epub")
        try FileManager.default.copyItem(at: demo("demo-book", "epub"), to: source)
        let imported = try await ImportService(modelContext: second).importBook(from: source)
        importedBooks.append((imported, second))
        XCTAssertEqual(pending.all().count, 1)
        XCTAssertNotNil(pending.waitingForAudio(bookID: imported.id.uuidString), "the waiting sync moved to the new book")
    }

    /// Finding 7: the preview measures an older progress row as the restore does.
    func testPreviewOffersPlacesForAnOlderProgressRow() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original")
        let place = try await annotate(original, in: first, word: 9)
        let backup = try await backUp(first, defaults: defaults())

        let second = try library()
        let copy = try demoBook(in: second, name: "copy")
        let row = ReadingProgress(book: copy, currentCFI: place.segmentID, currentPageIndex: 0, firstWordIndex: 15)
        second.insert(row)
        copy.progress = row
        try second.save()
        XCTAssertNil(row.bookWordIndex)
        let restoring = service(second)
        let preview = try await restoring.preview(backup) { _ in }
        XCTAssertEqual(preview.placesDiffer, 1, "an older row at word 15 differs from the backup's word 9")
        _ = try await restoring.restore(preview, restoreSettings: false, placesChoice: .useBackup) { _ in }
        XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord)
    }

    /// Finding 9: a book's file bytes move the bar, not only finished books.
    func testBackupReportsProgressWithinABook() async throws {
        let context = try library()
        _ = try demoBook(in: context, name: "original", aligned: true)
        var fractions: [Double] = []
        let result = try await service(context).makeBackup(includeFiles: true) { fractions.append($0.fraction) }
        LibraryBackupService.discard(result)
        for _ in 0..<5 { await Task.yield() }
        XCTAssertTrue(fractions.contains { $0 > 0.01 && $0 < 0.99 }, "\(fractions)")
    }

    /// Attaching the archive's audio resets every audio offset, so the
    /// backup's place must keep its audio position through it.
    func testArchiveAudioKeepsTheRestoredAudioPosition() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 6)
        let row = try XCTUnwrap(original.progress)
        row.currentAudioSeconds = 7.5
        row.audioPositionRecorded = true
        try first.save()
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)

        let second = try library()
        let copy = try demoBook(in: second, name: "copy", audio: false)
        let restoring = service(second)
        let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertNotNil(copy.resolvedAudiobookURL, "the archive's audio was installed")
        XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord)
        XCTAssertEqual(copy.progress?.savedAudioSeconds, 7.5, "the backup's audio position survives the attach")
        XCTAssertEqual(copy.progress?.audioPositionIsImported, true)
    }

    func testTakingAPlaceMovesTheLoadedPlayerBeforeDirectPlay() async throws {
        for (name, state, aligned, seconds) in [
            ("ready", AudioEngine.State.ready, true, nil as Double?),
            ("paused", .paused, false, nil),
            ("playing", .playing, true, 17.5),
            ("new-map", .playing, true, nil)
        ] {
            let first = try library()
            let original = try demoBook(in: first, name: "original-\(name)", aligned: aligned)
            let place = try await annotate(original, in: first, word: 11)
            if let seconds { original.progress?.currentAudioSeconds = seconds }
            try first.save()
            let backup = try await backUp(first, defaults: defaults())
            let second = try library()
            let copy = try demoBook(in: second, name: name, aligned: name == "ready")
            _ = try await annotate(copy, in: second, word: 2)
            let player = AudioCoordinator(playbackDefaults: defaults())
            defer { player.unload() }
            XCTAssertTrue(player.switchTo(book: copy))
            player.engine.seek(to: 8.5)
            if state != .ready { try player.engine.play() }
            if state == .paused { player.engine.pause() }
            XCTAssertEqual(player.engine.state, state)

            var restoring = service(second)
            restoring.audio = player
            let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                     restoreSettings: false, placesChoice: .useBackup) { _ in }
            XCTAssertEqual(report.restored, 1, name)
            XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord, name)
            XCTAssertNotEqual(player.engine.state, .playing, name)
            XCTAssertEqual(copy.progress?.savedAudioSeconds, seconds, name)
            let expected = seconds ?? (aligned ? 25.62 : 0)
            XCTAssertEqual(player.engine.currentTime, expected, accuracy: 0.01, name)
            try player.engine.play()
            XCTAssertEqual(player.engine.currentTime, expected, accuracy: 0.01, name)
            if aligned {
                XCTAssertEqual(try XCTUnwrap(copy.progress?.savedAudioSeconds), expected, accuracy: 0.01, name)
            } else {
                XCTAssertNil(copy.progress?.savedAudioSeconds, "leave the word available for a later sync")
            }
        }
    }

    func testTakingAPlaceWithoutAudioDropsTheSavedPosition() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 11)
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)

        // P1 includes an explicitly recorded zero. P2 can replace a place
        // before attaching the archive's audio or with audio already here.
        for (name, attached, seconds) in [("start", true, 0.0), ("attached", true, 8.5), ("attach", false, 8.5)] {
            let second = try library()
            let copy = try demoBook(in: second, name: name, audio: attached)
            let row = ReadingProgress(book: copy, currentAudioSeconds: seconds)
            row.bookWordIndex = seconds == 0 ? 0 : 2
            row.audioPositionRecorded = true
            row.audioPositionIsImported = true
            second.insert(row)
            copy.progress = row
            try second.save()
            let player = AudioCoordinator(playbackDefaults: defaults())
            defer { player.unload() }
            if attached { XCTAssertTrue(player.switchTo(book: copy)) }
            let restoring = service(second)
            let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                     restoreSettings: false, placesChoice: seconds == 0 ? .keepMine : .useBackup) { _ in }
            XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
            XCTAssertNotNil(copy.resolvedAudiobookURL, name)
            XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord, name)
            XCTAssertNil(copy.progress?.savedAudioSeconds, name)
            XCTAssertEqual(copy.progress?.currentAudioSeconds, 0, name)
            XCTAssertNotEqual(copy.progress?.audioPositionIsImported, true, name)
            let map = try AlignmentService.decodeAlignmentMap(at: XCTUnwrap(copy.resolvedAlignmentMapURL))
            let start = try XCTUnwrap(map.denseStart(segmentID: place.segmentID, wordIndex: 11))
            XCTAssertTrue(player.present(book: copy, backgroundMode: false, map: map))
            XCTAssertEqual(player.engine.currentTime, start, name)
        }
    }

    /// A data-only restore put the backup's place and audio position here
    /// first, so the later restore with files finds the same place and does
    /// not take it again. The position must still survive the attach,
    /// clamped to the attached audio.
    private func restoreDataOnlyThenWithFiles(audioSeconds: Double) async throws -> (Book, bookWord: Int) {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 6)
        let row = try XCTUnwrap(original.progress)
        row.currentAudioSeconds = audioSeconds
        row.audioPositionRecorded = true
        try first.save()
        let dataOnly = try await backUp(first, defaults: defaults())
        let withFiles = try await backUp(first, defaults: defaults(), includeFiles: true)

        let second = try library()
        let copy = try demoBook(in: second, name: "copy", audio: false)
        let restoring = service(second)
        _ = try await restoring.restore(try await restoring.preview(dataOnly) { _ in },
                                        restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(copy.progress?.savedAudioSeconds, audioSeconds, "the data-only restore took the place")
        let preview = try await restoring.preview(withFiles) { _ in }
        XCTAssertEqual(preview.placesDiffer, 0, "the same place, so nothing is taken again")
        let report = try await restoring.restore(preview, restoreSettings: false, placesChoice: .useBackup) { _ in }
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertNotNil(copy.resolvedAudiobookURL, "the archive's audio was installed")
        return (copy, place.bookWord)
    }

    func testArchiveAudioKeepsAnAudioPositionAlreadyAtTheSamePlace() async throws {
        let (copy, bookWord) = try await restoreDataOnlyThenWithFiles(audioSeconds: 7.5)
        XCTAssertEqual(copy.progress?.bookWordIndex, bookWord)
        XCTAssertEqual(copy.progress?.savedAudioSeconds, 7.5, "the position in effect survives the attach")
        XCTAssertEqual(copy.progress?.audioPositionIsImported, true)
    }

    func testArchiveAudioClampsTheKeptAudioPositionToTheAttachedDuration() async throws {
        let (copy, _) = try await restoreDataOnlyThenWithFiles(audioSeconds: 100_000)
        XCTAssertGreaterThan(copy.totalDurationSeconds, 0)
        XCTAssertLessThan(copy.totalDurationSeconds, 100_000)
        XCTAssertEqual(copy.progress?.savedAudioSeconds, copy.totalDurationSeconds, "clamped to the attached audio")
    }

    /// Keeping this device's place keeps its audio position too, through
    /// the attach of the archive's audio.
    func testArchiveAudioKeepsTheLocalAudioPositionWhenKeepingMyPlace() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 9)
        let row = try XCTUnwrap(original.progress)
        row.currentAudioSeconds = 7.5
        row.audioPositionRecorded = true
        try first.save()
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)

        let second = try library()
        let copy = try demoBook(in: second, name: "copy", audio: false)
        let mine = try await annotate(copy, in: second, word: 2)
        let local = try XCTUnwrap(copy.progress)
        local.currentAudioSeconds = 3.25
        local.audioPositionRecorded = true
        local.audioPositionIsImported = false
        try second.save()
        let restoring = service(second)
        let preview = try await restoring.preview(backup) { _ in }
        XCTAssertEqual(preview.placesDiffer, 1)
        let report = try await restoring.restore(preview, restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertNotNil(copy.resolvedAudiobookURL, "the archive's audio was installed")
        XCTAssertNotEqual(mine.bookWord, place.bookWord)
        XCTAssertEqual(copy.progress?.bookWordIndex, mine.bookWord)
        XCTAssertEqual(copy.progress?.savedAudioSeconds, 3.25, "this device's audio position survives the attach")
        XCTAssertEqual(copy.progress?.audioPositionIsImported, false)
    }

    func testRecordingReadFailureKeepsCommittedStateWithoutUnverifiedSeconds() async throws {
        for aligned in [false, true] {
            let first = try library()
            let original = try demoBook(in: first, name: "original-\(aligned)", aligned: aligned)
            let place = try await annotate(original, in: first, word: 11)
            original.progress?.currentAudioSeconds = 25
            try first.save()
            let backup = try await backUp(first, defaults: defaults())

            let second = try library()
            let copy = try demoBook(in: second, name: "copy-\(aligned)", aligned: true)
            // The audio path resolves but cannot be read as a recording.
            let url = try XCTUnwrap(copy.resolvedAudiobookURL)
            try FileManager.default.removeItem(at: url)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            let restoring = service(second)
            let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                     restoreSettings: false, placesChoice: .keepMine) { _ in }
            XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
            XCTAssertEqual(copy.annotations.count, 2)
            XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord)
            XCTAssertNil(copy.progress?.savedAudioSeconds, "aligned = \(aligned)")
            XCTAssertNotNil(copy.resolvedAlignmentMapURL)
            XCTAssertEqual(report.waitingForAudio, aligned ? 1 : 0)
        }
    }

    /// Finding 10: attaching the archive's audio also settles an older waiting sync.
    func testArchiveAudioSettlesAnOlderWaitingSync() async throws {
        let first = try library()
        _ = try demoBook(in: first, name: "original", aligned: true)
        let dataOnly = try await backUp(first, defaults: defaults())
        let withFiles = try await backUp(first, defaults: defaults(), includeFiles: true)

        let second = try library()
        let restoring = service(second)
        _ = try await restoring.restore(try await restoring.preview(dataOnly) { _ in },
                                        restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(pending.all().map(\.entry.stage), [.waitingForEbook])
        let report = try await restoring.restore(try await restoring.preview(withFiles) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        let book = try XCTUnwrap(try second.fetch(FetchDescriptor<Book>()).first)
        importedBooks.append((book, second))
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertNotNil(book.resolvedAlignmentMapURL)
        XCTAssertTrue(pending.all().isEmpty, "\(pending.all().map(\.entry))")
        XCTAssertEqual(report.keptLocalSync, [], "the backup's own sync applies, not the older waiting one")
    }

    /// Section 8: a book this restore imports holds only the waiting entry's
    /// place, so the newer of it and the backup's wins, the backup's on a tie.
    /// The places choice, picked for other books, does not decide.
    func testAnImportedBookTakesTheNewerOfTheWaitingAndTheArchivedPlace() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 6)
        let row = try XCTUnwrap(original.progress)
        row.currentAudioSeconds = 7.5
        row.audioPositionRecorded = true
        try first.save()
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)
        let archived = try XCTUnwrap(row.positionUpdatedAt)
        let older = archived.addingTimeInterval(-1000)
        let newer = archived.addingTimeInterval(1000)

        let cases: [(name: String, waiting: Date, words: Int, choice: LibraryBackupMerge.PlacesChoice, keepsWaiting: Bool)] = [
            ("newer waiting, keep mine", newer, 5, .keepMine, true),
            ("newer waiting, use backup", newer, 5, .useBackup, true),
            ("older waiting, keep mine", older, 5, .keepMine, false),
            ("tie, keep mine", archived, 5, .keepMine, false),
            ("older waiting on the same word", older, 0, .keepMine, false),
        ]
        for item in cases {
            let second = try library()
            var entry = waitingEntry(bookID: "", wordList: try await demoWordList())
            entry.stage = .waitingForEbook
            entry.bookId = nil
            let waitingPlace = SyncBackup.Progress(
                wordIndex: place.bookWord + item.words, audioSeconds: nil, percent: 0, updatedAt: item.waiting
            )
            try pending.save(entry, state: LibraryBackupState(place: waitingPlace), syncData: nil, cover: nil)
            let restoring = service(second)
            let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                     restoreSettings: false, placesChoice: item.choice) { _ in }
            let copy = try XCTUnwrap(try second.fetch(FetchDescriptor<Book>()).first)
            importedBooks.append((copy, second))
            XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
            XCTAssertTrue(pending.all().isEmpty, "\(item.name): the import took the waiting entry")
            XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord + (item.keepsWaiting ? item.words : 0), item.name)
            XCTAssertEqual(copy.progress?.positionUpdatedAt, item.keepsWaiting ? item.waiting : archived, item.name)
            XCTAssertEqual(copy.progress?.savedAudioSeconds, item.keepsWaiting ? nil : 7.5, item.name)
        }
    }

    func testNewerArchivePlaceDropsTheWaitingAudioPositionOnImport() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let place = try await annotate(original, in: first, word: 11)
        let archived = try XCTUnwrap(original.progress?.positionUpdatedAt)
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)

        let second = try library()
        var entry = waitingEntry(bookID: "", wordList: try await demoWordList())
        entry.stage = .waitingForEbook
        entry.bookId = nil
        let waiting = SyncBackup.Progress(wordIndex: place.bookWord, audioSeconds: 8.5, percent: 0,
                                          updatedAt: archived.addingTimeInterval(-60))
        try pending.save(entry, state: LibraryBackupState(place: waiting), syncData: nil, cover: nil)
        let restoring = service(second)
        let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        let copy = try XCTUnwrap(try second.fetch(FetchDescriptor<Book>()).first)
        importedBooks.append((copy, second))
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertTrue(pending.all().isEmpty)
        XCTAssertNotNil(copy.resolvedAudiobookURL)
        XCTAssertEqual(copy.progress?.bookWordIndex, place.bookWord)
        XCTAssertEqual(copy.progress?.positionUpdatedAt, archived)
        XCTAssertNil(copy.progress?.savedAudioSeconds)
    }

    /// Finding 11: a refused file adds nothing to the library or the waiting list.
    func testRefusedFixturesLeaveTheLibraryUntouched() async throws {
        let expected = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture("expected.json"))) as? [String: Any])
        let context = try library()
        let restoring = service(context)
        for (name, value) in expected {
            guard let refusal = (value as? [String: Any])?["refusal"] as? String else { continue }
            do {
                _ = try await restoring.preview(fixture(name)) { _ in }
                XCTFail("\(name) was accepted")
            } catch {
                XCTAssertEqual(error.localizedDescription, refusal, name)
            }
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Book>()), 0)
        XCTAssertTrue(pending.all().isEmpty)
    }

    /// Finding 11: the place vectors through the restore's own write, so the
    /// stored time is the backup's (P1) or this device's (P2, P3).
    func testPlaceVectorsThroughTheRestore() async throws {
        let cases = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture("merge-cases.json"))) as? [String: Any])
        let vectors = try XCTUnwrap(cases["places"] as? [[String: Any]])
        for vector in vectors {
            let id = vector["id"] as? String ?? "?"
            let context = try library()
            let book = try demoBook(in: context, name: id)
            let segments = try await segments(of: book)
            let total = segments.reduce(0) { $0 + tokenizeWords($1.text).count }
            if let local = vector["local"] as? [String: Any] {
                let row = ReadingProgress(book: book, currentAudioSeconds: local["audioSeconds"] as? Double ?? 0)
                row.bookWordIndex = local["wordIndex"] as? Int
                row.bookWordCount = total
                row.positionUpdatedAt = WireDate.parse(local["updatedAt"] as? String ?? "")
                context.insert(row)
                book.progress = row
                try context.save()
            }
            let incoming = try XCTUnwrap(vector["incoming"] as? [String: Any])
            let state = LibraryBackupState(place: SyncBackup.Progress(
                wordIndex: try XCTUnwrap(incoming["wordIndex"] as? Int), audioSeconds: nil, percent: 0,
                updatedAt: try XCTUnwrap(WireDate.parse(incoming["updatedAt"] as? String ?? ""))
            ))
            let choice = try XCTUnwrap(LibraryBackupMerge.PlacesChoice(rawValue: vector["choice"] as? String ?? ""))
            _ = try LibraryBackupApply(modelContext: context, alignment: alignment).applyState(
                state, to: book, segments: segments, sameWordList: vector["sameWordList"] as? Bool ?? false, placesChoice: choice
            )
            let want = vector["expect"] as? [String: Any]
            XCTAssertEqual(book.progress?.bookWordIndex, want?["wordIndex"] as? Int, id)
            XCTAssertEqual(book.progress?.positionUpdatedAt.map(WireDate.string), want?["updatedAt"] as? String, id)
        }
    }

    /// Finding 13: a second backup or restore waits while another is running,
    /// whichever window or menu started it.
    func testASecondFlowWaitsWhileAnotherIsBusy() throws {
        let settings = LibraryBackupModel()
        let menu = LibraryBackupModel()
        settings.startRestore()
        XCTAssertTrue(settings.showImporter)
        XCTAssertTrue(menu.isBusy)
        menu.startRestore()
        XCTAssertFalse(menu.showImporter, "the File menu must not start a second restore")
        settings.picked(.failure(CocoaError(.userCancelled)), service: service(try library()))
        XCTAssertFalse(menu.isBusy)
    }

    /// FORMAT P1: an older row without a book-wide word index resolves
    /// through its chapter anchor, and a real place there is never "at the
    /// start", so the backup's place does not silently replace it.
    func testOlderProgressRowsResolveBeforeCountingAsTheStart() throws {
        let context = try library()
        let book = try demoBook(in: context, name: "legacy")
        let segments = [
            TextSegment(id: "one", text: "Every afternoon as they were coming from school"),
            TextSegment(id: "two", text: "the children used to go and play in the garden"),
        ]
        let later = 1
        let theirs = SyncBackup.Progress(wordIndex: 3, audioSeconds: nil, percent: 0, updatedAt: .now)
        let apply = LibraryBackupApply(modelContext: context, alignment: alignment)

        func decision(cfi: String, word: Int, page: Int) throws -> LibraryBackupMerge.PlaceDecision {
            let row = book.progress ?? ReadingProgress(book: book)
            if book.progress == nil {
                context.insert(row)
                book.progress = row
            }
            row.currentCFI = cfi
            row.firstWordIndex = word
            row.currentPageIndex = page
            row.bookWordIndex = nil
            try context.save()
            return apply.placeDecision(for: book, segments: segments, sameWordList: true, incoming: theirs)
        }

        // A later chapter's anchor: a real place.
        XCTAssertEqual(try decision(cfi: segments[later].id, word: 0, page: 0), .differ)
        // Only a page was saved, past the first: still not the start.
        XCTAssertEqual(try decision(cfi: segments[0].id, word: -1, page: 3), .differ)
        // An anchor this text does not have: a real place, never the start.
        XCTAssertEqual(try decision(cfi: "gone-chapter", word: 12, page: 0), .differ)
        // The very first word with no audio is the start: the backup's place is taken.
        XCTAssertEqual(try decision(cfi: segments[0].id, word: 0, page: 0), .take)
        XCTAssertEqual(try decision(cfi: segments[0].id, word: -1, page: 0), .take)
    }

    // MARK: - Recheck nits

    private final class Flag: @unchecked Sendable {
        var raised = false
    }

    /// N1: a model made by a view's re-init does not invalidate every view
    /// that reads whether a backup is running; a real model's work does.
    func testRegisteringAModelDoesNotInvalidateBusyReaders() {
        let other = LibraryBackupModel()
        let reader = LibraryBackupModel()
        let flag = Flag()
        withObservationTracking { _ = reader.isBusy } onChange: { flag.raised = true }
        _ = LibraryBackupModel()
        XCTAssertFalse(flag.raised, "registering a model must not invalidate readers")
        other.startRestore()
        XCTAssertTrue(flag.raised, "another model's work must still invalidate readers")
        other.picked(.failure(CocoaError(.userCancelled)), service: service(try! library()))
    }

    /// N2: a late byte report never brings back an older label.
    func testProgressNeverGoesBackToAnEarlierStep() {
        var shown: [String] = []
        let gate = BackupProgressGate { shown.append($0.detail) }
        gate.send(.init(fraction: 0.2, detail: "book 1"), step: 0)
        gate.send(.init(fraction: 0.5, detail: "book 2"), step: 1)
        gate.send(.init(fraction: 0.6, detail: "late book 1"), step: 0)
        gate.send(.init(fraction: 1, detail: "Finishing"), step: 2)
        gate.send(.init(fraction: 1, detail: "late book 2"), step: 1)
        XCTAssertEqual(shown, ["book 1", "book 2", "Finishing"])
    }

    /// N3: a matched book whose notes were merged counts as restored even
    /// when its sync cannot be kept waiting.
    func testAMergedBookCountsAsRestoredWhenItsSyncCannotWait() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        _ = try await annotate(original, in: first, word: 4)
        let backup = try await backUp(first, defaults: defaults())
        let second = try library()
        let copy = try demoBook(in: second, name: "copy", audio: false)
        let folder = pending.root.appendingPathComponent("book-\(copy.id.uuidString.lowercased())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(#"{"pendingVersion":9,"stage":"later"}"#.utf8).write(to: folder.appendingPathComponent("pending.json"))
        let restoring = service(second)
        let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertEqual(Set(copy.annotations.map(\.kind)), [.note, .bookmark])
        XCTAssertTrue(report.lines.contains("\(copy.title): waiting entry from a newer version kept"), "\(report.lines)")
    }

    // MARK: - Cross-platform: the Flutter writer's backups

    /// Both Dart-written backups, plain and zip64, restore into an empty
    /// library as expected-flutter-roundtrip.json says. The Dart map has no
    /// word times, so the restore rebuilds them and read-along can load it.
    func testFlutterBackupsRestoreIntoAnEmptyLibrary() async throws {
        let expected = try XCTUnwrap(JSONSerialization.jsonObject(
            with: Data(contentsOf: fixture("expected-flutter-roundtrip.json"))) as? [String: Any])
        for name in ["flutter-roundtrip.echoleaf-backup", "flutter-roundtrip-zip64.echoleaf-backup"] {
            let want = try XCTUnwrap(expected[name] as? [String: Any])
            let wantBook = try XCTUnwrap((want["books"] as? [[String: Any]])?.first)
            let context = try library()
            let settings = defaults()
            let restoring = service(context, defaults: settings)
            let preview = try await restoring.preview(fixture(name)) { _ in }
            XCTAssertEqual(preview.books, 1, name)
            XCTAssertEqual(preview.needFiles, 0, name)
            XCTAssertTrue(preview.settingsIncluded, name)
            let report = try await restoring.restore(preview, restoreSettings: true, placesChoice: .keepMine) { _ in }
            let book = try XCTUnwrap(try context.fetch(FetchDescriptor<Book>()).first, name)
            importedBooks.append((book, context))
            XCTAssertEqual(report.restored, 1, "\(name): \(report.lines)")
            XCTAssertEqual(report.waitingForFiles + report.waitingForAudio, 0, "\(name): \(report.lines)")
            XCTAssertEqual(report.skipped, [], name)
            XCTAssertEqual(report.settings, true, name)
            XCTAssertTrue(pending.all().isEmpty, name)

            XCTAssertEqual(book.title, wantBook["title"] as? String, name)
            XCTAssertEqual(book.author, wantBook["author"] as? String, name)
            XCTAssertNil(book.coverImageData, name)
            let ebook = try XCTUnwrap(book.resolvedEbookURL, name)
            XCTAssertEqual(ebook.pathExtension, wantBook["ebookExtension"] as? String, name)
            XCTAssertEqual(try sha256(ofFileAt: ebook), wantBook["ebookFileSha256"] as? String, name)
            let audio = try XCTUnwrap(book.resolvedAudiobookURL, name)
            XCTAssertEqual(audio.pathExtension, wantBook["audioExtension"] as? String, name)
            XCTAssertEqual(try sha256(ofFileAt: audio), wantBook["audioSha256"] as? String, name)
            XCTAssertEqual(AudiobookSourceName.read(beside: audio), wantBook["audioOriginalFileName"] as? String, name)

            let segments = try await segments(of: book)
            XCTAssertEqual(SyncBackup.wordListSHA256(segments), wantBook["wordListSha256"] as? String, name)
            let shared = Annotation.shared(book.annotations, segments: segments)
            let wantNotes = try XCTUnwrap(wantBook["annotations"] as? [[String: Any]])
            XCTAssertEqual(shared.count, wantNotes.count, name)
            for (item, wantNote) in zip(shared, wantNotes) {
                XCTAssertEqual(item.id, wantNote["id"] as? String, name)
                XCTAssertEqual(item.kind.rawValue, wantNote["kind"] as? String, name)
                XCTAssertEqual(item.color.rawValue, wantNote["color"] as? String, name)
                XCTAssertEqual(item.note, wantNote["note"] as? String, name)
                XCTAssertEqual(item.quote, wantNote["quote"] as? String, name)
                XCTAssertEqual(item.quoteStart, wantNote["quoteStart"] as? Int, name)
                XCTAssertEqual(item.quoteEnd, wantNote["quoteEnd"] as? Int, name)
                XCTAssertEqual(item.paragraphIndex, wantNote["paragraphIndex"] as? Int, name)
                XCTAssertEqual(item.segmentId, wantNote["segmentId"] as? String, name)
                XCTAssertEqual(WireDate.string(item.createdAt), wantNote["createdAt"] as? String, name)
                let row = try XCTUnwrap(book.annotations.first { $0.exchangeID == item.id })
                XCTAssertEqual(row.updatedAt.map(WireDate.string), wantNote["updatedAt"] as? String, name)
            }
            let place = try XCTUnwrap(wantBook["place"] as? [String: Any])
            XCTAssertEqual(book.progress?.bookWordIndex, place["wordIndex"] as? Int, name)
            XCTAssertEqual(book.progress?.readingPercent, place["percent"] as? Int, name)
            XCTAssertEqual(book.progress?.positionUpdatedAt.map(WireDate.string), place["updatedAt"] as? String, name)

            // The read-along is linked and loads as a dense map.
            let map = await AlignmentService.loadAlignmentMap(at: try XCTUnwrap(book.resolvedAlignmentMapURL, name))
            XCTAssertNotNil(map, "\(name): the restored map must drive read-along")
            XCTAssertFalse(map?.wordTimes.isEmpty ?? true, name)

            // Settings: what this build applies, and the Flutter section kept.
            XCTAssertEqual(settings.string(forKey: "inkandecho.reader.font"), "atkinson", name)
            XCTAssertEqual(settings.string(forKey: "inkandecho.reader.margins"), "wide", name)
            XCTAssertEqual(settings.double(forKey: "inkandecho.playbackRate"), 1.25, name)
            let exported = LibraryBackupSettings.export(from: settings, canApplyCustomColors: LibraryBackupService.canApplyCustomColors)
            let wantSettings = try XCTUnwrap(want["settings"] as? [String: Any])
            let wantFile = try LibraryBackupSettingsFile.decode(JSONSerialization.data(withJSONObject: wantSettings))
            XCTAssertEqual(exported.values, wantFile.values, name)
            XCTAssertEqual(exported.platform["flutter"], wantFile.platform["flutter"], name)
        }
    }

    // MARK: - r41-final

    /// T1: with the switch off, settings.json is not read and the kept store
    /// stays as it was.
    func testSettingsOffLeavesTheKeptStoreUntouched() async throws {
        let context = try library()
        let settings = defaults()
        let kept = #"{"platform":{"flutter":{"inkandecho.pageTurnMode":"curl"}},"values":{}}"#
        settings.set(kept, forKey: LibraryBackup.keptSettingsKey)
        let restoring = service(context, defaults: settings)
        let report = try await restoring.restore(try await restoring.preview(fixture("data-only.echoleaf-backup")) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.settings, false)
        XCTAssertEqual(settings.string(forKey: LibraryBackup.keptSettingsKey), kept)
        XCTAssertNil(settings.object(forKey: "inkandecho.reader.font"))
    }

    /// Item 9: a restored playback rate reaches the player already loaded.
    func testARestoredPlaybackRateReachesTheLoadedPlayer() async throws {
        let context = try library()
        let player = AudioCoordinator()
        XCTAssertEqual(player.engine.rate, 1)
        var restoring = service(context)
        restoring.audio = player
        _ = try await restoring.restore(try await restoring.preview(fixture("data-only.echoleaf-backup")) { _ in },
                                        restoreSettings: true, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(player.engine.rate, 1.25)
    }

    /// Item 14: the backup summary's words (FORMAT.md section 13).
    func testBackupSummaryUsesTheSharedStrings() {
        let result = LibraryBackupService.BackupResult(
            stagedURL: directory, fileName: "x", books: 2, notesNotBackedUp: 3,
            skipped: [LibraryBackupSkipped(title: "T", reason: LibraryBackup.tooLargeToInclude)]
        )
        XCTAssertEqual(LibraryBackupModel.summary(of: result),
                       ["Backed up 2 books.", "3 notes could not be backed up.", "T: too large to include"])
        var unreadable = LibraryBackupService.Report()
        unreadable.restored = 1
        unreadable.settings = false
        unreadable.settingsReason = "could not be read"
        XCTAssertEqual(unreadable.lines, ["Restored 1 book.", "Settings and themes not restored: could not be read."])
        XCTAssertEqual(LibraryBackupError.notEnoughSpace(needed: 2_000_000_000).localizedDescription,
                       "There is not enough free space for this. It needs about 2 GB.")
    }

    /// Item 10: a book busy with an audio or sync task is read under its
    /// file guard: its notes and place are saved, its sync and audio left out.
    func testABusyBookKeepsItsNotesButNotItsSync() async throws {
        let context = try library()
        let book = try demoBook(in: context, name: "busy", aligned: true)
        _ = try await annotate(book, in: context, word: 3)
        XCTAssertTrue(alignment.beginBookFileOperation(for: book.id))
        defer { alignment.endBookFileOperation(for: book.id) }
        let result = try await service(context).makeBackup(includeFiles: false) { _ in }
        defer { LibraryBackupService.discard(result) }
        XCTAssertEqual(result.skipped, [LibraryBackupSkipped(title: book.title, reason: LibraryBackupService.busy)])
        let reader = try LibraryBackupReader(url: result.stagedURL)
        let entry = try XCTUnwrap(reader.manifest.books.first)
        XCTAssertFalse(entry.hasSync)
        XCTAssertNil(entry.audio)
        XCTAssertEqual(try reader.state(for: entry).annotations.count, 2)
        XCTAssertTrue(alignment.hasBookFileOperation(for: book.id), "the backup left the other task's guard alone")
    }

    // MARK: - Final recheck

    /// Item 7: straight apostrophes, the shared space sentence, singular notes.
    func testChoiceAndWarningStringsAreTheSharedOnes() {
        XCTAssertEqual(LibraryBackupModel.useBackupsPlaces, "Use the backup's places")
        XCTAssertEqual(LibraryBackupModel.keepMyPlaces, "Keep my places here")
        XCTAssertEqual(LibraryBackupModel.spaceWarning(needed: 3_000_000_000),
                       "There is not enough free space for this. It needs about 3 GB.")
        var report = LibraryBackupService.Report()
        report.restored = 1
        report.notesNotRestored = 1
        XCTAssertEqual(report.lines, ["Restored 1 book.", "1 note could not be restored."])
        let result = LibraryBackupService.BackupResult(stagedURL: directory, fileName: "x", books: 1, notesNotBackedUp: 1, skipped: [])
        XCTAssertEqual(LibraryBackupModel.summary(of: result), ["Backed up 1 book.", "1 note could not be backed up."])
    }

    /// Item 8: a library whose states cannot fit is refused before any book
    /// or audio file is copied.
    func testATooLargeLibraryIsRefusedBeforeAnyMediaIsCopied() async throws {
        let context = try library()
        _ = try demoBook(in: context, name: "big", aligned: true)
        var backup = service(context)
        backup.dataTotalLimit = 512
        var progressed: [String] = []
        do {
            _ = try await backup.makeBackup(includeFiles: true) { progressed.append($0.detail) }
            XCTFail("the backup should be refused")
        } catch {
            XCTAssertEqual(error.localizedDescription, "This library has too much data for one backup here. Back up fewer books.")
        }
        XCTAssertEqual(progressed, [], "refused before the first book was copied")
    }

    /// Item 11: an older waiting sync stays when this restore did not install
    /// the book's audio, even though the backup's own sync applied.
    func testAnOlderWaitingSyncStaysWhenTheRestoreInstalledNoAudio() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let older = try await SyncBackupExporter.data(for: original)
        let backup = try await backUp(first, defaults: defaults())
        let second = try library()
        let copy = try demoBook(in: second, name: "copy")
        try pending.save(waitingEntry(bookID: copy.id.uuidString, wordList: try await demoWordList()),
                         state: nil, syncData: older, cover: nil)
        let restoring = service(second)
        let report = try await restoring.restore(try await restoring.preview(backup) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1)
        XCTAssertNotNil(copy.resolvedAlignmentMapURL, "the backup's own sync applied")
        XCTAssertNotNil(pending.waitingForAudio(bookID: copy.id.uuidString), "the older entry stays")
    }

    /// Finding 2: the media taken out of the archive for one book is gone
    /// once that book is done, not kept until the whole restore ends.
    func testStagedMediaIsReleasedBookByBook() async throws {
        let first = try library()
        _ = try demoBook(in: first, name: "one", aligned: true)
        _ = try demoBook(in: first, name: "two", aligned: true)
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)
        let second = try library()
        var restoring = service(second)
        let staging = directory.appendingPathComponent("staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        restoring.workspaceRoot = staging
        let preview = try await restoring.preview(backup) { _ in }
        var leftWhenSecondStarted: [String]?
        let report = try await restoring.restore(preview, restoreSettings: false, placesChoice: .keepMine) { step in
            guard step.detail.hasPrefix("Restoring 2 of 2"), leftWhenSecondStarted == nil else { return }
            let workspace = (try? FileManager.default.contentsOfDirectory(atPath: staging.path))?.first
            leftWhenSecondStarted = workspace.flatMap {
                try? FileManager.default.contentsOfDirectory(atPath: staging.appendingPathComponent($0).path)
            }
        }
        for book in try second.fetch(FetchDescriptor<Book>()) { importedBooks.append((book, second)) }
        XCTAssertEqual(report.restored, 2, report.lines.joined(separator: "\n"))
        XCTAssertEqual(leftWhenSecondStarted, [], "the first book's extracted files are still staged")
    }

    /// Finding 4: a colour string the reader would refuse (too little
    /// contrast, so it never loads) is kept, not applied over the device's.
    func testCustomColorsTheReaderWouldRefuseAreKeptNotApplied() async throws {
        XCTAssertFalse(LibraryBackupService.canApplyCustomColors("808080:7F7F7F"))
        XCTAssertTrue(LibraryBackupService.canApplyCustomColors("F4EFE6:1F1A14"))
        let device = defaults()
        device.set("F4EFE6:1F1A14", forKey: "inkandecho.reader.customColors")
        let file = LibraryBackupSettingsFile(values: ["reader.customColors": .string("808080:7F7F7F")])
        LibraryBackupSettings.apply(file, to: device, canApplyCustomColors: LibraryBackupService.canApplyCustomColors)
        XCTAssertEqual(device.string(forKey: "inkandecho.reader.customColors"), "F4EFE6:1F1A14")
        let next = LibraryBackupSettings.export(from: device, canApplyCustomColors: LibraryBackupService.canApplyCustomColors)
        XCTAssertEqual(next.values["reader.customColors"], .string("808080:7F7F7F"), "kept for the next backup")
    }

    /// Finding 6: an imported book takes the manifest's last-read date even
    /// when the backup holds no place for it.
    func testImportedBookTakesTheManifestsLastReadWithoutAPlace() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original")
        let when = Date(timeIntervalSince1970: 1_800_000_000)
        let row = ReadingProgress(book: original, lastReadAt: when)
        first.insert(row)
        original.progress = row
        try first.save()
        let backup = try await backUp(first, defaults: defaults(), includeFiles: true)
        let second = try library()
        let restoring = service(second)
        let preview = try await restoring.preview(backup) { _ in }
        let report = try await restoring.restore(preview, restoreSettings: false, placesChoice: .keepMine) { _ in }
        let copy = try XCTUnwrap(try second.fetch(FetchDescriptor<Book>()).first)
        importedBooks.append((copy, second))
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertNil(try reader(of: backup).state(for: preview.reader.value.manifest.books[0]).place)
        XCTAssertEqual(copy.consolidatedProgress()?.lastReadAt, when)
    }

    private func reader(of url: URL) throws -> LibraryBackupReader { try LibraryBackupReader(url: url) }

    // MARK: - Finding 5: damaged, demo and archive pending entries

    /// Section 8: a backup whose own sync is damaged still counts as bringing
    /// one. The older entry is not applied first, and goes with the failure.
    func testADamagedSyncInTheBackupSettlesAnOlderWaitingSyncWithoutApplyingIt() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let older = try await SyncBackupExporter.data(for: original)
        let audio = try XCTUnwrap(original.resolvedAudiobookURL)
        let staged = directory.appendingPathComponent("damaged-sync.echoleaf-backup")
        let builder = try LibraryBackupBuilder(stagingURL: staged, contents: .dataAndFiles)
        try builder.add(LibraryBackupBookSource(
            key: UUID().uuidString.lowercased(), title: original.title, author: original.author, addedAt: nil, lastReadAt: nil,
            wordListSha256: try await demoWordList(), ebookURL: try XCTUnwrap(original.resolvedEbookURL),
            audio: .init(url: audio, sha256: try SyncBackup.decode(older).audio.sha256, durationSeconds: 60,
                         originalFileName: "audiobook.m4b", partsSha256: nil),
            state: LibraryBackupState(), syncData: Data("{ damaged".utf8), cover: nil
        ))
        _ = try builder.finish(settings: nil, createdAt: .now, platform: "apple", appVersion: "test")

        let second = try library()
        let copy = try demoBook(in: second, name: "copy", audio: false)
        try pending.save(waitingEntry(bookID: copy.id.uuidString, wordList: try await demoWordList()),
                         state: nil, syncData: older, cover: nil)
        let restoring = service(second)
        let report = try await restoring.restore(try await restoring.preview(staged) { _ in },
                                                 restoreSettings: false, placesChoice: .keepMine) { _ in }
        XCTAssertEqual(report.restored, 1, report.lines.joined(separator: "\n"))
        XCTAssertNotNil(copy.resolvedAudiobookURL, "the archive's audio was installed")
        XCTAssertNil(copy.resolvedAlignmentMapURL, "the older sync is not applied ahead of this backup's own")
        XCTAssertNil(pending.waitingForAudio(bookID: copy.id.uuidString), "the failure settled the older entry")
    }

    /// A waiting sync that cannot be read can never apply: the attach drops it.
    func testAWaitingSyncThatCannotBeReadIsDroppedOnAttach() async throws {
        let context = try library()
        let copy = try demoBook(in: context, name: "copy")
        try pending.save(waitingEntry(bookID: copy.id.uuidString, wordList: try await demoWordList()),
                         state: nil, syncData: Data("{ damaged".utf8), cover: nil)
        let restored = await LibraryBackupPending.afterAudioAttach(to: copy, context: context, alignment: alignment, store: pending)
        XCTAssertNil(restored)
        XCTAssertNil(pending.waitingForAudio(bookID: copy.id.uuidString))
    }

    /// Section 8 drops the entry only on a permanent failure: a sync file that
    /// is not there is one, a file that cannot be read right now is not.
    func testAWaitingEntryIsDroppedOnAttachOnlyWhenItsSyncFileIsMissing() async throws {
        let context = try library()
        let copy = try demoBook(in: context, name: "copy")
        let entry = waitingEntry(bookID: copy.id.uuidString, wordList: try await demoWordList())
        // A link to itself fails the read and the existence check alike.
        for sync in ["missing", "directory", "symlink loop"] {
            let item = try pending.save(entry, state: nil, syncData: nil, cover: nil)
            if sync == "directory" {
                try FileManager.default.createDirectory(at: item.syncURL, withIntermediateDirectories: false)
            } else if sync == "symlink loop" {
                try FileManager.default.createSymbolicLink(at: item.syncURL, withDestinationURL: item.syncURL)
            }
            let restored = await LibraryBackupPending.afterAudioAttach(to: copy, context: context, alignment: alignment, store: pending)
            XCTAssertNil(restored)
            let left = pending.waitingForAudio(bookID: copy.id.uuidString)
            XCTAssertEqual(left != nil, sync != "missing", sync)
            if let left { pending.remove(left) }
        }
    }

    func testImportKeepsAWaitingSyncWhenLookupFails() async throws {
        let context = try library()
        let copy = try demoBook(in: context, name: "copy", audio: false)
        let segments = try await segments(of: copy)
        var entry = waitingEntry(bookID: "", wordList: SyncBackup.wordListSHA256(segments))
        entry.stage = .waitingForEbook
        entry.bookId = nil
        let item = try pending.save(entry, state: LibraryBackupState(), syncData: nil, cover: nil)
        try FileManager.default.createSymbolicLink(at: item.syncURL, withDestinationURL: item.syncURL)

        await LibraryBackupPending.afterImport(of: copy, segments: segments, context: context)
        XCTAssertEqual(pending.all().map(\.entry.stage), [.waitingForEbook])
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: item.syncURL.path), item.syncURL.path)
    }

    /// Section 8: an entry whose state this build cannot read is never
    /// replaced or removed, an import included.
    func testAnImportLeavesAnEntryWithAnUnreadableStateAlone() async throws {
        let wordList = try await demoWordList()
        let entry = PendingBackupEntry(
            receivedAt: .now, backupCreatedAt: .now, stage: .waitingForEbook, bookId: nil, title: "The Selfish Giant",
            fingerprint: .init(wordListSha256: wordList, ebookFileSha256: nil), placesChoice: .keepMine, reason: nil
        )
        let item = try pending.save(entry, state: LibraryBackupState(), syncData: Data("sync".utf8), cover: nil)
        let damaged = Data("{ damaged".utf8)
        try damaged.write(to: item.stateURL)
        let context = try library()
        let source = directory.appendingPathComponent("again.epub")
        try FileManager.default.copyItem(at: demo("demo-book", "epub"), to: source)
        let imported = try await ImportService(modelContext: context).importBook(from: source)
        importedBooks.append((imported, context))
        XCTAssertTrue(notices.isEmpty, "nothing was restored")
        XCTAssertEqual(pending.all().map(\.entry.stage), [.waitingForEbook])
        XCTAssertEqual(try Data(contentsOf: item.stateURL), damaged)
        XCTAssertEqual(try Data(contentsOf: item.syncURL), Data("sync".utf8))
    }

    /// The demo book comes with its own audio and baked alignment, so an
    /// entry that found it on import settles there instead of waiting.
    func testInstallingTheDemoBookSettlesItsWaitingEntry() async throws {
        let first = try library()
        let original = try demoBook(in: first, name: "original", aligned: true)
        let syncData = try await SyncBackupExporter.data(for: original)
        let entry = PendingBackupEntry(
            receivedAt: .now, backupCreatedAt: .now, stage: .waitingForEbook, bookId: nil, title: "The Selfish Giant",
            fingerprint: .init(wordListSha256: try await demoWordList(), ebookFileSha256: nil), placesChoice: .keepMine, reason: nil
        )
        try pending.save(entry, state: LibraryBackupState(), syncData: syncData, cover: nil)
        let second = try library()
        let book = try await ImportService(modelContext: second).installDemoBook(
            epub: demo("demo-book", "epub"), audio: demo("demo-book", "m4b"), alignment: demo("demo-alignment", "json")
        )
        importedBooks.append((book, second))
        XCTAssertNotNil(book.resolvedAlignmentMapURL)
        XCTAssertEqual(pending.all().map(\.entry.stage), [], "no entry is left waiting for the demo's audio")
    }

    // MARK: - Finding 3: the model's busy state and the picked file's scope

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !condition() {
            XCTAssertLessThan(Date(), end, "timed out waiting for \(what)")
            if Date() >= end { throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @MainActor private final class Handoff {
        var state: (panelOpen: Bool, busy: Bool)?
    }

    /// The finished backup waits for the save panel for a beat: the model
    /// stays busy through that gap, so nothing else can start.
    func testTheModelStaysBusyBetweenTheBackupAndTheSavePanel() async throws {
        let context = try library()
        _ = try demoBook(in: context, name: "original")
        let model = LibraryBackupModel()
        let backing = service(context)
        defer { model.finishExport(nil, service: backing) }
        // Read at the handoff itself, not when a poll next wakes: the task
        // queued here runs as soon as the backup's task first suspends.
        let handoff = Handoff()
        withObservationTracking { _ = model.exporting } onChange: {
            Task { @MainActor in handoff.state = (model.showExporter, model.isBusy) }
        }
        model.backUp(backing)
        try await waitUntil("the staged backup") { handoff.state != nil }
        XCTAssertEqual(handoff.state?.panelOpen, false, "this is the gap before the panel opens")
        XCTAssertEqual(handoff.state?.busy, true, "a second backup or restore could start here")
        try await waitUntil("the save panel") { model.showExporter }
    }

    /// Swiping the summary sheet down ends the picked file's access.
    func testSwipingTheRestoreSummaryDownEndsTheFilesScope() async throws {
        let context = try library()
        let model = LibraryBackupModel()
        var started: [URL] = []
        var stopped: [URL] = []
        model.startScope = { started.append($0); return true }
        model.stopScope = { stopped.append($0) }
        let url = try fixture("data-only.echoleaf-backup")
        model.picked(.success(url), service: service(context))
        try await waitUntil("the summary") { if case .preview? = model.sheet { true } else { false } }
        XCTAssertEqual(started, [url])
        XCTAssertTrue(stopped.isEmpty, "still needed for the restore")
        model.sheet = nil
        XCTAssertEqual(stopped, [url])
    }
}
