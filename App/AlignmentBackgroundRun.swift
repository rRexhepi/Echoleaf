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
        onStart: @escaping @MainActor (AlignmentContinuedTask) -> Void,
        onExpire: @escaping @MainActor () -> Void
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

    private let scheduler: AlignmentContinuedScheduling?
    private let onExpiry: @MainActor () -> Void
    private var assertion: UIBackgroundTaskIdentifier = .invalid
    private let priorIdleTimer: Bool
    private var continued: AlignmentContinuedTask?
    private var reportedUnits: Int64 = -1
    private var reportedStatus = "Preparing"
    private var ended = false
    private var expired = false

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
        _ = scheduler?.submit(
            title: title, subtitle: "Preparing",
            onStart: { [weak self] task in self?.continuedStarted(task) },
            onExpire: { [weak self] in self?.continuedExpired() }
        )
    }

    /// The progress the alignment already shows, as whole percent units:
    /// the system's progress UI moves only on whole units.
    func report(_ stage: AlignmentStage) {
        guard let fraction = stage.progressFraction else { return }
        let units = Int64((min(1, max(0, fraction)) * Double(Self.progressUnits)).rounded(.down))
        // A newer chunk's snippet can arrive with a smaller fraction.
        guard units > reportedUnits else { return }
        reportedUnits = units
        reportedStatus = stage.displayText
        continued?.report(completed: units, of: Self.progressUnits, subtitle: reportedStatus)
    }

    func end(success: Bool) {
        guard !ended else { return }
        ended = true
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
            task.finish(success: true)
            return
        }
        continued = task
        if reportedUnits >= 0 {
            task.report(completed: reportedUnits, of: Self.progressUnits, subtitle: reportedStatus)
        }
    }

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
    private var pendingIdentifier: String?

    func submit(
        title: String, subtitle: String,
        onStart: @escaping @MainActor (AlignmentContinuedTask) -> Void,
        onExpire: @escaping @MainActor () -> Void
    ) -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        let identifier = "\(bundleID).alignment.\(UUID().uuidString)"
        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            nonisolated(unsafe) let started = task
            task.expirationHandler = {
                Task { @MainActor in onExpire() }
            }
            Task { @MainActor in onStart(SystemAlignmentContinuedTask(task: started)) }
        }
        guard registered else { return false }
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: subtitle)
        // Queue rather than fail: the assertion covers the wait.
        request.strategy = .queue
        pendingIdentifier = identifier
        nonisolated(unsafe) let submitted = request
        Task.detached(priority: .utility) {
            // Apple asks for submission off the main thread.
            do {
                if #available(iOS 27.0, *) {
                    try await BGTaskScheduler.shared.submitTaskRequest(submitted)
                } else {
                    try BGTaskScheduler.shared.submit(submitted)
                }
            } catch {
                // Not permitted, or unavailable (the simulator): the
                // background assertion remains the fallback.
            }
        }
        return true
    }

    func cancelPending() {
        guard let pendingIdentifier else { return }
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: pendingIdentifier)
        self.pendingIdentifier = nil
    }
}

@available(iOS 26.0, *)
@MainActor
private final class SystemAlignmentContinuedTask: AlignmentContinuedTask {
    nonisolated(unsafe) private let task: BGContinuedProcessingTask

    init(task: BGContinuedProcessingTask) {
        self.task = task
    }

    func report(completed: Int64, of total: Int64, subtitle: String) {
        task.progress.totalUnitCount = total
        task.progress.completedUnitCount = completed
        task.updateTitle(task.title, subtitle: subtitle)
    }

    func finish(success: Bool) {
        task.setTaskCompleted(success: success)
    }
}
#endif
