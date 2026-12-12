import Foundation
import Testing
@testable import InkAndEchoCore

/// FORMAT revision 3: the validation block of section 3, the limits and
/// media rules of section 9, and the settings rule for own-family keys.
@Suite("Library backup format revision 3")
struct LibraryBackupRevision3Tests {
    private func open(_ items: [ZipBytes.Item]) throws -> LibraryBackupReader {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        let url = directory.appendingPathComponent("case.echoleaf-backup")
        try ZipBytes.make(items).write(to: url)
        return try LibraryBackupReader(url: url)
    }

    private func refuses(_ items: [ZipBytes.Item]) -> Bool {
        do {
            _ = try open(items)
            return false
        } catch {
            return error as? LibraryBackupError == .notValid
        }
    }

    private func manifest(_ fields: String, books: String = "[]") throws -> LibraryBackupManifest {
        try LibraryBackupManifest.decode(Data("""
        {"format":"echoleaf-library-backup",\(fields)"createdAt":"2026-12-12T10:00:00.000Z","contents":"data","books":\(books)}
        """.utf8))
    }

    // MARK: - Section 3 validation

    @Test func manifestRules() throws {
        let plain = try manifest(#""formatVersion":1,"#)
        #expect(plain.platform == "", "app is optional")
        #expect(plain.settingsIncluded == false, "settingsIncluded missing means false")
        #expect(throws: LibraryBackupError.notValid) { try manifest(#""formatVersion":2.0,"#) }
        #expect(throws: LibraryBackupError.notValid) { try manifest(#""formatVersion":1.5,"#) }
        #expect(throws: LibraryBackupError.newerVersion) { try manifest(#""formatVersion":2,"#) }
        #expect(throws: LibraryBackupError.notValid) {
            try LibraryBackupManifest.decode(Data(#"{"format":"echoleaf-library-backup","formatVersion":1,"createdAt":"2026-12-12T10:00:00.000Z","contents":"data","books":{}}"#.utf8))
        }
    }

    @Test func bookEntryRules() throws {
        let h = ZipBytes.hashA
        func one(_ body: String) throws -> LibraryBackupManifest {
            try manifest(#""formatVersion":1,"#, books: "[\(body)]")
        }
        let base = #""key":"k","fingerprint":{"wordListSha256":"\#(h)"},"ebook":{"extension":"epub"}"#
        #expect(try one("{\(base),\"author\":\"A\"}").malformedBooks.count == 1, "title is required")
        #expect(try one("{\(base),\"title\":\"T\"}").malformedBooks.count == 1, "author is required")
        #expect(try one("{\(base),\"title\":\"T\",\"author\":7}").malformedBooks.count == 1, "author must be a string")
        let empty = try one("{\(base),\"title\":\"T\",\"author\":\"\"}")
        #expect(empty.books.first?.author == "", "author may be empty")
        #expect(empty.books.first?.hasSync == false, "hasSync defaults to false")
        #expect(try one("{\(base),\"title\":\"T\",\"author\":\"A\",\"hasSync\":\"yes\"}").malformedBooks.count == 1)
        let audio = #""audio":{"sha256":"\#(h)","durationSeconds":1,"extension":"m4b"}"#
        let noName = try one("{\(base),\"title\":\"T\",\"author\":\"A\",\(audio)}")
        #expect(noName.books.first?.audio != nil)
        #expect(noName.books.first?.audio?.originalFileName == nil, "missing means absent")
        let files = #""files":{"ebook":{"path":"files/k/book.epub","sha256":"\#(h)"}}"#
        let filesBook = try LibraryBackupManifest.decode(Data("""
        {"format":"echoleaf-library-backup","formatVersion":1,"createdAt":"2026-12-12T10:00:00.000Z",
         "contents":"data+files","books":[{\(base),"title":"T","author":"A",\(files)}]}
        """.utf8))
        #expect(filesBook.malformedBooks.count == 1, "files bytes are required")
    }

    @Test func aFlutterSourceHashIsReadAndWritten() throws {
        let h = ZipBytes.hashA
        let b = String(repeating: "b", count: 64)
        let m = try manifest(#""formatVersion":1,"#, books: #"[{"key":"k","title":"T","author":"A","fingerprint":{"wordListSha256":"\#(h)","ebookFileSha256":"\#(h)","ebookSourceSha256":"\#(b)"},"ebook":{"extension":"epub"}}]"#)
        #expect(m.books.first?.ebookSourceSha256 == b)
        let again = try LibraryBackupManifest.decode(m.encoded())
        #expect(again.books.first?.ebookSourceSha256 == b)
    }

    // MARK: - Section 9 limits, with synthetic central-directory sizes

    @Test func onlyManifestSettingsAndStatesCountTowardTheTotal() throws {
        let mib: UInt32 = 1 << 20
        let keys = ["a", "b", "c"]
        let m = ZipBytes.item("manifest.json", String(decoding: ZipBytes.manifest(books: keys.map { ZipBytes.book($0) }), as: UTF8.self))
        // Sync files, covers and unknown entries of any declared size are not totalled.
        let large = [
            ZipBytes.item("library/a/sync.inkecho-sync.json", stated: 600 * mib),
            ZipBytes.item("library/b/sync.inkecho-sync.json", stated: 600 * mib),
            ZipBytes.item("library/c/cover.jpg", stated: 600 * mib),
            ZipBytes.item("notes/huge.bin", stated: 900 * mib),
        ]
        #expect(!refuses([m] + large))
        let twoStates = (0..<2).map { ZipBytes.item("library/\(keys[$0])/state.json", stated: 120 * mib) }
        #expect(!refuses([m] + twoStates))
        let threeStates = keys.map { ZipBytes.item("library/\($0)/state.json", stated: 90 * mib) }
        #expect(refuses([m] + threeStates), "270 MiB of state.json is over 256 MiB")
    }

    @Test func twentyEntriesPerBookAndFiveThousandBooks() throws {
        let m = ZipBytes.item("manifest.json", String(decoding: ZipBytes.manifest(books: [ZipBytes.book("a")]), as: UTF8.self))
        let twenty = (0..<20).map { ZipBytes.item("library/a/extra-\($0).json") }
        #expect(!refuses([m] + twenty))
        #expect(refuses([m] + twenty + [ZipBytes.item("files/a/extra.bin")]), "21 entries of one book")
        // Entries under a key that is not in the manifest are unknown entries.
        #expect(!refuses([m] + (0..<30).map { ZipBytes.item("library/zz/extra-\($0).json") }))

        let books = (0..<LibraryBackup.Limits.books).map { ZipBytes.book("k\($0)") }
        let full = try LibraryBackupManifest.decode(ZipBytes.manifest(books: books))
        #expect(full.books.count == LibraryBackup.Limits.books)
        #expect(throws: LibraryBackupError.notValid) {
            try LibraryBackupManifest.decode(ZipBytes.manifest(books: books + [ZipBytes.book("one-more")]))
        }
    }

    @Test func mediaMustBeStoredAtTheirStatedSizeAndNotOverlap() throws {
        let h = ZipBytes.hashA
        let ebook = "EPUBDATA"
        let files = #","files":{"ebook":{"path":"files/a/book.epub","bytes":\#(ebook.utf8.count),"sha256":"\#(h)"}}"#
        let m = ZipBytes.item("manifest.json", String(decoding: ZipBytes.manifest(books: [ZipBytes.book("a", extra: files)], contents: "data+files"), as: UTF8.self))
        let state = ZipBytes.item("library/a/state.json", #"{"stateVersion":1}"#)
        #expect(!refuses([m, state, ZipBytes.item("files/a/book.epub", ebook)]))
        #expect(refuses([m, state, ZipBytes.item("files/a/book.epub", ebook, method: 8)]), "a Deflated files/ entry")
        #expect(refuses([m, state, ZipBytes.item("files/x/other.bin", "x", method: 8)]), "any Deflated files/ entry")
        #expect(refuses([m, state, ZipBytes.item("files/a/book.epub", ebook, stated: 7)]), "size differs from bytes")
        var overlap = ZipBytes.item("notes/also-state.json", #"{"stateVersion":1}"#)
        overlap.sharesHeaderOf = 1
        #expect(refuses([m, state, ZipBytes.item("files/a/book.epub", ebook), overlap]), "two entries share data")
    }

    // MARK: - hasSync clarification

    @Test func hasSyncWithTheSyncMissingOrForAnotherRecording() throws {
        let sync = try Data(contentsOf: #require(Bundle.module.url(
            forResource: "sync-backup.inkecho-sync", withExtension: "json", subdirectory: "Resources"
        )))
        let audio = #","audio":{"sha256":"\#(ZipBytes.hashA)","durationSeconds":1,"extension":"m4b"},"hasSync":true"#
        let m = ZipBytes.item("manifest.json", String(decoding: ZipBytes.manifest(books: [ZipBytes.book("a", extra: audio)]), as: UTF8.self))
        let state = ZipBytes.item("library/a/state.json", #"{"stateVersion":1}"#)
        let missing = try open([m, state])
        #expect(throws: LibraryBackupSkipped(title: "Book a", reason: LibraryBackupReader.Reason.syncMissing)) {
            try missing.sync(for: missing.manifest.books[0])
        }
        let other = try open([m, state, ZipBytes.Item(name: Array("library/a/sync.inkecho-sync.json".utf8), data: sync)])
        #expect(throws: LibraryBackupSkipped(title: "Book a", reason: LibraryBackupReader.Reason.syncAudioDiffers)) {
            try other.sync(for: other.manifest.books[0])
        }
        #expect(try other.state(for: other.manifest.books[0]).annotations.isEmpty, "the book itself still restores")
    }

    // MARK: - Settings (section 6)

    @Test func anOwnFamilyKeyWithAValueThisBuildCannotUseIsKept() {
        let name = "rev3-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { UserDefaults().removePersistentDomain(forName: name) }
        let file = LibraryBackupSettingsFile(platform: ["apple": ["inkandecho.librarySort": .string("author"), "inkandecho.backgroundAudio": .bool(true)]])
        LibraryBackupSettings.apply(file, to: defaults) { _ in true }
        #expect(defaults.object(forKey: "inkandecho.librarySort") == nil)
        #expect(defaults.bool(forKey: "inkandecho.backgroundAudio"))
        let export = LibraryBackupSettings.export(from: defaults) { _ in true }
        #expect(export.platform["apple"]?["inkandecho.librarySort"] == .string("author"))
    }

    // MARK: - A writer never writes what its readers refuse

    private func source(key: String, in directory: URL, sync: Data? = nil) throws -> LibraryBackupBookSource {
        let ebook = directory.appendingPathComponent("\(key).epub")
        try Data(repeating: 1, count: 64).write(to: ebook)
        let audio = directory.appendingPathComponent("\(key).wav")
        try Data(repeating: 2, count: 64).write(to: audio)
        return LibraryBackupBookSource(
            key: key, title: "Book \(key)", author: "A", addedAt: nil, lastReadAt: nil, wordListSha256: ZipBytes.hashA,
            ebookURL: ebook, audio: .init(url: audio, sha256: nil, durationSeconds: 1, originalFileName: "a.wav", partsSha256: nil),
            state: LibraryBackupState(), syncData: sync, cover: nil
        )
    }

    @Test func theWriterRefusesPastTheBooksLimitAndTheDataTotal() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var caps = LibraryBackupBuilder.Caps()
        caps.books = 1
        let few = try LibraryBackupBuilder(stagingURL: directory.appendingPathComponent("a.zip"), contents: .data, caps: caps)
        try few.add(source(key: "one", in: directory))
        #expect(throws: LibraryBackupError.libraryTooBig) { try few.add(source(key: "two", in: directory)) }

        caps = LibraryBackupBuilder.Caps()
        caps.dataTotal = 400
        let small = try LibraryBackupBuilder(stagingURL: directory.appendingPathComponent("b.zip"), contents: .data, caps: caps)
        try small.add(source(key: "one", in: directory))
        #expect(throws: LibraryBackupError.libraryTooBig) {
            _ = try small.finish(settings: nil, createdAt: .now, platform: "ios", appVersion: "1")
        }
        #expect(LibraryBackupError.libraryTooBig.localizedDescription
            == "This library has too much data for one backup here. Back up fewer books.")
    }

    @Test func theWriterLeavesOutAPartTooLargeForItsReader() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var caps = LibraryBackupBuilder.Caps()
        caps.sync = 10
        caps.ebook = 10
        let builder = try LibraryBackupBuilder(stagingURL: directory.appendingPathComponent("c.zip"), contents: .dataAndFiles, caps: caps)
        let reasons = try builder.add(source(key: "one", in: directory, sync: Data(repeating: 3, count: 100)))
        #expect(reasons == [LibraryBackup.tooLargeToInclude, LibraryBackup.tooLargeToInclude])
        #expect(LibraryBackup.tooLargeToInclude == "too large to include")
        let reader = try LibraryBackupReader(url: builder.finish(settings: nil, createdAt: .now, platform: "ios", appVersion: "1"))
        #expect(reader.manifest.books.first?.hasSync == false)
        #expect(reader.manifest.books.first?.files == nil)
    }

    // MARK: - Pending merge (section 8)

    @Test func aSecondBackupKeepsTheFirstFileHashAndTakesTheNewerChoice() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        let first = PendingBackupEntry(
            receivedAt: .now, backupCreatedAt: Date(timeIntervalSince1970: 1_800_000_000), stage: .waitingForEbook,
            bookId: nil, title: "T", fingerprint: .init(wordListSha256: ZipBytes.hashA, ebookFileSha256: String(repeating: "1", count: 64)),
            placesChoice: .keepMine, reason: nil
        )
        try store.save(first, state: nil, syncData: nil, cover: nil)
        var second = first
        second.backupCreatedAt = Date(timeIntervalSince1970: 1_800_000_500)
        second.placesChoice = .useBackup
        second.fingerprint = .init(wordListSha256: ZipBytes.hashA, ebookFileSha256: String(repeating: "2", count: 64),
                                   ebookSourceSha256: String(repeating: "3", count: 64))
        let merged = try store.save(second, state: nil, syncData: nil, cover: nil).entry
        #expect(merged.fingerprint.ebookFileSha256 == String(repeating: "1", count: 64))
        #expect(merged.fingerprint.ebookSourceSha256 == String(repeating: "3", count: 64))
        #expect(merged.placesChoice == .useBackup)
        #expect(merged.backupCreatedAt == second.backupCreatedAt)
        // An import of the original file finds it by the source hash.
        #expect(store.waitingForEbook(wordListSha256: String(repeating: "f", count: 64),
                                      ebookFileSha256: String(repeating: "3", count: 64)).count == 1)
    }

    // MARK: - Final recheck (section 8 and 9 wording)

    @Test func aBookWithNotesOverTheLimitIsLeftOutAndTheRestWritten() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var caps = LibraryBackupBuilder.Caps()
        caps.state = 10
        let builder = try LibraryBackupBuilder(stagingURL: directory.appendingPathComponent("s.zip"), contents: .data, caps: caps)
        var big = try source(key: "big", in: directory)
        big.state = LibraryBackupState(place: .init(wordIndex: 1, audioSeconds: nil, percent: 1, updatedAt: .now))
        #expect(throws: LibraryBackupSkipped(title: "Book big", reason: "too large to include")) { try builder.add(big) }
        let reader = try LibraryBackupReader(url: builder.finish(settings: nil, createdAt: .now, platform: "ios", appVersion: "1"))
        #expect(reader.manifest.books.isEmpty, "the oversized book is not in the backup")
    }

    @Test func anEbookOverItsLimitWritesNoFilesForThatBook() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var caps = LibraryBackupBuilder.Caps()
        caps.ebook = 10
        let builder = try LibraryBackupBuilder(stagingURL: directory.appendingPathComponent("e.zip"), contents: .dataAndFiles, caps: caps)
        #expect(try builder.add(source(key: "one", in: directory)) == ["too large to include"])
        let reader = try LibraryBackupReader(url: builder.finish(settings: nil, createdAt: .now, platform: "ios", appVersion: "1"))
        let book = try #require(reader.manifest.books.first)
        #expect(book.files == nil, "neither the ebook nor the audio is written")
        #expect(book.audio != nil, "the audio's details stay for matching")
    }

    @Test func onEqualBackupDatesTheIncomingPlacesChoiceWins() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        var entry = PendingBackupEntry(
            receivedAt: .now, backupCreatedAt: Date(timeIntervalSince1970: 1_800_000_000), stage: .waitingForEbook,
            bookId: nil, title: "T", fingerprint: .init(wordListSha256: ZipBytes.hashA, ebookFileSha256: nil),
            placesChoice: .keepMine, reason: nil
        )
        try store.save(entry, state: nil, syncData: nil, cover: nil)
        entry.placesChoice = .useBackup
        #expect(try store.save(entry, state: nil, syncData: nil, cover: nil).entry.placesChoice == .useBackup)
        entry.placesChoice = .keepMine
        #expect(try store.save(entry, state: nil, syncData: nil, cover: nil).entry.placesChoice == .keepMine)
    }
}
