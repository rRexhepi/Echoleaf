import Foundation
import Observation

@MainActor
@Observable
final class WatchDownloads {
    private struct Receipt: Codable {
        let audio: WatchAudioIdentity
        let generation: UInt64
        let result: WatchInstallResult

        func matches(_ metadata: WatchDownloadMetadata) -> Bool {
            audio == metadata.audio && generation == metadata.generation
        }
    }

    private struct ReceiverState: Codable {
        var events: [WatchOfflineEvent] = []
        var receipts: [UUID: Receipt] = [:]
        var generations: [UUID: UInt64] = [:]
        var removedThrough: [UUID: UInt64] = [:]
        var pendingRemovals: [WatchDownloadMetadata]?
        var absentRemovals: [UUID: WatchDownloadMetadata]?
    }

    struct Incoming: Sendable {
        let url: URL
        let metadata: WatchDownloadMetadata

        fileprivate init(url: URL, metadata: WatchDownloadMetadata) {
            self.url = url
            self.metadata = metadata
        }

        fileprivate init?(url: URL) {
            let fields = url.deletingPathExtension().lastPathComponent.split(separator: "_").map(String.init)
            guard fields.count == 5,
                  let metadata = WatchDownloadMetadata(dictionary: [
                    "transferID": fields[0], "bookID": fields[1], "sourceDigest": fields[2], "generation": fields[3]
                  ]) else { return nil }
            self.init(url: url, metadata: metadata)
        }
    }

    nonisolated static let defaultRoot = URL.applicationSupportDirectory.appending(path: "InkAndEcho/WatchDownloads")
    private let root: URL
    private var inbox: URL { root.appending(path: "Inbox", directoryHint: .isDirectory) }
    private var installedRoot: URL { root.appending(path: "Installed", directoryHint: .isDirectory) }
    private var stateURL: URL { root.appending(path: "Receiver.json") }
    private(set) var books: [WatchInstalledDownload] = []
    private(set) var activeInstall: UUID?
    var errorMessage: String?
    var storageReady = false
    var transfers: [WatchTransferSnapshot] { transferLedger.snapshots }

    @ObservationIgnored private var receiver = ReceiverState()
    @ObservationIgnored private var listening: WatchListeningLedger?
    private var transferLedger = WatchTransferLedger()
    @ObservationIgnored private var incoming: [Incoming] = []
    @ObservationIgnored private var installing: Incoming?
    @ObservationIgnored private var staging: Task<WatchStagedDownload, Error>?
    @ObservationIgnored private var stagingProgress: Progress?
    @ObservationIgnored var eventsReady: (() -> Void)?
    @ObservationIgnored var didInstall: ((WatchInstalledDownload) -> Void)?
    @ObservationIgnored var willRemove: ((WatchInstalledDownload) -> Bool)?
    @ObservationIgnored var didFinishInboxWork: (() -> Void)?

    init(root: URL = WatchDownloads.defaultRoot) {
        self.root = root
    }

    func open() {
        guard !storageReady else { return }
        do {
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: installedRoot, withIntermediateDirectories: true)
            for var directory in [inbox, installedRoot] {
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? directory.setResourceValues(values)
            }
            receiver = try WatchLedgerFile.load(ReceiverState.self, from: stateURL) ?? ReceiverState()
            listening = try WatchListeningLedger(fileURL: root.appending(path: "Positions.json"))
            transferLedger = try WatchTransferLedger(fileURL: root.appending(path: "Transfers.json"))
            for event in receiver.events {
                switch event {
                case .cancel, .removed: try transferLedger.apply(event)
                default: break
                }
            }
            try WatchDownloadPackage.cleanInterruptedInstalls(in: installedRoot)
            for removal in receiver.pendingRemovals ?? [] {
                do {
                    try finishRemoval(removal)
                } catch {
                    errorMessage = "Echoleaf couldn’t finish removing a download. Reopen the app to retry."
                }
            }
            try restoreDownloads()
            storageReady = true
            let files = try FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)
            incoming = files.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap(Incoming.init(url:))
        } catch {
            storageReady = false
            errorMessage = "Echoleaf couldn’t open Watch storage. Try reopening the app."
        }
        startNextInstall()
    }

    var hasInboxWork: Bool { storageReady && (activeInstall != nil || !incoming.isEmpty) }
    // Keep one durable copy of progress in the listening ledger. Attach it
    // to receipts at send time, including those queued before an upgrade.
    var deferredEvents: [WatchOfflineEvent] {
        receiver.events.compactMap { event in
            guard case .removed(let audio, let id, _) = event else { return event }
            // A ledger that failed to open cannot prove there's no checkpoint.
            guard let listening else { return nil }
            return .removed(audio: audio, transferID: id, finalPosition: listening.pendingPosition(for: audio))
        }
    }
    var pendingPositions: [WatchListeningPosition] { listening?.pendingPositions ?? [] }

    func position(for audio: WatchAudioIdentity) -> TimeInterval {
        listening?.position(for: audio)?.seconds ?? 0
    }

    func record(
        _ audio: WatchAudioIdentity, sessionID: UUID, startedAt: Date, listenedAt: Date, seconds: TimeInterval
    ) -> Bool {
        guard storageReady, listening != nil else { return false }
        do {
            try listening?.recordLocal(
                audio: audio, sessionID: sessionID, sessionStartedAt: startedAt, listenedAt: listenedAt, seconds: seconds
            )
            eventsReady?()
            return true
        } catch {
            errorMessage = "Echoleaf couldn’t save your listening position."
            return false
        }
    }

    func merge(
        _ position: WatchListeningPosition, apply: (WatchListeningPosition) -> Void
    ) -> WatchListeningAcknowledgement? {
        guard storageReady, books.contains(where: { $0.manifest.audio == position.audio }), listening != nil else { return nil }
        do {
            try merge(position, matching: position.audio, apply: apply)
            return WatchListeningAcknowledgement(position)
        } catch {
            return nil
        }
    }

    private func merge(
        _ position: WatchListeningPosition, matching audio: WatchAudioIdentity, apply: (WatchListeningPosition) -> Void
    ) throws {
        if try listening?.merge(position, matching: audio) == true, let winner = listening?.position(for: audio) {
            apply(winner)
        }
    }

    func acknowledge(_ acknowledgement: WatchListeningAcknowledgement) {
        _ = try? listening?.acknowledge(acknowledgement)
    }

    func update(_ snapshots: [WatchTransferSnapshot], reconcile: Bool) {
        guard storageReady else { return }
        do {
            for snapshot in snapshots {
                guard snapshot.generation >= generation(for: snapshot.book.id) else { continue }
                // The Watch can verify an owned package after an ambiguous sender error.
                if snapshot.id == activeInstall, snapshot.phase == .failed, snapshot.problem == .transferInterrupted {
                    continue
                }
                if snapshot.generation > transferLedger.generation(for: snapshot.book.id) {
                    try transferLedger.begin(snapshot)
                } else {
                    try transferLedger.update(snapshot)
                }
                if snapshot.phase == .cancelled {
                    try cancel(bookID: snapshot.book.id, transferID: snapshot.id, digest: snapshot.audio?.sourceDigest, send: false)
                    try rememberGeneration(snapshot.generation, for: snapshot.book.id)
                }
            }
            if reconcile && snapshots.count < 24 {
                // The phone owns outgoing work. No local transfer can finish
                // without an inbox file, committed download or live sender.
                let reported = Set(snapshots.map(\.id))
                for snapshot in transferLedger.snapshots where !snapshot.phase.isTerminal &&
                    snapshot.id != activeInstall && !reported.contains(snapshot.id) &&
                    !incoming.contains(where: { $0.metadata.transferID == snapshot.id }) {
                    try transferLedger.update(WatchTransferSnapshot(
                        id: snapshot.id, generation: snapshot.generation, audio: snapshot.audio,
                        book: snapshot.book, phase: .failed, progress: snapshot.progress,
                        problem: snapshot.audio == nil ? nil : .transferInterrupted
                    ))
                }
            }
        } catch {
            errorMessage = "Echoleaf couldn’t save the download status."
        }
    }

    func cancel(bookID: UUID, transferID: UUID, digest: String?, send: Bool) throws {
        guard storageReady else { throw CocoaError(.fileWriteUnknown) }
        let event = WatchOfflineEvent.cancel(bookID: bookID, transferID: transferID, sourceDigest: digest)
        if send { try queue(event) }
        try transferLedger.apply(event)
        if let metadata = installing?.metadata, transferID == metadata.transferID,
           transferLedger.isCancelled(bookID: bookID, transferID: transferID, sourceDigest: metadata.audio.sourceDigest) {
            staging?.cancel()
        }
        if send { eventsReady?() }
    }

    func confirmDelivery(_ event: WatchOfflineEvent) {
        var next = receiver
        // The position may already have been acknowledged on the other route.
        if case .removed(let audio, let id, _) = event {
            next.events.removeAll { $0 == .removed(audio: audio, transferID: id) }
        } else {
            next.events.removeAll { $0 == event }
        }
        if next.events.count != receiver.events.count { try? save(next) }
    }

    func installProgress(for snapshot: WatchTransferSnapshot) -> Double {
        guard activeInstall == snapshot.id, let stagingProgress else { return snapshot.progress }
        return max(snapshot.progress, 0.9 + 0.09 * stagingProgress.fractionCompleted)
    }

    // The system owns the received file until the WCSession delegate returns.
    // Keep the identifiers in the new name so a relaunched app can replay it.
    nonisolated static func takeOwnership(
        of url: URL, metadata: WatchDownloadMetadata, root: URL = defaultRoot
    ) throws -> Incoming {
        let inbox = root.appending(path: "Inbox", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let name = [
            metadata.transferID.uuidString, metadata.audio.bookID.uuidString, metadata.audio.sourceDigest,
            String(metadata.generation), UUID().uuidString
        ].joined(separator: "_")
        let owned = inbox.appending(path: name).appendingPathExtension("watchbook")
        try FileManager.default.moveItem(at: url, to: owned)
        return Incoming(url: owned, metadata: metadata)
    }

    func receive(_ file: Incoming) {
        open()
        guard installing?.url != file.url, !incoming.contains(where: { $0.url == file.url }) else { return }
        incoming.append(file)
        startNextInstall()
    }

    func couldNotReceive(_ metadata: WatchDownloadMetadata) {
        guard storageReady, metadata.transferID != activeInstall,
              !incoming.contains(where: { $0.metadata.transferID == metadata.transferID }) else { return }
        do {
            try complete(metadata, result: localResult(for: metadata) ?? .failed)
        } catch {
            errorMessage = "Echoleaf couldn’t save the received audiobook."
        }
    }

    func removeFromPhone(_ target: WatchDownloadMetadata) {
        guard storageReady, target.audio.isValid, target.generation > 0 else { return }
        if let download = books.first(where: { $0.manifest.metadata == target }) {
            remove(download)
            return
        }
        // A reset can erase even the install receipt. Distinguish absence
        // from an unreadable or just committed directory awaiting recovery.
        let id = target.transferID
        guard !receiver.events.contains(.removed(audio: target.audio, transferID: id)) else { return }
        guard receiver.receipts[id]?.matches(target) != false else { return }
        if let prior = receiver.absentRemovals?[id], prior != target { return }
        if let snapshot = transferLedger.snapshot(for: target.audio.bookID), snapshot.id == id,
           snapshot.generation != target.generation || (snapshot.audio != nil && snapshot.audio != target.audio) {
            return
        }
        do {
            let entries = try FileManager.default.contentsOfDirectory(at: installedRoot, includingPropertiesForKeys: nil)
            guard !entries.contains(where: { UUID(uuidString: $0.lastPathComponent) == id }) else { return }
            var next = receiver
            // Do not advance the generation floor for an unseen transfer.
            // Check this exact tombstone both before staging and before commit.
            if target.generation > (next.removedThrough[target.audio.bookID] ?? 0) {
                if next.absentRemovals == nil { next.absentRemovals = [:] }
                next.absentRemovals?[id] = target
            }
            try recordRemoval(target, in: next)
            if installing?.metadata == target { staging?.cancel() }
        } catch {
            errorMessage = "Echoleaf couldn’t confirm removal of this download. Try again."
        }
    }

    func remove(_ download: WatchInstalledDownload) {
        let metadata = download.manifest.metadata
        guard storageReady, books.contains(where: { $0.manifest.metadata == metadata }) else { return }
        // open() replays pendingRemovals without a player. Stop and durably
        // queue its last checkpoint before making even that intent recoverable.
        guard willRemove?(download) == true else {
            errorMessage = "Echoleaf couldn’t save your listening position. The download was kept."
            return
        }
        do {
            // Keep the exact removal intent across a restart between deletion and outbox save.
            var next = receiver
            let pending = next.pendingRemovals ?? []
            if !pending.contains(metadata) {
                next.pendingRemovals = pending + [metadata]
                try save(next)
            }
            try finishRemoval(metadata)
        } catch {
            errorMessage = "Echoleaf couldn’t finish removing this download. Reopen the app to retry."
        }
    }

    private func finishRemoval(_ metadata: WatchDownloadMetadata) throws {
        let directory = installedRoot.appending(path: metadata.transferID.uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.removeItem(at: directory)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            // A previous attempt may already have removed the directory.
        }
        books.removeAll { $0.manifest.metadata == metadata }
        let bookID = metadata.audio.bookID
        var next = receiver
        next.removedThrough[bookID] = max(next.removedThrough[bookID] ?? 0, metadata.generation)
        next.pendingRemovals?.removeAll { $0 == metadata }
        try recordRemoval(metadata, in: next)
        // A superseded copy may remain after an interrupted replacement.
        if let installed = try? WatchDownloadPackage.installed(in: installedRoot) {
            for stored in installed where stored.manifest.book.id == bookID && stored.manifest.generation < metadata.generation {
                try? WatchDownloadPackage.remove(stored)
            }
        }
    }

    private func recordRemoval(_ metadata: WatchDownloadMetadata, in state: ReceiverState) throws {
        let event = WatchOfflineEvent.removed(audio: metadata.audio, transferID: metadata.transferID)
        var next = state
        next.events.removeAll {
            if case .installResult(let audio, let id, _) = $0 { return audio == metadata.audio && id == metadata.transferID }
            return false
        }
        if !next.events.contains(event) { next.events.append(event) }
        try save(next)
        _ = try? transferLedger.apply(event)
        eventsReady?()
    }

    private func startNextInstall() {
        guard storageReady, activeInstall == nil, !incoming.isEmpty else { return }
        let file = incoming.removeFirst()
        let metadata = file.metadata
        installing = file
        activeInstall = metadata.transferID
        if let result = localResult(for: metadata) {
            finish(file, result: result)
            return
        }
        do {
            let manifest = try WatchDownloadPackage.readManifest(from: file.url)
            guard manifest.metadata == metadata else {
                finish(file, result: .failed)
                return
            }
            let snapshot = WatchTransferSnapshot(
                id: metadata.transferID, generation: metadata.generation,
                audio: metadata.audio, book: manifest.book, phase: .installing, progress: 0.9
            )
            try updateForInstall(snapshot)
            guard transferLedger.accepts(transferID: metadata.transferID, audio: metadata.audio, generation: metadata.generation) else {
                finish(file, result: localResult(for: metadata) ?? .failed)
                return
            }
        } catch {
            finish(file, result: .failed)
            return
        }
        let progress = Progress(totalUnitCount: 1000)
        let destination = installedRoot
        stagingProgress = progress
        let work = Task.detached(priority: .utility) {
            try WatchDownloadPackage.stage(
                from: file.url, in: destination, expectedTransferID: metadata.transferID,
                expectedAudio: metadata.audio, expectedGeneration: metadata.generation,
                checkCancellation: { try Task.checkCancellation() },
                progress: { progress.completedUnitCount = Int64($0 * 1000) }
            )
        }
        staging = work
        Task { [weak self] in
            let staged = await work.result
            self?.finishStaging(file, staged: staged)
        }
    }

    private func finishStaging(_ file: Incoming, staged: Result<WatchStagedDownload, Error>) {
        let metadata = file.metadata
        guard case .success(let package) = staged else {
            finish(file, result: localResult(for: metadata) ?? .failed)
            return
        }
        defer { WatchDownloadPackage.discard(package) }
        guard transferLedger.accepts(transferID: metadata.transferID, audio: metadata.audio, generation: metadata.generation),
              localResult(for: metadata) == nil else {
            finish(file, result: localResult(for: metadata) ?? .failed)
            return
        }
        do {
            // The old copy stays playable until the new directory has been published.
            let download = try WatchDownloadPackage.commit(package)
            try register(download)
            try? FileManager.default.removeItem(at: file.url)
            clearInstall()
        } catch {
            // A committed directory and its inbox file are both recoverable on next launch.
            if FileManager.default.fileExists(atPath: installedRoot.appending(path: metadata.transferID.uuidString).path) {
                errorMessage = "Echoleaf couldn’t finish saving this download. Reopen the app to retry."
                clearInstall()
            } else {
                finish(file, result: .failed)
            }
        }
    }

    private func register(_ download: WatchInstalledDownload) throws {
        let manifest = download.manifest
        if let seed = manifest.seedPosition, seed.isValid, seed.audio == manifest.audio {
            try merge(seed, matching: manifest.audio) { _ in }
        }
        try complete(manifest.metadata, result: .installed)
        let superseded = books.filter { $0.manifest.book.id == manifest.book.id && $0.manifest.transferID != manifest.transferID }
        books.removeAll { $0.manifest.book.id == manifest.book.id }
        books.append(download)
        sortBooks()
        didInstall?(download)
        for old in superseded { try? WatchDownloadPackage.remove(old) }
    }

    private func restoreDownloads() throws {
        let all = try WatchDownloadPackage.installed(in: installedRoot)
        books.removeAll()
        for download in all.sorted(by: { $0.manifest.generation > $1.manifest.generation }) {
            let manifest = download.manifest
            let bookID = manifest.book.id
            if isMarkedForRemoval(manifest.metadata) { continue }
            if books.contains(where: { $0.manifest.book.id == bookID }) ||
                manifest.generation <= (receiver.removedThrough[bookID] ?? 0) {
                try? WatchDownloadPackage.remove(download)
                continue
            }
            let id = manifest.transferID
            if transferLedger.isCancelled(bookID: bookID, transferID: id, sourceDigest: manifest.audio.sourceDigest) {
                try? WatchDownloadPackage.remove(download)
                continue
            }
            if manifest.generation >= generation(for: bookID) {
                let snapshot = WatchTransferSnapshot(
                    id: id, generation: manifest.generation, audio: manifest.audio,
                    book: manifest.book, phase: .installing, progress: 0.9
                )
                try updateForInstall(snapshot)
                if receiver.receipts[id]?.matches(manifest.metadata) != true ||
                    receiver.receipts[id]?.result != .installed {
                    if let seed = manifest.seedPosition, seed.isValid, seed.audio == manifest.audio {
                        try merge(seed, matching: manifest.audio) { _ in }
                    }
                    try complete(manifest.metadata, result: .installed)
                }
            }
            books.append(download)
        }
        sortBooks()
    }

    private func sortBooks() {
        books.sort { $0.manifest.book.title.localizedStandardCompare($1.manifest.book.title) == .orderedAscending }
    }

    private func updateForInstall(_ snapshot: WatchTransferSnapshot) throws {
        if snapshot.generation > transferLedger.generation(for: snapshot.book.id) {
            try transferLedger.begin(snapshot)
        } else {
            try transferLedger.update(snapshot)
        }
    }

    private func localResult(for metadata: WatchDownloadMetadata) -> WatchInstallResult? {
        let bookID = metadata.audio.bookID
        let transferID = metadata.transferID
        if transferLedger.isCancelled(bookID: bookID, transferID: transferID, sourceDigest: metadata.audio.sourceDigest) ||
            metadata.generation < generation(for: bookID) ||
            metadata.generation <= (receiver.removedThrough[bookID] ?? 0) || isMarkedForRemoval(metadata) {
            return .cancelled
        }
        if let snapshot = transferLedger.snapshot(for: bookID), snapshot.id == transferID {
            guard snapshot.generation == metadata.generation, snapshot.audio == nil || snapshot.audio == metadata.audio else {
                return .failed
            }
            if snapshot.phase == .removed || snapshot.phase == .sourceChanged { return .cancelled }
            if snapshot.phase == .failed {
                guard snapshot.problem == .transferInterrupted, snapshot.audio == metadata.audio else { return .failed }
                // Only a local install receipt can settle an ambiguous transport failure.
            }
        }
        if let receipt = receiver.receipts[transferID] {
            return receipt.matches(metadata) ? receipt.result : .failed
        }
        return nil
    }

    private func isMarkedForRemoval(_ metadata: WatchDownloadMetadata) -> Bool {
        receiver.absentRemovals?[metadata.transferID] == metadata || receiver.pendingRemovals?.contains {
            $0.audio.bookID == metadata.audio.bookID && metadata.generation <= $0.generation
        } == true
    }

    private func finish(_ file: Incoming, result: WatchInstallResult) {
        do {
            try complete(file.metadata, result: result)
            try? FileManager.default.removeItem(at: file.url)
        } catch {
            errorMessage = "Echoleaf couldn’t finish saving this download. Reopen the app to retry."
        }
        clearInstall()
    }

    private func clearInstall() {
        staging = nil
        stagingProgress = nil
        installing = nil
        activeInstall = nil
        startNextInstall()
        didFinishInboxWork?()
    }

    private func complete(_ metadata: WatchDownloadMetadata, result: WatchInstallResult) throws {
        let event = WatchOfflineEvent.installResult(audio: metadata.audio, transferID: metadata.transferID, result: result)
        if let snapshot = transferLedger.snapshot(for: metadata.audio.bookID), snapshot.id == metadata.transferID,
           snapshot.generation != metadata.generation || (snapshot.audio != nil && snapshot.audio != metadata.audio) {
            return
        }
        if metadata.generation <= (receiver.removedThrough[metadata.audio.bookID] ?? 0) || isMarkedForRemoval(metadata) {
            return
        }
        if let receipt = receiver.receipts[metadata.transferID], !receipt.matches(metadata) {
            try queue(event)
            eventsReady?()
            return
        }
        try transferLedger.apply(event)
        var next = receiver
        if next.receipts[metadata.transferID] == nil {
            next.receipts[metadata.transferID] = Receipt(
                audio: metadata.audio, generation: metadata.generation, result: result
            )
        }
        let bookID = metadata.audio.bookID
        next.generations[bookID] = max(metadata.generation, next.generations[bookID] ?? 0)
        if !next.events.contains(event) { next.events.append(event) }
        try save(next)
        eventsReady?()
    }

    private func queue(_ event: WatchOfflineEvent) throws {
        guard !receiver.events.contains(event) else { return }
        var next = receiver
        next.events.append(event)
        try save(next)
    }

    private func generation(for bookID: UUID) -> UInt64 {
        max(transferLedger.generation(for: bookID), receiver.generations[bookID] ?? 0)
    }

    private func rememberGeneration(_ generation: UInt64, for bookID: UUID) throws {
        guard generation > (receiver.generations[bookID] ?? 0) else { return }
        var next = receiver
        next.generations[bookID] = generation
        try save(next)
    }

    private func save(_ state: ReceiverState) throws {
        try WatchLedgerFile.save(state, to: stateURL)
        receiver = state
    }
}
