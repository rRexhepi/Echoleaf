import Foundation
import Testing
@testable import InkAndEchoCore

struct WatchRemoteStateTests {
    @Test func commandsRoundTripThroughWatchConnectivityData() throws {
        let id = UUID()
        let actions: [WatchTransport] = [
            .play, .pause, .skipBack, .skipForward, .rate(1.25),
            .sleepMinutes(30), .sleepEndOfChapter, .cancelSleep
        ]
        let commands: [WatchRemoteCommand?] = [nil, .startBook(id)] + actions.map { .transport(bookID: id, action: $0) }
        for command in commands {
            let request = WatchRemoteRequest(command: command, includeLibrary: command == nil, knownArtworkID: id)
            let data = try WatchRemoteProtocol.encode(request)
            let decoded = try WatchRemoteProtocol.decode(WatchRemoteRequest.self, from: data)
            #expect(decoded == request)
        }
    }

    @Test func playbackReplyRoundTripsWithArtworkAndLibrary() throws {
        let book = WatchBookSummary(id: UUID(), title: "The Selfish Giant", author: "Oscar Wilde")
        let playback = state(for: book, position: 40, duration: 100)
        let reply = WatchRemoteReply(playback: playback, artwork: Data([1, 2, 3]), library: [book])
        let data = try WatchRemoteProtocol.encode(reply)
        #expect(try WatchRemoteProtocol.decode(WatchRemoteReply.self, from: data) == reply)
        #expect(playback.progress == 0.4)
    }

    @Test(arguments: [false, true])
    func iCloudSyncIsAnOptionalLiveSettingForVersionOnePeers(enabled: Bool) throws {
        struct LegacyRequest: Codable {
            let command: WatchRemoteCommand?
            let includeLibrary: Bool
            let knownArtworkID: UUID?
            let offline: WatchOfflineRequest?
        }
        struct LegacyReply: Codable {
            let playback: WatchPlayback?
            let offline: WatchOfflineReply?
        }

        var gate = WatchICloudSyncGate()
        let setting = gate.snapshot(enabled: enabled)
        let reply = WatchRemoteReply(playback: nil, offline: .init(sentenceMode: true), iCloudSync: setting)
        let replyData = try WatchRemoteProtocol.encode(reply)
        #expect(try WatchRemoteProtocol.decode(WatchRemoteReply.self, from: replyData) == reply)
        let legacyReply = try WatchRemoteProtocol.decode(LegacyReply.self, from: replyData)
        #expect(legacyReply.offline == reply.offline)
        let oldData = try WatchRemoteProtocol.encode(legacyReply)
        #expect(try WatchRemoteProtocol.decode(WatchRemoteReply.self, from: oldData).iCloudSync == nil)

        let request = WatchRemoteRequest(command: nil, includeLibrary: false, knownArtworkID: nil,
                                         offline: .init(), setICloudSync: setting.requesting(!enabled))
        let data = try WatchRemoteProtocol.encode(request)
        let decoded = try WatchRemoteProtocol.decode(WatchRemoteRequest.self, from: data)
        #expect(decoded == request)
        let change = try #require(decoded.setICloudSync)
        #expect(change.isEnabled == !enabled)
        let accepted = gate.accept(change, current: enabled)
        #expect(accepted)

        // An older phone sees only a poll. That same poll must never write a setting.
        let poll = try WatchRemoteProtocol.decode(LegacyRequest.self, from: data)
        #expect(poll.command == nil && poll.offline == request.offline)
        let pollData = try WatchRemoteProtocol.encode(poll)
        #expect(try WatchRemoteProtocol.decode(WatchRemoteRequest.self, from: pollData).setICloudSync == nil)
    }

    @Test func iCloudSyncChangeCanOvertakeAPollButCannotReplayAfterTurningOff() {
        var gate = WatchICloudSyncGate()
        let old = gate.snapshot(enabled: false).requesting(true)
        let enable = gate.snapshot(enabled: false).requesting(true)
        let overlapping = gate.snapshot(enabled: false).requesting(true)
        let tooOld = gate.accept(old, current: false)
        #expect(!tooOld)
        let accepted = gate.accept(enable, current: false)
        #expect(accepted)
        // Even if iPhone disables sync before the next poll, no earlier
        // request can re-enable it.
        let replay = gate.accept(enable, current: false)
        let late = gate.accept(overlapping, current: false)
        #expect(!replay && !late)
    }

    @Test func iCloudSyncAllowsReplyTransitAndOverlappingRefreshBeforeCommand() {
        var gate = WatchICloudSyncGate()
        let start = ContinuousClock.now
        let enable = gate.snapshot(enabled: false, now: start).requesting(true)
        let refresh = WatchRequestState.Kind.refresh.timeout
        _ = gate.snapshot(enabled: false, now: start + refresh)
        let arrival = start + refresh + refresh + WatchRequestState.Kind.command.timeout
        let accepted = gate.accept(enable, current: false, now: arrival)
        #expect(accepted)
    }

    @Test func iCloudSyncRejectsExpiredDisconnectedAndSupersededChanges() {
        var gate = WatchICloudSyncGate()
        let start = ContinuousClock.now
        let enable = gate.snapshot(enabled: false, now: start).requesting(true)
        let expired = gate.accept(enable, current: false, now: start + WatchICloudSyncGate.snapshotLifetime)
        #expect(!expired)

        let previousConnection = gate.connectionID
        let pending = gate.snapshot(enabled: false).requesting(true)
        gate = WatchICloudSyncGate()
        let disconnected = gate.accept(pending, current: false)
        #expect(!disconnected)
        let delayed = gate.snapshot(for: previousConnection, enabled: false)
        let unreachable = gate.snapshot(for: nil, enabled: false)
        let fresh = gate.snapshot(for: gate.connectionID, enabled: false)
        #expect(delayed == nil && unreachable == nil && fresh != nil)

        let superseded = gate.snapshot(enabled: false).requesting(true)
        _ = gate.snapshot(enabled: true)
        _ = gate.snapshot(enabled: false)
        let stale = gate.accept(superseded, current: false)
        #expect(!stale)
        let concurrent = gate.snapshot(enabled: false).requesting(true)
        let alreadyOn = gate.accept(concurrent, current: true)
        #expect(!alreadyOn)
    }

    @Test func versionIsCheckedBeforeDecodingAnUnknownMessage() throws {
        let legacyReply = try PropertyListEncoder().encode(WatchRemoteReply(playback: nil))
        let futureReply = try PropertyListSerialization.data(
            fromPropertyList: ["version": WatchRemoteProtocol.version + 1, "message": "future payload"],
            format: .binary, options: 0
        )
        for data in [legacyReply, futureReply] {
            #expect(throws: WatchRemoteProtocol.ProtocolError.incompatibleVersion) {
                try WatchRemoteProtocol.decode(WatchRemoteReply.self, from: data)
            }
        }
    }

    @Test func stalledActivationStopsLoadingAndAllowsALateRefresh() {
        let start = ContinuousClock.now
        var state = WatchRequestState(now: start)
        let deadline = start + WatchRequestState.Kind.refresh.timeout
        #expect(state.shouldWaitForActivation(isInactive: false, now: start))
        #expect(!state.shouldWaitForActivation(isInactive: true, now: start))
        #expect(state.shouldWaitForActivation(isInactive: false, now: deadline - .milliseconds(1)))
        if !state.shouldWaitForActivation(isInactive: false, now: deadline) {
            _ = state.loseReachability()
        }
        #expect(state.status == .disconnected)
        #expect(!state.canSendCommand)

        let refresh = UUID()
        let started = state.begin(.refresh, id: refresh)
        #expect(started)
        #expect(state.complete(refresh, result: .received) == .refresh)
        #expect(state.status == .connected)
        #expect(state.canSendCommand)
    }

    @Test func staleRefreshKeepsTheSnapshotUntilAnotherMiss() {
        var state = connectedState()
        let first = UUID()
        let firstStarted = state.begin(.refresh, id: first)
        #expect(firstStarted)
        #expect(state.complete(first, result: .missed(isReachable: true)) == .refresh)
        #expect(state.status == .stale)
        #expect(!state.canSendCommand)
        let second = UUID()
        let secondStarted = state.begin(.refresh, id: second)
        #expect(secondStarted)
        #expect(state.complete(second, result: .missed(isReachable: true)) == .refresh)
        #expect(state.status == .disconnected)
    }

    @Test func commandTimeoutDiscardsLateRepliesAndRequiresRefresh() {
        var state = connectedState()
        let oldPoll = UUID()
        let command = UUID()
        #expect(WatchRequestState.Kind.command.timeout > WatchRequestState.Kind.refresh.timeout)
        let pollStarted = state.begin(.refresh, id: oldPoll)
        #expect(pollStarted)
        let commandStarted = state.begin(.command, id: command)
        #expect(commandStarted)
        #expect(state.complete(oldPoll, result: .received) == nil)
        let overlappingPoll = state.begin(.refresh, id: UUID())
        #expect(!overlappingPoll)
        #expect(state.complete(command, result: .missed(isReachable: true)) == .command)
        let repeatedCommand = state.begin(.command, id: UUID())
        #expect(!repeatedCommand)

        let recovery = UUID()
        let recoveryStarted = state.begin(.refresh, id: recovery)
        #expect(recoveryStarted)
        #expect(state.complete(command, result: .received) == nil)
        #expect(state.complete(recovery, result: .received) == .refresh)
        #expect(state.canSendCommand)
    }

    @Test func incompatibleReplyAndLostReachabilityDisableControls() {
        var state = connectedState()
        let command = UUID()
        let commandStarted = state.begin(.command, id: command)
        #expect(commandStarted)
        let commandUnconfirmed = state.loseReachability()
        #expect(commandUnconfirmed)
        #expect(state.status == .disconnected)
        #expect(!state.canSendCommand)

        let refresh = UUID()
        let refreshStarted = state.begin(.refresh, id: refresh)
        #expect(refreshStarted)
        #expect(state.complete(refresh, result: .incompatible) == .refresh)
        #expect(state.status == .incompatible)
        #expect(!state.canSendCommand)
    }

    @Test func watchReadAlongRequiresSentenceModeAndLimitsItsText() {
        let text = String(repeating: "é", count: 2_001)
        #expect(WatchReadAlong.display(sentenceMode: false, timingState: .sentence(text)) == .sentenceModeRequired)
        #expect(WatchReadAlong.display(sentenceMode: true, timingState: nil) == .preparing)
        #expect(WatchReadAlong.display(sentenceMode: true, timingState: .alignmentRequired) == .alignmentRequired)
        #expect(WatchReadAlong.display(sentenceMode: true, timingState: .sentence(text)) ==
                .sentence(String(text.prefix(2_000)) + "…"))
    }

    private func connectedState() -> WatchRequestState {
        var state = WatchRequestState()
        let first = UUID()
        let started = state.begin(.refresh, id: first)
        #expect(started)
        #expect(state.complete(first, result: .received) == .refresh)
        return state
    }

    @Test func playbackProgressClampsToAValidFraction() {
        let book = WatchBookSummary(id: UUID(), title: "The Selfish Giant", author: "Oscar Wilde")
        #expect(state(for: book, position: -1, duration: 100).progress == 0)
        #expect(state(for: book, position: 101, duration: 100).progress == 1)
        #expect(state(for: book, position: 5, duration: 0).progress == 0)
        #expect(state(for: book, position: .nan, duration: 100).progress == 0)
    }

    private func state(for book: WatchBookSummary, position: TimeInterval, duration: TimeInterval) -> WatchPlayback {
        WatchPlayback(
            book: book, artworkID: UUID(), chapter: "The Garden", position: position,
            duration: duration, isPlaying: true, rate: 1.25, sleepRemaining: 30,
            sleepAtChapterEnd: true, canSleepAtChapterEnd: true, readAlong: .sentence("It was a lovely garden.")
        )
    }
}
