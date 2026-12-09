import Foundation
import SwiftData
import XCTest
import InkAndEchoCore
@testable import InkAndEcho

@MainActor
final class ReadingProgressTests: XCTestCase {
    func testDuoRapidUnfoldSurvivesAnUncommittedFoldAndSinglePageReflow() {
        var continuity = ReaderDuoContinuity()
        continuity.observe(.inner, spread: true)
        let outer = continuity.observe(.possibleOuter, spread: false)
        XCTAssertFalse(outer.followsNarration)
        XCTAssertFalse(outer.placesPageOnRight)

        // The outer slot never commits. The intermediate size fits neither display.
        continuity.observe(.ordinary, spread: false)
        let singlePage = continuity.observe(.inner, spread: false)
        XCTAssertFalse(continuity.isCurrent(outer))
        XCTAssertTrue(singlePage.followsNarration)
        XCTAssertFalse(singlePage.placesPageOnRight)
        continuity.finishInnerReflow(placedOnRight: singlePage.placesPageOnRight)

        let ordinary = continuity.observe(.ordinary, spread: true)
        XCTAssertFalse(ordinary.followsNarration)
        XCTAssertFalse(ordinary.placesPageOnRight)
        let spread = continuity.observe(.inner, spread: true)
        XCTAssertFalse(spread.followsNarration)
        XCTAssertTrue(spread.placesPageOnRight)
        continuity.finishInnerReflow(placedOnRight: spread.placesPageOnRight)

        let repeated = continuity.observe(.inner, spread: true)
        XCTAssertFalse(repeated.followsNarration)
        XCTAssertFalse(repeated.placesPageOnRight)
    }

    func testDuoNewUnfoldInvalidatesAnOlderInnerPagination() {
        var continuity = ReaderDuoContinuity()
        continuity.observe(.possibleOuter, spread: false)
        let firstUnfold = continuity.observe(.inner, spread: true)

        let closed = continuity.observe(.possibleOuter, spread: false)
        XCTAssertFalse(closed.followsNarration)
        XCTAssertFalse(closed.placesPageOnRight)
        let latestUnfold = continuity.observe(.inner, spread: true)
        XCTAssertFalse(continuity.isCurrent(firstUnfold))
        XCTAssertTrue(continuity.isCurrent(latestUnfold))
        XCTAssertTrue(latestUnfold.followsNarration)
        XCTAssertTrue(latestUnfold.placesPageOnRight)
    }

    func testBackupImportsAndExportsPlaceAcrossBothFixtureSources() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let schema = Schema(versionedSchema: InkAndEchoSchemaV3.self)
        let store = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("library.store"))
        let container = try ModelContainer(for: schema, configurations: [store])
        let context = container.mainContext
        let ebook = directory.appendingPathComponent("book.epub")
        let audio = directory.appendingPathComponent("audiobook.m4b")
        try Data().write(to: ebook)
        try Data("fixture audio".utf8).write(to: audio)
        let book = Book(title: "Fixture", author: "Tester", ebookFileURL: ebook, audiobookFileURL: audio)
        context.insert(book)
        try context.save()
        let input = AlignmentInput(segments: [
            TextSegment(id: "chapter-1", text: "Call me Ishmael."),
            TextSegment(id: "appendix-🌿", text: "Café\u{2009}déjà\u{00A0}vu."),
        ])
        let service = AlignmentService(modelContext: context)
        let apple = try backupURL("sync-backup-progress")
        let android = try backupURL("sync-backup-progress-android")
        let old = try backupURL("sync-backup")

        // Opening to the first page updates library recency, so it is newer
        // than either fixture even though this reader has never moved.
        let placeholder = ReadingProgress(book: book)
        context.insert(placeholder)
        book.progress = placeholder
        placeholder.recordReadingPosition(
            segmentID: "chapter-1", page: 0, word: 0, visibleBookWord: 0,
            wordCount: 6, opening: true, at: Date(timeIntervalSince1970: 1_820_000_000)
        )
        XCTAssertNil(placeholder.savedPositionDate)
        XCTAssertEqual(placeholder.readingPercent, 0)
        try context.save()

        let appleExpected = try XCTUnwrap(SyncBackup.decode(Data(contentsOf: apple)).progress)
        let first = try await service.importSyncBackup(from: apple, for: book, input: input)
        XCTAssertEqual(first.progress, .applied(audioSeconds: nil, movedBackward: false))
        XCTAssertNil(book.progress?.savedAudioSeconds)
        XCTAssertEqual(book.progress?.currentCFI, "chapter-1")
        XCTAssertEqual(book.progress?.firstWordIndex, 2)
        XCTAssertEqual(book.progress?.readingPercent, 33)
        let firstExport = try await service.exportSyncBackup(for: book, input: input)
        XCTAssertEqual(try SyncBackup.decode(firstExport).progress, appleExpected)

        let androidExpected = try XCTUnwrap(SyncBackup.decode(Data(contentsOf: android)).progress)
        let second = try await service.importSyncBackup(from: android, for: book, input: input)
        XCTAssertEqual(second.progress, .applied(audioSeconds: 2.25, movedBackward: false))
        XCTAssertEqual(book.progress?.savedAudioSeconds, 2.25)
        XCTAssertEqual(book.progress?.currentCFI, "appendix-🌿")
        XCTAssertEqual(book.progress?.firstWordIndex, 1)
        XCTAssertEqual(book.progress?.bookWordIndex, 4)
        XCTAssertEqual(book.progress?.readingPercent, 66)
        XCTAssertEqual(book.progress?.positionUpdatedAt, androidExpected.updatedAt)

        let duplicate = try await service.importSyncBackup(from: android, for: book, input: input)
        XCTAssertEqual(duplicate.progress, .unchanged)
        XCTAssertNil(duplicate.progress.notice)
        let older = try await service.importSyncBackup(from: apple, for: book, input: input)
        XCTAssertEqual(older.progress, .keptLocal)
        XCTAssertEqual(older.progress.notice, "Kept your place on this device, it was newer")
        let withoutProgress = try await service.importSyncBackup(from: old, for: book, input: input)
        XCTAssertEqual(withoutProgress.progress, .unchanged)
        let remapped = AlignmentInput(segments: [TextSegment(id: "different", text: "Call me Ishmael."), input.segments[1]])
        let mismatched = try await service.importSyncBackup(from: android, for: book, input: remapped)
        XCTAssertEqual(mismatched.progress, .unchanged)
        let secondExport = try await service.exportSyncBackup(for: book, input: input)
        XCTAssertEqual(try SyncBackup.decode(secondExport).progress, androidExpected)

        // A reflow puts the same local word on a page starting one word earlier.
        placeholder.recordReadingPosition(
            segmentID: "appendix-🌿", page: 0, word: 1, visibleBookWord: 3, wordCount: 6, opening: false
        )
        try context.save()
        let reflowed = try await service.exportSyncBackup(for: book, input: input)
        let reflowedPlace = try XCTUnwrap(SyncBackup.decode(reflowed).progress)
        XCTAssertEqual(reflowedPlace.wordIndex, 3)
        XCTAssertEqual(reflowedPlace.percent, 50)
        XCTAssertEqual(reflowedPlace.updatedAt, androidExpected.updatedAt)
        XCTAssertEqual(placeholder.firstWordIndex, 1)

        placeholder.recordReadingPosition(
            segmentID: "appendix-🌿", page: 1, word: 2, visibleBookWord: 5, wordCount: 6,
            opening: false, at: androidExpected.updatedAt.addingTimeInterval(-0.5)
        )
        placeholder.currentAudioSeconds = 3
        try context.save()
        let backward = try await service.importSyncBackup(from: android, for: book, input: input)
        XCTAssertEqual(backward.progress, .applied(audioSeconds: 2.25, movedBackward: true))
        XCTAssertEqual(backward.progress.notice, "A newer backup restored an earlier place")
        XCTAssertEqual(placeholder.firstWordIndex, 1)
        XCTAssertEqual(placeholder.currentAudioSeconds, 2.25)
        XCTAssertEqual(try ModelContext(container).fetch(FetchDescriptor<ReadingProgress>()).count, 1)
    }

    func testDirectAudioSwitchKeepsBothPlayheadsAndLoadsImportedTimeExactly() throws {
        let schema = Schema(versionedSchema: InkAndEchoSchemaV3.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = container.mainContext
        let file = try XCTUnwrap(Bundle.main.url(forResource: "demo-book", withExtension: "m4b"))
        let a = Book(title: "A", author: "Tester", audiobookFileURL: file)
        let b = Book(title: "B", author: "Tester", audiobookFileURL: file)
        context.insert(a)
        context.insert(b)
        let imported = ReadingProgress(book: b, currentAudioSeconds: 25, lastReadAt: .distantPast)
        imported.audioPositionRecorded = true
        imported.audioPositionIsImported = true
        context.insert(imported)
        b.progress = imported
        try context.save()

        let coordinator = AudioCoordinator()
        defer { coordinator.unload() }
        XCTAssertTrue(coordinator.switchTo(book: a))
        coordinator.engine.seek(to: 12.5)
        XCTAssertTrue(coordinator.switchTo(book: b, smartRewind: true))
        XCTAssertEqual(coordinator.engine.currentTime, 25)
        XCTAssertEqual(a.progress?.savedAudioSeconds, 12.5)
        coordinator.engine.seek(to: 31)
        XCTAssertTrue(coordinator.switchTo(book: a))
        XCTAssertEqual(coordinator.engine.currentTime, 12.5)
        XCTAssertEqual(b.progress?.savedAudioSeconds, 31)
        XCTAssertEqual(b.progress?.audioPositionIsImported, false)
    }

    func testResumeShortcutContinuesPreviouslyPlayingBookAtSavedPosition() throws {
        for readerLoadsFirst in [false, true] {
            try withShortcutAudioFixture { book, defaults in
                do {
                    let previous = AudioCoordinator(playbackDefaults: defaults)
                    XCTAssertTrue(previous.switchTo(book: book))
                    previous.engine.seek(to: 25)
                    try previous.engine.play()
                }
                // The normal reader can start loading before perform() runs.
                // Age the checkpoint enough to detect an accidental rewind.
                let progress = try XCTUnwrap(book.progress)
                progress.lastReadAt = .distantPast
                let current = AudioCoordinator(playbackDefaults: defaults)
                defer { current.unload() }
                if readerLoadsFirst {
                    XCTAssertTrue(current.present(book: book, backgroundMode: false))
                    XCTAssertEqual(current.engine.state, .ready)
                    XCTAssertEqual(current.engine.currentTime, 25 - AudioEngine.smartRewindSeconds)
                }
                current.resumePlaybackForShortcut(for: book)
                XCTAssertTrue(current.isLoaded(book))
                XCTAssertEqual(current.engine.state, .playing)
                XCTAssertEqual(current.engine.currentTime, 25)

                current.engine.seek(to: 31)
                current.resumePlaybackForShortcut(for: book)
                XCTAssertEqual(current.engine.state, .playing)
                XCTAssertEqual(current.engine.currentTime, 31)
            }
        }
    }

    func testResumeShortcutLeavesPausedBookPausedAcrossRelaunch() throws {
        try withShortcutAudioFixture { book, defaults in
            do {
                let previous = AudioCoordinator(playbackDefaults: defaults)
                XCTAssertTrue(previous.switchTo(book: book))
                previous.engine.seek(to: 25)
                try previous.engine.play()
                previous.engine.pause()
                previous.resumePlaybackForShortcut(for: book)
                XCTAssertEqual(previous.engine.state, .paused)
            }

            let current = AudioCoordinator(playbackDefaults: defaults)
            defer { current.unload() }
            XCTAssertTrue(current.present(book: book, backgroundMode: false))
            current.resumePlaybackForShortcut(for: book)
            XCTAssertEqual(current.engine.state, .ready)
            XCTAssertEqual(current.engine.currentTime, book.progress?.savedAudioSeconds)
        }
    }

    private func withShortcutAudioFixture(_ test: (Book, UserDefaults) throws -> Void) throws {
        let suite = "ResumeCurrentBookTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let schema = Schema(versionedSchema: InkAndEchoSchemaV3.self)
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let audio = try XCTUnwrap(Bundle.main.url(forResource: "demo-book", withExtension: "m4b"))
        let book = Book(title: "Fixture", author: "Tester", audiobookFileURL: audio)
        container.mainContext.insert(book)
        try container.mainContext.save()
        try test(book, defaults)
    }

    private func backupURL(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "inkecho-sync.json"))
    }
}
