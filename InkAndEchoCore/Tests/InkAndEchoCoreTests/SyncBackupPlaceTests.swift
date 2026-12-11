import Foundation
import Testing
@testable import InkAndEchoCore

struct SyncBackupPlaceTests {
    private let book = [
        TextSegment(id: "cover", title: "Cover", text: ""),
        TextSegment(id: "one", title: "Chapter One", text: String(repeating: "word ", count: 3_000)),
        TextSegment(id: "two", title: " Chapter Two\n", text: String(repeating: "word ", count: 3_000)),
        TextSegment(id: "three", text: String(repeating: "word ", count: 4_000)),
        TextSegment(id: "empty", text: ""),
    ]
    private let firstPage = SyncBackupGeometry.pages(current: 0, count: 40, pairing: nil, target: 18)
    private let laterPage = SyncBackupGeometry.pages(current: 29, count: 40, pairing: nil, target: 18)

    private func place(
        _ word: Int, audio: Double? = nil, segments: [TextSegment]? = nil, duration: Double = 36_000
    ) throws -> SyncBackupPlace {
        try #require(SyncBackupPlace(
            progress: SyncBackup.Progress(wordIndex: word, audioSeconds: audio, percent: 1, updatedAt: .distantPast),
            segments: segments ?? book, backupDuration: duration
        ))
    }

    @Test func firstPageUsesGeometryAndExactAudioZero() throws {
        let incoming = try place(4_200, audio: 5_400)
        // Rows 2 and 4: nil and recorded zero are both at the start.
        for savedAudio: Double? in [nil, 0] {
            #expect(SyncBackupPlace.decide(
                incoming, geometry: firstPage, localWord: 6, savedAudio: savedAudio, playerTime: nil
            ) == .take)
        }
        #expect(incoming.restoredNotice == "Restored your place: Chapter Two, 42%.")
        // Rows 5 and 6: any actual audio movement, saved or live, counts.
        for (saved, player) in [(0.5, nil), (nil, 30)] as [(Double?, Double?)] {
            #expect(SyncBackupPlace.decide(
                incoming, geometry: firstPage, localWord: 6, savedAudio: saved, playerTime: player
            ) == .ask("This backup was at Chapter Two, 42%. You are at 0% here."))
        }
        // Row 3: the synthetic cover has no alignment segment.
        #expect(SyncBackupPlace.decide(
            incoming, geometry: firstPage, localWord: 0, savedAudio: nil, playerTime: nil
        ) == .take)
    }

    @Test func anotherPageAsksInEitherDirection() throws {
        let incoming = try place(4_200, audio: 5_400)
        // Rows 7, 19 and 20. The backup's stored percent and stamp are ignored.
        for (word, percent, audio) in [(250, 2, 0), (7_000, 70, 9_000), (1_000, 10, 1_300)] {
            #expect(SyncBackupPlace.decide(
                incoming, geometry: laterPage, localWord: word, savedAudio: Double(audio), playerTime: nil
            ) == .ask("This backup was at Chapter Two, 42%. You are at \(percent)% here."))
        }
        // Row 17: equal footer percentages do not make two leaves the same page.
        let longBook = [TextSegment(id: "nine", title: "Chapter Nine", text: String(repeating: "word ", count: 100_000))]
        #expect(SyncBackupPlace.decide(
            try place(42_400, segments: longBook), geometry: laterPage, localWord: 42_000,
            savedAudio: nil, playerTime: nil
        ) == .ask("This backup was at Chapter Nine, 42%. You are at 42% here."))
    }

    @Test func thisLeafAndTheOtherLeafOfThePairedSpreadKeepPlace() throws {
        // Row 15: the target is on the current page.
        let same = SyncBackupGeometry.pages(current: 18, count: 40, pairing: nil, target: 18)
        #expect(SyncBackupPlace.decide(
            try place(4_200, audio: 5_400), geometry: same, localWord: 4_150, savedAudio: nil, playerTime: nil
        ) == .keep)
        // Row 18b: a shifted pairing displays flat pages 11 and 12 together.
        let shifted = ReaderPagePairing(rightPage: 12)
        let spread = SyncBackupGeometry.pages(current: 11, count: 40, pairing: shifted, target: 12)
        #expect(SyncBackupPlace.decide(
            try place(3_100), geometry: spread, localWord: 2_800, savedAudio: nil, playerTime: nil
        ) == .keep)
        #expect(SyncBackupGeometry.visiblePages(current: 0, count: 40, pairing: shifted) == [0])
    }

    @Test func scrollUsesSegmentTopAndVisibleWordBounds() throws {
        // Row 10: the first segment is on screen, two viewport heights down.
        let scrolled = SyncBackupGeometry.scroll(
            segmentID: "one", isFirstSegment: true, segmentTop: -1_200, height: 600, words: 600...880
        )
        #expect(SyncBackupPlace.decide(
            try place(4_200), geometry: scrolled, localWord: 600, savedAudio: nil, playerTime: nil
        ) == .ask("This backup was at Chapter Two, 42%. You are at 6% here."))
        #expect(scrolled.contains(try place(600)))
        #expect(scrolled.contains(try place(880)))
        #expect(!scrolled.contains(try place(881)))
        #expect(!SyncBackupGeometry.scroll(
            segmentID: "one", isFirstSegment: true, segmentTop: nil, height: 600, words: 600...880
        ).isAtStart)
        #expect(SyncBackupGeometry.scroll(
            segmentID: "one", isFirstSegment: true, segmentTop: -599, height: 600, words: 300...550
        ).isAtStart)
    }

    @Test func zeroIsAPlaceButMissingProgressIsNot() throws {
        let zero = try place(0)
        #expect(zero.restoredNotice == "Restored your place: Chapter One, 0%.")
        // Rows 11, 13 and 14.
        #expect(SyncBackupPlace.decide(
            zero, geometry: firstPage, localWord: 6, savedAudio: nil, playerTime: nil
        ) == .take)
        #expect(SyncBackupPlace.decide(
            zero, geometry: laterPage, localWord: 7_000, savedAudio: 9_000, playerTime: nil
        ) == .ask("This backup was at Chapter One, 0%. You are at 70% here."))
        #expect(SyncBackupPlace.decide(
            nil, geometry: firstPage, localWord: 0, savedAudio: nil, playerTime: nil
        ) == .none)
    }

    @Test func endSkipsTrailingEmptySegmentsAndSingleUntitledSegmentOmitsChapter() throws {
        // Rows 23 and 24, both resolving to the exact end.
        for index in [12_000, 10_000] {
            let end = try place(index)
            #expect(end.bookWord == 10_000)
            #expect(end.segmentID == "three")
            #expect(end.segmentWord == 4_000)
            #expect(end.restoredNotice == "Restored your place: Chapter 3, 100%.")
        }
        // Rows 25 and 26.
        let unnamed = try place(4_200, segments: [TextSegment(id: "book", text: String(repeating: "word ", count: 10_000))])
        #expect(unnamed.restoredNotice == "Restored your place: 42%.")
        #expect(SyncBackupPlace.decide(
            unnamed, geometry: laterPage, localWord: 1_000, savedAudio: nil, playerTime: nil
        ) == .ask("This backup was at 42%. You are at 10% here."))
    }

    @Test func audioClampFallsBackOnlyToKnownDurations() throws {
        // Rows 36b and 36c.
        let long = try place(4_200, audio: 40_000)
        #expect(long.clampedAudioSeconds(attachedDuration: 0) == 36_000)
        #expect(long.clampedAudioSeconds(attachedDuration: .infinity) == 36_000)
        #expect(long.clampedAudioSeconds(attachedDuration: 30_000) == 30_000)
        let unknown = try place(4_200, audio: 5_400, duration: 0)
        #expect(unknown.clampedAudioSeconds(attachedDuration: 0) == 5_400)
        #expect(try place(4_200).clampedAudioSeconds(attachedDuration: 36_000) == nil)
    }
}
