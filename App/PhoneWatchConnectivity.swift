#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import InkAndEchoCore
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
    private var timelineSource: PhoneWatchTimeline.Source?
    private var timeline: PhoneWatchTimeline?
    private var timelineTask: Task<Void, Never>?
    private var coverSource: Data?
    private var artworkID: UUID?
    private var artwork: Data?

    init(audio: AudioCoordinator, alignment: AlignmentCoordinator, context: ModelContext) {
        self.audio = audio
        self.alignment = alignment
        self.context = context
        super.init()
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?
    ) {}

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func session(
        _ session: WCSession, didReceiveMessageData data: Data, replyHandler: @escaping (Data) -> Void
    ) {
        let handler = PhoneWatchReplyHandler(call: replyHandler)
        let request = Result { try WatchRemoteProtocol.decode(WatchRemoteRequest.self, from: data) }
        Task { @MainActor in
            let reply: WatchRemoteReply
            switch request {
            case .success(let request):
                reply = respond(to: request)
            case .failure(let error):
                let failure: WatchRemoteFailure = error is WatchRemoteProtocol.ProtocolError
                    ? .incompatibleVersion : .invalidCommand
                reply = WatchRemoteReply(playback: nil, failure: failure)
            }
            handler.call((try? WatchRemoteProtocol.encode(reply)) ?? Data())
        }
    }

    private func respond(to request: WatchRemoteRequest) -> WatchRemoteReply {
        var failure: WatchRemoteFailure?
        if let command = request.command {
            switch command {
            case .transport(let bookID, let action):
                failure = transport(action, for: bookID)
            case .startBook(let bookID):
                failure = startBook(bookID)
            }
        }
        let playback = playbackState()
        let library = request.includeLibrary ? try? recentLibrary() : nil
        if request.includeLibrary && library == nil && failure == nil {
            failure = .libraryUnavailable
        }
        let cover = playback.flatMap { $0.artworkID != request.knownArtworkID ? artwork : nil }
        return WatchRemoteReply(playback: playback, artwork: cover, library: library, failure: failure)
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
        WatchBookSummary(id: book.id, title: String(book.title.prefix(160)), author: String(book.author.prefix(100)))
    }

    private func playbackState() -> WatchPlayback? {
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
