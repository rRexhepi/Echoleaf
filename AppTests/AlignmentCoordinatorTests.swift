import Foundation
import SwiftData
import XCTest
import InkAndEchoCore
@testable import InkAndEcho

@MainActor
final class AlignmentCoordinatorTests: XCTestCase {
    func testDismissAndReopenKeepsTheJobAndCancelClearsItsRequest() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let coordinator = AlignmentCoordinator(store: fixture.store)

        XCTAssertNil(coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .lightFast))
        XCTAssertTrue(coordinator.showsProgress)
        coordinator.continueInBackground()
        XCTAssertFalse(coordinator.showsProgress)
        XCTAssertTrue(coordinator.isRunning(for: fixture.book.id))
        XCTAssertEqual(fixture.store.load()?.choiceRaw, AlignmentChoice.lightFast.rawValue)
        coordinator.reopenProgress(for: UUID())
        XCTAssertFalse(coordinator.showsProgress)
        coordinator.reopenProgress(for: fixture.book.id)
        XCTAssertTrue(coordinator.showsProgress)

        coordinator.cancel()
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertFalse(coordinator.showsProgress)
        XCTAssertNil(fixture.store.load())
        XCTAssertNil(coordinator.notice)
    }

    func testAnotherJobOrFileOperationBlocksBeforeAnyQuestion() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let coordinator = AlignmentCoordinator(store: fixture.store)
        let other = UUID()
        XCTAssertNil(coordinator.startBlockedReason(for: other))

        XCTAssertTrue(coordinator.beginBookFileOperation(for: other))
        XCTAssertEqual(
            coordinator.startBlockedReason(for: other),
            "An audiobook or sync backup operation is in progress for this book."
        )
        coordinator.endBookFileOperation(for: other)

        XCTAssertNil(coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .lightFast))
        // The reader shows this before the download question, not after it.
        XCTAssertEqual(
            coordinator.startBlockedReason(for: other),
            "Still aligning “Test book”. Open its progress to cancel it."
        )
        XCTAssertEqual(
            coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .lightFast),
            coordinator.startBlockedReason(for: fixture.book.id)
        )
        coordinator.cancel()
        XCTAssertNil(coordinator.startBlockedReason(for: other))
    }

    func testRemovingABookForgetsItsAudiobookOffer() throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let key = ReaderAudioRequest.offeredKey(for: fixture.book.id)
        UserDefaults.standard.set(true, forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }
        try ImportService(modelContext: fixture.context).deleteBook(fixture.book)
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
    }

    func testCoordinatorAsksForContinuedProcessingAndPausesWhenItEnds() async throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("The Mac keeps running in the background; jobs never expire there.")
        #endif
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let scheduler = FakeAlignmentScheduler()
        let coordinator = AlignmentCoordinator(store: fixture.store)
        coordinator.makeBackgroundScheduler = { scheduler }
        var attempts = 0
        coordinator.beforeAlignment = {
            attempts += 1
            try await Task.sleep(for: .seconds(60))
        }
        coordinator.setSceneActive(true, modelContext: fixture.context)
        XCTAssertNil(coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .fast))
        try await waitUntil { attempts == 1 }
        XCTAssertEqual(scheduler.titles, ["Syncing “Test book”"])
        let task = FakeAlignmentTask()
        scheduler.start(task)

        // The system ends the time (or the person cancels it): the job
        // pauses and its checkpoints wait for the next activation.
        coordinator.setSceneActive(false, modelContext: fixture.context)
        scheduler.expire()
        XCTAssertTrue(coordinator.isPaused)
        try await waitUntil { task.finished == [false] }
        XCTAssertNotNil(fixture.store.load())
        coordinator.cancel()
    }

    func testCancelInTheProgressViewStopsTheBackgroundSyncForGood() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let scheduler = FakeAlignmentScheduler()
        let coordinator = AlignmentCoordinator(store: fixture.store)
        coordinator.makeBackgroundScheduler = { scheduler }
        var attempts = 0
        coordinator.beforeAlignment = {
            attempts += 1
            try await Task.sleep(for: .seconds(60))
        }
        coordinator.setSceneActive(true, modelContext: fixture.context)
        XCTAssertNil(coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .fast))
        try await waitUntil { attempts == 1 }
        let task = FakeAlignmentTask()
        scheduler.start(task)

        coordinator.cancel()
        try await waitUntil { task.finished == [false] }
        XCTAssertNil(fixture.store.load())
        // Coming back does not start it again.
        coordinator.setSceneActive(false, modelContext: fixture.context)
        coordinator.setSceneActive(true, modelContext: fixture.context)
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertEqual(attempts, 1)
    }

    func testExpiredJobUnwindsAndResumesOnActivation() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let coordinator = AlignmentCoordinator(store: fixture.store)

        var attempts = 0
        var unwound = false
        coordinator.beforeAlignment = {
            attempts += 1
            if attempts == 1 {
                defer { unwound = true }
                try await Task.sleep(for: .seconds(60))
            }
        }
        coordinator.setSceneActive(true, modelContext: fixture.context)
        coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .fast)
        try await waitUntil { attempts == 1 }
        coordinator.continueInBackground()
        coordinator.setSceneActive(false, modelContext: fixture.context)
        coordinator.backgroundTimeExpired()
        try await waitUntil { unwound }
        let job = try XCTUnwrap(fixture.store.load())
        XCTAssertTrue(coordinator.isPaused)
        XCTAssertEqual(attempts, 1)
        XCTAssertNil(coordinator.notice)
        XCTAssertFalse(coordinator.canBeginBookFileOperation(for: fixture.book.id))
        try fixture.stageMap(for: job)

        coordinator.setSceneActive(true, modelContext: fixture.context)
        try await waitForNotice(on: coordinator)
        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(coordinator.notice?.failed, false)
        XCTAssertFalse(coordinator.showsProgress)
        XCTAssertNotNil(fixture.book.resolvedAlignmentMapURL)
        XCTAssertNil(fixture.store.load())
        let notice = try XCTUnwrap(coordinator.notice)
        let relaunched = AlignmentCoordinator(store: fixture.store)
        relaunched.setSceneActive(true, modelContext: fixture.context)
        XCTAssertFalse(relaunched.isRunning)
        XCTAssertEqual(relaunched.notice?.id, notice.id)
        relaunched.dismissNotice(notice.id)
        XCTAssertNil(fixture.store.loadNotice())
    }

    func testRelaunchPublishesAStagedMapWithoutRetranscribing() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let job = AlignmentRequest(
            bookID: fixture.book.id, choiceRaw: AlignmentChoice.fast.rawValue, allowOtherTranscriptModels: false
        )
        try fixture.store.save(job)
        try fixture.stageMap(for: job)
        let coordinator = AlignmentCoordinator(store: fixture.store)

        coordinator.setSceneActive(true, modelContext: fixture.context)
        XCTAssertTrue(coordinator.isRunning)
        XCTAssertFalse(coordinator.showsProgress)
        try await waitForNotice(on: coordinator)
        let map = try XCTUnwrap(fixture.book.resolvedAlignmentMapURL)
        XCTAssertEqual(try AlignmentService.decodeAlignmentMap(at: map).modelIdentifier, "fixture")
        XCTAssertEqual(coordinator.notice?.failed, false)
        XCTAssertNil(fixture.store.load())
    }

    func testRelaunchRestoresTheSavedRequestAndReportsFailureOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let job = AlignmentRequest(
            bookID: fixture.book.id, choiceRaw: AlignmentChoice.light.rawValue, allowOtherTranscriptModels: false
        )
        try fixture.store.save(job)
        fixture.book.audiobookFileURL = nil
        let coordinator = AlignmentCoordinator(store: fixture.store)

        coordinator.setSceneActive(true, modelContext: fixture.context)
        XCTAssertTrue(coordinator.isRunning(for: fixture.book.id))
        XCTAssertFalse(coordinator.showsProgress)
        try await waitForNotice(on: coordinator)
        let failure = try XCTUnwrap(coordinator.notice)
        XCTAssertTrue(failure.failed)
        XCTAssertEqual(failure.bookTitle, fixture.book.title)
        XCTAssertNil(fixture.store.load())
        coordinator.setSceneActive(true, modelContext: fixture.context)
        XCTAssertEqual(coordinator.notice?.id, failure.id)
    }

    func testRepeatedRelaunchWithoutNewCheckpointsWaitsForManualResume() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let job = AlignmentRequest(
            bookID: fixture.book.id, choiceRaw: AlignmentChoice.normal.rawValue, allowOtherTranscriptModels: true
        )
        try fixture.store.save(job)
        XCTAssertTrue(try fixture.store.allowAutoResume(of: job))
        let coordinator = AlignmentCoordinator(store: fixture.store)
        coordinator.setSceneActive(true, modelContext: fixture.context)
        XCTAssertTrue(coordinator.requiresManualResume)
        XCTAssertTrue(coordinator.isPaused)
        XCTAssertNil(coordinator.notice)

        try fixture.stageMap(for: job)
        coordinator.resumeManually(modelContext: fixture.context)
        try await waitForNotice(on: coordinator)
        XCTAssertFalse(coordinator.requiresManualResume)
        XCTAssertEqual(coordinator.notice?.failed, false)
    }

    func testFailedCheckpointSurvivesAndCanBeRetried() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let audio = try XCTUnwrap(fixture.book.audiobookFileURL)
        let coordinator = AlignmentCoordinator(store: fixture.store)
        coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .fast)
        let job = try XCTUnwrap(fixture.store.load())
        try fixture.stageMap(for: job)
        fixture.book.audiobookFileURL = nil
        try await waitForNotice(on: coordinator)
        XCTAssertEqual(coordinator.notice?.failed, true)
        XCTAssertTrue(fixture.store.hasFailedCheckpoint(job))

        fixture.book.audiobookFileURL = audio
        coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .fast)
        XCTAssertEqual(fixture.store.load()?.id, job.id)
        try await waitForNotice(on: coordinator)
        XCTAssertEqual(coordinator.notice?.failed, false)
        XCTAssertFalse(fixture.store.hasFailedCheckpoint(job))
    }

    private func waitForNotice(on coordinator: AlignmentCoordinator) async throws {
        try await waitUntil { coordinator.notice != nil }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(condition())
    }

    @MainActor
    private struct Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let container: ModelContainer
        let book: Book
        var store: AlignmentJobStore { .init(directory: directory.appendingPathComponent("jobs")) }
        var context: ModelContext { container.mainContext }

        init() throws {
            container = try ModelContainer(
                for: Schema(versionedSchema: InkAndEchoSchemaV4.self),
                configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
            )
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let ebook = directory.appendingPathComponent("book.epub")
            let audio = directory.appendingPathComponent("audio.m4b")
            try Data().write(to: ebook)
            try Data().write(to: audio)
            book = Book(title: "Test book", author: "Test author", ebookFileURL: ebook, audiobookFileURL: audio)
            context.insert(book)
            try context.save()
        }

        func stageMap(for job: AlignmentRequest) throws {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let map = AlignmentMap(words: [], sentences: [], createdAt: .now, modelIdentifier: "fixture")
            try encoder.encode(map).write(to: store.checkpointDirectory(job).appendingPathComponent("alignment.json"))
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
