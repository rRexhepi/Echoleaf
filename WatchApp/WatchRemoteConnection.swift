import Foundation
import Observation
import WatchConnectivity
import WatchKit
import os

@MainActor
final class WatchApplicationDelegate: NSObject, WKApplicationDelegate {
    func applicationDidFinishLaunching() {
        _ = WatchRemoteConnection.shared
    }

    func handle(_ backgroundTasks: Set<WKRefreshBackgroundTask>) {
        WatchRemoteConnection.shared.handleBackgroundTasks(backgroundTasks)
    }
}

@MainActor
@Observable
final class WatchRemoteConnection: NSObject, WCSessionDelegate {
    static let shared = WatchRemoteConnection()

    let downloads = WatchDownloads()
    let player = WatchOfflinePlayer()
    private var requests = WatchRequestState()
    var status: WatchRequestState.Status { requests.status }
    var controlsDisabled: Bool { !requests.canSendCommand || commandError != nil }
    private(set) var playback: WatchPlayback?
    private(set) var artwork: Data?
    private(set) var library: [WatchBookSummary]?
    private(set) var libraryFailed = false
    var commandError: String?
    private(set) var preparing: [UUID: UUID] = [:]
    private(set) var iCloudSync: WatchICloudSyncSetting?
    private(set) var checkingSettings = true
    private(set) var requestedICloudSync: Bool?
    var iCloudSyncError: String?

    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var preActivationRequest: UUID?
    @ObservationIgnored private var commandSucceeded: (() -> Void)?
    @ObservationIgnored private var lastLibraryRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var outstandingOffline: WatchOfflineCommand?
    @ObservationIgnored private var acknowledgements: [WatchListeningAcknowledgement] = []
    @ObservationIgnored private var positionCursor = 0
    @ObservationIgnored private var receiptCursor = 0
    @ObservationIgnored private var deferredCheckpoints: [WatchAudioIdentity: (WatchListeningPosition, ContinuousClock.Instant)] = [:]
    @ObservationIgnored private var backgroundTasks: [WKWatchConnectivityRefreshBackgroundTask] = []
    @ObservationIgnored private var pendingObservation: NSKeyValueObservation?
    @ObservationIgnored private var activationFinished = false
    @ObservationIgnored nonisolated private let pendingDeliveries = OSAllocatedUnfairLock(initialState: 0)

    private override init() {
        super.init()
        player.sentenceMode = UserDefaults.standard.object(forKey: "inkandecho.watch.sentenceMode") as? Bool
        player.savePosition = { [weak self] audio, sessionID, startedAt, listenedAt, seconds in
            self?.downloads.record(audio, sessionID: sessionID, startedAt: startedAt, listenedAt: listenedAt, seconds: seconds) == true
        }
        downloads.eventsReady = { [weak self] in self?.flushDeferred() }
        downloads.didFinishInboxWork = { [weak self] in self?.completeBackgroundTasksIfReady() }
        downloads.didInstall = { [weak self] download in
            guard let self, let previous = self.player.download, previous.manifest.book.id == download.manifest.book.id,
                  previous.manifest.transferID != download.manifest.transferID else { return }
            self.player.checkpoint()
            let play = self.player.wantsPlayback &&
                previous.manifest.audio == download.manifest.audio
            self.playDownload(download, play: play)
        }
        downloads.willRemove = { [weak self] download in
            guard let self else { return false }
            guard self.player.download?.manifest.metadata == download.manifest.metadata else { return true }
            guard self.player.stop(requiringCheckpoint: true) else { return false }
            UserDefaults.standard.removeObject(forKey: Self.selectedBookKey)
            return true
        }
        downloads.open()
        if let selected = UserDefaults.standard.string(forKey: Self.selectedBookKey),
           let download = downloads.books.first(where: { $0.manifest.book.id.uuidString == selected }) {
            playDownload(download, play: false)
        }
        guard WCSession.isSupported() else {
            disconnected()
            return
        }
        let session = WCSession.default
        session.delegate = self
        pendingObservation = session.observe(\.hasContentPending, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor [weak self] in self?.completeBackgroundTasksIfReady() }
        }
        session.activate()
    }

    private static let selectedBookKey = "inkandecho.watch.selectedDownload"

    func playDownload(_ download: WatchInstalledDownload, play: Bool = true) {
        let position = downloads.position(for: download.manifest.audio)
        player.load(download, at: position, play: play)
        UserDefaults.standard.set(download.manifest.book.id.uuidString, forKey: Self.selectedBookKey)
    }

    func usePhone() {
        player.stop()
        UserDefaults.standard.removeObject(forKey: Self.selectedBookKey)
    }

    func refresh(includeLibrary: Bool) {
        flushDeferred()
        guard requests.activeID == nil else { return }
        let now = ContinuousClock.now
        let needsLibrary = includeLibrary && (lastLibraryRefresh.map { now - $0 >= .seconds(4) } ?? true)
        if !controlsDisabled, let event = downloads.deferredEvents.first(where: {
            if case .cancel = $0 { return true }
            return false
        }), case .cancel(let bookID, let transferID, let digest) = event {
            send(command: nil, includeLibrary: needsLibrary, offline: .cancel(
                bookID: bookID, transferID: transferID, sourceDigest: digest
            ))
            return
        }
        send(command: nil, includeLibrary: needsLibrary)
    }

    func perform(_ command: WatchRemoteCommand, onSuccess: (() -> Void)? = nil) {
        guard !controlsDisabled else { return }
        send(command: command, includeLibrary: false, onSuccess: onSuccess)
    }

    func requireFreshSettings() {
        preActivationRequest = requests.activeID
        checkingSettings = true
        iCloudSync = nil
    }

    func setICloudSync(_ enabled: Bool) {
        guard !controlsDisabled, let iCloudSync, enabled != iCloudSync.isEnabled else { return }
        send(command: nil, includeLibrary: false, setICloudSync: iCloudSync.requesting(enabled))
    }

    func sendToWatch(_ book: WatchBookSummary) {
        guard !controlsDisabled, downloads.storageReady, preparing[book.id] == nil else { return }
        let id = UUID()
        preparing[book.id] = id
        send(command: nil, includeLibrary: false, offline: .send(bookID: book.id, transferID: id))
    }

    func cancelDownload(bookID: UUID, transferID: UUID, digest: String?) {
        do {
            try downloads.cancel(bookID: bookID, transferID: transferID, digest: digest, send: true)
            preparing[bookID] = nil
            if !controlsDisabled {
                send(command: nil, includeLibrary: false, offline: .cancel(
                    bookID: bookID, transferID: transferID, sourceDigest: digest
                ))
            }
        } catch {
            downloads.errorMessage = "Echoleaf couldn’t save the cancellation. Try again."
        }
    }

    private func send(
        command: WatchRemoteCommand?, includeLibrary: Bool, offline: WatchOfflineCommand? = nil,
        setICloudSync: WatchICloudSyncSetting? = nil, onSuccess: (() -> Void)? = nil
    ) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        let activation = session.activationState
        guard activation == .activated else {
            if !requests.shouldWaitForActivation(isInactive: activation == .inactive) { disconnected() }
            clearPreparing(for: offline)
            return
        }
        guard session.isReachable else {
            disconnected()
            clearPreparing(for: offline)
            return
        }

        let positions = nextPositions()
        let sentAcks = Array(acknowledgements.prefix(24))
        // A cold position hash should never delay a user command.
        let kind: WatchRequestState.Kind = command == nil && offline == nil && setICloudSync == nil ? .refresh : .command
        let removalReceipt = kind == .refresh ? nextRemovalReceipt() : nil
        let request = WatchRemoteRequest(
            command: command, includeLibrary: includeLibrary, knownArtworkID: playback?.artworkID,
            offline: WatchOfflineRequest(command: offline, positions: positions, acknowledgements: sentAcks,
                                         removalReceipt: removalReceipt),
            setICloudSync: setICloudSync
        )
        guard let data = try? WatchRemoteProtocol.encode(request) else {
            clearPreparing(for: offline)
            return
        }
        let id = UUID()
        guard requests.begin(kind, id: id) else {
            clearPreparing(for: offline)
            return
        }
        // A command supersedes a poll. Replies use their original ID so a
        // delayed poll or command can never overwrite a newer snapshot.
        timeout?.cancel()
        commandSucceeded = onSuccess
        outstandingOffline = offline
        requestedICloudSync = setICloudSync?.isEnabled
        if includeLibrary { lastLibraryRefresh = .now }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: kind.timeout)
            guard !Task.isCancelled else { return }
            self?.requestFailed(id)
        }
        // The watch initiates the exchange so an active session can wake a
        // suspended iPhone app. Polling stops when the watch app goes inactive.
        session.sendMessageData(data, replyHandler: { @Sendable [weak self] reply in
            Task { @MainActor [weak self] in self?.receive(reply, for: id, sentAcks: sentAcks) }
        }, errorHandler: { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.requestFailed(id) }
        })
    }

    private func receive(_ data: Data, for id: UUID, sentAcks: [WatchListeningAcknowledgement]) {
        let reply: WatchRemoteReply
        do {
            reply = try WatchRemoteProtocol.decode(WatchRemoteReply.self, from: data)
        } catch WatchRemoteProtocol.ProtocolError.incompatibleVersion {
            incompatible(id)
            return
        } catch {
            requestFailed(id)
            return
        }
        if reply.failure == .incompatibleVersion {
            incompatible(id)
            return
        }
        if let offline = reply.offline {
            acknowledgements.removeAll { sentAcks.contains($0) }
            receiveOffline(offline, for: id)
        }
        guard let kind = requests.complete(id, result: .received) else { return }
        if id != preActivationRequest {
            iCloudSync = reply.iCloudSync
            checkingSettings = false
        }
        if let requestedICloudSync {
            if reply.iCloudSync == nil {
                showUnconfirmedCommand(nil)
            } else if reply.iCloudSync?.isEnabled != requestedICloudSync {
                iCloudSyncError = "The iPhone didn’t apply this change. Check the setting and try again."
            }
        }
        let followUp = commandSucceeded
        let offlineCommand = outstandingOffline
        clearPendingReply()
        if reply.playback?.artworkID != playback?.artworkID { artwork = reply.artwork }
        if playback != reply.playback { playback = reply.playback }
        if let books = reply.library {
            if library != books { library = books }
            libraryFailed = false
        }
        if reply.failure == .libraryUnavailable { libraryFailed = true }
        if case .cancel(let bookID, let transferID, let digest) = offlineCommand,
           let offlineReply = reply.offline, offlineReply.failure == nil || offlineReply.failure == .transferUnavailable {
            downloads.confirmDelivery(.cancel(bookID: bookID, transferID: transferID, sourceDigest: digest))
        } else if let offlineCommand, let failure = reply.offline?.failure {
            clearPreparing(for: offlineCommand)
            downloads.errorMessage = offlineMessage(for: failure)
        } else if offlineCommand != nil, reply.offline == nil {
            clearPreparing(for: offlineCommand)
            downloads.errorMessage = "Update Echoleaf on iPhone to download audiobooks."
        } else if kind == .command, let failure = reply.failure {
            commandError = message(for: failure)
        } else {
            followUp?()
        }
    }

    private func clearPendingReply() {
        timeout?.cancel()
        timeout = nil
        commandSucceeded = nil
        outstandingOffline = nil
        requestedICloudSync = nil
        completeBackgroundTasksIfReady()
    }

    private func requestFailed(_ id: UUID) {
        let session = WCSession.default
        let reachable = session.activationState == .activated && session.isReachable
        guard let kind = requests.complete(id, result: .missed(isReachable: reachable)) else { return }
        let offline = outstandingOffline
        clearPreparing(for: offline)
        if kind == .command { showUnconfirmedCommand(offline) }
        clearPendingReply()
        lastLibraryRefresh = nil
    }

    private func incompatible(_ id: UUID) {
        guard requests.complete(id, result: .incompatible) != nil else { return }
        clearPreparing(for: outstandingOffline)
        clearPendingReply()
        lastLibraryRefresh = nil
    }

    private func disconnected() {
        let commandUnconfirmed = requests.loseReachability()
        let offline = outstandingOffline
        clearPreparing(for: offline)
        if commandUnconfirmed { showUnconfirmedCommand(offline) }
        clearPendingReply()
        lastLibraryRefresh = nil
    }

    private func showUnconfirmedCommand(_ offline: WatchOfflineCommand?) {
        if requestedICloudSync != nil {
            iCloudSyncError = "The iPhone didn’t confirm the change. Check iCloud Sync on your iPhone before trying again."
        } else if case .send = offline {
            downloads.errorMessage = "The iPhone didn’t confirm the download. Check its status after reconnecting."
        } else if offline == nil {
            commandError = "The iPhone didn’t confirm this control. Check playback after it refreshes before trying again."
        }
    }

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.activationFinished = true
            self.checkReachability()
            self.flushDeferred()
            self.completeBackgroundTasksIfReady()
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            self?.checkReachability()
            self?.flushDeferred()
            self?.completeBackgroundTasksIfReady()
        }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let metadata = file.metadata.flatMap(WatchDownloadMetadata.init(dictionary:)) else { return }
        pendingDeliveries.withLock { $0 += 1 }
        let owned = try? WatchDownloads.takeOwnership(of: file.fileURL, metadata: metadata)
        Task { @MainActor [weak self] in
            guard let self else { return }
            if let owned {
                self.downloads.receive(owned)
            } else {
                self.downloads.couldNotReceive(metadata)
            }
            self.finishDelivery()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        guard let data = userInfo[WatchOfflineEvent.userInfoKey] as? Data,
              let event = try? WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: data) else { return }
        pendingDeliveries.withLock { $0 += 1 }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.receiveDeferred(event)
            self.finishDelivery()
        }
    }

    nonisolated func session(_ session: WCSession, didFinish transfer: WCSessionUserInfoTransfer, error: Error?) {
        guard error == nil, let data = transfer.userInfo[WatchOfflineEvent.userInfoKey] as? Data,
              let event = try? WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: data) else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.downloads.confirmDelivery(event)
            if case .acknowledgement(let ack) = event { self.acknowledgements.removeAll { $0 == ack } }
            self.flushDeferred()
        }
    }

    func handleBackgroundTasks(_ tasks: Set<WKRefreshBackgroundTask>) {
        for task in tasks {
            if let task = task as? WKWatchConnectivityRefreshBackgroundTask {
                backgroundTasks.append(task)
            } else {
                task.setTaskCompletedWithSnapshot(false)
            }
        }
        completeBackgroundTasksIfReady()
    }

    private func finishDelivery() {
        pendingDeliveries.withLock { $0 -= 1 }
        completeBackgroundTasksIfReady()
    }

    private func completeBackgroundTasksIfReady() {
        guard requests.shouldCheckRemovals || !backgroundTasks.isEmpty else { return }
        // A deferred wake-up might be delivered during activation or a poll.
        // Keep the background task alive for the fresh reply (or its timeout).
        let session = WCSession.default
        if requests.shouldCheckRemovals, session.activationState == .activated, session.isReachable {
            // Never replay a user command just to retry a wake-up.
            send(command: nil, includeLibrary: false)
        }
        guard !backgroundTasks.isEmpty, activationFinished, pendingDeliveries.withLock({ $0 == 0 }),
              !downloads.hasInboxWork, requests.activeID == nil else { return }
        guard session.activationState != .activated || !session.hasContentPending else { return }
        let tasks = backgroundTasks
        backgroundTasks.removeAll()
        for task in tasks { task.setTaskCompletedWithSnapshot(false) }
    }

    private func receiveOffline(_ reply: WatchOfflineReply, for id: UUID) {
        let latest = requests.activeID == id
        if latest, let sentenceMode = reply.sentenceMode {
            player.sentenceMode = sentenceMode
            UserDefaults.standard.set(sentenceMode, forKey: "inkandecho.watch.sentenceMode")
        }
        downloads.update(reply.transfers, reconcile: latest)
        for transfer in reply.transfers where preparing[transfer.book.id] == transfer.id {
            preparing[transfer.book.id] = nil
        }
        for acknowledgement in reply.acknowledgements { downloads.acknowledge(acknowledgement) }
        if let id = reply.confirmedRemoval, let event = downloads.deferredEvents.first(where: {
            if case .removed(_, let transferID, _) = $0 { return transferID == id }
            return false
        }) {
            downloads.confirmDelivery(event)
        }
        // The current reply itself is evidence of contact. A subsequent
        // reachability sample can already be false by the time it runs.
        if requests.acceptRemovalReply(for: id) {
            for target in reply.removals ?? [] { downloads.removeFromPhone(target) }
        }
        for position in reply.positions { receivePosition(position) }
        flushDeferred()
    }

    private func receiveDeferred(_ event: WatchOfflineEvent) {
        switch event {
        case .checkRemovals:
            requests.requestRemovalCheck()
        case .checkpoint(let position):
            receivePosition(position)
            flushDeferred()
        case .acknowledgement(let acknowledgement):
            downloads.acknowledge(acknowledgement)
        case .cancel(let bookID, let transferID, let digest):
            do {
                try downloads.cancel(bookID: bookID, transferID: transferID, digest: digest, send: false)
                if preparing[bookID] == transferID { preparing[bookID] = nil }
            } catch {
                downloads.errorMessage = "Echoleaf couldn’t save the cancellation from iPhone."
            }
        case .installResult, .removed:
            break
        }
    }

    private func receivePosition(_ position: WatchListeningPosition) {
        if player.download?.manifest.audio == position.audio, !player.checkpoint() { return }
        if let ack = downloads.merge(position, apply: player.apply), !acknowledgements.contains(ack) {
            acknowledgements.append(ack)
        }
    }

    private func nextPositions() -> [WatchListeningPosition] {
        let pending = downloads.pendingPositions
        guard pending.count > 12 else { return pending }
        let start = positionCursor % pending.count
        positionCursor = (start + 12) % pending.count
        return (0..<12).map { pending[(start + $0) % pending.count] }
    }

    private func nextRemovalReceipt() -> WatchOfflineEvent? {
        let receipts = downloads.deferredEvents.filter { if case .removed = $0 { true } else { false } }
        guard !receipts.isEmpty else { return nil }
        let index = receiptCursor % receipts.count
        receiptCursor = (index + 1) % receipts.count
        return receipts[index]
    }

    private func flushDeferred() {
        // Custom messages sync the same ledger on the simulator. Apple only
        // delivers queued WatchConnectivity transfers on paired hardware.
        #if !targetEnvironment(simulator)
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        let outstanding = session.outstandingUserInfoTransfers.compactMap { transfer -> WatchOfflineEvent? in
            guard let data = transfer.userInfo[WatchOfflineEvent.userInfoKey] as? Data else { return nil }
            return try? WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: data)
        }
        var queuedAudio = Set(outstanding.compactMap { event -> WatchAudioIdentity? in
            if case .checkpoint(let position) = event { return position.audio }
            return nil
        })
        for event in downloads.deferredEvents where !outstanding.contains(event) {
            enqueue(event, on: session)
        }
        for ack in acknowledgements {
            let event = WatchOfflineEvent.acknowledgement(ack)
            if !outstanding.contains(event) { enqueue(event, on: session) }
        }
        for position in downloads.pendingPositions where queuedAudio.insert(position.audio).inserted {
            if let (prior, queuedAt) = deferredCheckpoints[position.audio],
               prior == position, ContinuousClock.now - queuedAt < .seconds(60) { continue }
            enqueue(.checkpoint(position), on: session)
            deferredCheckpoints[position.audio] = (position, .now)
        }
        #endif
    }

    private func enqueue(_ event: WatchOfflineEvent, on session: WCSession) {
        if let data = try? WatchRemoteProtocol.encode(event) {
            session.transferUserInfo([WatchOfflineEvent.userInfoKey: data])
        }
    }

    private func clearPreparing(for command: WatchOfflineCommand?) {
        if case .send(let bookID, let id) = command, preparing[bookID] == id { preparing[bookID] = nil }
    }

    private func offlineMessage(for failure: WatchOfflineFailure) -> String {
        switch failure {
        case .bookUnavailable: "This audiobook is unavailable on iPhone."
        case .transferUnavailable: "This download has already ended."
        case .sourceChanged: "The audiobook changed on iPhone. Send it again to download the new copy."
        case .cannotPrepare: "Echoleaf couldn’t prepare this audiobook on iPhone."
        }
    }

    private func checkReachability() {
        let session = WCSession.default
        if session.activationState != .activated || !session.isReachable { disconnected() }
    }

    private func message(for failure: WatchRemoteFailure) -> String {
        switch failure {
        case .bookUnavailable: "This audiobook is unavailable on iPhone."
        case .playbackChanged: "Playback changed on iPhone. Try again."
        case .cannotPlay: "Echoleaf couldn’t start playback. Open Echoleaf on iPhone and try again."
        case .chapterUnavailable: "The current chapter’s end is unavailable."
        case .invalidCommand: "Echoleaf couldn’t apply this control."
        case .libraryUnavailable: "Echoleaf couldn’t load your audiobooks."
        case .incompatibleVersion: "Update Echoleaf on your iPhone and Apple Watch."
        }
    }
}
