#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import InkAndEchoCore
import os
import SwiftData
import WatchConnectivity

/// WatchConnectivity supplies an Objective-C reply block without Sendable
/// annotations. Hand it to the main actor for exactly one asynchronous reply.
private struct PhoneWatchReplyHandler: @unchecked Sendable {
    let call: (Data) -> Void
}

/// Lives with the phone app so a live message can start or control playback
/// when WatchConnectivity wakes the app in the background.
@MainActor
final class PhoneWatchConnectivity: NSObject, WCSessionDelegate {
    private let audio: AudioCoordinator
    private let alignment: AlignmentCoordinator
    private let context: ModelContext
    private let listening: PhoneWatchListeningSync
    let transfers: PhoneWatchTransfers
    // Reset synchronously on the WCSession delegate queue, before any later
    // message can carry a previous connection's token to the main actor.
    nonisolated private let iCloudSyncGate = OSAllocatedUnfairLock(initialState: WatchICloudSyncGate())
    private var receivingPositions: Set<UUID> = []
    private var replyAcknowledgements: [UUID: WatchListeningAcknowledgement] = [:]
    private var positionBatchOffset = 0
    private var removalBatchOffset = 0
    private var recentWatchBookIDs: Set<UUID> = []
    private var lastDurableFlush: ContinuousClock.Instant?
    private var timelineSource: PhoneWatchTimeline.Source?
    private var timeline: PhoneWatchTimeline?
    private var timelineTask: Task<Void, Never>?
    private var coverSource: Data?
    private var artworkID: UUID?
    private var artwork: Data?

    convenience init(audio: AudioCoordinator, alignment: AlignmentCoordinator, context: ModelContext) {
        #if DEBUG && targetEnvironment(simulator)
        // Give the sheet UI test its own persistent ledger across app launches.
        if let fixture = ProcessInfo.processInfo.environment["ECHOLEAF_TEST_WATCH_TRANSFER"].flatMap(UUID.init(uuidString:)) {
            let directory = FileManager.default.temporaryDirectory.appending(path: "watch-ui-\(fixture)")
            do {
                var ledger = try WatchTransferLedger(fileURL: directory.appending(path: "transfers.json"))
                try ledger.begin(WatchTransferSnapshot(
                    id: UUID(), generation: 1, audio: .init(bookID: fixture, sourceDigest: String(repeating: "a", count: 64)),
                    book: .init(id: fixture, title: "The Selfish Giant", author: "Oscar Wilde"), phase: .installed
                ))
            } catch {
                fatalError("Cannot seed the Watch transfer UI test: \(error)")
            }
            self.init(audio: audio, alignment: alignment, context: context, directory: directory)
            transfers.presentedBook = transfers.snapshot(for: fixture)?.book
            return
        }
        #endif
        let directory = URL.applicationSupportDirectory.appendingPathComponent("InkAndEcho/WatchOffline", isDirectory: true)
        self.init(audio: audio, alignment: alignment, context: context, directory: directory)
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    init(audio: AudioCoordinator, alignment: AlignmentCoordinator, context: ModelContext, directory: URL) {
        self.audio = audio
        self.alignment = alignment
        self.context = context
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let identities = PhoneWatchAudioIdentities(in: directory)
        listening = PhoneWatchListeningSync(audio: audio, context: context, identities: identities, directory: directory)
        transfers = PhoneWatchTransfers(
            context: context, alignment: alignment, identities: identities, listening: listening, directory: directory
        )
        super.init()
        listening.didRecordCheckpoint = { [weak self] force in
            self?.flushDurablePositions(force: force)
        }
    }

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {
        guard state == .activated, error == nil else { return }
        Task { @MainActor [weak self] in
            self?.transfers.activationChanged()
            self?.flushDurablePositions(force: true)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {
        iCloudSyncGate.withLock { $0 = WatchICloudSyncGate() }
    }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        iCloudSyncGate.withLock { $0 = WatchICloudSyncGate() }
        guard session.isReachable else { return }
        Task { @MainActor [weak self] in
            self?.transfers.flushPendingRequests()
            self?.flushDurablePositions(force: true)
        }
    }

    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        guard let fields = fileTransfer.file.metadata,
              let metadata = WatchDownloadMetadata(dictionary: fields) else { return }
        let message = error.map {
            AudiobookFileError.isOutOfStorage($0) ? "Apple Watch or iPhone needs more storage." : $0.localizedDescription
        }
        Task { @MainActor [weak self] in
            self?.transfers.didFinish(metadata, errorMessage: message)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let data = userInfo[WatchOfflineEvent.userInfoKey] as? Data,
              let event = try? WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: data) else { return }
        Task { @MainActor [weak self] in
            await self?.receiveDurableEvent(event)
        }
    }

    nonisolated func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        guard let data = userInfoTransfer.userInfo[WatchOfflineEvent.userInfoKey] as? Data,
              let event = try? WatchRemoteProtocol.decode(WatchOfflineEvent.self, from: data) else { return }
        let succeeded = error == nil
        Task { @MainActor [weak self] in
            self?.transfers.durableEventFinished(event, succeeded: succeeded)
        }
    }

    nonisolated func session(
        _ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void
    ) {
        let connection = session.activationState == .activated && session.isReachable
            ? iCloudSyncGate.withLock { $0.connectionID } : nil
        let handler = PhoneWatchReplyHandler(call: replyHandler)
        let request = Result { try WatchRemoteProtocol.decode(WatchRemoteRequest.self, from: data) }
        Task { @MainActor in
            let reply: WatchRemoteReply
            switch request {
            case .success(let request):
                reply = await respond(to: request, connection: connection)
            case .failure(let error):
                let failure: WatchRemoteFailure = error is WatchRemoteProtocol.ProtocolError
                    ? .incompatibleVersion : .invalidCommand
                reply = WatchRemoteReply(playback: nil, failure: failure)
            }
            handler.call((try? WatchRemoteProtocol.encode(reply)) ?? Data())
        }
    }

    private func respond(to request: WatchRemoteRequest, connection: UUID?) async -> WatchRemoteReply {
        var failure: WatchRemoteFailure?
        if let change = request.setICloudSync, let connection,
           WCSession.default.activationState == .activated, WCSession.default.isReachable {
            let current = ICloudSync.shared.isEnabled
            let accepted = iCloudSyncGate.withLock {
                $0.connectionID == connection && $0.accept(change, current: current)
            }
            if accepted { ICloudSync.shared.setEnabled(change.isEnabled) }
        }
        if let command = request.command {
            switch command {
            case .transport(let bookID, let action):
                failure = transport(action, for: bookID)
            case .startBook(let bookID):
                failure = startBook(bookID)
            }
        }
        let library = request.includeLibrary ? try? recentLibrary() : nil
        if let library { recentWatchBookIDs = Set(library.map(\.id)) }
        if request.includeLibrary && library == nil && failure == nil {
            failure = .libraryUnavailable
        }
        var offline: WatchOfflineReply?
        if let payload = request.offline { offline = await offlineReply(payload) }
        let playback = playbackState()
        let cover = playback.flatMap { $0.artworkID != request.knownArtworkID ? artwork : nil }
        let enabled = ICloudSync.shared.isEnabled
        let sync = WCSession.default.activationState == .activated && WCSession.default.isReachable
            ? iCloudSyncGate.withLock { $0.snapshot(for: connection, enabled: enabled) } : nil
        return WatchRemoteReply(playback: playback, artwork: cover, library: library, failure: failure,
                                offline: offline, iCloudSync: sync)
    }

    func offlineReply(_ request: WatchOfflineRequest) async -> WatchOfflineReply {
        for acknowledgement in request.acknowledgements.prefix(24) { listening.acknowledge(acknowledgement) }
        let batch = request.positions.prefix(12)
        var finalPosition: WatchListeningPosition?
        if case .removed(let audio, _, let bundled) = request.removalReceipt {
            // Older senders can include the same checkpoint only in the batch.
            finalPosition = bundled?.audio == audio ? bundled : batch.first { $0.audio == audio }
        }
        for position in batch where position != finalPosition { receiveInteractivePosition(position) }
        var replies: [WatchListeningAcknowledgement] = []
        if let finalPosition, let ack = await listening.receive(finalPosition) {
            replies.append(ack)
            if replyAcknowledgements[finalPosition.audio.bookID] == ack {
                replyAcknowledgements[finalPosition.audio.bookID] = nil
            }
        }
        // Publish removal only after trying the final merge. If the attachment
        // is temporarily unreadable, its independent ledger entry stays queued.
        let confirmed = request.removalReceipt.flatMap(transfers.receiveRemoval)
        let failure = request.command.flatMap(transfers.handle)
        transfers.readTransferProgress()
        let replyIDs = Array(replyAcknowledgements.keys.prefix(24 - replies.count))
        replies += replyIDs.compactMap { replyAcknowledgements.removeValue(forKey: $0) }
        let allPositions = transferablePositions.sorted { $0.audio.bookID.uuidString < $1.audio.bookID.uuidString }
        if positionBatchOffset >= allPositions.count { positionBatchOffset = 0 }
        let positions = Array(allPositions.dropFirst(positionBatchOffset).prefix(12))
        positionBatchOffset += positions.count
        let active = transfers.snapshots.filter { !$0.phase.isTerminal }
        let recent = transfers.snapshots.filter { $0.phase.isTerminal && recentWatchBookIDs.contains($0.book.id) }
        // Independent of the recent library. A large or stalled queue must not starve older books.
        let pending = transfers.pendingRemovals
        if removalBatchOffset >= pending.count { removalBatchOffset = 0 }
        let removals = Array(pending.dropFirst(removalBatchOffset).prefix(12))
        removalBatchOffset += removals.count
        return WatchOfflineReply(
            transfers: Array((active + recent).prefix(24)), positions: positions, acknowledgements: replies,
            failure: failure, sentenceMode: PhoneWatchTransfers.sentenceMode,
            removals: removals.isEmpty ? nil : removals, confirmedRemoval: confirmed
        )
    }

    private func receiveInteractivePosition(_ position: WatchListeningPosition) {
        let id = position.audio.bookID
        guard receivingPositions.insert(id).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            defer { receivingPositions.remove(id) }
            if let acknowledgement = await listening.receive(position) {
                replyAcknowledgements[id] = acknowledgement
            }
        }
    }

    func receiveDurableEvent(_ event: WatchOfflineEvent) async {
        switch event {
        case .checkpoint(let position):
            if let acknowledgement = await listening.receive(position) {
                PhoneWatchTransfers.enqueue(.acknowledgement(acknowledgement))
            }
        case .acknowledgement(let acknowledgement):
            listening.acknowledge(acknowledgement)
        case .removed(let audio, _, let position):
            if let position, position.audio == audio, let ack = await listening.receive(position) {
                PhoneWatchTransfers.enqueue(.acknowledgement(ack))
            }
            transfers.received(event)
            flushDurablePositions(force: true)
        case .installResult, .cancel:
            transfers.received(event)
            flushDurablePositions(force: true)
        case .checkRemovals:
            break
        }
    }

    private func flushDurablePositions(force: Bool) {
        #if !targetEnvironment(simulator)
        let now = ContinuousClock.now
        guard force || (lastDurableFlush.map { now - $0 >= .seconds(30) } ?? true) else { return }
        lastDurableFlush = now
        for position in transferablePositions {
            PhoneWatchTransfers.enqueue(.checkpoint(position))
        }
        #endif
    }

    private var transferablePositions: [WatchListeningPosition] {
        #if targetEnvironment(simulator)
        // Local fixture installs have no phone-side WatchConnectivity receipt.
        return listening.pendingPositions
        #else
        let installed = transfers.installedAudio
        return listening.pendingPositions.filter { installed.contains($0.audio) }
        #endif
    }

    private func transport(_ action: WatchTransport, for bookID: UUID) -> WatchRemoteFailure? {
        guard audio.loadedBookID == bookID else { return .playbackChanged }
        let engine = audio.engine
        switch action {
        case .play:
            do {
                if engine.state != .playing { try engine.play() }
            } catch {
                return .cannotPlay
            }
        case .pause:
            engine.pause()
        case .skipBack, .skipForward:
            audio.disarmShadowing()
            let distance = Double(AudiobookControls.skipSeconds)
            engine.seek(to: engine.currentTime + (action == .skipBack ? -distance : distance))
        case .rate(let rate):
            guard AudiobookControls.rates.contains(rate) else { return .invalidCommand }
            audio.setPlaybackRate(rate)
        case .sleepMinutes(let minutes):
            guard AudiobookControls.sleepMinutes.contains(minutes) else { return .invalidCommand }
            audio.setSleepTimer(minutes: minutes)
        case .sleepEndOfChapter:
            refreshTimeline(for: context.book(withID: bookID))
            guard let end = chapter()?.end, end > engine.currentTime + 1 else { return .chapterUnavailable }
            audio.setSleepTimer(untilAudioTime: end)
        case .cancelSleep:
            audio.cancelSleepTimer()
        }
        return nil
    }

    private func startBook(_ id: UUID) -> WatchRemoteFailure? {
        guard !alignment.hasBookFileOperation(for: id),
              let book = context.book(withID: id), book.resolvedAudiobookURL != nil else {
            return .bookUnavailable
        }
        guard audio.switchTo(book: book, smartRewind: true) else { return .cannotPlay }
        do {
            if audio.engine.state != .playing { try audio.engine.play() }
            return nil
        } catch {
            return .cannotPlay
        }
    }

    private func recentLibrary() throws -> [WatchBookSummary] {
        let books = try context.fetch(FetchDescriptor<Book>()).sorted {
            ($0.progress?.lastReadAt ?? $0.addedAt) > ($1.progress?.lastReadAt ?? $1.addedAt)
        }
        return books.lazy.filter { $0.resolvedAudiobookURL != nil }.prefix(12).map(summary)
    }

    private func summary(_ book: Book) -> WatchBookSummary {
        PhoneWatchTransfers.summary(book)
    }

    private func playbackState() -> WatchPlayback? {
        audio.expirePausedSleepTimer()
        let book = audio.loadedBookID.flatMap(context.book(withID:))
        refreshTimeline(for: book)
        refreshCover(from: audio.loadedCoverData)
        guard let book else { return nil }
        let engine = audio.engine
        let currentChapter = chapter()
        let mode = UserDefaults.standard.string(forKey: AppSettings.readAlongModeKey)
            ?? AppSettings.initialReadAlongModeRaw()
        let sentenceMode = mode == ReadAlongMode.sentence.rawValue
        let readAlong = WatchReadAlong.display(
            sentenceMode: sentenceMode, timingState: sentenceMode ? timeline?.readAlong(at: engine.audibleTime) : nil
        )
        let sleepAtChapterEnd = if case .audioTime = audio.sleepTarget { true } else { false }
        return WatchPlayback(
            book: summary(book), artworkID: artworkID, chapter: currentChapter?.title,
            position: engine.currentTime, duration: engine.duration, isPlaying: engine.state == .playing,
            rate: engine.rate, sleepRemaining: audio.sleepRemainingSeconds, sleepAtChapterEnd: sleepAtChapterEnd,
            canSleepAtChapterEnd: (currentChapter?.end ?? 0) > engine.currentTime + 1, readAlong: readAlong
        )
    }

    private func chapter() -> ReadAlongTiming.Chapter? {
        timeline?.chapter(at: audio.engine.audibleTime, duration: audio.engine.duration)
    }

    private func refreshTimeline(for book: Book?) {
        let source: PhoneWatchTimeline.Source?
        if let book, let audioURL = book.resolvedAudiobookURL {
            let map = book.resolvedAlignmentMapURL
            let modified = try? map?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            source = .init(audioFileRevision: audio.audioFileRevision, audioURL: audioURL, ebookURL: book.resolvedEbookURL,
                           alignmentURL: map, alignmentModifiedAt: modified)
        } else {
            source = nil
        }
        guard source != timelineSource else { return }
        timelineSource = source
        timelineTask?.cancel()
        timeline = nil
        guard let source else {
            timelineTask = nil
            return
        }
        timelineTask = Task { [weak self] in
            let prepared = await PhoneWatchTimeline.load(source)
            guard let self, !Task.isCancelled else { return }
            self.timeline = prepared
            self.timelineTask = nil
        }
    }

    private func refreshCover(from data: Data?) {
        guard data != coverSource else { return }
        coverSource = data
        artwork = data.flatMap { original in
            let thumbnail = downsampledCoverData(original, maxEdge: 72)
            if thumbnail.count <= 16_384 { return thumbnail }
            let smaller = downsampledCoverData(original, maxEdge: 48)
            return smaller.count <= 16_384 ? smaller : nil
        }
        artworkID = artwork == nil ? nil : UUID()
    }
}
#endif
