import Foundation
import UIKit
import InkAndEchoCore
#if os(iOS) && !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif

/// A continued-processing task the system started for an alignment.
@MainActor
protocol AlignmentContinuedTask: AnyObject {
    func report(completed: Int64, of total: Int64, subtitle: String)
    func finish(success: Bool)
}

/// Asks the system to keep an alignment running after the app leaves the
/// foreground. `onStart` hands over the task once the system runs it and
/// `onExpire` runs when the system ends it or the person cancels it.
@MainActor
protocol AlignmentContinuedScheduling: AnyObject {
    func submit(
        title: String, subtitle: String,
        onStart: @escaping @MainActor @Sendable (AlignmentContinuedTask) -> Void,
        onExpire: @escaping @MainActor @Sendable () -> Void
    ) -> Bool
    func cancelPending()
}

/// Keeps one alignment attempt alive in the background. On iOS 26 and later
/// it asks for a continued-processing task, which the system shows with the
/// alignment's progress; the short background assertion stays as the
/// fallback and covers the moments before that task starts. When the system
/// ends the time anyway, `onExpiry` pauses the job: its checkpoints and staged
/// map let it resume when the app is active again.
@MainActor
final class AlignmentBackgroundRun {
    /// The system scheduler where continued processing exists, else nil.
    static func systemScheduler() -> AlignmentContinuedScheduling? {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if #available(iOS 26.0, *) { return SystemAlignmentContinuedScheduling() }
        #endif
        return nil
    }

    /// What the sync question tells the person about leaving the app. Keep
    /// it in step with `systemScheduler()` and the expiry handling in
    /// AlignmentCoordinator, which pauses only off the Mac.
    static var behavior: AlignmentBackgroundBehavior {
        #if targetEnvironment(macCatalyst)
        return .runsWhileOpen
        #else
        if #available(iOS 26.0, *) { return .continuesWithSystemProgress }
        return .pausesSoonAfterLeaving
        #endif
    }

    private let scheduler: AlignmentContinuedScheduling?
    private let onExpiry: @MainActor () -> Void
    private var assertion: UIBackgroundTaskIdentifier = .invalid
    private let priorIdleTimer: Bool
    private var continued: AlignmentContinuedTask?
    private var reportedUnits: Int64 = -1
    private var reportedStatus = "Preparing"
    private var reportedRank = -1
    private var ended = false
    private var expired = false
    /// How the run ended, kept apart from the run so a task the system
    /// starts after the run is gone still reports the real outcome.
    private let outcome = Outcome()

    @MainActor private final class Outcome {
        var succeeded = false
    }

    static let progressUnits: Int64 = 100

    init(
        title: String, scheduler: AlignmentContinuedScheduling?, holdsAssertion: Bool = true,
        onExpiry: @escaping @MainActor () -> Void
    ) {
        self.scheduler = scheduler
        self.onExpiry = onExpiry
        priorIdleTimer = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        if holdsAssertion {
            assertion = UIApplication.shared.beginBackgroundTask(withName: "InkAndEcho.alignment") {
                @MainActor @Sendable [weak self] in self?.assertionExpired()
            }
        }
        let outcome = outcome
        _ = scheduler?.submit(
            title: title, subtitle: "Preparing",
            onStart: { [weak self] task in
                // A run already released still owes the system a completion.
                guard let self else { return task.finish(success: outcome.succeeded) }
                self.continuedStarted(task)
            },
            onExpire: { [weak self] in self?.continuedExpired() }
        )
    }

    /// The progress the alignment already shows, as whole percent units:
    /// the system's progress UI moves only on whole units.
    func report(_ stage: AlignmentStage) {
        guard let fraction = Self.overallFraction(of: stage) else { return }
        let units = Int64((min(1, max(0, fraction)) * Double(Self.progressUnits)).rounded(.down))
        // A newer chunk's snippet can arrive with a smaller fraction. On the same unit only a later stage
        // updates the words: token callbacks repeat a stage and can arrive after the next one.
        let rank = Self.rank(of: stage)
        guard units > reportedUnits || (units == reportedUnits && rank > reportedRank) else { return }
        reportedUnits = units
        reportedRank = rank
        reportedStatus = stage.displayText
        continued?.report(completed: units, of: Self.progressUnits, subtitle: reportedStatus)
    }

    private static func rank(of stage: AlignmentStage) -> Int {
        switch stage {
        case .downloadingModel: 0
        case .loadingModel: 1
        case .transcribing: 2
        case .aligning: 3
        case .complete: 4
        case .lowMatchWarning: -1
        }
    }

    /// The whole job's share done: the model download, then transcription,
    /// then matching. The stage's own fraction restarts at zero when
    /// transcription begins, which would hold the system's bar at the
    /// download's end.
    static func overallFraction(of stage: AlignmentStage) -> Double? {
        switch stage {
        case .downloadingModel(let fraction): min(1, max(0, fraction)) * 0.1
        case .loadingModel: 0.1
        case .transcribing(_, let fraction, _): fraction.map { 0.1 + min(1, max(0, $0)) * 0.85 }
        case .aligning: 0.95
        case .complete: 1
        case .lowMatchWarning: nil
        }
    }

    func end(success: Bool) {
        guard !ended else { return }
        ended = true
        outcome.succeeded = success && !expired
        UIApplication.shared.isIdleTimerDisabled = priorIdleTimer
        endAssertion()
        if let continued {
            continued.finish(success: success && !expired)
        } else {
            scheduler?.cancelPending()
        }
        continued = nil
    }

    /// The short assertion ran out. A running continued task keeps the
    /// alignment going, so only the assertion ends then.
    func assertionExpired() {
        endAssertion()
        guard continued == nil, !ended, !expired else { return }
        expired = true
        onExpiry()
    }

    private func continuedStarted(_ task: AlignmentContinuedTask) {
        guard !ended else {
            task.finish(success: outcome.succeeded)
            return
        }
        continued = task
        if reportedUnits >= 0 {
            task.report(completed: reportedUnits, of: Self.progressUnits, subtitle: reportedStatus)
        }
    }

    /// The system ending the time and a person's Stop in the system's
    /// progress UI both land here with no reason given: Apple's
    /// BGContinuedProcessingTask article says only that a person's cancel
    /// invokes the expiration handler, and Apple developer forum threads
    /// 818889 and 809183 confirm there is no way to tell the two apart yet.
    /// Both pause the job, which resumes cleanly when the app is active
    /// again; the app's own Cancel in the progress view stops it for good.
    private func continuedExpired() {
        guard !ended, !expired else { return }
        expired = true
        onExpiry()
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
/// BGTaskScheduler's continued processing (iOS 26 and later). Each attempt
/// registers its own identifier under the app's permitted
/// `<bundle id>.alignment.*` prefix, then submits it: the system rejects one
/// handler for the whole wildcard.
@available(iOS 26.0, *)
@MainActor
final class SystemAlignmentContinuedScheduling: AlignmentContinuedScheduling {
    /// The calls into BGTaskScheduler, so a test can stand in for the system.
    struct Backend: Sendable {
        var register: @Sendable (String, @escaping @Sendable (any AlignmentContinuedTaskHandle) -> Void) -> Bool
        var submit: @Sendable (_ identifier: String, _ title: String, _ subtitle: String) async throws -> Void
        var cancel: @Sendable (String) -> Void

        static let system = Backend(
            register: { SystemAlignmentContinuedScheduling.register($0, handler: $1) },
            submit: { identifier, title, subtitle in
                let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
                // Queue rather than fail: the assertion covers the wait.
                request.strategy = .queue
                if #available(iOS 27.0, *) {
                    try await BGTaskScheduler.shared.submitTaskRequest(request)
                } else {
                    try BGTaskScheduler.shared.submit(request)
                }
            },
            cancel: { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: $0) }
        )
    }

    /// Remembers that a request was cancelled, so a submit that runs later,
    /// or is still in flight, cannot leave it queued.
    private final class CancelGate: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    private let backend: Backend
    private var pendingIdentifier: String?
    private var pendingGate: CancelGate?
    private var pendingSubmission: Task<Void, Never>?

    init(backend: Backend = .system) {
        self.backend = backend
    }

    /// The submission in flight, for a test to wait on.
    var submissionForTesting: Task<Void, Never>? { pendingSubmission }

    func submit(
        title: String, subtitle: String,
        onStart: @escaping @MainActor @Sendable (AlignmentContinuedTask) -> Void,
        onExpire: @escaping @MainActor @Sendable () -> Void
    ) -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let identifier = "\(bundleID).alignment.\(UUID().uuidString)"
        let handler = Self.launchHandler(onStart: onStart, onExpire: onExpire)
        guard backend.register(identifier, handler) else { return false }
        // Only one request is tracked: an earlier one would be left queued.
        cancelPending()
        pendingIdentifier = identifier
        let gate = CancelGate()
        pendingGate = gate
        let backend = backend
        pendingSubmission = Task.detached(priority: .utility) {
            // Apple asks for submission off the main thread, so a cancel can
            // land before it, during it or after it: skip it when already
            // cancelled, and cancel again when the cancel came while it ran.
            guard !gate.isCancelled else { return }
            do {
                try await backend.submit(identifier, title, subtitle)
            } catch {
                // Not permitted, or unavailable (the simulator): the
                // background assertion remains the fallback.
            }
            if gate.isCancelled { backend.cancel(identifier) }
        }
        return true
    }

    /// Registered from a nonisolated context, so the closure handed to the
    /// system cannot inherit the main actor: the system runs it on its own
    /// queue, where a main-actor closure traps on a device. Keep it
    /// nonisolated and out of `submit`: written there, the closure would be
    /// main-actor isolated again and still compile. A hosted test calls it
    /// from a nonisolated function to hold it there.
    nonisolated static func register(
        _ identifier: String, handler: @escaping @Sendable (any AlignmentContinuedTaskHandle) -> Void
    ) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in handler(task) }
    }

    /// The system calls this on a background queue, so it must not be
    /// main-actor isolated: Swift 6 would trap at its entry on a device.
    /// App state is reached by hopping to the main actor.
    nonisolated static func launchHandler(
        onStart: @escaping @MainActor @Sendable (AlignmentContinuedTask) -> Void,
        onExpire: @escaping @MainActor @Sendable () -> Void
    ) -> @Sendable (any AlignmentContinuedTaskHandle) -> Void {
        { task in
            guard task.isContinuedProcessing else {
                task.setTaskCompleted(success: false)
                return
            }
            nonisolated(unsafe) let started = task
            task.expirationHandler = {
                Task { @MainActor in onExpire() }
            }
            Task { @MainActor in onStart(SystemAlignmentContinuedTask(task: started)) }
        }
    }

    func cancelPending() {
        guard let pendingIdentifier else { return }
        pendingGate?.cancel()
        backend.cancel(pendingIdentifier)
        self.pendingIdentifier = nil
        pendingGate = nil
    }
}

/// What the launch handler needs of the system's task, so a test can hand it
/// one off the main thread.
protocol AlignmentContinuedTaskHandle: AnyObject {
    var isContinuedProcessing: Bool { get }
    var expirationHandler: (() -> Void)? { get set }
    func setTaskCompleted(success: Bool)
    func report(completed: Int64, of total: Int64, subtitle: String)
}

extension BGTask: AlignmentContinuedTaskHandle {
    var isContinuedProcessing: Bool {
        if #available(iOS 26.0, *) { return self is BGContinuedProcessingTask }
        return false
    }

    func report(completed: Int64, of total: Int64, subtitle: String) {
        guard #available(iOS 26.0, *), let task = self as? BGContinuedProcessingTask else { return }
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = completed
        task.updateTitle(task.title, subtitle: subtitle)
    }
}

@MainActor
final class SystemAlignmentContinuedTask: AlignmentContinuedTask {
    nonisolated(unsafe) private let task: any AlignmentContinuedTaskHandle

    init(task: any AlignmentContinuedTaskHandle) {
        self.task = task
    }

    func report(completed: Int64, of total: Int64, subtitle: String) {
        task.report(completed: completed, of: total, subtitle: subtitle)
    }

    func finish(success: Bool) {
        task.setTaskCompleted(success: success)
    }
}
#endif
