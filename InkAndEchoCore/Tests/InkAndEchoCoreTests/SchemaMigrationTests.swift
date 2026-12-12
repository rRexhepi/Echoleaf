import Testing
import Foundation
import SwiftData
@testable import InkAndEchoCore

/// Open stores from both shipped schemas through the same migration plan as
/// the app. A recovery store cannot satisfy these assertions.
@Suite("Schema migration")
struct SchemaMigrationTests {
    @Test func twoBooksKeepIndependentPagesAndPlayheadsAcrossStoreReopen() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkandecho-resume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema([Book.self, Annotation.self, ReadingProgress.self])
        let configuration = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("library.store"))

        func openLibrary() throws -> ModelContext {
            ModelContext(try ModelContainer(for: schema, configurations: [configuration]))
        }

        do {
            let context = try openLibrary()
            let a = Book(title: "A", author: "Tester")
            let b = Book(title: "B", author: "Tester")
            context.insert(a)
            context.insert(b)
            for (book, chapter, page, word, audio) in [(a, "chapter-8", 12, 840, 42.5), (b, "chapter-2", 3, 120, 0)] {
                let progress = ReadingProgress(
                    book: book, currentCFI: chapter, currentAudioSeconds: audio,
                    currentPageIndex: page, firstWordIndex: word
                )
                context.insert(progress)
                book.progress = progress
                try context.save()
            }
        }

        let context = try openLibrary()
        let books = try context.fetch(FetchDescriptor<Book>(sortBy: [SortDescriptor(\.title)]))
        #expect(books.map { $0.progress?.currentCFI } == ["chapter-8", "chapter-2"])
        #expect(books.map { $0.progress?.currentPageIndex } == [12, 3])
        #expect(books.map { $0.progress?.firstWordIndex } == [840, 120])
        #expect(books.map { $0.progress?.currentAudioSeconds } == [42.5, 0])
    }

    @Test func v1StoreMigratesToCurrentWithDataIntact() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("inkandecho-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("test.store")

        // Write a store with the frozen V1 schema (what build 11 shipped).
        do {
            let v1 = Schema(versionedSchema: InkAndEchoSchemaV1.self)
            let container = try ModelContainer(
                for: v1,
                configurations: [ModelConfiguration(schema: v1, url: storeURL)]
            )
            let context = ModelContext(container)
            let book = InkAndEchoSchemaV1.Book(title: "Migrate Me", author: "Tester")
            context.insert(book)
            let progress = InkAndEchoSchemaV1.ReadingProgress(
                book: book, currentCFI: "c1", currentPageIndex: 7
            )
            context.insert(progress)
            book.progress = progress
            let note = InkAndEchoSchemaV1.Annotation(
                book: book, cfiStart: "c1#p2", cfiEnd: "c1#p2",
                kindRaw: "note", colorRaw: "amber", note: "survives"
            )
            context.insert(note)
            book.annotations.append(note)
            try context.save()
        }

        // Reopen with the current schema through the migration plan, as
        // `InkAndEchoApp.makeContainer()` runs on first launch after update.
        let current = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(
            for: current,
            migrationPlan: InkAndEchoMigrationPlan.self,
            configurations: [ModelConfiguration(schema: current, url: storeURL)]
        )
        let context = ModelContext(container)
        let books = try context.fetch(FetchDescriptor<Book>())

        #expect(books.count == 1)
        let book = try #require(books.first)
        #expect(book.title == "Migrate Me")
        #expect(book.progress?.currentPageIndex == 7)
        #expect(book.progress?.firstWordIndex == -1)   // V2 addition defaulted
        #expect(book.annotations.count == 1)
        #expect(book.annotations.first?.note == "survives")
    }

    @Test func v2StoreMigratesWithItsLocalWordAndAudioPosition() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.store")
        let lastRead = Date(timeIntervalSince1970: 1_800_000_000)
        let cover = Data(repeating: 11, count: 65_536)
        let bookID = UUID()

        do {
            let schema = Schema(versionedSchema: InkAndEchoSchemaV2.self)
            let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
            let context = ModelContext(container)
            let book = InkAndEchoSchemaV2.Book(id: bookID, title: "V2 book", author: "Tester", coverImageData: cover)
            let progress = InkAndEchoSchemaV2.ReadingProgress(
                book: book, currentCFI: "c4", currentAudioSeconds: 91.25,
                currentPageIndex: 12, firstWordIndex: 650, lastReadAt: lastRead
            )
            context.insert(book)
            context.insert(progress)
            book.progress = progress
            try context.save()
        }

        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(
            for: schema, migrationPlan: InkAndEchoMigrationPlan.self,
            configurations: [ModelConfiguration(schema: schema, url: url)]
        )
        let context = ModelContext(container)
        let book = try #require(try context.fetch(FetchDescriptor<Book>()).first)
        let progress = try #require(book.progress)
        #expect(book.id == bookID)
        #expect(book.coverImageData == cover)
        #expect(progress.book === book)
        #expect(progress.currentCFI == "c4")
        #expect(progress.currentPageIndex == 12)
        #expect(progress.firstWordIndex == 650)
        #expect(progress.savedAudioSeconds == 91.25)
        #expect(progress.savedPositionDate == lastRead)
        #expect(progress.readingPercent == nil)
    }

    @Test func v3StoreMigratesToV4WithAnnotationsAndProgressUnchanged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("library.store")
        let created = Date(timeIntervalSince1970: 1_800_000_123)
        let positionDate = Date(timeIntervalSince1970: 1_800_000_456)
        let bookID = UUID()

        do {
            let schema = Schema(versionedSchema: InkAndEchoSchemaV3.self)
            let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url)])
            let context = ModelContext(container)
            let book = InkAndEchoSchemaV3.Book(id: bookID, title: "V3 book", author: "Tester")
            let progress = InkAndEchoSchemaV3.ReadingProgress(
                book: book, currentCFI: "c2", currentAudioSeconds: 12.5, currentPageIndex: 3, firstWordIndex: 40
            )
            progress.bookWordIndex = 140
            progress.bookWordCount = 900
            progress.positionUpdatedAt = positionDate
            progress.audioPositionRecorded = true
            let note = InkAndEchoSchemaV3.Annotation(
                book: book, cfiStart: "c2#p1w3", cfiEnd: "c2#p1w5", kindRaw: "note", colorRaw: "rose",
                note: "kept", createdAt: created
            )
            note.sharedID = "SHARED-1"
            note.quoteStart = 4
            note.quoteEnd = 9
            context.insert(book)
            context.insert(progress)
            context.insert(note)
            book.progress = progress
            book.annotations.append(note)
            try context.save()
        }

        let schema = Schema(versionedSchema: InkAndEchoSchemaV4.self)
        let container = try ModelContainer(
            for: schema, migrationPlan: InkAndEchoMigrationPlan.self,
            configurations: [ModelConfiguration(schema: schema, url: url)]
        )
        let context = ModelContext(container)
        let book = try #require(try context.fetch(FetchDescriptor<Book>()).first)
        #expect(book.id == bookID)
        let progress = try #require(book.progress)
        #expect(progress.bookWordIndex == 140)
        #expect(progress.bookWordCount == 900)
        #expect(progress.positionUpdatedAt == positionDate)
        #expect(progress.savedAudioSeconds == 12.5)
        let note = try #require(book.annotations.first)
        #expect(note.kind == .note)
        #expect(note.color == .rose)
        #expect(note.note == "kept")
        #expect(note.createdAt == created)
        #expect(note.sharedID == "SHARED-1")
        #expect(note.quoteStart == 4 && note.quoteEnd == 9)
        #expect(note.updatedAt == nil)

        let edit = Date(timeIntervalSince1970: 1_800_001_000)
        note.editNote("kept", at: edit)
        #expect(note.updatedAt == nil)
        note.editNote("changed", at: edit)
        #expect(note.updatedAt == edit)
        note.editColor(.sage, at: edit.addingTimeInterval(5))
        #expect(note.color == .sage && note.updatedAt == edit.addingTimeInterval(5))
        try context.save()
    }
}
