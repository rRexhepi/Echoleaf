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
            let data = try PropertyListEncoder().encode(request)
            let decoded = try PropertyListDecoder().decode(WatchRemoteRequest.self, from: data)
            #expect(decoded == request)
        }
    }

    @Test func playbackReplyRoundTripsWithArtworkAndLibrary() throws {
        let book = WatchBookSummary(id: UUID(), title: "The Selfish Giant", author: "Oscar Wilde")
        let playback = state(for: book, position: 40, duration: 100)
        let reply = WatchRemoteReply(playback: playback, artwork: Data([1, 2, 3]), library: [book])
        let data = try PropertyListEncoder().encode(reply)
        #expect(try PropertyListDecoder().decode(WatchRemoteReply.self, from: data) == reply)
        #expect(playback.progress == 0.4)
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
