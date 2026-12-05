import Foundation
import Testing
@testable import InkAndEchoCore

@Suite("AudiobookChapters")
struct AudiobookChaptersTests {
    @Test func exportUsesOnlyCompleteOrderedSHA256Digests() {
        let chapters = [
            AudiobookChapters.Chapter(title: "Part 1", startSeconds: 0),
            .init(title: "Part 2", startSeconds: 1800),
        ]
        let first = String(repeating: "a", count: 64)
        let second = String(repeating: "b", count: 64)
        #expect(AudiobookChapters(chapters: chapters, partsSha256: [first, second]).validatedPartsSha256 == [first, second])
        #expect(AudiobookChapters(chapters: Array(chapters.prefix(1)), partsSha256: [first]).validatedPartsSha256 == nil)
        for hashes in [[first], [first, second, first], [first, second.uppercased()], [first, "not-a-digest"]] {
            #expect(AudiobookChapters(chapters: chapters, partsSha256: hashes).validatedPartsSha256 == nil)
        }
    }

    @Test func roundTripsThroughDisk() throws {
        let chapters = AudiobookChapters(chapters: [
            .init(title: "Part 1", startSeconds: 0),
            .init(title: "Part 2", startSeconds: 1832.5),
            .init(title: "Part 3", startSeconds: 3719.25),
        ])
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("chapters-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try chapters.write(to: url)
        #expect(try AudiobookChapters.load(from: url) == chapters)
    }
}
