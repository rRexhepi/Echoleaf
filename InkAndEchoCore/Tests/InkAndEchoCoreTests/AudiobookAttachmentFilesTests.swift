import Foundation
import SwiftData
import Testing
@testable import InkAndEchoCore

@Suite("Audiobook attachment rollback")
struct AudiobookAttachmentFilesTests {
    private enum SaveFailure: Error { case simulated }

    @MainActor
    @Test(arguments: [true, false])
    func replacingAttachmentResetsPositionOnlyOnSuccessfulSave(failSave: Bool) throws {
        let directory = try makeBookDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let audio = directory.appendingPathComponent("audiobook.m4a")
        let incoming = directory.appendingPathComponent("incoming.m4a")
        let alignment = directory.appendingPathComponent("alignment.json")
        for (url, text) in [(audio, "old"), (incoming, "new"), (alignment, "alignment")] {
            try Data(text.utf8).write(to: url)
        }

        let schema = Schema(versionedSchema: InkAndEchoSchemaV3.self)
        let container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        ])
        let context = container.mainContext
        let book = Book(title: "Book", author: "Author", audiobookFileURL: audio, alignmentMapURL: alignment,
                        totalDurationSeconds: 128)
        let time = Date(timeIntervalSince1970: 1_000)
        let progress = ReadingProgress(book: book, currentCFI: "chapter", currentAudioSeconds: 42,
                                       currentPageIndex: 3, firstWordIndex: 70, lastReadAt: time)
        context.insert(book)
        context.insert(progress)
        book.progress = progress
        try context.save()

        do {
            try AudiobookAttachmentFiles.install(audio: incoming, at: audio, sidecars: [(nil, alignment)]) {
                try book.commitAudiobookAttachment(at: audio, duration: 64) {
                    #expect(progress.currentAudioSeconds == 0)
                    if failSave { throw SaveFailure.simulated }
                    try context.save()
                }
            }
            #expect(!failSave)
        } catch SaveFailure.simulated {
            #expect(failSave)
        }

        #expect(try String(contentsOf: audio, encoding: .utf8) == (failSave ? "old" : "new"))
        #expect(FileManager.default.fileExists(atPath: alignment.path) == failSave)
        #expect(book.alignmentMapURL == (failSave ? alignment : nil))
        #expect(book.totalDurationSeconds == (failSave ? 128 : 64))

        let reloaded = ModelContext(container)
        let saved = try #require(reloaded.fetch(FetchDescriptor<ReadingProgress>()).first)
        #expect(progress.currentAudioSeconds == (failSave ? 42 : 0))
        #expect(saved.currentAudioSeconds == progress.currentAudioSeconds)
        #expect(saved.currentCFI == "chapter")
        #expect(saved.currentPageIndex == 3)
        #expect(saved.firstWordIndex == 70)
        #expect(saved.lastReadAt == time)
    }

    @Test(arguments: [true, false])
    func failedSaveRestoresAudioAndSidecars(sameExtension: Bool) throws {
        let book = try makeBookDirectory()
        defer { try? FileManager.default.removeItem(at: book) }
        let attached = book.appendingPathComponent("audiobook.m4a")
        let destination = sameExtension ? attached : book.appendingPathComponent("audiobook.wav")
        let alignment = book.appendingPathComponent("alignment.json")
        let metadata = book.appendingPathComponent("chapters.json")
        let incoming = book.appendingPathComponent("incoming-audio")
        let incomingMetadata = book.appendingPathComponent("incoming-chapters")
        let originalFiles = [(attached, "attached"), (alignment, "alignment"), (metadata, "chapters")]
        for (url, text) in originalFiles + [(incoming, "new audio"), (incomingMetadata, "new chapters")] {
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        #expect(throws: SaveFailure.simulated) {
            try AudiobookAttachmentFiles.install(audio: incoming, at: destination, sidecars: [
                (nil, alignment), (incomingMetadata, metadata),
            ]) {
                #expect(try String(contentsOf: destination, encoding: .utf8) == "new audio")
                #expect(!FileManager.default.fileExists(atPath: alignment.path))
                throw SaveFailure.simulated
            }
        }
        for (url, text) in originalFiles {
            #expect(try String(contentsOf: url, encoding: .utf8) == text)
        }
        if !sameExtension { #expect(!FileManager.default.fileExists(atPath: destination.path)) }
    }

    @Test func cancelledBeforeCommitKeepsExistingAudioAndAlignment() async throws {
        let book = try makeBookDirectory()
        defer { try? FileManager.default.removeItem(at: book) }
        let audio = book.appendingPathComponent("audiobook.m4a")
        let alignment = book.appendingPathComponent("alignment.json")
        let incoming = book.appendingPathComponent("incoming-audio")
        for url in [audio, alignment, incoming] { try Data(url.lastPathComponent.utf8).write(to: url) }

        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try AudiobookAttachmentFiles.install(audio: incoming, at: audio, sidecars: [(nil, alignment)]) {
                Issue.record("A cancelled replacement reached the persistence step")
            }
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        for url in [audio, alignment, incoming] {
            #expect(try String(contentsOf: url, encoding: .utf8) == url.lastPathComponent)
        }
    }

    @Test func cleanupKeepsActivePreparationsAndRollbackFiles() throws {
        let book = try makeBookDirectory()
        defer { try? FileManager.default.removeItem(at: book) }
        let stale = AudiobookAttachmentFiles.preparationDirectory(in: book)
        let active = AudiobookAttachmentFiles.preparationDirectory(in: book)
        let legacyBackup = book.appendingPathComponent("attach-\(UUID().uuidString)", isDirectory: true)
        let backup = book.appendingPathComponent("attach-backup-\(UUID().uuidString)", isDirectory: true)
        let files = FileManager.default
        for directory in [stale, active, legacyBackup, backup] {
            try files.createDirectory(at: directory, withIntermediateDirectories: false)
            try Data("audio".utf8).write(to: directory.appendingPathComponent("audio.m4a"))
        }
        AudiobookAttachmentFiles.discardAbandonedPreparations(in: book, keeping: [active])
        #expect(!files.fileExists(atPath: stale.path))
        for directory in [active, legacyBackup, backup] {
            #expect(files.fileExists(atPath: directory.appendingPathComponent("audio.m4a").path))
        }
    }

    @Test(arguments: [false, true])
    func audioCleanupKeepsTheAttachedFileThroughDirectoryAlias(aliasIsBookDirectory: Bool) throws {
        let directory = try makeBookDirectory()
        let files = FileManager.default
        defer { try? files.removeItem(at: directory) }
        let library = directory.appendingPathComponent("library", isDirectory: true)
        let book = library.appendingPathComponent("book", isDirectory: true)
        let alias = directory.appendingPathComponent("alias", isDirectory: true)
        try files.createDirectory(at: book, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: alias, withDestinationURL: aliasIsBookDirectory ? book : library)
        let aliasedBook = aliasIsBookDirectory ? alias : alias.appendingPathComponent("book", isDirectory: true)
        let keep = book.appendingPathComponent("audiobook.m4a")
        let remove = book.appendingPathComponent("audiobook.mp3")
        let chapters = book.appendingPathComponent("chapters.json")
        for url in [keep, remove, chapters] { try Data(url.lastPathComponent.utf8).write(to: url) }
        AudiobookAttachmentFiles.removeSupersededAudio(beside: aliasedBook.appendingPathComponent("audiobook.m4a"))
        #expect(files.fileExists(atPath: keep.path))
        #expect(!files.fileExists(atPath: remove.path))
        #expect(files.fileExists(atPath: chapters.path))
    }

    @Test func replacingLegacyUppercaseExtensionKeepsNewAudio() throws {
        let book = try makeBookDirectory()
        let files = FileManager.default
        defer { try? files.removeItem(at: book) }
        let old = book.appendingPathComponent("audiobook.M4B")
        let incoming = book.appendingPathComponent("incoming-audio")
        let attached = book.appendingPathComponent("audiobook.m4b")
        try Data("legacy audio".utf8).write(to: old)
        try Data("replacement".utf8).write(to: incoming)

        try AudiobookAttachmentFiles.install(audio: incoming, at: attached, sidecars: []) {}
        AudiobookAttachmentFiles.removeSupersededAudio(beside: attached)

        #expect(try Data(contentsOf: attached) == Data("replacement".utf8))
        #expect(try files.contentsOfDirectory(atPath: book.path).count == 1)
    }

    private func makeBookDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        return directory
    }
}
