#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import InkAndEchoCore
import Observation
import OSLog
import SwiftData
import UIKit
import WatchConnectivity

@MainActor
@Observable
final class PhoneWatchTransfers {
    private enum AvailabilityError: LocalizedError {
        case watchUnavailable

        var errorDescription: String? {
            "Echoleaf is unavailable on the paired Apple Watch. Try again when it’s installed."
        }
    }

    private let context: ModelContext
    private let alignment: AlignmentCoordinator
    private let identities: PhoneWatchAudioIdentities
    private let listening: PhoneWatchListeningSync
    private let outgoing: URL
    private let cancellationsURL: URL
    private let logger = Logger(subsystem: "com.rexhep.InkAndEcho", category: "WatchTransfers")
    @ObservationIgnored private var ledger: WatchTransferLedger?
    @ObservationIgnored private var preparations: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var backgroundTasks: [UUID: UIBackgroundTaskIdentifier] = [:]
    @ObservationIgnored private var missingSince: [UUID: ContinuousClock.Instant] = [:]
    @ObservationIgnored private var pendingCleanup: Set<UUID> = []
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var pendingCancels: [UUID: WatchOfflineEvent]

    private(set) var snapshots: [WatchTransferSnapshot] = []
    private(set) var pendingRemovals: [WatchDownloadMetadata] = []
    private(set) var failureMessage: String?
    var presentedBook: WatchBookSummary?

    init(
        context: ModelContext, alignment: AlignmentCoordinator, identities: PhoneWatchAudioIdentities,
        listening: PhoneWatchListeningSync, directory: URL
    ) {
        self.context = context
        self.alignment = alignment
        self.identities = identities
        self.listening = listening
        outgoing = directory.appendingPathComponent("Outgoing", isDirectory: true)
        cancellationsURL = directory.appendingPathComponent("transfer-cancels.json")
        pendingCancels = (try? JSONDecoder().decode([UUID: WatchOfflineEvent].self, from: Data(contentsOf: cancellationsURL))) ?? [:]
        do {
            ledger = try WatchTransferLedger(fileURL: directory.appendingPathComponent("transfers.json"))
            reloadSnapshots()
            try prepareStagingDirectory()
        } catch {
            failureMessage = message(for: error)
        }
    }

    static var sentenceMode: Bool {
        let raw = UserDefaults.standard.string(forKey: AppSettings.readAlongModeKey)
            ?? AppSettings.initialReadAlongModeRaw()
        return raw == ReadAlongMode.sentence.rawValue
    }

    var canSend: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
        #endif
    }

    static func summary(_ book: Book) -> WatchBookSummary {
        WatchBookSummary(id: book.id, title: String(book.title.prefix(160)), author: String(book.author.prefix(100)))
    }

    func snapshot(for bookID: UUID) -> WatchTransferSnapshot? {
        snapshots.first { $0.book.id == bookID }
    }

    var installedAudio: Set<WatchAudioIdentity> { ledger?.installedAudio ?? [] }

    func sendFromPhone(_ book: Book) {
        failureMessage = nil
        presentedBook = Self.summary(book)
        guard snapshot(for: book.id) == nil else { return }
        _ = send(bookID: book.id, transferID: UUID())
    }

    func retry(_ bookID: UUID) {
        _ = send(bookID: bookID, transferID: UUID())
    }

    func handle(_ command: WatchOfflineCommand) -> WatchOfflineFailure? {
        switch command {
        case .send(let bookID, let transferID):
            return send(bookID: bookID, transferID: transferID)
        case .cancel(let bookID, let transferID, let digest):
            return cancel(bookID: bookID, transferID: transferID, digest: digest) ? nil : .transferUnavailable
        }
    }

    func attachmentChanged(for bookID: UUID) {
        do {
            if try ledger?.sourceChanged(for: bookID) == true {
                reloadSnapshots()
                cancelQueuedCheckpointsWithoutInstalledCopy()
            }
        } catch {
            failureMessage = message(for: error)
        }
        if let snapshot = snapshot(for: bookID), isActive(snapshot.phase) {
            _ = cancel(bookID: bookID, transferID: snapshot.id, digest: snapshot.audio?.sourceDigest)
        }
    }

    func cancel(_ snapshot: WatchTransferSnapshot) {
        _ = cancel(bookID: snapshot.book.id, transferID: snapshot.id, digest: snapshot.audio?.sourceDigest)
    }

    func setRemovalPending(_ pending: Bool, for copy: WatchDownloadMetadata) {
        do {
            guard try ledger?.setRemovalPending(pending, for: copy) == true else { return }
            failureMessage = nil
            reloadSnapshots()
            if pending { Self.enqueue(.checkRemovals) }
        } catch {
            failureMessage = "Echoleaf couldn’t save the change on iPhone. Try again."
        }
    }

    private func send(bookID: UUID, transferID: UUID) -> WatchOfflineFailure? {
        failureMessage = nil
        if ledger?.isCancelled(bookID: bookID, transferID: transferID) == true { return nil }
        if let current = snapshot(for: bookID) {
            if current.id == transferID { return nil }
            if current.problem == .openIPhone && UIApplication.shared.applicationState == .background {
                return .cannotPrepare
            }
            if current.problem == .transferInterrupted && outstandingTransfers()[current.id] != nil {
                failureMessage = "The previous transfer is still finishing. Try again in a moment."
                return .transferUnavailable
            }
            if isActive(current.phase) {
                failureMessage = "A download for this audiobook is already in progress."
                return .transferUnavailable
            }
        }
        guard canSend else {
            #if targetEnvironment(simulator)
            failureMessage = "Sending audiobooks requires a paired Apple Watch."
            #else
            failureMessage = "Install Echoleaf on your paired Apple Watch to send audiobooks."
            #endif
            return .transferUnavailable
        }
        guard !alignment.hasBookFileOperation(for: bookID), let book = context.book(withID: bookID),
              let source = book.resolvedAudiobookURL.flatMap(PhoneWatchAudioSource.init) else {
            failureMessage = "This audiobook is unavailable or being updated."
            return .bookUnavailable
        }
        let bookSummary = Self.summary(book)
        let previousGeneration = ledger?.generation(for: bookID) ?? 0
        guard previousGeneration < UInt64.max else { return .cannotPrepare }
        let snapshot = WatchTransferSnapshot(id: transferID, generation: previousGeneration + 1,
                                             audio: nil, book: bookSummary, phase: .preparing)
        do {
            guard try ledger?.begin(snapshot) == true else { return .cannotPrepare }
            reloadSnapshots()
        } catch {
            failureMessage = message(for: error)
            return .cannotPrepare
        }
        let map = book.resolvedAlignmentMapURL
        let mapDate = try? map?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let timeline = PhoneWatchTimeline.Source(
            audioFileRevision: 0, audioURL: source.url, ebookURL: book.resolvedEbookURL,
            alignmentURL: map, alignmentModifiedAt: mapDate
        )
        let artwork = book.coverImageData.map { downsampledCoverData($0, maxEdge: 72) }
            .flatMap { $0.count <= 16_384 ? $0 : nil }
        let assertion = UIApplication.shared.beginBackgroundTask(withName: "Echoleaf Watch audiobook") {
            @Sendable [weak self] in
            // UIKit calls the expiration handler on the main thread. End
            // the assertion there, even if the encode is still unwinding.
            MainActor.assumeIsolated {
                self?.expire(snapshot)
            }
        }
        if assertion == .invalid && UIApplication.shared.applicationState == .background {
            fail(snapshot, problem: .openIPhone)
            return .cannotPrepare
        }
        backgroundTasks[transferID] = assertion
        preparations[transferID] = Task { [weak self] in
            await self?.prepare(snapshot, source: source, timeline: timeline, artwork: artwork)
        }
        return nil
    }

    private func prepare(
        _ snapshot: WatchTransferSnapshot, source: PhoneWatchAudioSource, timeline: PhoneWatchTimeline.Source, artwork: Data?
    ) async {
        let id = snapshot.id
        let bookID = snapshot.book.id
        let work = transferDirectory(id)
        let audioURL = work.appendingPathComponent("audio.m4a")
        let package = work.appendingPathComponent("audiobook.echoleafwatch")
        var handedOff = false
        defer {
            preparations[id] = nil
            endBackgroundTask(id)
            if !handedOff { try? FileManager.default.removeItem(at: work) }
        }
        do {
            let identity = try await identities.resolve(bookID: bookID, source: source)
            try checkSource(source, for: bookID)
            guard let current = self.snapshot(for: bookID), current.id == id, current.phase == .preparing else { return }
            try update(current, audio: identity, phase: .preparing, progress: 0.04)
            try prepareStagingDirectory()
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

            async let maps = PhoneWatchTimeline.load(timeline)
            let encoded = try await WatchAACEncoder.encode(from: source.url, to: audioURL) { @Sendable [weak self] fraction in
                Task { @MainActor [weak self] in
                    self?.encodingProgress(bookID: bookID, id: id, fraction: 0.04 + fraction * 0.40)
                }
            }
            try checkSource(source, for: bookID)
            let preparedTimeline = await maps
            let seed = listening.seed(for: identity, source: source).flatMap {
                $0.seconds <= encoded.duration + 1 ? $0 : nil
            }
            // AAC priming can move the reported EOF by a fraction of a
            // sample. Keep an exact existing EOF checkpoint in its timeline.
            let duration = max(encoded.duration, seed?.seconds ?? 0)
            let sentenceMode = Self.sentenceMode
            let packaging = Task.detached(priority: .utility) {
                let checked = try WatchDownloadPackage.inspectAudio(at: audioURL, checkCancellation: Task.checkCancellation)
                let manifest = WatchDownloadManifest(
                    transferID: id, generation: snapshot.generation, audio: identity, book: snapshot.book,
                    duration: duration, audioByteCount: checked.byteCount, audioSHA256: checked.sha256, artwork: artwork,
                    chapters: preparedTimeline.downloadChapters(duration: duration),
                    sentenceCues: try preparedTimeline.downloadSentences(duration: duration),
                    seedPosition: seed, sentenceMode: sentenceMode
                )
                try WatchDownloadPackage.write(manifest: manifest, audioURL: audioURL, to: package,
                                               checkCancellation: Task.checkCancellation)
                return manifest.metadata
            }
            let metadata = try await withTaskCancellationHandler {
                try await packaging.value
            } onCancel: {
                packaging.cancel()
            }
            try checkSource(source, for: bookID)
            guard canSend else { throw AvailabilityError.watchUnavailable }
            guard let current = self.snapshot(for: bookID), current.id == id,
                  ledger?.accepts(transferID: id, audio: identity, generation: snapshot.generation) == true else {
                throw PhoneWatchFileError.sourceChanged
            }
            try FileManager.default.removeItem(at: audioURL)
            try update(current, phase: .transferring, progress: 0.50)
            #if !targetEnvironment(simulator)
            WCSession.default.transferFile(package, metadata: metadata.dictionary)
            handedOff = true
            startMonitoring()
            #endif
        } catch {
            guard let current = self.snapshot(for: bookID), current.id == id, isActive(current.phase) else { return }
            failureMessage = message(for: error)
            fail(current)
        }
    }

    private func checkSource(_ source: PhoneWatchAudioSource, for bookID: UUID) throws {
        try Task.checkCancellation()
        guard listening.currentSource(for: bookID) == source else { throw PhoneWatchFileError.sourceChanged }
    }

    private func encodingProgress(bookID: UUID, id: UUID, fraction: Double) {
        guard let current = snapshot(for: bookID), current.id == id, current.phase == .preparing,
              fraction >= current.progress + 0.01 else { return }
        try? update(current, phase: .preparing, progress: fraction)
    }

    private func cancel(bookID: UUID, transferID: UUID, digest: String?) -> Bool {
        if ledger?.isCancelled(bookID: bookID, transferID: transferID, sourceDigest: digest) == true { return true }
        guard let current = snapshot(for: bookID), current.id == transferID else {
            // A queued Watch cancellation can arrive before the live Send.
            // Preserve its tombstone so that the delayed request cannot start.
            let early = WatchOfflineEvent.cancel(bookID: bookID, transferID: transferID, sourceDigest: digest)
            return (try? ledger?.apply(early)) == true
        }
        guard isActive(current.phase),
              digest == nil || current.audio?.sourceDigest == digest else { return false }
        let event = WatchOfflineEvent.cancel(bookID: bookID, transferID: transferID, sourceDigest: current.audio?.sourceDigest)
        do {
            guard try ledger?.apply(event) == true else { return false }
            reloadSnapshots()
        } catch {
            failureMessage = message(for: error)
            preparations[transferID]?.cancel()
            endBackgroundTask(transferID)
            return false
        }
        preparations[transferID]?.cancel()
        endBackgroundTask(transferID)
        #if !targetEnvironment(simulator)
        for transfer in outstandingTransfers()[transferID] ?? [] {
            transfer.cancel()
        }
        if current.phase != .preparing {
            pendingCancels[transferID] = event
            persistCancels()
            flushPendingRequests()
        }
        #endif
        removeOutgoingIfUnused(transferID)
        return true
    }

    private func expire(_ snapshot: WatchTransferSnapshot) {
        endBackgroundTask(snapshot.id)
        preparations[snapshot.id]?.cancel()
        guard let current = self.snapshot(for: snapshot.book.id), current.id == snapshot.id,
              current.phase == .preparing else { return }
        fail(current, problem: .openIPhone)
    }

    private func endBackgroundTask(_ id: UUID) {
        guard let task = backgroundTasks.removeValue(forKey: id), task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
    }

    func activationChanged() {
        #if !targetEnvironment(simulator)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        missingSince.removeAll()
        let outstanding = outstandingTransfers()
        for snapshot in snapshots {
            switch snapshot.phase {
            case .preparing:
                if preparations[snapshot.id] == nil {
                    fail(snapshot, problem: .openIPhone)
                    removeOutgoingIfUnused(snapshot.id)
                }
            case .transferring:
                // A completed transfer can disappear from this list before
                // its delegate callback or install receipt reaches us.
                break
            case .installing:
                removeOutgoingIfUnused(snapshot.id)
            case .cancelled:
                if let identity = snapshot.audio {
                    pendingCancels[snapshot.id] = .cancel(
                        bookID: snapshot.book.id, transferID: snapshot.id, sourceDigest: identity.sourceDigest
                    )
                }
                for transfer in outstanding[snapshot.id] ?? [] { transfer.cancel() }
                removeOutgoingIfUnused(snapshot.id)
            case .installed, .failed, .removed, .sourceChanged:
                removeOutgoingIfUnused(snapshot.id)
            }
        }
        let transferring = snapshots.filter { $0.phase == .transferring }.map(\.id)
        removeOrphanDirectories(keeping: Set(outstanding.keys).union(preparations.keys).union(transferring))
        persistCancels()
        flushPendingRequests()
        cancelQueuedCheckpointsWithoutInstalledCopy()
        if !transferring.isEmpty || !outstanding.isEmpty { startMonitoring() }
        #endif
    }

    func didFinish(_ metadata: WatchDownloadMetadata, errorMessage: String?) {
        let id = metadata.transferID
        defer { removeOutgoingIfUnused(id) }
        guard let current = snapshot(for: metadata.audio.bookID), current.id == id,
              current.generation == metadata.generation, current.audio == metadata.audio,
              current.phase == .transferring || current.problem == .transferInterrupted else { return }
        if let errorMessage {
            guard WCSession.default.activationState == .activated, outstandingTransfers()[id] == nil else { return }
            missingSince[id] = nil
            failureMessage = errorMessage
            fail(current, problem: .transferInterrupted)
        } else {
            missingSince[id] = nil
            try? update(current, phase: .installing, progress: 0.95)
        }
    }

    func received(_ event: WatchOfflineEvent) {
        switch event {
        case .installResult(let audio, let transferID, let result):
            guard let current = snapshot(for: audio.bookID), current.id == transferID, current.audio == audio else { return }
            do {
                if try ledger?.apply(event) == true {
                    if result == .failed { failureMessage = "Apple Watch couldn’t install the audiobook. Check its available storage and try again." }
                    reloadSnapshots()
                    if result == .installed { cancelQueuedCheckpointsWithoutInstalledCopy() }
                }
                removeOutgoingIfUnused(transferID)
            } catch {
                failureMessage = message(for: error)
            }
        case .removed:
            _ = receiveRemoval(event)
        case .cancel(let bookID, let transferID, let digest):
            _ = cancel(bookID: bookID, transferID: transferID, digest: digest)
        case .checkRemovals, .checkpoint, .acknowledgement:
            break
        }
    }

    // An interactive receipt and a background delivery can arrive in either order.
    // Acknowledge duplicates, but leave a failed write in the watch outbox.
    func receiveRemoval(_ event: WatchOfflineEvent) -> UUID? {
        guard case .removed(let audio, let transferID, _) = event else { return nil }
        do {
            guard let changed = try ledger?.apply(event) else { return nil }
            if changed {
                if presentedBook?.id == audio.bookID { failureMessage = nil }
                reloadSnapshots()
                cancelQueuedCheckpointsWithoutInstalledCopy()
                removeOutgoingIfUnused(transferID)
            }
            return transferID
        } catch {
            failureMessage = message(for: error)
            return nil
        }
    }

    func durableEventFinished(_ event: WatchOfflineEvent, succeeded: Bool) {
        if case .cancel(_, let id, _) = event, succeeded {
            pendingCancels[id] = nil
            persistCancels()
        }
    }

    func flushPendingRequests() {
        for event in pendingCancels.values { Self.enqueue(event) }
        if !pendingRemovals.isEmpty { Self.enqueue(.checkRemovals) }
    }

    static func enqueue(_ event: WatchOfflineEvent) {
        #if !targetEnvironment(simulator)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isPaired, WCSession.default.isWatchAppInstalled,
              let data = try? WatchRemoteProtocol.encode(event) else { return }
        let session = WCSession.default
        for outstanding in session.outstandingUserInfoTransfers {
            guard let oldData = outstanding.userInfo[WatchOfflineEvent.userInfoKey] as? Data else { continue }
            if oldData == data { return }
            if case .checkpoint(let position) = event,
               let old = try? WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: oldData),
               case .checkpoint(let prior) = old, prior.audio == position.audio {
                outstanding.cancel()
            }
        }
        session.transferUserInfo([WatchOfflineEvent.userInfoKey: data])
        #endif
    }

    private func cancelQueuedCheckpointsWithoutInstalledCopy() {
        #if !targetEnvironment(simulator)
        guard let ledger, WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let installed = ledger.installedAudio
        for transfer in WCSession.default.outstandingUserInfoTransfers {
            guard let data = transfer.userInfo[WatchOfflineEvent.userInfoKey] as? Data,
                  case .checkpoint(let position) = try? WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: data),
                  !installed.contains(position.audio) else { continue }
            transfer.cancel()
        }
        #endif
    }

    private func startMonitoring() {
        guard monitor == nil else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if !self.readTransferProgress() { break }
            }
            self?.monitor = nil
        }
    }

    @discardableResult
    func readTransferProgress() -> Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return false }
        let now = ContinuousClock.now
        let outstanding = outstandingTransfers()
        for snapshot in snapshots where snapshot.phase == .transferring {
            let transfers = outstanding[snapshot.id, default: []].filter {
                let fields = metadata(for: $0)
                return fields?.generation == snapshot.generation && fields?.audio == snapshot.audio
            }
            guard let progress = transfers.map({ $0.progress.fractionCompleted }).max() else {
                let firstMissing = missingSince[snapshot.id] ?? now
                missingSince[snapshot.id] = firstMissing
                if now - firstMissing >= .seconds(20) {
                    fail(snapshot, problem: .transferInterrupted)
                    removeOutgoingIfUnused(snapshot.id)
                }
                continue
            }
            missingSince[snapshot.id] = nil
            let fraction = 0.50 + min(1, max(0, progress)) * 0.44
            if fraction > snapshot.progress + 0.005 {
                try? update(snapshot, phase: .transferring, progress: fraction)
            }
        }
        for id in pendingCleanup where outstanding[id] == nil { removeOutgoingIfUnused(id) }
        missingSince = missingSince.filter { id, _ in snapshots.contains { $0.id == id && $0.phase == .transferring } }
        return !outstanding.isEmpty || snapshots.contains { $0.phase == .transferring }
        #endif
    }

    private func outstandingTransfers() -> [UUID: [WCSessionFileTransfer]] {
        #if targetEnvironment(simulator)
        return [:]
        #else
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return [:] }
        return WCSession.default.outstandingFileTransfers.reduce(into: [:]) { result, transfer in
            if let metadata = metadata(for: transfer) { result[metadata.transferID, default: []].append(transfer) }
        }
        #endif
    }

    private func metadata(for transfer: WCSessionFileTransfer) -> WatchDownloadMetadata? {
        transfer.file.metadata.flatMap(WatchDownloadMetadata.init(dictionary:))
    }

    private func persistCancels() {
        do {
            try JSONEncoder().encode(pendingCancels).write(to: cancellationsURL, options: .atomic)
        } catch {
            logger.error("Saving Watch transfer cancellations failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func fail(_ snapshot: WatchTransferSnapshot, problem: WatchTransferProblem? = nil) {
        do {
            try update(snapshot, phase: .failed, progress: snapshot.progress, problem: problem)
        } catch {
            logger.error("Saving failed Watch transfer state failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func update(
        _ snapshot: WatchTransferSnapshot, audio: WatchAudioIdentity? = nil, phase: WatchTransferPhase,
        progress: Double, problem: WatchTransferProblem? = nil
    ) throws {
        if try ledger?.update(WatchTransferSnapshot(
            id: snapshot.id, generation: snapshot.generation, audio: audio ?? snapshot.audio,
            book: snapshot.book, phase: phase, progress: progress, problem: problem
        )) == true {
            reloadSnapshots()
        }
    }

    private func reloadSnapshots() {
        snapshots = ledger?.snapshots ?? []
        pendingRemovals = ledger?.pendingRemovals ?? []
    }

    private func transferDirectory(_ id: UUID) -> URL { outgoing.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func prepareStagingDirectory() throws {
        var staging = outgoing
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try staging.setResourceValues(resources)
    }

    private func removeOutgoingIfUnused(_ id: UUID) {
        guard preparations[id] == nil else { return }
        let directory = transferDirectory(id)
        #if !targetEnvironment(simulator)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              !WCSession.default.outstandingFileTransfers.contains(where: {
                  metadata(for: $0)?.transferID == id ||
                      $0.file.fileURL.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL
              }) else {
            pendingCleanup.insert(id)
            return
        }
        #endif
        pendingCleanup.remove(id)
        try? FileManager.default.removeItem(at: directory)
    }

    private func removeOrphanDirectories(keeping: Set<UUID>) {
        guard let children = try? FileManager.default.contentsOfDirectory(at: outgoing, includingPropertiesForKeys: nil) else { return }
        for url in children {
            if let id = UUID(uuidString: url.lastPathComponent), !keeping.contains(id) { removeOutgoingIfUnused(id) }
        }
    }

    private func isActive(_ phase: WatchTransferPhase) -> Bool {
        !phase.isTerminal
    }

    private func message(for error: Error) -> String {
        if AudiobookFileError.isOutOfStorage(error) { return "Free some storage on iPhone before sending this audiobook." }
        return error.localizedDescription
    }
}
#endif
