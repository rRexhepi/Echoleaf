import Foundation
import SwiftData
import UIKit
import InkAndEchoCore

/// App-level alignment state. Owns the long-running WhisperKit Task so it
/// survives `ReaderView` being popped off the navigation stack. Library
/// rows + reader banner both subscribe to the same instance.
///
/// Single in-flight job at a time — the WhisperKit instance and the JIT
/// CoreML kernels can't safely be shared across two concurrent alignment
/// runs. The `start(book:)` call is a no-op when another job is running.
@MainActor
@Observable
final class AlignmentCoordinator {
    private(set) var currentBookID: UUID?
    /// Title of the running job's book, for named busy copy when a second
    /// book asks for the single alignment slot.
    private(set) var currentBookTitle: String?
    private(set) var stage: AlignmentStage?
    private(set) var showsProgress = false
    private(set) var isPaused = false
    private(set) var requiresManualResume = false
    private(set) var notice: AlignmentNotice?
    private(set) var backupNotice: AlignmentNotice?

    /// Interim alignment for the running job, truncated at the transcription
    /// frontier (`partialCoveredThrough`, audio seconds). Views observe
    /// `partialRevision` for each partial and the book's file revision when
    /// the job ends, without comparing multi-MB maps.
    private(set) var partialMap: AlignmentMap?
    private(set) var partialCoveredThrough: Double = 0
    private(set) var partialRevision = 0
    /// Anchors-per-minute measured a couple of chunks in, when suspiciously
    /// low (likely the wrong audiobook for this book). Persistent for the
    /// rest of the job — the stage pipe is one-way, so the existing cancel
    /// affordances are the escape hatch, not a blocking dialog.
    private(set) var lowMatchWarning: Double?

    var isRunning: Bool { currentBookID != nil }

    var progressDescription: String {
        if requiresManualResume { return "Paused. Open progress to resume." }
        if isPaused { return "Waiting to resume" }
        return stage?.displayText ?? "Preparing"
    }

    func isRunning(for bookID: UUID) -> Bool { currentBookID == bookID }

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var request: AlignmentRequest?
    @ObservationIgnored private var sceneActive = false
    @ObservationIgnored private var cleanedOrphans = false
    private let store: AlignmentJobStore?
    #if DEBUG
    var beforeAlignment: (@MainActor () async throws -> Void)?
    #endif

    init(store: AlignmentJobStore? = .device) {
        self.store = store
    }
    private var pendingAlignmentTasks: [UUID: Int] = [:]
    private var bookFileOperations: Set<UUID> = []
    private var fileChangeRevisions: [UUID: Int] = [:]

    func hasBookFileOperation(for bookID: UUID) -> Bool { bookFileOperations.contains(bookID) }

    func canBeginBookFileOperation(for bookID: UUID) -> Bool {
        !isRunning(for: bookID) && pendingAlignmentTasks[bookID] == nil && !hasBookFileOperation(for: bookID)
    }

    func beginBookFileOperation(for bookID: UUID) -> Bool {
        guard canBeginBookFileOperation(for: bookID) else { return false }
        bookFileOperations.insert(bookID)
        return true
    }

    func endBookFileOperation(for bookID: UUID) {
        bookFileOperations.remove(bookID)
    }

    func fileChangeRevision(for bookID: UUID) -> Int { fileChangeRevisions[bookID, default: 0] }

    @discardableResult
    func alignmentFileChanged(for bookID: UUID) -> Int {
        fileChangeRevisions[bookID, default: 0] += 1
        store?.discardFailedCheckpoints(for: bookID)
        return fileChangeRevision(for: bookID)
    }

    /// Book-local feedback when a job cannot start now. Checked before any
    /// question, so consent is never asked for a job that cannot run.
    func startBlockedReason(for bookID: UUID) -> String? {
        if hasBookFileOperation(for: bookID) {
            return "An audiobook or sync backup operation is in progress for this book."
        }
        guard isRunning else { return nil }
        let running = currentBookTitle.map { "“\($0)”" } ?? "another book"
        return "Still aligning \(running). Open its progress to cancel it."
    }

    // Each attempt fences its progress callbacks and map publication.
    private var generation = 0

    /// Returns book-local feedback if the single alignment slot is busy.
    @discardableResult
    func start(
        book: Book,
        modelContext: ModelContext,
        choice: AlignmentChoice,
        allowOtherTranscriptModels: Bool = true
    ) -> String? {
        if let busy = startBlockedReason(for: book.id) { return busy }
        let job = store?.retry(for: book.id, choice: choice, allowOtherModels: allowOtherTranscriptModels) ?? AlignmentRequest(
            bookID: book.id, choiceRaw: choice.rawValue, allowOtherTranscriptModels: allowOtherTranscriptModels
        )
        do {
            try store?.save(job)
        } catch {
            notice = AlignmentNotice(bookTitle: book.title, message: error.localizedDescription, failed: true)
            return nil
        }
        if let notice { dismissNotice(notice.id) }
        begin(job, for: book, showProgress: true)
        run(job, book: book, modelContext: modelContext, choice: choice)
        return nil
    }

    private func begin(_ job: AlignmentRequest, for book: Book, showProgress: Bool) {
        request = job
        currentBookID = book.id
        currentBookTitle = book.title
        showsProgress = showProgress
        stage = .loadingModel(model: "preparing")
    }

    func reopenProgress(for bookID: UUID) {
        if isRunning(for: bookID) { showsProgress = true }
    }

    func continueInBackground() {
        showsProgress = false
    }

    func resumeManually(modelContext: ModelContext) {
        guard requiresManualResume, let request else { return }
        do {
            try store?.resetAutoResume(for: request)
            requiresManualResume = false
            resumeIfNeeded(modelContext: modelContext)
        } catch {
            retire(request, result: .init(
                bookTitle: currentBookTitle ?? "", message: error.localizedDescription, failed: true
            ))
        }
    }

    func dismissNotice(_ id: UUID) {
        if backupNotice?.id == id {
            backupNotice = nil
            return
        }
        guard notice?.id == id else { return }
        notice = nil
        try? store?.dismissNotice(id)
    }

    func showBackupNotice(bookTitle: String, message: String, failed: Bool = false) {
        backupNotice = AlignmentNotice(bookTitle: bookTitle, message: message, failed: failed)
    }

    func setSceneActive(_ active: Bool, modelContext: ModelContext) {
        sceneActive = active
        if active {
            if !cleanedOrphans {
                store?.removeOrphans()
                cleanedOrphans = true
            }
            if notice == nil { notice = store?.loadNotice() }
            resumeIfNeeded(modelContext: modelContext)
        }
    }

    private func resumeIfNeeded(modelContext: ModelContext) {
        guard !requiresManualResume, let job = request ?? store?.load(), task == nil,
              let choice = AlignmentChoice(rawValue: job.choiceRaw) else { return }

        let id = job.bookID
        let descriptor = FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        guard let books = try? modelContext.fetch(descriptor) else { return }
        guard let book = books.first else {
            if request != nil {
                retire(job)
            } else {
                try? store?.remove(job)
            }
            return
        }
        if request == nil {
            begin(job, for: book, showProgress: false)
            if let store, (try? store.allowAutoResume(of: job)) != true {
                requiresManualResume = true
                isPaused = true
                return
            }
        }
        run(job, book: book, modelContext: modelContext, choice: choice)
    }

    private func run(_ job: AlignmentRequest, book: Book, modelContext: ModelContext, choice: AlignmentChoice) {
        let bookID = book.id
        generation += 1
        let attempt = generation
        let predecessor = task
        isPaused = false
        stage = .loadingModel(model: "preparing")
        pendingAlignmentTasks[bookID, default: 0] += 1
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                let remaining = self.pendingAlignmentTasks[bookID, default: 1] - 1
                self.pendingAlignmentTasks[bookID] = remaining > 0 ? remaining : nil
                if self.request == nil, self.generation == attempt + 1 { self.task = nil }
                if self.request?.id != job.id, self.store?.hasFailedCheckpoint(job) != true {
                    self.store?.removeCheckpoint(job)
                }
            }
            await predecessor?.value
            guard self.generation == attempt else { return }

            let lease = AlignmentBackgroundLease { @MainActor @Sendable [weak self] in
                #if !targetEnvironment(macCatalyst)
                guard let self, self.generation == attempt else { return }
                self.backgroundTimeExpired()
                #endif
            }
            defer { lease.end() }

            let service = AlignmentService(modelContext: modelContext)
            let result: AlignmentNotice
            do {
                #if DEBUG
                try await self.beforeAlignment?()
                #endif
                let map = try await service.runAlignment(
                    for: book, choice: choice, allowOtherTranscriptModels: job.allowOtherTranscriptModels,
                    checkpointDirectory: self.store?.checkpointDirectory(job),
                    canPublish: { self.generation == attempt }
                ) { [weak self] map, coveredThrough in
                    guard let self, self.generation == attempt, !self.isPaused,
                          coveredThrough > self.partialCoveredThrough else { return }
                    self.partialMap = map
                    self.partialCoveredThrough = coveredThrough
                    self.partialRevision += 1
                } progress: { [weak self] stage in
                    guard let self, self.generation == attempt, !self.isPaused else { return }
                    self.updateStage(stage)
                }
                result = AlignmentNotice(bookTitle: book.title, message: Self.completionToast(for: map), failed: false)
            } catch {
                guard self.generation == attempt else { return }
                if self.isPaused {
                    // The staged map or last committed transcript clip will
                    // be available to the next attempt, even after relaunch.
                    self.generation += 1
                    self.task = nil
                    if self.sceneActive { self.resumeIfNeeded(modelContext: modelContext) }
                    return
                }
                result = AlignmentNotice(bookTitle: book.title, message: error.localizedDescription, failed: true)
            }
            guard self.generation == attempt else { return }
            self.retire(job, result: result)
        }
    }

    private func updateStage(_ next: AlignmentStage) {
        // The matcher can be done while its map is still being saved.
        if case .complete = next { return }
        if case .lowMatchWarning(let perMinute) = next {
            lowMatchWarning = perMinute
            return
        }
        // WhisperKit's snippet callbacks may arrive after a newer stage.
        if case .transcribing(_, let fraction, _) = next {
            switch stage {
            case .aligning:
                return
            case .transcribing(_, let previous?, _) where (fraction ?? 0) < previous:
                return
            default:
                break
            }
        }
        stage = next
    }

    /// "Synced N% · K rough chapters" when the map carries per-chapter
    /// confidence and any chapter fell under the rough threshold; the
    /// familiar anchor-count line otherwise.
    private static func completionToast(for map: AlignmentMap) -> String {
        let count = map.words.count
        guard count > 0 else {
            return "Alignment finished but no anchors landed. The audiobook may not match this EPUB."
        }
        let rough = map.roughSegmentIDs().count
        if rough > 0, let fraction = map.overallMatchedFraction {
            let pct = Int((fraction * 100).rounded())
            return "Alignment complete · synced ~\(pct)% · \(rough) rough chapter\(rough == 1 ? "" : "s") won't word-highlight"
        }
        return "Alignment complete · \(count) paragraph anchors synced"
    }

    func cancel() {
        guard let job = request else { return }
        task?.cancel()
        retire(job)
    }

    func backgroundTimeExpired() {
        guard task != nil else { return }
        isPaused = true
        task?.cancel()
    }

    private func retire(_ job: AlignmentRequest, result: AlignmentNotice? = nil) {
        // Keep an unwinding task as the predecessor of a new job.
        generation += 1
        request = nil
        currentBookID = nil
        currentBookTitle = nil
        showsProgress = false
        isPaused = false
        requiresManualResume = false
        stage = nil
        partialMap = nil
        partialCoveredThrough = 0
        lowMatchWarning = nil
        fileChangeRevisions[job.bookID, default: 0] += 1
        try? store?.finish(job, result: result)
        if task == nil, result?.failed != true { store?.removeCheckpoint(job) }
        if let result { notice = result }
    }
}

struct AlignmentNotice: Codable, Identifiable {
    let id: UUID
    let bookTitle: String
    let message: String
    let failed: Bool

    init(bookTitle: String, message: String, failed: Bool) {
        id = UUID()
        self.bookTitle = bookTitle
        self.message = message
        self.failed = failed
    }
}

struct AlignmentRequest: Codable {
    let id: UUID
    let bookID: UUID
    let choiceRaw: String
    let allowOtherTranscriptModels: Bool

    init(bookID: UUID, choiceRaw: String, allowOtherTranscriptModels: Bool) {
        self.id = UUID()
        self.bookID = bookID
        self.choiceRaw = choiceRaw
        self.allowOtherTranscriptModels = allowOtherTranscriptModels
    }
}

struct AlignmentJobStore {
    private struct State: Codable {
        var request: AlignmentRequest?
        var notice: AlignmentNotice?
        var attempts: Int?
        var checkpointCount: Int?
        var failed: [AlignmentRequest]?
    }

    let directory: URL

    static var device: Self? {
        #if targetEnvironment(macCatalyst)
        nil
        #else
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.map {
            Self(directory: $0.appendingPathComponent("AlignmentJobs"))
        }
        #endif
    }

    private var stateURL: URL { directory.appendingPathComponent("state.json") }

    func checkpointDirectory(_ job: AlignmentRequest) -> URL {
        directory.appendingPathComponent(job.id.uuidString)
    }

    func load() -> AlignmentRequest? { read().request }
    func loadNotice() -> AlignmentNotice? { read().notice }

    func retry(for bookID: UUID, choice: AlignmentChoice, allowOtherModels: Bool) -> AlignmentRequest? {
        read().failed?.first {
            $0.bookID == bookID && $0.choiceRaw == choice.rawValue && $0.allowOtherTranscriptModels == allowOtherModels
        }
    }

    func save(_ job: AlignmentRequest) throws {
        var directory = directory
        try FileManager.default.createDirectory(at: checkpointDirectory(job), withIntermediateDirectories: true)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        var state = read()
        state.request = job
        state.failed?.removeAll { $0.id == job.id }
        state.attempts = 1
        state.checkpointCount = countCheckpoints(job)
        try write(state)
    }

    func remove(_ job: AlignmentRequest) throws {
        try finish(job, result: nil)
        removeCheckpoint(job)
    }

    func finish(_ job: AlignmentRequest, result: AlignmentNotice?) throws {
        var state = read()
        guard state.request?.id == job.id else { return }
        state.request = nil
        state.attempts = nil
        state.checkpointCount = nil
        if let result { state.notice = result }
        if result?.failed == true, countCheckpoints(job) > 0 { state.failed = (state.failed ?? []) + [job] }
        try write(state)
    }

    func allowAutoResume(of job: AlignmentRequest) throws -> Bool {
        var state = read()
        guard state.request?.id == job.id else { return false }
        let count = countCheckpoints(job)
        let hasProgress = count > (state.checkpointCount ?? 0)
        let attempts = hasProgress ? 0 : (state.attempts ?? 0)
        // Repeated termination during model load must not create a launch
        // loop. A new checkpoint or an explicit Resume resets the limit.
        guard attempts < 2 else { return false }
        state.attempts = attempts + 1
        state.checkpointCount = count
        try write(state)
        return true
    }

    func resetAutoResume(for job: AlignmentRequest) throws {
        var state = read()
        guard state.request?.id == job.id else { return }
        state.attempts = 1
        state.checkpointCount = countCheckpoints(job)
        try write(state)
    }

    func dismissNotice(_ id: UUID) throws {
        var state = read()
        guard state.notice?.id == id else { return }
        state.notice = nil
        try write(state)
    }

    func removeCheckpoint(_ job: AlignmentRequest) {
        try? FileManager.default.removeItem(at: checkpointDirectory(job))
    }

    func hasFailedCheckpoint(_ job: AlignmentRequest) -> Bool {
        read().failed?.contains { $0.id == job.id } == true
    }

    func discardFailedCheckpoints(for bookID: UUID) {
        var state = read()
        let removed = state.failed?.filter { $0.bookID == bookID } ?? []
        guard !removed.isEmpty else { return }
        state.failed?.removeAll { $0.bookID == bookID }
        guard (try? write(state)) != nil else { return }
        removed.forEach(removeCheckpoint)
    }

    func removeOrphans() {
        let state = read()
        var retained = Set((state.failed ?? []).map(\.id))
        if let request = state.request { retained.insert(request.id) }
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for url in urls {
            guard let id = UUID(uuidString: url.lastPathComponent), !retained.contains(id) else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func countCheckpoints(_ job: AlignmentRequest) -> Int {
        let files = FileManager.default.enumerator(
            at: checkpointDirectory(job), includingPropertiesForKeys: nil, options: .skipsHiddenFiles
        )
        return files?.allObjects.compactMap { $0 as? URL }.count { $0.pathExtension == "json" } ?? 0
    }

    private func read() -> State {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return state
    }

    private func write(_ state: State) throws {
        try JSONEncoder().encode(state).write(to: stateURL, options: .atomic)
    }
}

@MainActor
private final class AlignmentBackgroundLease {
    private var id: UIBackgroundTaskIdentifier = .invalid
    private let priorIdleTimer = UIApplication.shared.isIdleTimerDisabled
    private var ended = false

    init(onExpiry: @escaping @MainActor @Sendable () -> Void) {
        UIApplication.shared.isIdleTimerDisabled = true
        id = UIApplication.shared.beginBackgroundTask(withName: "InkAndEcho.alignment") { @MainActor @Sendable [weak self] in
            onExpiry()
            self?.endAssertion()
        }
    }

    func end() {
        guard !ended else { return }
        ended = true
        UIApplication.shared.isIdleTimerDisabled = priorIdleTimer
        endAssertion()
    }

    private func endAssertion() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
