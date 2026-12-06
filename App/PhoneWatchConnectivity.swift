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
        let request = try? PropertyListDecoder().decode(WatchRemoteRequest.self, from: data)
        Task { @MainActor in
            let reply: WatchRemoteReply
            if let request {
                reply = await respond(to: request)
            } else {
                reply = WatchRemoteReply(playback: nil, failure: .invalidCommand)
            }
            handler.call((try? PropertyListEncoder().encode(reply)) ?? Data())
        }
    }

    private func respond(to request: WatchRemoteRequest) async -> WatchRemoteReply {
        var failure: WatchRemoteFailure?
        if let command = request.command {
            switch command {
            case .transport(let bookID, let action):
                failure = transport(action, for: bookID)
            case .startBook(let bookID):
                failure = await startBook(bookID)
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
        guard !audio.isLoadingPhoneBook, audio.loadedBookID == bookID else { return .playbackChanged }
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
            audio.disarmShadowing()
            engine.setRate(rate)
            UserDefaults.standard.set(Double(rate), forKey: AppSettings.playbackRateKey)
        case .sleepMinutes(let minutes):
            guard AudiobookControls.sleepMinutes.contains(minutes) else { return .invalidCommand }
            audio.setSleepTimer(minutes: minutes)
        case .sleepEndOfChapter:
            refreshTimeline(for: audio.loadedPhoneBook)
            guard let end = chapter()?.end, end > engine.currentTime + 1 else { return .chapterUnavailable }
            audio.setSleepTimer(untilAudioTime: end)
        case .cancelSleep:
            audio.cancelSleepTimer()
        }
        audio.savePhonePlaybackProgress()
        return nil
    }

    private func startBook(_ id: UUID) async -> WatchRemoteFailure? {
        guard !audio.isLoadingPhoneBook, !alignment.hasBookFileOperation(for: id) else {
            return .bookUnavailable
        }
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate<Book> { $0.id == id })
        descriptor.fetchLimit = 1
        guard let book = try? context.fetch(descriptor).first, book.resolvedAudiobookURL != nil else {
            return .bookUnavailable
        }
        guard await audio.switchTo(book: book, resume: .smartRewind) else { return .cannotPlay }
        guard audio.loadedBookID == id else { return .playbackChanged }
        do {
            if audio.engine.state != .playing { try audio.engine.play() }
            audio.savePhonePlaybackProgress()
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
        guard !audio.isLoadingPhoneBook else { return nil }
        let book = audio.loadedPhoneBook
        refreshTimeline(for: book)
        refreshCover(from: audio.loadedCoverData)
        guard let book else { return nil }
        let engine = audio.engine
        let currentChapter = chapter()
        let mode = UserDefaults.standard.string(forKey: AppSettings.readAlongModeKey)
            ?? AppSettings.initialReadAlongModeRaw()
        let readAlong: WatchReadAlong
        if mode == ReadAlongMode.sentence.rawValue {
            let state = timeline?.readAlong(at: engine.audibleTime) ?? .preparing
            if case .sentence(let text) = state, text.count > 2_000 {
                readAlong = .sentence(String(text.prefix(2_000)) + "…")
            } else {
                readAlong = state
            }
        } else {
            readAlong = .sentenceModeRequired
        }
        let sleepAtChapterEnd = if case .audioTime = audio.sleepTarget { true } else { false }
        return WatchPlayback(
            book: summary(book), artworkID: artworkID, chapter: currentChapter?.title,
            position: engine.currentTime, duration: engine.duration, isPlaying: engine.state == .playing,
            rate: engine.rate, sleepRemaining: audio.sleepRemainingSeconds, sleepAtChapterEnd: sleepAtChapterEnd,
            canSleepAtChapterEnd: (currentChapter?.end ?? 0) > engine.currentTime + 1, readAlong: readAlong
        )
    }

    private func chapter() -> PhoneWatchTimeline.Chapter? {
        timeline?.chapter(at: audio.engine.audibleTime, duration: audio.engine.duration)
    }

    private func refreshTimeline(for book: Book?) {
        let source: PhoneWatchTimeline.Source?
        if let book, let audioURL = book.resolvedAudiobookURL {
            let map = book.resolvedAlignmentMapURL
            let modified = try? map?.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            source = .init(audioLoadID: audio.phoneAudioLoadID, audioURL: audioURL, ebookURL: book.resolvedEbookURL,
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
