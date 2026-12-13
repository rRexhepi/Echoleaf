import Foundation
import SwiftData
import SwiftUI
import XCTest
import InkAndEchoCore
@testable import InkAndEcho

@MainActor
final class AnnotationTransferTests: XCTestCase {
    private let alignment = AlignmentCoordinator(store: nil)
    private let input = AlignmentInput(segments: [
        TextSegment(id: "chapter-1", text: "Call me Ishmael."),
        TextSegment(id: "appendix-🌿", text: "Café\u{2009}déjà\u{00A0}vu."),
    ])
    private var directory: URL!
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let store = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("library.store"))
        container = try ModelContainer(for: schema, configurations: [store])
    }

    override func tearDown() async throws {
        container = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testLibraryCardsCanRenderAfterRemovingOneOfTwoCopies() throws {
        let kept = try makeBook("original")
        let removed = try makeBook("duplicate")
        removed.progress = ReadingProgress(book: removed, currentAudioSeconds: 42)
        try context.save()

        // Hold on to the same views across the save, as SwiftUI can do
        // when the query changes while the removal alert is dismissing.
        let cards = VStack(spacing: 0) {
            BookCard(book: removed)
            ContinueCard(book: removed, onOpen: {})
            BookCard(book: kept)
        }.frame(width: 180)
        let keptOnly = BookCard(book: kept).frame(width: 180)
        let expected = try XCTUnwrap(ImageRenderer(content: keptOnly).cgImage)
        let before = try XCTUnwrap(ImageRenderer(content: cards).cgImage)
        XCTAssertGreaterThan(before.height, expected.height)

        try ImportService(modelContext: context).deleteBook(removed)
        XCTAssertEqual(try context.fetch(FetchDescriptor<Book>()).map(\.id), [kept.id])
        let after = try XCTUnwrap(ImageRenderer(content: cards).cgImage)
        XCTAssertEqual(after.height, expected.height)
    }

    func testLibraryRemovalOffersOnlyTheMostCompleteAvailableBackup() throws {
        let book = try makeBook("removal-options")
        XCTAssertNil(LibraryBookRemoval(book: book).backup)

        let mark = Annotation(cfiStart: "chapter-1#p0", cfiEnd: "chapter-1#p0", kind: .note, note: "Keep this")
        context.insert(mark)
        book.annotations.append(mark)
        XCTAssertEqual(LibraryBookRemoval(book: book).backup, .annotations)

        let map = directory.appendingPathComponent("alignment.json")
        try demoData("demo-alignment", extension: "json").write(to: map)
        book.alignmentMapURL = map
        XCTAssertEqual(LibraryBookRemoval(book: book).backup, .sync)
        XCTAssertNil(LibraryBookRemoval(book: book, didExport: true).backup)
    }

    func testLibrarySyncBackupRestoresMapPlaceAndAnnotations() async throws {
        let original = try makeBook("library-export")
        let restored = try makeBook("library-restore")
        let ebook = try demoData("demo-book", extension: "epub")
        let audio = try demoData("demo-book", extension: "m4b")
        for book in [original, restored] {
            try ebook.write(to: XCTUnwrap(book.ebookFileURL))
            try audio.write(to: XCTUnwrap(book.audiobookFileURL))
        }
        let mapURL = try XCTUnwrap(original.resolvedEbookURL).deletingLastPathComponent().appendingPathComponent("alignment.json")
        try demoData("demo-alignment", extension: "json").write(to: mapURL)
        original.alignmentMapURL = mapURL

        let ebookURL = try XCTUnwrap(restored.resolvedEbookURL)
        let importer = try XCTUnwrap(EBookImporterRegistry.importer(for: ebookURL))
        let segments = try await importer.importBook(from: ebookURL).segments
        let counts = segments.map { tokenizeWords($0.text).count }
        let chapter = try XCTUnwrap(counts.firstIndex { $0 >= 3 })
        let bookWord = counts.prefix(chapter).reduce(0, +) + 1
        let segmentID = segments[chapter].id
        let progress = ReadingProgress(book: original, currentAudioSeconds: 2.25)
        progress.recordReadingPosition(
            segmentID: segmentID, page: 0, word: 1, visibleBookWord: bookWord,
            wordCount: counts.reduce(0, +), opening: false
        )
        context.insert(progress)
        original.progress = progress
        let locator = Annotation.locator(segmentID: segmentID, paragraphIndex: 0)
        let mark = Annotation(cfiStart: locator, cfiEnd: locator, kind: .note, note: "Keep this")
        context.insert(mark)
        original.annotations.append(mark)
        try context.save()

        let backupOption = try XCTUnwrap(LibraryBookRemoval(book: original).backup)
        let document = try await backupOption.document(for: original)
        XCTAssertEqual(document.fileName, SyncBackup.fileName(for: original.title))
        let exportURL = directory.appendingPathComponent(document.fileName)
        try document.data.write(to: exportURL)

        let service = AlignmentService(modelContext: context)
        let result = try await service.importSyncBackup(from: exportURL, for: restored, input: AlignmentInput(segments: segments), alignment: alignment)
        let place = try XCTUnwrap(result.publishedSync?.place)
        XCTAssertTrue(alignment.beginBookFileOperation(for: restored.id))
        defer { alignment.endBookFileOperation(for: restored.id) }
        XCTAssertEqual(service.commitBackupPlace(place, to: restored), .applied(place, audioSeconds: 2.25))
        XCTAssertFalse(result.failed)
        XCTAssertEqual(restored.progress?.bookWordIndex, bookWord)
        XCTAssertEqual(restored.progress?.savedAudioSeconds, 2.25)
        XCTAssertEqual(restored.annotations.map(\.note), ["Keep this"])
        XCTAssertNotNil(restored.resolvedAlignmentMapURL)
    }

    func testStandaloneImportPersistsExportsExactlyAndOnlyAdds() async throws {
        let book = try makeBook("a")
        let file = try fixtureURL("annotations-shared")
        let service = AnnotationTransferService(modelContext: context)

        let first = try await service.importFile(from: file, for: book, segments: input.segments)
        XCTAssertEqual(first.message, "Added 4 highlights and notes")
        XCTAssertEqual(book.annotations.count, 4)
        XCTAssertEqual(try stored(for: book).count, 4)
        let exporter = AnnotationExporter(book: book, segments: input.segments)
        // Writing again reuses the same two paths.
        let written = try await exporter.jsonFileURL()
        let rewritten = try await exporter.jsonFileURL()
        XCTAssertEqual(written, rewritten)
        XCTAssertEqual(written.lastPathComponent, "Fixture annotations.json")
        XCTAssertEqual(try exporter.markdownFileURL(), try exporter.markdownFileURL())
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: written.deletingLastPathComponent().path).count, 2
        )
        // A replaced run writes nothing over the newer file.
        try Data("newer".utf8).write(to: written)
        let replaced = Task { @MainActor in try await exporter.jsonFileURL() }
        replaced.cancel()
        let result = await replaced.result
        XCTAssertThrowsError(try result.get())
        XCTAssertEqual(try Data(contentsOf: written), Data("newer".utf8))
        let exported = try await exporter.jsonData()
        XCTAssertEqual(try items(exported), try items(Data(contentsOf: file)))

        let again = try await service.importFile(from: file, for: book, segments: input.segments)
        XCTAssertEqual(again.message, "Added 0 highlights and notes, 4 were already here")
        XCTAssertEqual(try stored(for: book).count, 4)

        // A deleted item comes back. The others are left alone.
        let removed = try XCTUnwrap(book.annotations.first { $0.kind == .note })
        context.delete(removed)
        try context.save()
        let kept = try XCTUnwrap(book.annotations.first { $0.kind == .bookmark })
        kept.color = .plum
        try context.save()
        let restored = try await service.importFile(from: file, for: book, segments: input.segments)
        XCTAssertEqual(restored.message, "Added 1 highlight or note, 3 were already here")
        XCTAssertEqual(try stored(for: book).count, 4)
        XCTAssertEqual(kept.color, .plum)

        // The same ids in a second copy of the book never move the first one's rows.
        let copy = try makeBook("b")
        let other = try await service.importFile(from: file, for: copy, segments: input.segments)
        XCTAssertEqual(other.added, 4)
        XCTAssertEqual(try stored(for: book).count, 4)
        XCTAssertEqual(try stored(for: copy).count, 4)

        // A sync backup gives only its annotations here.
        let backup = try makeBook("c")
        let fromBackup = try await service.importFile(
            from: fixtureURL("sync-backup-annotations.inkecho-sync"), for: backup, segments: input.segments
        )
        XCTAssertEqual(fromBackup.added, 4)
        XCTAssertNil(backup.progress)
        XCTAssertNil(backup.alignmentMapURL)
    }

    func testSyncBackupCarriesAnnotationsBesideProgress() async throws {
        let service = AlignmentService(modelContext: context)
        let file = try fixtureURL("sync-backup-annotations.inkecho-sync")
        let book = try makeBook("a")

        var first = try await service.importSyncBackup(from: file, for: book, input: input, alignment: alignment)
        let place = try XCTUnwrap(first.publishedSync?.place)
        XCTAssertNil(book.progress)
        first.progress = service.commitBackupPlace(place, to: book)
        XCTAssertEqual(first.progress, .applied(place, audioSeconds: nil))
        XCTAssertEqual(first.notice, "Sync backup restored.\n\(place.restoredNotice)\nAdded 4 highlights and notes")
        XCTAssertEqual(try stored(for: book).count, 4)
        let exported = try await SyncBackupExporter.data(for: book, input: input)
        XCTAssertEqual(try items(exported), try items(Data(contentsOf: file)))

        // A kept place neither stops the merge nor hides the other lines.
        let progress = try XCTUnwrap(book.progress)
        progress.positionUpdatedAt = Date(timeIntervalSince1970: 1_900_000_000)
        context.delete(try XCTUnwrap(book.annotations.first { $0.kind == .bookmark }))
        try context.save()
        let kept = try await service.importSyncBackup(from: file, for: book, input: input, alignment: alignment)
        XCTAssertEqual(kept.progress, .unchanged)
        XCTAssertEqual(kept.notice, """
        Sync backup restored.
        Added 1 highlight or note, 3 were already here
        """)

        // An old file imports as before and says nothing about annotations.
        let old = try await service.importSyncBackup(
            from: fixtureURL("sync-backup.inkecho-sync"), for: book, input: input, alignment: alignment
        )
        XCTAssertNil(old.annotations)
        XCTAssertEqual(old.notice, "Sync backup restored.")
        XCTAssertEqual(try stored(for: book).count, 4)

        // Different words: annotations still import where their text is found.
        let changed = AlignmentInput(segments: [
            TextSegment(id: "chapter-1", text: "Do call me Ishmael."), input.segments[1],
        ])
        let other = try makeBook("b")
        let remapped = try await service.importSyncBackup(from: file, for: other, input: changed, alignment: alignment)
        // Row 27: the sync is rebuilt, but the place does not match this text.
        XCTAssertNotNil(remapped.publishedSync)
        XCTAssertNil(remapped.publishedSync?.place)
        XCTAssertEqual(
            remapped.annotations,
            .merged(AnnotationImportSummary(added: 3, alreadyHere: 0, unplaced: 1))
        )
        XCTAssertEqual(
            try stored(for: other).first { $0.sharedID == "6F1B2C34-9A1D-4E5B-8C7F-0123456789AB" }?.cfiStart,
            "chapter-1#p0w2"
        )

        let plain = try makeBook("c")
        _ = try await service.importSyncBackup(from: fixtureURL("sync-backup.inkecho-sync"), for: plain, input: input, alignment: alignment)
        let without = try await SyncBackupExporter.data(for: plain, input: input)
        XCTAssertNil(try object(without)["annotations"])
    }

    func testAnnotationsStillImportWhenOnlyTheTextCannotBeSynced() async throws {
        let service = AlignmentService(modelContext: context)
        let changed = AlignmentInput(segments: [
            TextSegment(id: "chapter-1", text: "Do call me Ishmael."), input.segments[1],
        ])
        let cases: [(name: String, transcript: Any?, error: SyncBackupError)] = [
            ("none", nil, .bookMismatchWithoutTranscript),
            ("unusable", ["modelIdentifier": "openai_whisper-base.en", "words": [["zzz", 0, 1]]], .unusableTranscript),
        ]
        for (name, transcript, error) in cases {
            let file = try backup(name) { $0["transcript"] = transcript }
            let book = try makeBook(name)
            let result = try await service.importSyncBackup(from: file, for: book, input: changed, alignment: alignment)
            XCTAssertEqual(result.notice, """
            \(try XCTUnwrap(error.errorDescription))
            Added 3 highlights and notes, 1 could not be placed
            """)
            XCTAssertTrue(result.failed)
            XCTAssertNil(book.alignmentMapURL)
            XCTAssertNil(book.progress)
            XCTAssertEqual(try stored(for: book).count, 3)
        }

        // Another recording: nothing at all is imported.
        let other = try makeBook("other-audio")
        try Data("another recording".utf8).write(to: try XCTUnwrap(other.audiobookFileURL))
        let mismatch = try backup("mismatch") { $0["transcript"] = nil }
        await assertThrows(.audioMismatch) {
            _ = try await service.importSyncBackup(from: mismatch, for: other, input: changed, alignment: alignment)
        }
        XCTAssertEqual(try stored(for: other).count, 0)

        // Nothing to keep: the error stays an error.
        let bare = try backup("bare") { $0["transcript"] = nil; $0["annotations"] = nil }
        let plain = try makeBook("bare")
        await assertThrows(.bookMismatchWithoutTranscript) {
            _ = try await service.importSyncBackup(from: bare, for: plain, input: changed, alignment: alignment)
        }
    }

    func testExportNeverOffersAFileOlderThanTheList() async {
        let files = AnnotationExportFiles()
        let old = URL(fileURLWithPath: "/tmp/old")
        let new = URL(fileURLWithPath: "/tmp/new")
        await files.prepare(for: ["a"], markdown: { old }, json: { old })
        XCTAssertEqual(files.files(for: ["a"])?.json, old)
        // The marks changed, even before anything was rewritten.
        XCTAssertNil(files.files(for: ["a", "b"]))

        // Hold the next JSON back, as hashing a long book would.
        let (held, release) = AsyncStream<URL>.makeStream()
        let (started, signal) = AsyncStream<Void>.makeStream()
        let slow = Task { @MainActor in
            await files.prepare(for: ["a", "b"], markdown: { old }, json: {
                signal.yield()
                var urls = held.makeAsyncIterator()
                return await urls.next()
            })
        }
        for await _ in started { break }
        XCTAssertNil(files.files(for: ["a", "b"]))

        // A newer run finishes first, and the older one must not replace it.
        await files.prepare(for: ["c"], markdown: { new }, json: { new })
        release.yield(old)
        await slow.value
        XCTAssertEqual(files.files(for: ["c"]), .init(markdown: new, json: new))

        // Neither file could be written: there is nothing to offer.
        await files.prepare(for: ["d"], markdown: { nil }, json: { nil })
        XCTAssertNil(files.files(for: ["d"]))
        await files.prepare(for: ["e"], markdown: { new }, json: { nil })
        XCTAssertEqual(files.files(for: ["e"]), .init(markdown: new, json: nil))
    }

    func testARestoreFromElsewhereChangesWhatTheExportIsMadeFrom() async throws {
        let book = try makeBook("a")
        let empty = AnnotationExporter.contents(of: book.annotations)
        _ = try await AlignmentService(modelContext: context).importSyncBackup(
            from: fixtureURL("sync-backup-annotations.inkecho-sync"), for: book, input: input, alignment: alignment
        )
        let restored = AnnotationExporter.contents(of: book.annotations)
        XCTAssertNotEqual(restored, empty)
        XCTAssertEqual(AnnotationExporter.contents(of: book.annotations.reversed()), restored)
        try XCTUnwrap(book.annotations.first { $0.kind == .note }).note = "edited"
        XCTAssertNotEqual(AnnotationExporter.contents(of: book.annotations), restored)
    }

    private func backup(_ name: String, edit: (inout [String: Any]) -> Void) throws -> URL {
        let data = try Data(contentsOf: fixtureURL("sync-backup-annotations.inkecho-sync"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        edit(&json)
        let url = directory.appendingPathComponent("\(name).inkecho-sync.json")
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        return url
    }

    private func assertThrows(
        _ expected: SyncBackupError, _ work: () async throws -> Void, line: UInt = #line
    ) async {
        do {
            try await work()
            XCTFail("Expected \(expected)", line: line)
        } catch {
            XCTAssertEqual(error as? SyncBackupError, expected, line: line)
        }
    }

    private func makeBook(_ name: String) throws -> Book {
        let folder = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ebook = folder.appendingPathComponent("book.epub")
        let audio = folder.appendingPathComponent("audiobook.m4b")
        try Data().write(to: ebook)
        try Data("fixture audio".utf8).write(to: audio)
        let book = Book(title: "Fixture", author: "Test Author", ebookFileURL: ebook, audiobookFileURL: audio)
        context.insert(book)
        try context.save()
        return book
    }

    /// What is really on disk, read through a fresh context.
    private func stored(for book: Book) throws -> [Annotation] {
        let id = book.id
        return try ModelContext(container).fetch(FetchDescriptor<Annotation>()).filter { $0.book?.id == id }
    }

    private func object(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    private func items(_ data: Data) throws -> NSArray {
        try XCTUnwrap(object(data)["annotations"] as? NSArray)
    }

    private func fixtureURL(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
    }

    private func demoData(_ name: String, extension fileExtension: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: name, withExtension: fileExtension)))
    }
}
