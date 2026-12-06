import Foundation
import Observation
import WatchConnectivity

@MainActor
@Observable
final class WatchRemoteConnection: NSObject, WCSessionDelegate {
    private var requests = WatchRequestState()
    var status: WatchRequestState.Status { requests.status }
    var controlsDisabled: Bool { !requests.canSendCommand || commandError != nil }
    private(set) var playback: WatchPlayback?
    private(set) var artwork: Data?
    private(set) var library: [WatchBookSummary]?
    private(set) var libraryFailed = false
    var commandError: String?

    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var commandSucceeded: (() -> Void)?
    @ObservationIgnored private var lastLibraryRefresh: ContinuousClock.Instant?

    override init() {
        super.init()
        guard WCSession.isSupported() else {
            disconnected()
            return
        }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func refresh(includeLibrary: Bool) {
        guard requests.activeID == nil else { return }
        let now = ContinuousClock.now
        let needsLibrary = includeLibrary && (lastLibraryRefresh.map { now - $0 >= .seconds(4) } ?? true)
        send(command: nil, includeLibrary: needsLibrary)
    }

    func perform(_ command: WatchRemoteCommand, onSuccess: (() -> Void)? = nil) {
        guard !controlsDisabled else { return }
        send(command: command, includeLibrary: false, onSuccess: onSuccess)
    }

    private func send(
        command: WatchRemoteCommand?, includeLibrary: Bool, onSuccess: (() -> Void)? = nil
    ) {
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
        guard let data = try? WatchRemoteProtocol.encode(request) else { return }
        let kind: WatchRequestState.Kind = command == nil ? .refresh : .command
        let id = UUID()
        guard requests.begin(kind, id: id) else { return }
        // A command supersedes a poll. Replies use their original ID so a
        // delayed poll or command can never overwrite a newer snapshot.
        timeout?.cancel()
        commandSucceeded = onSuccess
        if includeLibrary { lastLibraryRefresh = .now }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: kind.timeout)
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
        guard id == requests.activeID else { return }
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
        guard let kind = requests.complete(id, result: .received) else { return }
        let followUp = commandSucceeded
        clearPendingReply()
        if reply.playback?.artworkID != playback?.artworkID { artwork = reply.artwork }
        if playback != reply.playback { playback = reply.playback }
        if let books = reply.library {
            if library != books { library = books }
            libraryFailed = false
        }
        if reply.failure == .libraryUnavailable { libraryFailed = true }
        if kind == .command, let failure = reply.failure {
            commandError = message(for: failure)
        } else {
            followUp?()
        }
    }

    private func clearPendingReply() {
        timeout?.cancel()
        timeout = nil
        commandSucceeded = nil
    }

    private func requestFailed(_ id: UUID) {
        let session = WCSession.default
        let reachable = session.activationState == .activated && session.isReachable
        guard let kind = requests.complete(id, result: .missed(isReachable: reachable)) else { return }
        clearPendingReply()
        lastLibraryRefresh = nil
        if kind == .command { showUnconfirmedCommand() }
    }

    private func incompatible(_ id: UUID) {
        guard requests.complete(id, result: .incompatible) != nil else { return }
        clearPendingReply()
        lastLibraryRefresh = nil
    }

    private func disconnected() {
        let commandUnconfirmed = requests.loseReachability()
        clearPendingReply()
        lastLibraryRefresh = nil
        if commandUnconfirmed { showUnconfirmedCommand() }
    }

    private func showUnconfirmedCommand() {
        commandError = "The iPhone didn’t confirm this control. Check playback after it refreshes before trying again."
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
        case .cannotPlay: "Echoleaf couldn’t start playback. Open Echoleaf on iPhone and try again."
        case .chapterUnavailable: "The current chapter’s end is unavailable."
        case .invalidCommand: "Echoleaf couldn’t apply this control."
        case .libraryUnavailable: "Echoleaf couldn’t load your audiobooks."
        case .incompatibleVersion: "Update Echoleaf on your iPhone and Apple Watch."
        }
    }
}
