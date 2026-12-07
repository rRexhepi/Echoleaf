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

    func testExpiredJobCanFinishPublishingACompletedMap() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let coordinator = AlignmentCoordinator(store: fixture.store)

        coordinator.start(book: fixture.book, modelContext: fixture.context, choice: .fast)
        coordinator.continueInBackground()
        coordinator.backgroundTimeExpired()
        let job = try XCTUnwrap(fixture.store.load())
        XCTAssertTrue(coordinator.isPaused)
        XCTAssertFalse(coordinator.canBeginBookFileOperation(for: fixture.book.id))
        try fixture.stageMap(for: job)

        coordinator.setSceneActive(true, modelContext: fixture.context)
        try await waitForNotice(on: coordinator)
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

    private func waitForNotice(on coordinator: AlignmentCoordinator) async throws {
        for _ in 0..<100 where coordinator.notice == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(coordinator.notice)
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
                for: Schema(versionedSchema: InkAndEchoSchemaV2.self),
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
