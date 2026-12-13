import CryptoKit
import Foundation
import Testing
@testable import InkAndEchoCore

@Suite("Library backup format")
struct LibraryBackupFormatTests {
    private let expected: [String: Any]

    init() throws {
        expected = try LibraryBackupFixtures.json("expected.json")
    }

    private func expectation(_ name: String) throws -> [String: Any] {
        try #require(expected[name] as? [String: Any])
    }

    // MARK: - expected.json

    @Test func dataOnlyFixtureReadsAsExpected() throws {
        let want = try expectation("data-only.echoleaf-backup")
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url("data-only.echoleaf-backup"))
        #expect(reader.manifest.formatVersion == want["formatVersion"] as? Int)
        #expect(reader.manifest.platform == want["platform"] as? String)
        #expect(reader.manifest.contents.rawValue == want["contents"] as? String)
        #expect(reader.manifest.settingsIncluded == want["settingsIncluded"] as? Bool)
        #expect(reader.manifest.malformedBooks.isEmpty)
        let books = try #require(want["books"] as? [[String: Any]])
        #expect(reader.manifest.books.count == books.count)
        for (book, want) in zip(reader.manifest.books, books) {
            #expect(book.title == want["title"] as? String)
            #expect(book.wordListSha256 == want["wordListSha256"] as? String)
            #expect(book.hasSync == want["hasSync"] as? Bool)
            let state = try reader.state(for: book)
            #expect(state.annotations.count == want["annotations"] as? Int)
            #expect(state.malformedAnnotations == 0)
            #expect(state.place?.percent == want["placePercent"] as? Int)
            if let syncDigest = want["syncFileSha256"] as? String {
                let sync = try #require(try reader.sync(for: book))
                #expect(sha256Hex(SHA256.hash(data: sync.data)) == syncDigest)
            } else {
                #expect(try reader.sync(for: book) == nil)
            }
        }
        let settings = try #require(try reader.settings())
        #expect(settings.values["reader.customColors"] == .string(try #require(want["customColorsString"] as? String)))
    }

    @Test func withFilesFixtureExtractsVerifiedFilesThatParseToItsFingerprint() async throws {
        let want = try #require((try expectation("with-files.echoleaf-backup"))["books"] as? [[String: Any]]).first!
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url("with-files.echoleaf-backup"))
        #expect(reader.manifest.contents == .dataAndFiles)
        #expect(reader.manifest.platform == "android")
        #expect(reader.manifest.settingsIncluded == false)
        #expect(try reader.settings() == nil)
        let book = try #require(reader.manifest.books.first)
        #expect(book.title == want["title"] as? String)
        #expect(book.wordListSha256 == want["wordListSha256"] as? String)
        #expect(book.ebookFileSha256 == want["ebookFileSha256"] as? String)
        #expect(book.audio?.sha256 == want["audioSha256"] as? String)
        #expect(book.files?.audio.first?.sha256 == want["storedAudioSha256"] as? String)
        #expect(book.coverExtension == want["coverFormat"] as? String)
        #expect(LibraryBackupImage.format(of: try #require(reader.cover(for: book))) == "png")
        let state = try reader.state(for: book)
        #expect(state.annotations.count == want["annotations"] as? Int)
        #expect(state.place?.percent == want["placePercent"] as? Int)
        let converted = try #require(want["convertedSource"] as? [String: String])
        #expect(state.convertedSource == ConvertedAudiobookSource(
            sourceSHA256: try #require(converted["sourceSHA256"]), convertedSHA256: try #require(converted["convertedSHA256"])
        ))

        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ebook = directory.appendingPathComponent("book.epub")
        let audio = directory.appendingPathComponent("audio.wav")
        var streamed: Int64 = 0
        try reader.extractEbook(of: book, to: ebook) { streamed += $0 }
        try reader.extractAudio(of: book, to: audio)
        #expect(streamed == book.files?.ebook?.bytes)
        #expect(try sha256(ofFileAt: ebook) == want["ebookFileSha256"] as? String)
        #expect(try sha256(ofFileAt: audio) == want["storedAudioSha256"] as? String)
        let parsed = try await EPUBImporter().importBook(from: ebook)
        #expect(parsed.segments.map(\.id) == ["chapter-1_0", "chapter-2_0"])
        #expect(SyncBackup.wordListSHA256(parsed.segments) == book.wordListSha256)
    }

    @Test func iosRoundTripFixtureMatchesItsExpectationsAndTheDemoBook() async throws {
        let want = try LibraryBackupFixtures.json("expected-ios-roundtrip.json")
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url("ios-roundtrip.echoleaf-backup"))
        #expect(reader.manifest.formatVersion == want["formatVersion"] as? Int)
        #expect(reader.manifest.platform == want["platform"] as? String)
        #expect(reader.manifest.contents.rawValue == want["contents"] as? String)
        #expect(reader.manifest.settingsIncluded == want["settingsIncluded"] as? Bool)
        let books = try #require(want["books"] as? [[String: Any]])
        #expect(reader.manifest.books.count == books.count)
        let demo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("App/DemoBook")
        for (book, want) in zip(reader.manifest.books, books) {
            #expect(book.title == want["title"] as? String)
            #expect(book.author == want["author"] as? String)
            #expect(book.wordListSha256 == want["wordListSha256"] as? String)
            #expect(book.ebookFileSha256 == want["ebookFileSha256"] as? String)
            #expect(book.audio?.sha256 == want["audioSha256"] as? String)
            #expect(book.hasSync == want["hasSync"] as? Bool)
            let state = try reader.state(for: book)
            #expect(state.annotations.count == want["annotations"] as? Int)
            #expect(state.annotations.map(\.shared.kind.rawValue).sorted() == want["annotationKinds"] as? [String])
            let edited = try #require(want["editedNote"] as? [String: String])
            let note = try #require(state.annotations.first { $0.shared.kind == .note })
            #expect(note.shared.note == edited["note"])
            #expect(note.updatedAt.map(WireDate.string) == edited["updatedAt"])
            let place = try #require(want["place"] as? [String: Any])
            #expect(state.place?.wordIndex == place["wordIndex"] as? Int)
            #expect(state.place.map { WireDate.string($0.updatedAt) } == place["updatedAt"] as? String)
            let sync = try #require(try reader.sync(for: book))
            #expect(sha256Hex(SHA256.hash(data: sync.data)) == want["syncFileSha256"] as? String)
        }
        // The fingerprint is what the importer makes of the bundled demo book.
        let epub = demo.appendingPathComponent("demo-book.epub")
        #expect(try sha256(ofFileAt: epub) == books.first?["ebookFileSha256"] as? String)
        #expect(try sha256(ofFileAt: demo.appendingPathComponent("demo-book.m4b")) == books.first?["audioSha256"] as? String)
        let segments = try await EPUBImporter().importBook(from: epub).segments
        #expect(SyncBackup.wordListSHA256(segments) == books.first?["wordListSha256"] as? String)
        let settings = try #require(try reader.settings())
        let values = try #require(want["settings"] as? [String: String])
        #expect(settings.values == values.mapValues(JSONValue.string))
        #expect(settings.platform.allSatisfy { $0.value.isEmpty })
    }

    @Test func edgeCasesSkipOnlyTheDamagedParts() throws {
        let want = try #require((try expectation("edge-cases.echoleaf-backup"))["books"] as? [[String: Any]])
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url("edge-cases.echoleaf-backup"))
        #expect(reader.manifest.books.map(\.title) == want.map { $0["title"] as? String })
        let a = reader.manifest.books[0]
        let state = try reader.state(for: a)
        #expect(state.annotations.count == want[0]["annotationsRestored"] as? Int)
        #expect(state.malformedAnnotations == want[0]["annotationsSkipped"] as? Int)
        #expect(state.annotations.first?.shared.id == "EDGE-OK-1")
        #expect(throws: LibraryBackupSkipped(title: "Edge B", reason: LibraryBackupReader.Reason.stateMissing)) {
            try reader.state(for: reader.manifest.books[1])
        }
        #expect(want[1]["result"] as? String == "skipped: state.json missing")
    }

    @Test(arguments: [
        "newer-format", "bad-format-value", "bad-version-zero", "bad-version-float", "no-manifest", "not-a-backup",
        "refused-dotdot", "refused-absolute", "refused-backslash", "refused-drive", "refused-symlink",
        "refused-duplicate-case", "refused-size-lie",
    ])
    func refusedFixturesWriteNothing(name: String) throws {
        let want = try expectation("\(name).echoleaf-backup")
        // A copy alone in its folder: refusing it must leave the folder as it was.
        let folder = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("\(name).echoleaf-backup")
        try FileManager.default.copyItem(at: LibraryBackupFixtures.url("\(name).echoleaf-backup"), to: copy)
        let before = try Data(contentsOf: copy)
        do {
            _ = try LibraryBackupReader(url: copy)
            Issue.record("\(name) was accepted")
        } catch let error as LibraryBackupError {
            #expect(error.localizedDescription == want["refusal"] as? String)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [copy.lastPathComponent])
        #expect(try Data(contentsOf: copy) == before)
        // The app half checks that a refused restore adds nothing to the library
        // (LibraryBackupAppTests.testRefusedFixturesLeaveTheLibraryUntouched).
    }

    @Test func aTinyFileWithAZip64LocatorIsRefusedNotACrash() throws {
        // A zip64 locator then an end record with all-ones counts: 42 bytes,
        // too short to hold the zip64 record the locator points at.
        var bytes: [UInt8] = [0x50, 0x4B, 0x06, 0x07] + [UInt8](repeating: 0, count: 16)
        bytes += [0x50, 0x4B, 0x05, 0x06, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF]
            + [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0, 0]
        #expect(bytes.count == 42)
        #expect(try refuses(Data(bytes)))
    }

    @Test func hugeManifestSizesAreClampedAndSpaceNeverOverflows() throws {
        let manifest = try LibraryBackupManifest.decode(Data("""
        {"format":"echoleaf-library-backup","formatVersion":1,"createdAt":"2026-12-12T10:00:00.000Z",
         "app":{"platform":"ios","version":"1"},"contents":"data+files","settingsIncluded":false,
         "sizes":{"dataBytes":9000000000000000000,"filesBytes":9223372036854775807},"books":[]}
        """.utf8))
        #expect(manifest.dataBytes <= 1 << 50 && manifest.filesBytes <= 1 << 50)
        #expect(manifest.dataBytes >= 0)
        _ = LibraryBackupBuilder.requiredSpace(for: manifest.dataBytes + manifest.filesBytes, temporaryCopy: true)
        #expect(LibraryBackupBuilder.requiredSpace(for: .max, temporaryCopy: true) == .max)
        #expect(LibraryBackupBuilder.requiredSpace(for: .max - 10, temporaryCopy: false) == .max)
        let negative = try LibraryBackupManifest.decode(ZipBytes.manifest().replacingSize(-5))
        #expect(negative.dataBytes == 0)
    }

    @Test func aWriteFailureWhileExtractingIsNotCalledDamage() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("case.echoleaf-backup")
        try ZipBytes.make([.init(name: Array("manifest.json".utf8), data: ZipBytes.manifest())]).write(to: url)
        let archive = try LibraryBackupArchiveReader(url: url)
        #expect(throws: CocoaError(.fileWriteOutOfSpace)) {
            try archive.stream("manifest.json", limit: 1 << 20) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
    }

    // MARK: - Names and integrity, beyond the fixtures

    private func refuses(_ data: Data) throws -> Bool {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("case.echoleaf-backup")
        try data.write(to: url)
        do {
            _ = try LibraryBackupReader(url: url)
            return false
        } catch LibraryBackupError.notValid {
            return true
        }
    }

    @Test func aHandBuiltValidArchiveOpens() throws {
        #expect(try !refuses(ZipBytes.make([.init(name: Array("manifest.json".utf8), data: ZipBytes.manifest())])))
    }

    @Test func refusesNULAndControlCharactersInNames() throws {
        for name in [[0x61, 0x00, 0x62] as [UInt8], [0x61, 0x0A], [0x7F]] {
            let items: [ZipBytes.Item] = [
                .init(name: Array("manifest.json".utf8), data: ZipBytes.manifest()),
                .init(name: name, data: Data("x".utf8)),
            ]
            #expect(try refuses(ZipBytes.make(items)))
        }
    }

    @Test func refusesASymlinkWhateverHostMadeIt() throws {
        for host in [UInt16(0x0014), 0x0314, 0x0B14] {
            let items: [ZipBytes.Item] = [
                .init(name: Array("manifest.json".utf8), data: ZipBytes.manifest()),
                .init(name: Array("library/link".utf8), data: Data("../x".utf8), versionMadeBy: host,
                      externalAttributes: 0o120777 << 16),
            ]
            #expect(try refuses(ZipBytes.make(items)))
        }
    }

    @Test func refusesAnExactDuplicateAndADrivePathWithBackslash() throws {
        let manifest = ZipBytes.Item(name: Array("manifest.json".utf8), data: ZipBytes.manifest())
        #expect(try refuses(ZipBytes.make([manifest, manifest])))
        #expect(try refuses(ZipBytes.make([manifest, .init(name: Array("c:\\x".utf8), data: Data())])))
        #expect(try refuses(ZipBytes.make([manifest, .init(name: Array("a/../b".utf8), data: Data())])))
    }

    @Test func readsAZip64Archive() throws {
        let data = ZipBytes.make([.init(name: Array("manifest.json".utf8), data: ZipBytes.manifest())], zip64: true)
        #expect(try !refuses(data))
    }

    @Test func aCRCMismatchOrShortEntryIsRefused() throws {
        var items = [ZipBytes.Item(name: Array("manifest.json".utf8), data: ZipBytes.manifest())]
        var damaged = ZipBytes.make(items)
        // Flip one byte inside the stored manifest: same length, wrong CRC.
        damaged[46] ^= 0x20
        #expect(try refuses(damaged))
        items[0].declaredSize = UInt32(ZipBytes.manifest().count + 10)
        #expect(try refuses(ZipBytes.make(items)))
    }

    @Test func unknownEntriesAreAllowedButCounted() throws {
        let manifest = ZipBytes.Item(name: Array("manifest.json".utf8), data: ZipBytes.manifest())
        let few = (0..<5).map { ZipBytes.Item(name: Array("notes/\($0).txt".utf8), data: Data("x".utf8)) }
        #expect(try !refuses(ZipBytes.make([manifest] + few)))
        let many = (0...LibraryBackup.Limits.unknownEntries).map {
            ZipBytes.Item(name: Array("notes/\($0).txt".utf8), data: Data())
        }
        #expect(try refuses(ZipBytes.make([manifest] + many)))
    }

    @Test func aManifestOverItsLimitIsRefusedWhileStreaming() throws {
        let padding = String(repeating: " ", count: Int(LibraryBackup.Limits.manifest))
        var body = ZipBytes.manifest()
        body.append(Data(padding.utf8))
        #expect(try refuses(ZipBytes.make([.init(name: Array("manifest.json".utf8), data: body)])))
    }

    @Test func versionChecksFollowTheFormatOrder() throws {
        func manifest(_ fields: String) throws -> LibraryBackupManifest {
            try LibraryBackupManifest.decode(Data("""
            {\(fields)"createdAt":"2026-12-12T10:00:00+02:00","app":{"platform":"futureOS","version":"9"},
             "contents":"data","settingsIncluded":false,"books":[]}
            """.utf8))
        }
        #expect(throws: LibraryBackupError.newerVersion) { try manifest(#""format":"other","formatVersion":2,"#) }
        #expect(throws: LibraryBackupError.newerVersion) { try manifest(#""formatVersion":3,"#) }
        #expect(throws: LibraryBackupError.notValid) { try manifest(#""format":"echoleaf-library-backup","formatVersion":"1","#) }
        #expect(throws: LibraryBackupError.notValid) { try manifest(#""format":"echoleaf-library-backup","formatVersion":-1,"#) }
        #expect(throws: LibraryBackupError.notValid) { try manifest(#""format":"echoleaf-library-backup","formatVersion":1e0,"#) }
        let accepted = try manifest(#""format":"echoleaf-library-backup","formatVersion":1,"#)
        #expect(accepted.platform == "futureOS")
        #expect(WireDate.string(accepted.createdAt) == "2026-12-12T08:00:00.000Z")
    }

    @Test func aDamagedBookEntryIsSkippedAndTheRestRead() throws {
        let good = #"{"key":"good","title":"Good","author":"A","fingerprint":{"wordListSha256":"\#(String(repeating: "a", count: 64))"},"ebook":{"extension":"epub"},"hasSync":false}"#
        let books = [
            good,
            #"{"key":"Bad Key","title":"Bad key","fingerprint":{"wordListSha256":"\#(String(repeating: "a", count: 64))"},"ebook":{"extension":"epub"}}"#,
            #"{"key":"badhash","title":"Bad hash","fingerprint":{"wordListSha256":"xyz"},"ebook":{"extension":"epub"}}"#,
            #"{"key":"badext","title":"Bad format","fingerprint":{"wordListSha256":"\#(String(repeating: "b", count: 64))"},"ebook":{"extension":"azw3"}}"#,
            #"{"key":"badcover","title":"Bad cover","fingerprint":{"wordListSha256":"\#(String(repeating: "c", count: 64))"},"ebook":{"extension":"epub"},"cover":{"path":"library/other/cover.jpg"}}"#,
            #"{"key":"oddcover","title":"Odd cover","author":"A","fingerprint":{"wordListSha256":"\#(String(repeating: "d", count: 64))"},"ebook":{"extension":"epub"},"hasSync":false,"cover":5}"#,
            good,
            "42",
        ]
        let manifest = try LibraryBackupManifest.decode(ZipBytes.manifest(books: "[\(books.joined(separator: ","))]"))
        #expect(manifest.books.map(\.key) == ["good"])
        #expect(manifest.malformedBooks.map(\.title) == ["Bad key", "Bad hash", "Bad format", "Bad cover", "Odd cover", "Good", "A book"])
    }

    // MARK: - Round trip and cancel

    private struct Library {
        let directory: URL
        let ebook: URL
        let audio: URL
        let segments: [TextSegment]
    }

    private func seededLibrary() async throws -> Library {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url("with-files.echoleaf-backup"))
        let book = try #require(reader.manifest.books.first)
        let bookFolder = directory.appendingPathComponent("Books/one", isDirectory: true)
        try FileManager.default.createDirectory(at: bookFolder, withIntermediateDirectories: true)
        let ebook = bookFolder.appendingPathComponent("book.epub")
        try reader.extractEbook(of: book, to: ebook)
        let audio = bookFolder.appendingPathComponent("audiobook.wav")
        try LibraryBackupFixtures.silentWAV(at: audio)
        let segments = try await EPUBImporter().importBook(from: ebook).segments
        return Library(directory: directory, ebook: ebook, audio: audio, segments: segments)
    }

    private func source(_ library: Library, key: String = "00000000-0000-4000-8000-000000000001") -> LibraryBackupBookSource {
        let note = SharedAnnotation(
            id: "ROUND-1", kind: .note, color: .plum, note: "round trip", quote: "quick brown",
            segmentId: "chapter-1_0", paragraphIndex: 0, quoteStart: 4, quoteEnd: 15,
            createdAt: Date(timeIntervalSince1970: 1_800_000_000.25)
        )
        let state = LibraryBackupState(
            annotations: [BackupAnnotation(note, updatedAt: Date(timeIntervalSince1970: 1_800_000_100.5))],
            place: SyncBackup.Progress(wordIndex: 5, audioSeconds: 0.25, percent: 29, updatedAt: Date(timeIntervalSince1970: 1_800_000_200)),
            chapters: AudiobookChapters(chapters: [.init(title: "One", startSeconds: 0)]),
            audioOriginalName: "Original.m4b"
        )
        return LibraryBackupBookSource(
            key: key, title: "Tiny Files Book", author: "Test Author",
            addedAt: Date(timeIntervalSince1970: 1_799_000_000), lastReadAt: Date(timeIntervalSince1970: 1_800_000_200),
            wordListSha256: SyncBackup.wordListSHA256(library.segments), ebookURL: library.ebook,
            audio: .init(url: library.audio, sha256: nil, durationSeconds: 1, originalFileName: "Original.m4b", partsSha256: nil),
            state: state, syncData: nil, cover: Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        )
    }

    @Test(arguments: [LibraryBackupManifest.Contents.data, .dataAndFiles])
    func roundTripKeepsEveryPart(contents: LibraryBackupManifest.Contents) async throws {
        let library = try await seededLibrary()
        defer { try? FileManager.default.removeItem(at: library.directory) }
        let staging = library.directory.appendingPathComponent("staging.echoleaf-backup")
        let builder = try LibraryBackupBuilder(stagingURL: staging, contents: contents)
        let book = source(library)
        let sync = try Data(contentsOf: Bundle.module.url(
            forResource: "sync-backup-annotations.inkecho-sync", withExtension: "json", subdirectory: "Resources"
        )!)
        var withSync = book
        withSync.key = "second"
        withSync.syncData = sync
        withSync.audio = nil
        try builder.add(book)
        try builder.add(withSync)
        let settings = LibraryBackupSettingsFile(values: ["reader.font": .string("atkinson")], platform: ["flutter": ["k": .bool(true)]])
        let created = Date(timeIntervalSince1970: 1_800_001_000.123)
        let staged = try builder.finish(settings: settings, createdAt: created, platform: "ios", appVersion: "1.0")
        let destination = library.directory.appendingPathComponent("Echoleaf Library 2026-12-12.echoleaf-backup")
        try LibraryBackupBuilder.publish(staged, to: destination)

        let reader = try LibraryBackupReader(url: destination)
        #expect(reader.manifest.contents == contents)
        #expect(WireDate.milliseconds(reader.manifest.createdAt) == 1_800_001_000_123)
        #expect(reader.manifest.books.map(\.key) == [book.key, "second"])
        let first = reader.manifest.books[0]
        #expect(first.title == book.title && first.author == book.author)
        #expect(first.wordListSha256 == book.wordListSha256)
        #expect(first.ebookFileSha256 == (try sha256(ofFileAt: library.ebook)))
        #expect(first.audio?.sha256 == (try sha256(ofFileAt: library.audio)))
        #expect(first.audio?.extension == "wav")
        #expect(first.coverExtension == "jpg")
        #expect(first.addedAt == book.addedAt && first.lastReadAt == book.lastReadAt)
        let state = try reader.state(for: first)
        #expect(state == book.state)
        #expect(try reader.sync(for: reader.manifest.books[1])?.data == sync)
        #expect(try reader.settings() == settings)
        #expect(reader.manifest.dataBytes > 0)
        if contents == .dataAndFiles {
            #expect(reader.manifest.filesBytes == (try FileManager.default.attributesOfItem(atPath: library.ebook.path)[.size] as! NSNumber).int64Value * 2
                + (try FileManager.default.attributesOfItem(atPath: library.audio.path)[.size] as! NSNumber).int64Value)
            let out = library.directory.appendingPathComponent("restored.wav")
            try reader.extractAudio(of: first, to: out)
            #expect(try sha256(ofFileAt: out) == (try sha256(ofFileAt: library.audio)))
        } else {
            #expect(reader.manifest.books.allSatisfy { $0.files == nil })
            #expect(reader.manifest.filesBytes == 0)
        }
    }

    @Test func convertedAudioKeepsTheOriginalsIdentity() async throws {
        let library = try await seededLibrary()
        defer { try? FileManager.default.removeItem(at: library.directory) }
        let original = String(repeating: "e", count: 64)
        try ConvertedAudiobookSource(sourceSHA256: original, convertedSHA256: sha256(ofFileAt: library.audio))
            .write(to: ConvertedAudiobookSource.sidecar(in: library.audio.deletingLastPathComponent()))
        let builder = try LibraryBackupBuilder(stagingURL: library.directory.appendingPathComponent("s.zip"), contents: .dataAndFiles)
        try builder.add(source(library))
        let reader = try LibraryBackupReader(url: builder.finish(settings: nil, createdAt: .now, platform: "ios", appVersion: "1"))
        #expect(reader.manifest.books[0].audio?.sha256 == original)
        #expect(reader.manifest.books[0].files?.audio.first?.sha256 == (try sha256(ofFileAt: library.audio)))
    }

    @Test func cancellingLeavesNoFileAnywhere() async throws {
        let library = try await seededLibrary()
        defer { try? FileManager.default.removeItem(at: library.directory) }
        let staging = library.directory.appendingPathComponent("staging.echoleaf-backup")
        let destination = library.directory.appendingPathComponent("out.echoleaf-backup")
        let book = source(library)
        let task = Task {
            let builder = try LibraryBackupBuilder(stagingURL: staging, contents: .dataAndFiles)
            do {
                try builder.add(book)
                withUnsafeCurrentTask { $0?.cancel() }
                try builder.add(book)
                let staged = try builder.finish(settings: nil, createdAt: .now, platform: "ios", appVersion: "1")
                try LibraryBackupBuilder.publish(staged, to: destination)
            } catch {
                builder.discard()
                throw error
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: library.directory.path)
        #expect(leftovers.sorted() == ["Books"])
    }

    @Test func aFailedPublishLeavesNoPartialFile() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let missing = directory.appendingPathComponent("no-such-file")
        let destination = directory.appendingPathComponent("out.echoleaf-backup")
        #expect(throws: LibraryBackupError.destinationUnavailable) { try LibraryBackupBuilder.publish(missing, to: destination) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func fileNameIsSafeAndDated() {
        let date = Date(timeIntervalSince1970: 1_797_000_000) // 2026-12-11 14:40 UTC
        let utc = TimeZone(identifier: "UTC")!
        #expect(LibraryBackup.fileName(date: date, timeZone: utc) == "Echoleaf Library 2026-12-11.echoleaf-backup")
        #expect(LibraryBackup.fileName(libraryName: "My: Books", date: date, timeZone: utc) == "My_ Books 2026-12-11.echoleaf-backup")
    }

    // MARK: - Damaged input never crashes

    @Test(arguments: ["data-only.echoleaf-backup", "with-files.echoleaf-backup", "edge-cases.echoleaf-backup"])
    func mutatedBytesNeverCrash(name: String) throws {
        let original = try Data(contentsOf: LibraryBackupFixtures.url(name))
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var generator = SeededGenerator(seed: UInt64(name.utf8.count) &* 7919)
        var opened = 0
        for round in 0..<120 {
            var bytes = [UInt8](original)
            switch round % 4 {
            case 0:
                for _ in 0..<Int.random(in: 1...8, using: &generator) {
                    let at = Int.random(in: 0..<bytes.count, using: &generator)
                    bytes[at] = UInt8.random(in: 0...255, using: &generator)
                }
            case 1:
                bytes = Array(bytes.prefix(Int.random(in: 0..<bytes.count, using: &generator)))
            case 2:
                // Damage the central directory, where sizes and offsets live.
                let tail = max(0, bytes.count - 400)
                for _ in 0..<4 {
                    let at = Int.random(in: tail..<bytes.count, using: &generator)
                    bytes[at] = UInt8.random(in: 0...255, using: &generator)
                }
            default:
                let at = Int.random(in: 0..<bytes.count, using: &generator)
                bytes.insert(contentsOf: (0..<16).map { _ in UInt8.random(in: 0...255, using: &generator) }, at: at)
            }
            let url = directory.appendingPathComponent("\(round).echoleaf-backup")
            try Data(bytes).write(to: url)
            guard let reader = try? LibraryBackupReader(url: url) else { continue }
            opened += 1
            _ = try? reader.settings()
            for book in reader.manifest.books {
                _ = try? reader.state(for: book)
                _ = try? reader.sync(for: book)
                _ = reader.cover(for: book)
                let out = directory.appendingPathComponent("out-\(round)")
                try? reader.extractEbook(of: book, to: out)
                try? reader.extractAudio(of: book, to: out)
                try? FileManager.default.removeItem(at: out)
            }
        }
        // A mutation often leaves the archive readable: if none ever opened,
        // the loop above checked nothing.
        #expect(opened > 0)
    }
}
