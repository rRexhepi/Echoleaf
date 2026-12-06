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
    @ObservationIgnored private var reconciling: Set<UUID> = []
    @ObservationIgnored private var monitor: Task<Void, Never>?
    @ObservationIgnored private var pendingCancels: [UUID: WatchOfflineEvent]

    private(set) var snapshots: [WatchTransferSnapshot] = []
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
            try FileManager.default.createDirectory(at: outgoing, withIntermediateDirectories: true)
            ledger = try WatchTransferLedger(fileURL: directory.appendingPathComponent("transfers.json"))
            reloadSnapshots()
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

    func sendFromPhone(_ book: Book) {
        presentedBook = Self.summary(book)
        if let current = snapshot(for: book.id), isActive(current.phase) { return }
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
        guard let snapshot = snapshot(for: bookID), isActive(snapshot.phase) else { return }
        _ = cancel(bookID: bookID, transferID: snapshot.id, digest: snapshot.audio?.sourceDigest)
    }

    func cancel(_ snapshot: WatchTransferSnapshot) {
        _ = cancel(bookID: snapshot.book.id, transferID: snapshot.id, digest: snapshot.audio?.sourceDigest)
    }

    private func send(bookID: UUID, transferID: UUID) -> WatchOfflineFailure? {
        failureMessage = nil
        if ledger?.isCancelled(bookID: bookID, transferID: transferID) == true { return nil }
        if let current = snapshot(for: bookID) {
            if current.id == transferID { return nil }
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
        backgroundTasks[transferID] = UIApplication.shared.beginBackgroundTask(withName: "Echoleaf Watch audiobook") {
            @Sendable [weak self] in
            // UIKit calls the expiration handler on the main thread. End
            // the assertion there, even if the encode is still unwinding.
            MainActor.assumeIsolated {
                self?.expire(snapshot)
            }
        }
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
        for transfer in WCSession.default.outstandingFileTransfers where metadata(for: transfer)?.transferID == transferID {
            transfer.cancel()
        }
        if current.phase != .preparing {
            pendingCancels[transferID] = event
            persistCancels()
            flushCancellations()
        }
        #endif
        if preparations[transferID] == nil { removeOutgoing(transferID) }
        return true
    }

    private func expire(_ snapshot: WatchTransferSnapshot) {
        endBackgroundTask(snapshot.id)
        preparations[snapshot.id]?.cancel()
        guard let current = self.snapshot(for: snapshot.book.id), current.id == snapshot.id,
              current.phase == .preparing else { return }
        failureMessage = "Keep Echoleaf open on iPhone while it prepares this audiobook, then try again."
        fail(current)
    }

    private func endBackgroundTask(_ id: UUID) {
        guard let task = backgroundTasks.removeValue(forKey: id), task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
    }

    func activationChanged() {
        #if !targetEnvironment(simulator)
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let outstanding = outstandingTransfers()
        for snapshot in snapshots {
            switch snapshot.phase {
            case .preparing:
                if preparations[snapshot.id] == nil { fail(snapshot); removeOutgoing(snapshot.id) }
            case .transferring:
                if outstanding[snapshot.id] == nil {
                    resumeHandoff(snapshot)
                }
            case .installing:
                removeOutgoing(snapshot.id)
            case .cancelled:
                if let identity = snapshot.audio {
                    pendingCancels[snapshot.id] = .cancel(
                        bookID: snapshot.book.id, transferID: snapshot.id, sourceDigest: identity.sourceDigest
                    )
                }
                outstanding[snapshot.id]?.cancel()
                removeOutgoing(snapshot.id)
            case .installed, .failed:
                outstanding[snapshot.id]?.cancel()
                removeOutgoing(snapshot.id)
            }
        }
        removeOrphanDirectories(keeping: Set(outstanding.keys).union(preparations.keys).union(reconciling))
        persistCancels()
        flushCancellations()
        if !outstanding.isEmpty { startMonitoring() }
        #endif
    }

    private func resumeHandoff(_ snapshot: WatchTransferSnapshot) {
        #if !targetEnvironment(simulator)
        let id = snapshot.id
        let bookID = snapshot.book.id
        let url = transferDirectory(id).appendingPathComponent("audiobook.echoleafwatch")
        guard reconciling.insert(id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { reconciling.remove(id) }
            do {
                guard let identity = snapshot.audio, let source = listening.currentSource(for: bookID),
                      FileManager.default.fileExists(atPath: url.path),
                      try await identities.resolve(bookID: bookID, source: source) == identity else {
                    throw PhoneWatchFileError.sourceChanged
                }
                let manifest = try await Task.detached(priority: .utility) {
                    try WatchDownloadPackage.readManifest(from: url)
                }.value
                guard manifest.metadata == WatchDownloadMetadata(
                    transferID: id, audio: identity, generation: snapshot.generation
                ) else { throw PhoneWatchFileError.sourceChanged }
                try checkSource(source, for: bookID)
                guard self.snapshot(for: bookID)?.phase == .transferring,
                      ledger?.accepts(transferID: id, audio: identity, generation: snapshot.generation) == true,
                      outstandingTransfers()[id] == nil else { return }
                guard canSend else { throw AvailabilityError.watchUnavailable }
                // No OS transfer survives. Re-enqueue the already verified
                // package with the same ID; installation of that ID is
                // idempotent and the watch can re-send its receipt.
                WCSession.default.transferFile(url, metadata: manifest.metadata.dictionary)
                startMonitoring()
            } catch {
                guard let current = self.snapshot(for: bookID), current.id == id, current.phase == .transferring else { return }
                failureMessage = message(for: error)
                fail(current)
                removeOutgoing(id)
            }
        }
        #endif
    }

    func didFinish(_ metadata: WatchDownloadMetadata, errorMessage: String?) {
        let id = metadata.transferID
        defer { removeOutgoing(id) }
        guard let current = snapshot(for: metadata.audio.bookID), current.id == id,
              current.generation == metadata.generation, current.audio == metadata.audio,
              isActive(current.phase) else { return }
        if let errorMessage {
            failureMessage = errorMessage
            fail(current)
        } else {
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
                }
                removeOutgoing(transferID)
            } catch {
                failureMessage = message(for: error)
            }
        case .cancel(let bookID, let transferID, let digest):
            _ = cancel(bookID: bookID, transferID: transferID, digest: digest)
        case .checkpoint, .acknowledgement:
            break
        }
    }

    func durableEventFinished(_ event: WatchOfflineEvent, succeeded: Bool) {
        if case .cancel(_, let id, _) = event, succeeded {
            pendingCancels[id] = nil
            persistCancels()
        }
    }

    func flushCancellations() {
        for event in pendingCancels.values { Self.enqueue(event) }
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
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return false }
        let outstanding = outstandingTransfers()
        for snapshot in snapshots where snapshot.phase == .transferring {
            guard let transfer = outstanding[snapshot.id], let metadata = metadata(for: transfer),
                  metadata.generation == snapshot.generation, metadata.audio == snapshot.audio else { continue }
            let fraction = 0.50 + min(1, max(0, transfer.progress.fractionCompleted)) * 0.44
            if fraction > snapshot.progress + 0.005 { try? update(snapshot, phase: .transferring, progress: fraction) }
        }
        return !outstanding.isEmpty
    }

    private func outstandingTransfers() -> [UUID: WCSessionFileTransfer] {
        #if targetEnvironment(simulator)
        return [:]
        #else
        guard WCSession.default.activationState == .activated else { return [:] }
        return WCSession.default.outstandingFileTransfers.reduce(into: [:]) { result, transfer in
            if let metadata = metadata(for: transfer) { result[metadata.transferID] = transfer }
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

    private func fail(_ snapshot: WatchTransferSnapshot) {
        do {
            try update(snapshot, phase: .failed, progress: snapshot.progress)
        } catch {
            logger.error("Saving failed Watch transfer state failed: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func update(
        _ snapshot: WatchTransferSnapshot, audio: WatchAudioIdentity? = nil, phase: WatchTransferPhase, progress: Double
    ) throws {
        if try ledger?.update(WatchTransferSnapshot(
            id: snapshot.id, generation: snapshot.generation, audio: audio ?? snapshot.audio,
            book: snapshot.book, phase: phase, progress: progress
        )) == true {
            reloadSnapshots()
        }
    }

    private func reloadSnapshots() { snapshots = ledger?.snapshots ?? [] }

    private func transferDirectory(_ id: UUID) -> URL { outgoing.appendingPathComponent(id.uuidString, isDirectory: true) }

    private func removeOutgoing(_ id: UUID) { try? FileManager.default.removeItem(at: transferDirectory(id)) }

    private func removeOrphanDirectories(keeping: Set<UUID>) {
        guard let children = try? FileManager.default.contentsOfDirectory(at: outgoing, includingPropertiesForKeys: nil) else { return }
        for url in children {
            if let id = UUID(uuidString: url.lastPathComponent), !keeping.contains(id) { removeOutgoing(id) }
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
