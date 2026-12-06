import Foundation
import Observation
import WatchConnectivity

@MainActor
@Observable
final class WatchRemoteConnection: NSObject, WCSessionDelegate {
    enum Status {
        case connecting
        case connected
        case disconnected
    }

    private(set) var status: Status = .connecting
    private(set) var playback: WatchPlayback?
    private(set) var artwork: Data?
    private(set) var library: [WatchBookSummary]?
    private(set) var libraryFailed = false
    private(set) var sendingCommand = false
    var commandError: String?

    @ObservationIgnored private var activeRequest: UUID?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var commandSucceeded: (() -> Void)?
    @ObservationIgnored private var lastLibraryRefresh: ContinuousClock.Instant?

    override init() {
        super.init()
        guard WCSession.isSupported() else {
            status = .disconnected
            return
        }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func refresh(includeLibrary: Bool) {
        guard activeRequest == nil else { return }
        let now = ContinuousClock.now
        let needsLibrary = includeLibrary && (lastLibraryRefresh.map { now - $0 >= .seconds(4) } ?? true)
        send(command: nil, includeLibrary: needsLibrary)
    }

    func perform(_ command: WatchRemoteCommand, onSuccess: (() -> Void)? = nil) {
        guard status == .connected, !sendingCommand else { return }
        // A reply to an earlier poll must never overwrite a command result.
        finishRequest()
        commandSucceeded = onSuccess
        send(command: command, includeLibrary: false)
    }

    private func send(command: WatchRemoteCommand?, includeLibrary: Bool) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            if session.activationState == .inactive { disconnected() }
            return
        }
        guard session.isReachable else {
            disconnected()
            return
        }

        let request = WatchRemoteRequest(
            command: command, includeLibrary: includeLibrary, knownArtworkID: playback?.artworkID
        )
        guard let data = try? PropertyListEncoder().encode(request) else { return }
        let id = UUID()
        activeRequest = id
        sendingCommand = command != nil
        if includeLibrary { lastLibraryRefresh = .now }
        if status == .disconnected { status = .connecting }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.requestFailed(id)
        }
        // The watch initiates the exchange so an active session can wake a
        // suspended iPhone app. Polling stops when the watch app goes inactive.
        session.sendMessageData(data, replyHandler: { @Sendable [weak self] reply in
            Task { @MainActor [weak self] in self?.receive(reply, for: id) }
        }, errorHandler: { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.requestFailed(id) }
        })
    }

    private func receive(_ data: Data, for id: UUID) {
        guard id == activeRequest else { return }
        guard let reply = try? PropertyListDecoder().decode(WatchRemoteReply.self, from: data) else {
            requestFailed(id)
            return
        }
        let followUp = commandSucceeded
        let wasCommand = sendingCommand
        finishRequest()
        status = .connected
        if reply.playback?.artworkID != playback?.artworkID { artwork = reply.artwork }
        if playback != reply.playback { playback = reply.playback }
        if let books = reply.library {
            if library != books { library = books }
            libraryFailed = false
        }
        if reply.failure == .libraryUnavailable { libraryFailed = true }
        if wasCommand, let failure = reply.failure {
            commandError = message(for: failure)
        } else {
            followUp?()
        }
    }

    private func finishRequest() {
        timeout?.cancel()
        timeout = nil
        activeRequest = nil
        commandSucceeded = nil
        sendingCommand = false
    }

    private func requestFailed(_ id: UUID) {
        guard activeRequest == id else { return }
        disconnected()
    }

    private func disconnected() {
        finishRequest()
        status = .disconnected
        lastLibraryRefresh = nil
    }

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {
        Task { @MainActor [weak self] in self?.checkReachability() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in self?.checkReachability() }
    }

    private func checkReachability() {
        let session = WCSession.default
        if session.activationState != .activated || !session.isReachable { disconnected() }
    }

    private func message(for failure: WatchRemoteFailure) -> String {
        switch failure {
        case .bookUnavailable: "This audiobook is unavailable on iPhone."
        case .playbackChanged: "Playback changed on iPhone. Try again."
        case .cannotPlay: "Echoleaf couldn’t play this audiobook on iPhone."
        case .chapterUnavailable: "The current chapter’s end is unavailable."
        case .invalidCommand: "Echoleaf couldn’t apply this control."
        case .libraryUnavailable: "Echoleaf couldn’t load your audiobooks."
        }
    }
}
