import Foundation
import Testing
@testable import InkAndEchoCore

struct WatchOfflinePackageTests {
    private let book = WatchBookSummary(id: UUID(), title: "A book", author: "An author")
    private var audio: WatchAudioIdentity { .init(bookID: book.id, sourceDigest: String(repeating: "a", count: 64)) }

    @Test func packagesInstallAtomicallyAndDuplicateDeliveryIsIdempotent() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let manifest = try makeManifest(for: fixture)
        try WatchDownloadPackage.write(manifest: manifest, audioURL: fixture.audio, to: fixture.package)
        #expect(try WatchDownloadPackage.readManifest(from: fixture.package) == manifest)

        let staged = try WatchDownloadPackage.stage(
            from: fixture.package, in: fixture.library, expectedTransferID: manifest.transferID,
            expectedAudio: audio, expectedGeneration: manifest.generation
        )
        #expect(try WatchDownloadPackage.installed(in: fixture.library).isEmpty)
        let installed = try WatchDownloadPackage.commit(staged)
        #expect(installed.manifest == manifest)
        #expect(try Data(contentsOf: installed.audioURL) == Data(contentsOf: fixture.audio))
        #expect(try WatchDownloadPackage.installed(in: fixture.library) == [installed])

        let duplicate = try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library)
        #expect(try WatchDownloadPackage.commit(duplicate) == installed)
        #expect(try WatchDownloadPackage.commit(staged) == installed)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.library.path) == [manifest.transferID.uuidString])
        try WatchDownloadPackage.remove(installed)
        try WatchDownloadPackage.remove(installed)
        #expect(try WatchDownloadPackage.installed(in: fixture.library).isEmpty)
    }

    @Test func cancelledOrInterruptedStagingLeavesTheOldDownloadVisibleAndCanRetry() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let old = try makeManifest(for: fixture, generation: 1)
        try WatchDownloadPackage.write(manifest: old, audioURL: fixture.audio, to: fixture.package)
        let first = try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library)
        let installed = try WatchDownloadPackage.commit(first)
        try FileManager.default.removeItem(at: fixture.package)

        let current = try makeManifest(for: fixture, generation: 2)
        try WatchDownloadPackage.write(manifest: current, audioURL: fixture.audio, to: fixture.package)
        let token = fixture.root.appendingPathComponent("cancel")
        #expect(throws: CancellationError.self) {
            try WatchDownloadPackage.stage(
                from: fixture.package, in: fixture.library,
                checkCancellation: {
                    if FileManager.default.fileExists(atPath: token.path) { throw CancellationError() }
                }, progress: { _ in try? Data().write(to: token) }
            )
        }
        #expect(FileManager.default.fileExists(atPath: token.path))
        #expect(try WatchDownloadPackage.installed(in: fixture.library) == [installed])
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.library.path) == [old.transferID.uuidString])

        _ = try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library)
        #expect(try WatchDownloadPackage.installed(in: fixture.library) == [installed])
        try WatchDownloadPackage.cleanInterruptedInstalls(in: fixture.library)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.library.path) == [old.transferID.uuidString])
        let retry = try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library)
        let replacement = try WatchDownloadPackage.commit(retry)
        #expect(try WatchDownloadPackage.installed(in: fixture.library) == [replacement, installed])
    }

    @Test func immutableWriterRejectsChangedAudioAndExistingDestination() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let manifest = try makeManifest(for: fixture)
        let original = try Data(contentsOf: fixture.audio)
        var changed = original
        changed[0] ^= 0xff
        try changed.write(to: fixture.audio)
        #expect(throws: WatchDownloadPackage.PackageError.checksumMismatch) {
            try WatchDownloadPackage.write(manifest: manifest, audioURL: fixture.audio, to: fixture.package)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.package.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path) == ["source.m4a"])
        try original.write(to: fixture.audio)
        try WatchDownloadPackage.write(manifest: manifest, audioURL: fixture.audio, to: fixture.package)
        #expect(throws: WatchDownloadPackage.PackageError.destinationExists) {
            try WatchDownloadPackage.write(manifest: manifest, audioURL: fixture.audio, to: fixture.package)
        }
        #expect(try WatchDownloadPackage.readManifest(from: fixture.package) == manifest)
    }

    @Test func installMatchesTransferIDSourceDigestAndGenerationBeforeWriting() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let manifest = try makeManifest(for: fixture)
        try WatchDownloadPackage.write(manifest: manifest, audioURL: fixture.audio, to: fixture.package)
        let replacement = WatchAudioIdentity(bookID: book.id, sourceDigest: String(repeating: "b", count: 64))
        #expect(throws: WatchDownloadPackage.PackageError.transferMismatch) {
            try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library, expectedTransferID: UUID())
        }
        #expect(throws: WatchDownloadPackage.PackageError.audioMismatch) {
            try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library, expectedAudio: replacement)
        }
        #expect(throws: WatchDownloadPackage.PackageError.generationMismatch) {
            try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library,
                                           expectedGeneration: manifest.generation + 1)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.library.path))
    }

    @Test func malformedHeaderLengthVersionOrAudioCannotBecomeVisible() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let manifest = try makeManifest(for: fixture)
        try WatchDownloadPackage.write(manifest: manifest, audioURL: fixture.audio, to: fixture.package)
        let data = try Data(contentsOf: fixture.package)
        var badMagic = data
        badMagic[0] = 0
        var future = data
        future[11] = 2
        var oversizedHeader = data
        oversizedHeader[12] = 255
        var badJSON = data
        badJSON[16] = 0
        var badHash = data
        badHash[data.count - 1] ^= 0xff
        let damaged: [(Data, WatchDownloadPackage.PackageError)] = [
            (badMagic, .invalidHeader), (Data(data.prefix(14)), .invalidHeader),
            (future, .unsupportedVersion), (oversizedHeader, .invalidHeader), (badJSON, .invalidManifest),
            (data.dropLast(), .invalidAudioLength), (data + Data([0]), .invalidAudioLength), (badHash, .checksumMismatch)
        ]
        for (bytes, error) in damaged {
            try bytes.write(to: fixture.package)
            #expect(throws: error) {
                try WatchDownloadPackage.stage(from: fixture.package, in: fixture.library)
            }
            #expect(try WatchDownloadPackage.installed(in: fixture.library).isEmpty)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.library.path).isEmpty)
    }

    @Test func lookupHandlesBoundsTiesOverlapsAndUnalignedGaps() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let manifest = try makeManifest(for: fixture)
        try manifest.validate()
        #expect(manifest.chapter(at: -1) == nil)
        #expect(manifest.chapter(at: 0)?.title == "Opening")
        #expect(manifest.chapter(at: 20)?.title == "Middle")
        #expect(manifest.chapter(at: 60)?.title == "Middle")
        #expect(manifest.chapter(at: 61) == nil)
        #expect(manifest.nextChapter(after: 0)?.start == 20)
        #expect(manifest.nextChapter(after: 20) == nil)
        #expect(manifest.sentence(at: .nan) == nil)
        #expect(manifest.sentence(at: 0) == nil)
        #expect(manifest.sentence(at: 2)?.text == "First sentence.")
        #expect(manifest.sentence(at: 3)?.text == "Most recent start tie.")
        #expect(manifest.sentence(at: 4)?.text == "Short overlap.")
        #expect(manifest.sentence(at: 5)?.text == "First sentence.")
        #expect(manifest.sentence(at: 8) == nil)
        #expect(manifest.sentence(at: 12)?.text == "After a gap.")
        #expect(manifest.sentence(at: 13) == nil)
        #expect(manifest.sentenceMode)
        #expect(manifest.seedPosition?.seconds == 0)
    }

    @Test func rejectsInvalidTimingsAndMismatchedSeed() throws {
        let fixture = try fixture()
        defer { fixture.remove() }
        let digest = try WatchDownloadPackage.inspectAudio(at: fixture.audio)
        let start = Date.now
        let replacement = WatchAudioIdentity(bookID: book.id, sourceDigest: String(repeating: "b", count: 64))
        let seed = WatchListeningPosition(audio: replacement, deviceID: UUID(), sessionID: UUID(), sessionStartedAt: start,
                                          sequence: 1, listenedAt: start, seconds: 0)
        let invalid: [([WatchDownloadChapter], [WatchSentenceCue], WatchListeningPosition?)] = [
            ([.init(title: "At EOF", start: 60)], [], nil),
            ([.init(title: "A", start: 1), .init(title: "B", start: 1)], [], nil),
            ([], [.init(start: 1, end: 1, text: "Zero-length.")], nil),
            ([], [.init(start: 1, end: 61, text: "Out of bounds.")], nil),
            ([], [.init(start: 10, end: 20, text: "First."), .init(start: 3, end: 4, text: "Second.")], nil),
            ([], [], seed)
        ]
        for (chapters, cues, seed) in invalid {
            let manifest = WatchDownloadManifest(transferID: UUID(), generation: 2, audio: audio, book: book, duration: 60,
                                                 audioByteCount: digest.byteCount, audioSHA256: digest.sha256,
                                                 chapters: chapters, sentenceCues: cues, seedPosition: seed)
            #expect(throws: WatchDownloadPackage.PackageError.invalidManifest) { try manifest.validate() }
        }
    }

    private struct Fixture {
        let root: URL
        var audio: URL { root.appendingPathComponent("source.m4a") }
        var package: URL { root.appendingPathComponent("download") }
        var library: URL { root.appendingPathComponent("library") }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }

    private func fixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fixture = Fixture(root: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 2_200_000).write(to: fixture.audio)
        return fixture
    }

    private func makeManifest(for fixture: Fixture, generation: UInt64 = 3) throws -> WatchDownloadManifest {
        let digest = try WatchDownloadPackage.inspectAudio(at: fixture.audio)
        let start = Date(timeIntervalSince1970: 1_000)
        let seed = WatchListeningPosition(audio: audio, deviceID: UUID(), sessionID: UUID(), sessionStartedAt: start,
                                          sequence: 1, listenedAt: start, seconds: 0)
        return WatchDownloadManifest(
            transferID: UUID(), generation: generation, audio: audio, book: book, duration: 60,
            audioByteCount: digest.byteCount, audioSHA256: digest.sha256, artwork: Data([0xff, 0xd8]),
            chapters: [.init(title: "Opening", start: 0), .init(title: "Middle", start: 20)],
            sentenceCues: [.init(start: 2, end: 8, text: "First sentence."),
                           .init(start: 3, end: 5, text: "Short overlap."),
                           .init(start: 3, end: 4, text: "Most recent start tie."),
                           .init(start: 12, end: 13, text: "After a gap.")],
            seedPosition: seed, sentenceMode: true
        )
    }
}
