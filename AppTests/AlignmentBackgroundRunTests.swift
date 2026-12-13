import Foundation
@testable import InkAndEchoCore
import XCTest
@testable import InkAndEcho

@MainActor
final class AlignmentBackgroundRunTests: XCTestCase {
    func testContinuedTaskCarriesProgressAndOutlastsTheAssertion() {
        let scheduler = FakeAlignmentScheduler()
        var expiries = 0
        let run = AlignmentBackgroundRun(title: "Syncing “Book”", scheduler: scheduler, holdsAssertion: false) {
            expiries += 1
        }
        XCTAssertEqual(scheduler.titles, ["Syncing “Book”"])
        run.report(.loadingModel(model: "base"))
        let task = FakeAlignmentTask()
        scheduler.start(task)
        // Progress reported before the start arrives with it.
        XCTAssertEqual(task.reports.last?.completed, 10)
        run.report(.transcribing(snippet: nil, fraction: 0.42, etaSeconds: nil))
        run.report(.transcribing(snippet: "later", fraction: 0.40, etaSeconds: nil))
        XCTAssertEqual(task.reports.map(\.completed), [10, 45])
        XCTAssertEqual(task.reports.last?.total, 100)

        // The short assertion runs out while the continued task keeps going.
        run.assertionExpired()
        XCTAssertEqual(expiries, 0)

        run.end(success: true)
        XCTAssertEqual(task.finished, [true])
        XCTAssertEqual(scheduler.cancelled, 0)
    }

    /// A finished download and the model loading sit on the same percent as the first transcription
    /// snapshot: the words under the bar still have to change.
    func testSubtitleChangesAtTheSamePercent() {
        let scheduler = FakeAlignmentScheduler()
        let run = AlignmentBackgroundRun(title: "Syncing", scheduler: scheduler, holdsAssertion: false) {}
        let task = FakeAlignmentTask()
        scheduler.start(task)
        run.report(.downloadingModel(fraction: 1))
        run.report(.loadingModel(model: "base"))
        run.report(.transcribing(snippet: nil, fraction: 0, etaSeconds: nil))
        XCTAssertEqual(task.reports.map(\.completed), [10, 10, 10])
        XCTAssertEqual(Set(task.subtitles).count, 3, "subtitles: \(task.subtitles)")
        run.end(success: true)
    }

    /// Token callbacks arrive unordered and unfiltered: on the same percent the subtitle never goes
    /// back to an earlier stage and never changes for a repeat of the same stage.
    func testSameUnitSubtitleOnlyMovesForwardByStage() {
        let scheduler = FakeAlignmentScheduler()
        let run = AlignmentBackgroundRun(title: "Syncing", scheduler: scheduler, holdsAssertion: false) {}
        let task = FakeAlignmentTask()
        scheduler.start(task)
        run.report(.transcribing(snippet: "one", fraction: 1, etaSeconds: nil))
        run.report(.transcribing(snippet: "two", fraction: 1, etaSeconds: 30))
        run.report(.aligning)
        run.report(.transcribing(snippet: "late", fraction: 1, etaSeconds: nil))
        run.report(.transcribing(snippet: "later", fraction: 1, etaSeconds: nil))
        XCTAssertEqual(task.reports.map(\.completed), [95, 95], "reports: \(task.subtitles)")
        XCTAssertEqual(task.subtitles.last, AlignmentStage.aligning.displayText)
        run.end(success: true)
    }

    func testProgressCoversTheDownloadTranscriptionAndMatching() {
        func percent(_ stage: AlignmentStage) -> Int? {
            AlignmentBackgroundRun.overallFraction(of: stage).map { Int(($0 * 100).rounded()) }
        }
        XCTAssertEqual(percent(.downloadingModel(fraction: 0.5)), 5)
        XCTAssertEqual(percent(.downloadingModel(fraction: 1)), 10)
        // Transcription continues from the download's end instead of restarting at zero.
        XCTAssertEqual(percent(.transcribing(snippet: nil, fraction: 0, etaSeconds: nil)), 10)
        XCTAssertEqual(percent(.transcribing(snippet: nil, fraction: 0.5, etaSeconds: nil)), 53)
        XCTAssertEqual(percent(.aligning), 95)
        XCTAssertEqual(percent(.complete(wordsAligned: 1, sentencesAligned: 1)), 100)

        let scheduler = FakeAlignmentScheduler()
        let run = AlignmentBackgroundRun(title: "Syncing", scheduler: scheduler, holdsAssertion: false) {}
        let task = FakeAlignmentTask()
        scheduler.start(task)
        run.report(.downloadingModel(fraction: 1))
        run.report(.transcribing(snippet: nil, fraction: 0.05, etaSeconds: nil))
        run.report(.aligning)
        XCTAssertEqual(task.reports.map(\.completed), [10, 14, 95])
        run.end(success: true)
    }

    func testARunReleasedBeforeTheTaskStartsStillCompletesIt() async {
        for success in [true, false] {
            let scheduler = FakeAlignmentScheduler()
            var run: AlignmentBackgroundRun? = AlignmentBackgroundRun(
                title: "Syncing", scheduler: scheduler, holdsAssertion: false
            ) {}
            run?.end(success: success)
            run = nil
            let task = FakeAlignmentTask()
            scheduler.start(task)
            // The real outcome, not a blanket success.
            XCTAssertEqual(task.finished, [success])
            XCTAssertNil(run)
        }
        let scheduler = FakeAlignmentScheduler()
        let run = AlignmentBackgroundRun(title: "Syncing", scheduler: scheduler, holdsAssertion: false) {}
        run.end(success: false)
        let late = FakeAlignmentTask()
        scheduler.start(late)
        XCTAssertEqual(late.finished, [false])
    }

    #if !targetEnvironment(macCatalyst)
    /// The system calls the launch handler on its own queue. A handler that
    /// inherits the main actor traps there on a device.
    func testLaunchHandlerRunsOffTheMainThreadAndHopsToTheMainActor() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Continued processing needs iOS 26") }
        let started = expectation(description: "started on the main actor")
        let expired = expectation(description: "expired on the main actor")
        let handler = SystemAlignmentContinuedScheduling.launchHandler(
            onStart: { _ in
                XCTAssertTrue(Thread.isMainThread)
                started.fulfill()
            },
            onExpire: {
                XCTAssertTrue(Thread.isMainThread)
                expired.fulfill()
            }
        )
        let task = FakeHandle(continued: true)
        let other = FakeHandle(continued: false)
        DispatchQueue.global().async {
            handler(task)
            handler(other)
            task.expirationHandler?()
        }
        await fulfillment(of: [started, expired], timeout: 5)
        XCTAssertEqual(other.completed, [false])
    }

    /// Called synchronously from a nonisolated function: this stops
    /// compiling if `register` gains the main actor, whose closure would
    /// trap when the system runs it on its own queue.
    nonisolated func testRegisterBuildsTheSystemsHandlerOffTheMainActor() throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Continued processing needs iOS 26") }
        let identifier = "\(Bundle.main.bundleIdentifier ?? "").alignment.\(UUID().uuidString)"
        _ = SystemAlignmentContinuedScheduling.register(identifier) { task in task.setTaskCompleted(success: false) }
    }
    #endif

    /// The app on iPhone and iPad keeps the mel step off the GPU; the Mac,
    /// which keeps running in the background, keeps it.
    func testOnlyIPhoneAndIPadCountAsRunningInTheBackground() {
        #if targetEnvironment(macCatalyst)
        XCTAssertFalse(AlignmentChoice.canRunInBackground)
        #else
        XCTAssertTrue(AlignmentChoice.canRunInBackground)
        #endif
    }

    /// The sync question names what this platform's run does on leaving:
    /// the Mac keeps running while open, iOS 26 hands off to the system,
    /// earlier iOS pauses when the short assertion ends.
    func testTheSyncQuestionMatchesThisPlatformsBackgroundRun() {
        #if targetEnvironment(macCatalyst)
        XCTAssertEqual(AlignmentBackgroundRun.behavior, .runsWhileOpen)
        XCTAssertNil(AlignmentBackgroundRun.systemScheduler())
        #else
        if #available(iOS 26.0, *) {
            XCTAssertEqual(AlignmentBackgroundRun.behavior, .continuesWithSystemProgress)
            XCTAssertNotNil(AlignmentBackgroundRun.systemScheduler())
        } else {
            XCTAssertEqual(AlignmentBackgroundRun.behavior, .pausesSoonAfterLeaving)
            XCTAssertNil(AlignmentBackgroundRun.systemScheduler())
        }
        #endif
    }

    func testWithoutAContinuedTaskTheAssertionPausesTheJob() {
        let scheduler = FakeAlignmentScheduler()
        var expiries = 0
        let run = AlignmentBackgroundRun(title: "Syncing", scheduler: scheduler, holdsAssertion: false) { expiries += 1 }
        run.assertionExpired()
        run.assertionExpired()
        XCTAssertEqual(expiries, 1)
        run.end(success: false)
        XCTAssertEqual(scheduler.cancelled, 1, "A request that never started is withdrawn")
    }

    func testSystemExpiryOrCancelPausesAndFinishesUnsuccessfully() {
        let scheduler = FakeAlignmentScheduler()
        var expiries = 0
        let run = AlignmentBackgroundRun(title: "Syncing", scheduler: scheduler, holdsAssertion: false) { expiries += 1 }
        let task = FakeAlignmentTask()
        scheduler.start(task)
        scheduler.expire()
        XCTAssertEqual(expiries, 1)
        run.end(success: true)
        XCTAssertEqual(task.finished, [false])
    }
}

@MainActor
final class FakeAlignmentScheduler: AlignmentContinuedScheduling {
    var titles: [String] = []
    var cancelled = 0
    private var onStart: ((AlignmentContinuedTask) -> Void)?
    private var onExpire: (() -> Void)?

    func submit(
        title: String, subtitle: String,
        onStart: @escaping @MainActor @Sendable (AlignmentContinuedTask) -> Void,
        onExpire: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        titles.append(title)
        self.onStart = onStart
        self.onExpire = onExpire
        return true
    }

    func cancelPending() { cancelled += 1 }
    func start(_ task: FakeAlignmentTask) { onStart?(task) }
    func expire() { onExpire?() }
}

@MainActor
final class FakeAlignmentTask: AlignmentContinuedTask {
    var reports: [(completed: Int64, total: Int64)] = []
    var subtitles: [String] = []
    var finished: [Bool] = []

    func report(completed: Int64, of total: Int64, subtitle: String) {
        reports.append((completed, total))
        subtitles.append(subtitle)
    }

    func finish(success: Bool) { finished.append(success) }
}

#if !targetEnvironment(macCatalyst)
private final class FakeHandle: AlignmentContinuedTaskHandle, @unchecked Sendable {
    let isContinuedProcessing: Bool
    var expirationHandler: (() -> Void)?
    var completed: [Bool] = []

    init(continued: Bool) { isContinuedProcessing = continued }
    func setTaskCompleted(success: Bool) { completed.append(success) }
    func report(completed: Int64, of total: Int64, subtitle: String) {}
}
#endif

#if !targetEnvironment(macCatalyst)
/// The system scheduler submits off the main thread, so a cancel can land
/// before, during or after the submit. A request that reaches the system
/// after the run ended would sit in the queue and start a task nobody ends.
@MainActor
final class SystemSchedulingCancelOrderTests: XCTestCase {
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [String] = []
        func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
        var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
        /// Whether the last word on the request is that it is queued.
        var leavesRequestQueued: Bool {
            guard let last = all.last(where: { $0 == "submit" || $0 == "cancel" }) else { return false }
            return last == "submit"
        }
    }

    @available(iOS 26.0, *)
    private func scheduler(_ events: Events, submitting: @escaping @Sendable () async -> Void = {}) -> SystemAlignmentContinuedScheduling {
        SystemAlignmentContinuedScheduling(backend: .init(
            register: { _, _ in true },
            submit: { _, _, _ in
                await submitting()
                events.add("submit")
            },
            cancel: { _ in events.add("cancel") }
        ))
    }

    func testCancelRightAfterSubmitLeavesNothingQueued() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Continued processing needs iOS 26") }
        let events = Events()
        let system = scheduler(events)
        XCTAssertTrue(system.submit(title: "Syncing", subtitle: "Preparing", onStart: { _ in }, onExpire: {}))
        system.cancelPending()
        await system.submissionForTesting?.value
        XCTAssertFalse(events.leavesRequestQueued, "events: \(events.all)")
    }

    func testCancelWhileTheSubmitIsInFlightCancelsAfterIt() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Continued processing needs iOS 26") }
        let events = Events()
        let started = expectation(description: "submit in flight")
        let (release, releaseSignal) = AsyncStream<Void>.makeStream()
        let system = scheduler(events) {
            started.fulfill()
            for await _ in release { break }
        }
        XCTAssertTrue(system.submit(title: "Syncing", subtitle: "Preparing", onStart: { _ in }, onExpire: {}))
        await fulfillment(of: [started], timeout: 5)
        system.cancelPending()
        releaseSignal.yield()
        await system.submissionForTesting?.value
        XCTAssertFalse(events.leavesRequestQueued, "events: \(events.all)")
    }

    func testSubmittingAgainLeavesNoEarlierRequestQueued() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Continued processing needs iOS 26") }
        let events = Events()
        let system = SystemAlignmentContinuedScheduling(backend: .init(
            register: { _, _ in true },
            submit: { identifier, _, _ in events.add("submit \(identifier)") },
            cancel: { events.add("cancel \($0)") }
        ))
        for _ in 0..<2 {
            XCTAssertTrue(system.submit(title: "Syncing", subtitle: "Preparing", onStart: { _ in }, onExpire: {}))
            await system.submissionForTesting?.value
        }
        system.cancelPending()
        let submitted = events.all.filter { $0.hasPrefix("submit ") }.map { String($0.dropFirst(7)) }
        XCTAssertEqual(submitted.count, 2)
        XCTAssertEqual(submitted.filter { !events.all.contains("cancel \($0)") }, [], "events: \(events.all)")
    }

    func testCancelAfterTheSubmitCancelsTheRequest() async throws {
        guard #available(iOS 26.0, *) else { throw XCTSkip("Continued processing needs iOS 26") }
        let events = Events()
        let system = scheduler(events)
        XCTAssertTrue(system.submit(title: "Syncing", subtitle: "Preparing", onStart: { _ in }, onExpire: {}))
        await system.submissionForTesting?.value
        system.cancelPending()
        XCTAssertEqual(events.all, ["submit", "cancel"])
    }
}
#endif
