import CryptoKit
import Foundation
import Testing
@testable import InkAndEchoCore

/// The two backups the Flutter writer made (plain and with zip64 records),
/// read and restored as expected-flutter-roundtrip.json says.
@Suite("Library backup from Flutter")
struct LibraryBackupFlutterFixtureTests {
    static let names = ["flutter-roundtrip.echoleaf-backup", "flutter-roundtrip-zip64.echoleaf-backup"]

    private func expectation(_ name: String) throws -> [String: Any] {
        try #require(try LibraryBackupFixtures.json("expected-flutter-roundtrip.json")[name] as? [String: Any])
    }

    @Test(arguments: names)
    func manifestSettingsAndStateAreAsWritten(name: String) throws {
        let want = try expectation(name)
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url(name))
        #expect(reader.manifest.formatVersion == want["formatVersion"] as? Int)
        #expect(reader.manifest.platform == want["platform"] as? String)
        #expect(reader.manifest.contents.rawValue == want["contents"] as? String)
        #expect(reader.manifest.settingsIncluded == want["settingsIncluded"] as? Bool)
        #expect(reader.manifest.malformedBooks.isEmpty)

        let settings = try #require(try reader.settings())
        let wantSettings = try #require(want["settings"] as? [String: Any])
        let data = try JSONSerialization.data(withJSONObject: wantSettings)
        #expect(settings == (try LibraryBackupSettingsFile.decode(data)))

        let books = try #require(want["books"] as? [[String: Any]])
        #expect(reader.manifest.books.count == books.count)
        for (book, want) in zip(reader.manifest.books, books) {
            #expect(book.title == want["title"] as? String)
            #expect(book.author == want["author"] as? String)
            #expect(book.wordListSha256 == want["wordListSha256"] as? String)
            #expect(book.ebookExtension == want["ebookExtension"] as? String)
            #expect(book.ebookFileSha256 == want["ebookFileSha256"] as? String)
            #expect(book.files?.ebook?.bytes == (want["ebookBytes"] as? NSNumber)?.int64Value)
            #expect(book.audio?.sha256 == want["audioSha256"] as? String)
            #expect(book.audio?.extension == want["audioExtension"] as? String)
            #expect(book.audio?.originalFileName == want["audioOriginalFileName"] as? String)
            #expect(book.files?.audio.first?.bytes == (want["audioBytes"] as? NSNumber)?.int64Value)
            #expect(book.hasSync == want["hasSync"] as? Bool)
            #expect(want["cover"] is NSNull && book.coverExtension == nil && reader.cover(for: book) == nil)

            let state = try reader.state(for: book)
            #expect(state.malformedAnnotations == 0)
            let annotations = try #require(want["annotations"] as? [[String: Any]])
            #expect(state.annotations.count == annotations.count)
            for (item, want) in zip(state.annotations, annotations) {
                #expect(item.shared.id == want["id"] as? String)
                #expect(item.shared.kind.rawValue == want["kind"] as? String)
                #expect(item.shared.color.rawValue == want["color"] as? String)
                #expect(item.shared.note == want["note"] as? String)
                #expect(item.shared.quote == want["quote"] as? String)
                #expect(item.shared.quoteStart == want["quoteStart"] as? Int)
                #expect(item.shared.quoteEnd == want["quoteEnd"] as? Int)
                #expect(item.shared.paragraphIndex == want["paragraphIndex"] as? Int)
                #expect(item.shared.segmentId == want["segmentId"] as? String)
                #expect(WireDate.string(item.shared.createdAt) == want["createdAt"] as? String)
                #expect(item.updatedAt.map(WireDate.string) == want["updatedAt"] as? String)
            }
            let place = try #require(want["place"] as? [String: Any])
            #expect(state.place?.wordIndex == place["wordIndex"] as? Int)
            #expect(state.place?.percent == place["percent"] as? Int)
            #expect(state.place.map { WireDate.string($0.updatedAt) } == place["updatedAt"] as? String)
        }
    }

    /// The files stream out with their digests, the text parses to the
    /// fingerprint, and the Dart sync (no word times) restores against the
    /// archive's audio by rebuilding dense times from its transcript.
    @Test(arguments: names)
    func filesVerifyAndTheSyncRestoresWithDenseTimes(name: String) async throws {
        let want = try #require((try expectation(name))["books"] as? [[String: Any]]).first!
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url(name))
        let book = try #require(reader.manifest.books.first)
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let ebook = directory.appendingPathComponent("book.epub")
        let audio = directory.appendingPathComponent("audiobook.wav")
        try reader.extractEbook(of: book, to: ebook)
        try reader.extractAudio(of: book, to: audio)
        #expect(try sha256(ofFileAt: ebook) == want["ebookFileSha256"] as? String)
        #expect(try sha256(ofFileAt: audio) == want["audioSha256"] as? String)
        let segments = try await EPUBImporter().importBook(from: ebook).segments
        #expect(SyncBackup.wordListSHA256(segments) == book.wordListSha256)

        let sync = try #require(try reader.sync(for: book))
        #expect(sync.backup.alignment.wordTimes.isEmpty, "the Dart map has no word times")
        let cache = TranscriptCache(directory: directory.appendingPathComponent("cache"))
        let restored = try sync.backup.restore(forAudioAt: audio, input: AlignmentInput(segments: segments), cache: cache)
        #expect(restored.sameBook)
        #expect(!restored.alignment.words.isEmpty)
        #expect(!restored.alignment.wordTimes.isEmpty, "Apple rebuilds dense times so read-along works")
    }

    /// The zip64 file really uses zip64 records, and the reader takes every
    /// size and offset from them.
    @Test func theZip64FileIsReadFromItsZip64Records() throws {
        let url = try LibraryBackupFixtures.url("flutter-roundtrip-zip64.echoleaf-backup")
        let bytes = [UInt8](try Data(contentsOf: url))
        let end = bytes.count - 22
        #expect(bytes[end..<(end + 4)].elementsEqual([0x50, 0x4B, 0x05, 0x06]))
        #expect(bytes[(end + 10)..<(end + 20)].allSatisfy { $0 == 0xFF }, "the end record defers to zip64")
        #expect(bytes[(end - 20)..<(end - 16)].elementsEqual([0x50, 0x4B, 0x06, 0x07]), "a zip64 locator")
        let records = try ZipCentralDirectory.read(url)
        let plain = try ZipCentralDirectory.read(LibraryBackupFixtures.url("flutter-roundtrip.echoleaf-backup"))
        #expect(records.map(\.name) == plain.map(\.name))
        #expect(records.map(\.uncompressedSize) == plain.map(\.uncompressedSize))
        #expect(records.map(\.compressedSize) == plain.map(\.compressedSize))
        #expect(records.map(\.crc32) == plain.map(\.crc32))
        #expect(records.allSatisfy { !$0.isSymlink && $0.flags & (1 << 11) != 0 })
        let reader = try LibraryBackupReader(url: url)
        #expect(try reader.settings() != nil)
    }
}
