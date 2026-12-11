import Foundation
import InkAndEchoCore
import SwiftData
import XCTest
@testable import InkAndEcho

@MainActor
final class BackupPlaceRestoreTests: XCTestCase {
    private let input = AlignmentInput(segments: [
        TextSegment(id: "one", title: "Chapter One", text: String(repeating: "word ", count: 3_000)),
        TextSegment(id: "two", title: "Chapter Two", text: String(repeating: "word ", count: 3_000)),
        TextSegment(id: "three", text: String(repeating: "word ", count: 4_000)),
    ])
    private let alignment = AlignmentCoordinator(store: nil)
    private var directory: URL!
    private var container: ModelContainer!
    private var context: ModelContext { container.mainContext }
    private var service: AlignmentService { AlignmentService(modelContext: context) }

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let schema = Schema(versionedSchema: InkAndEchoSchemaV3.self)
        let store = ModelConfiguration(schema: schema, url: directory.appendingPathComponent("library.store"))
        container = try ModelContainer(for: schema, configurations: [store])
    }

    override func tearDown() async throws {
        container = nil
        try FileManager.default.removeItem(at: directory)
    }

    func testWalkthroughRestoresAnOlderBackupOverFirstPageWordSix() async throws {
        // Row 1. Re-importing and opening the same ebook saved word 6 with
        // a newer timestamp, but it is still the first page.
        let book = try makeBook()
        let local = try saveLocalPlace(
            book, word: 6, audio: nil, at: Date(timeIntervalSince1970: 1_796_724_060)
        )
        let incoming = SyncBackup.Progress(
            wordIndex: 1_500, audioSeconds: 140, percent: 15, updatedAt: Date(timeIntervalSince1970: 1_796_679_000)
        )
        let source = try makeBackup(for: book, progress: incoming)
        XCTAssertTrue(alignment.beginBookFileOperation(for: book.id))
        defer { alignment.endBookFileOperation(for: book.id) }
        var restored = try await service.importSyncBackup(from: source, for: book, input: input, alignment: alignment)
        let published = try XCTUnwrap(restored.publishedSync)
        XCTAssertEqual(published.revision, alignment.fileChangeRevision(for: book.id))
        XCTAssertNotNil(book.alignmentMapURL)
        XCTAssertEqual(local.firstWordIndex, 6)
        XCTAssertEqual(SyncBackupPlace.decide(
            published.place, geometry: .pages(current: 0, count: 40, pairing: nil, target: 5),
            localWord: 6, savedAudio: nil, playerTime: 0
        ), .take)
        let place = try XCTUnwrap(published.place)
        let now = Date(timeIntervalSince1970: 1_798_000_000.1258)
        restored.progress = service.commitBackupPlace(place, to: book, now: now)
        XCTAssertEqual(restored.notice, "Sync backup restored.\nRestored your place: Chapter One, 15%.")
        let saved = try savedPlaceOnDisk()
        XCTAssertEqual(saved.word, 1_500)
        XCTAssertEqual(saved.audio, 140)
        XCTAssertEqual(saved.positionDate, Date(timeIntervalSince1970: 1_798_000_000.125))
    }

    func testImmediateAndConfirmedSaveFailuresKeepSyncAndPlace() async throws {
        // Rows 31 and 32.
        let book = try makeBook()
        let local = try saveLocalPlace(book, word: 6, audio: 0)
        let before = BackupSavedProgress(local)
        let error = CocoaError(.fileWriteOutOfSpace)
        let source = try makeBackup(for: book, progress: progress())
        let restored = try await service.importSyncBackup(from: source, for: book, input: input, alignment: alignment)
        let question = try question(for: book, published: restored.publishedSync)
        XCTAssertTrue(alignment.beginBookFileOperation(for: book.id))
        var immediate = restored
        immediate.progress = service.commitBackupPlace(question.place, to: book, save: { throw error })
        alignment.endBookFileOperation(for: book.id)
        XCTAssertEqual(immediate.notice, "Sync restored. Reading progress could not be saved. \(error.localizedDescription)")
        XCTAssertEqual(BackupSavedProgress(local), before)
        XCTAssertEqual(try savedPlaceOnDisk(), before)

        let confirmed = service.goToBackupPlace(question, alignment: alignment, isCurrentReader: { true }, save: { throw error })
        XCTAssertEqual(confirmed.notice, immediate.notice)
        XCTAssertEqual(try savedPlaceOnDisk(), before)
        XCTAssertEqual(BackupSavedProgress(local), before)
        XCTAssertNotNil(book.resolvedAlignmentMapURL)
    }

    func testStayHereStaleConfirmationsAndBusyLeaveThePlaceAlone() throws {
        let book = try makeBook()
        let local = try saveLocalPlace(book, word: 7_000, audio: 9_000)
        let before = BackupSavedProgress(local)
        let place = try makePlace()
        let question = BackupPlaceQuestion(bookID: book.id, revision: 0, place: place, title: "Restore?")

        // Row 37: the cancel action clears the question. A retained Go
        // There callback can no longer commit.
        XCTAssertEqual(service.goToBackupPlace(question, alignment: alignment, isCurrentReader: { false }), .unchanged)
        XCTAssertTrue(alignment.beginBookFileOperation(for: book.id))
        XCTAssertEqual(service.goToBackupPlace(question, alignment: alignment, isCurrentReader: { true }), .busy)
        alignment.endBookFileOperation(for: book.id)
        XCTAssertEqual(BackupSavedProgress(local), before)

        // Row 33a and b: replacing audio and rewriting the same alignment URL
        // each invalidate a question, even if the file paths stay the same.
        for _ in 0..<2 {
            let oldRevision = alignment.fileChangeRevision(for: book.id)
            let stale = BackupPlaceQuestion(bookID: book.id, revision: oldRevision, place: place, title: "Restore?")
            alignment.alignmentFileChanged(for: book.id)
            XCTAssertEqual(service.goToBackupPlace(stale, alignment: alignment, isCurrentReader: { true }), .unchanged)
            XCTAssertEqual(try savedPlaceOnDisk(), before)
        }

        // Row 33c: a re-import has a different book ID even if the files
        // and title are the same.
        let removed = BackupPlaceQuestion(
            bookID: book.id, revision: alignment.fileChangeRevision(for: book.id), place: place, title: "Restore?"
        )
        context.delete(book)
        try context.save()
        let replacement = try makeBook()
        XCTAssertEqual(service.goToBackupPlace(removed, alignment: alignment, isCurrentReader: { true }), .unchanged)
        XCTAssertNil(replacement.progress)
    }

    func testBackgroundTakeRequiresStartAndAnUnchangedSavedPlace() throws {
        let book = try makeBook()
        let local = try saveLocalPlace(book, word: 6, audio: nil)
        let place = try makePlace()
        let later = try service.backupStartSnapshot(for: book, textIsAtStart: false, playerTime: nil)
        let start = try service.backupStartSnapshot(for: book, textIsAtStart: true, playerTime: nil)
        XCTAssertTrue(alignment.beginBookFileOperation(for: book.id))
        defer { alignment.endBookFileOperation(for: book.id) }
        // Row 38.
        XCTAssertEqual(service.commitBackupPlace(place, to: book, snapshot: later), .unchanged)
        // Row 40.
        local.currentAudioSeconds = 3
        local.audioPositionRecorded = true
        try context.save()
        XCTAssertEqual(service.commitBackupPlace(place, to: book, snapshot: start), .unchanged)
        XCTAssertEqual(try savedPlaceOnDisk().audio, 3)
        // Row 40 without audio: a page turn saved after the snapshot is
        // read here, even though the audio is still at the start.
        local.currentAudioSeconds = 0
        try context.save()
        let textStart = try service.backupStartSnapshot(for: book, textIsAtStart: true, playerTime: 0)
        local.firstWordIndex = 250
        local.bookWordIndex = 250
        try context.save()
        XCTAssertEqual(service.commitBackupPlace(place, to: book, snapshot: textStart), .unchanged)
        XCTAssertEqual(try savedPlaceOnDisk().bookWord, 250)
        // Row 39, a fresh preflight with the player at the start.
        let unchangedStart = try service.backupStartSnapshot(for: book, textIsAtStart: true, playerTime: 0)
        XCTAssertEqual(service.commitBackupPlace(place, to: book, snapshot: unchangedStart), .applied(place, audioSeconds: 5_400))
        XCTAssertEqual(try savedPlaceOnDisk().bookWord, 4_200)
    }

    func testReaderGoneNoticeShowsOnlyForAPlaceOrAnnotations() throws {
        // Rows 38 and 39: a background KEEP says nothing, as before, even
        // when the transcript could not be cached.
        var restored = AlignmentService.BackupRestoreResult(transcriptCacheFailed: true, annotations: nil)
        XCTAssertFalse(restored.hasDetails)
        restored.progress = .applied(try makePlace(), audioSeconds: 5_400)
        XCTAssertTrue(restored.hasDetails)
        XCTAssertEqual(
            restored.notice,
            "Sync restored. The transcript could not be cached.\nRestored your place: Chapter Two, 42%."
        )
    }

    func testNoAudioInBackupKeepsPlaybackAndTimerAndImportedFlag() throws {
        // Row 35: use the real player and timer over the bundled audiobook.
        let book = try makeBook()
        book.audiobookFileURL = try XCTUnwrap(Bundle.main.url(forResource: "demo-book", withExtension: "m4b"))
        let local = try saveLocalPlace(book, word: 6, audio: 40)
        local.audioPositionIsImported = true
        try context.save()
        let suite = "BackupPlaceRestoreTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let audio = AudioCoordinator(playbackDefaults: defaults)
        XCTAssertTrue(audio.switchTo(book: book))
        try audio.engine.play()
        defer { audio.engine.pause() }
        audio.setSleepTimer(minutes: 15)
        let before = audio.engine.currentTime
        let saved = local.savedAudioSeconds
        let place = try makePlace(audio: nil)
        let question = BackupPlaceQuestion(bookID: book.id, revision: 0, place: place, title: "Restore?")
        let result = service.goToBackupPlace(question, alignment: alignment, isCurrentReader: { true })
        XCTAssertEqual(result, .applied(place, audioSeconds: nil))
        audio.applyCommittedBackupAudio(result, for: book)
        XCTAssertEqual(audio.engine.state, .playing)
        XCTAssertNotNil(audio.sleepTarget)
        XCTAssertEqual(audio.engine.currentTime, before, accuracy: 1)
        XCTAssertEqual(local.savedAudioSeconds, saved)
        XCTAssertEqual(local.audioPositionIsImported, true)
    }

    func testFollowStaysHeldAcrossKeepAndPendingAskUntilManualCooldown() throws {
        let place = try makePlace()
        let follow = FollowState()
        let now = Date(timeIntervalSince1970: 1_797_000_000)
        for target in [16, 12] {
            follow.beginBackupRestore()
            // Rows 41 and 42: a map reload and later narration ticks still
            // pass the same gate while KEEP is decided or ASK is displayed.
            let decision = SyncBackupPlace.decide(
                place, geometry: .pages(current: 16, count: 40, pairing: nil, target: target),
                localWord: 4_150, savedAudio: 1_000, playerTime: 1_000
            )
            XCTAssertEqual(decision, target == 16 ? .keep : .ask("This backup was at Chapter Two, 42%. You are at 41% here."))
            XCTAssertFalse(follow.canFollowNarration(at: now))
            XCTAssertFalse(follow.canFollowNarration(at: now.addingTimeInterval(30)))
            follow.finishBackupRestore(at: now)
            XCTAssertFalse(follow.canFollowNarration(at: now.addingTimeInterval(3.9)))
            XCTAssertTrue(follow.canFollowNarration(at: now.addingTimeInterval(4)))
        }
    }

    #if !targetEnvironment(macCatalyst)
    func testEarlierWatchCheckpointDoesNotUndoGoThere() async throws {
        // Row 34a: receive a real Watch checkpoint through the existing ledger.
        let book = try makeBook()
        _ = try saveLocalPlace(book, word: 7_000, audio: 9_000, at: .distantPast)
        let place = try makePlace()
        let question = BackupPlaceQuestion(bookID: book.id, revision: 0, place: place, title: "Restore?")
        XCTAssertEqual(service.goToBackupPlace(question, alignment: alignment, isCurrentReader: { true }), .applied(place, audioSeconds: 5_400))
        let committed = try savedPlaceOnDisk()
        let identities = PhoneWatchAudioIdentities(in: directory)
        let audio = AudioCoordinator()
        let listening = PhoneWatchListeningSync(audio: audio, context: context, identities: identities, directory: directory)
        let source = try XCTUnwrap(listening.currentSource(for: book.id))
        let identity = try await identities.resolve(bookID: book.id, source: source)
        let date = try XCTUnwrap(committed.positionDate)
        let incoming = WatchListeningPosition(
            audio: identity, deviceID: UUID(), sessionID: UUID(), sessionStartedAt: date.addingTimeInterval(-10),
            sequence: 1, listenedAt: date.addingTimeInterval(-5), seconds: 42
        )
        let acknowledged = await listening.receive(incoming)
        XCTAssertNotNil(acknowledged)
        XCTAssertEqual(try savedPlaceOnDisk(), committed)
    }
    #endif

    private func makeBook() throws -> Book {
        let folder = directory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ebook = folder.appendingPathComponent("book.epub")
        let audio = folder.appendingPathComponent("audiobook.m4b")
        try Data().write(to: ebook)
        try Data("fixture audio".utf8).write(to: audio)
        let book = Book(title: "Fixture", author: "Tester", ebookFileURL: ebook, audiobookFileURL: audio)
        context.insert(book)
        try context.save()
        return book
    }

    private func saveLocalPlace(
        _ book: Book, word: Int, audio: Double?, at date: Date = .now
    ) throws -> ReadingProgress {
        let progress = ReadingProgress(book: book, currentCFI: "one", firstWordIndex: word, lastReadAt: date)
        progress.bookWordIndex = word
        progress.bookWordCount = 10_000
        progress.positionUpdatedAt = date
        progress.currentAudioSeconds = audio ?? 0
        progress.audioPositionRecorded = audio != nil
        context.insert(progress)
        book.progress = progress
        try context.save()
        return progress
    }

    private func savedPlaceOnDisk() throws -> BackupSavedProgress {
        let rows = try ModelContext(container).fetch(FetchDescriptor<ReadingProgress>())
        return BackupSavedProgress(try XCTUnwrap(rows.first))
    }

    private func progress(audio: Double? = 5_400) -> SyncBackup.Progress {
        SyncBackup.Progress(wordIndex: 4_200, audioSeconds: audio, percent: 42, updatedAt: .distantPast)
    }

    private func makePlace(audio: Double? = 5_400) throws -> SyncBackupPlace {
        try XCTUnwrap(SyncBackupPlace(progress: progress(audio: audio), segments: input.segments, backupDuration: 36_000))
    }

    private func question(for book: Book, published: AlignmentService.PublishedSync?) throws -> BackupPlaceQuestion {
        let sync = try XCTUnwrap(published)
        return BackupPlaceQuestion(
            bookID: book.id, revision: sync.revision, place: try XCTUnwrap(sync.place), title: "Restore?"
        )
    }

    private func makeBackup(for book: Book, progress: SyncBackup.Progress) throws -> URL {
        let file = directory.appendingPathComponent("restore.inkecho-sync.json")
        let map = AlignmentMap(words: [], sentences: [], createdAt: .now, modelIdentifier: "fixture-model")
        let backup = try SyncBackup.make(
            app: .init(platform: .macos, version: "test"), audioURL: XCTUnwrap(book.resolvedAudiobookURL),
            durationSeconds: 36_000, originalFileName: "audiobook.m4b", alignment: map,
            title: book.title, author: book.author, input: input, progress: progress
        )
        try backup.encoded().write(to: file)
        return file
    }
}
