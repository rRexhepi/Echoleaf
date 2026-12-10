import Foundation
import OSLog
import SwiftData
import InkAndEchoCore

/// When the sleep timer pauses playback.
enum SleepTarget: Equatable {
    /// Fixed wall-clock deadline (the 15/30/45/60-minute presets). Keeps
    /// counting while paused, like every audiobook player's sleep timer.
    case wallClock(Date)
    /// Playhead position in audio seconds ("End of chapter"). Compared
    /// against `engine.currentTime`, so it's rate-change-proof for free and
    /// waits out a manual pause.
    case audioTime(TimeInterval)
}

/// One armed sentence for shadowing: the reader's tick pauses playback when
/// the narrated word crosses `end`. Word indices are chapter-global (the
/// reader's dense-word space).
struct ShadowedSentence: Equatable {
    let segmentID: String
    let start: Int
    let end: Int
}

/// App-level owner of the single shared `AudioEngine`. Lives for the whole
/// session (held by `InkAndEchoApp`, injected via environment) so audio keeps
/// playing when a `ReaderView` is popped — the foundation for lock-screen
/// controls and "listen while you browse the library".
///
/// Tracks WHICH book the engine is currently loaded with (`loadedBookID`),
/// separate from whatever book a reader is displaying. Read-along, progress
/// saving, and the audio bar all gate on whether the displayed book IS the
/// loaded one, so a reader showing book B never drives its highlight or
/// clobbers its saved position from book A's playback timeline.
@MainActor
@Observable
final class AudioCoordinator {
    /// The one engine. Audio bars and the reader talk to it directly for
    /// transport; the coordinator owns load/switch and book identity.
    let engine = AudioEngine()
    static let playbackRates = AudiobookControls.rates
    static let sleepMinutes = AudiobookControls.sleepMinutes

    private(set) var loadedBookID: UUID?
    private(set) var loadedTitle: String = ""
    private(set) var loadedAuthor: String = ""
    private(set) var loadedCoverData: Data?
    @ObservationIgnored private var progressContext: ModelContext?
    @ObservationIgnored private let playbackDefaults: UserDefaults
    @ObservationIgnored private var launchPlayingBookID: UUID?
    private static let playingBookKey = "inkandecho.playingBookID"
    private static let logger = Logger(subsystem: "com.rexhep.InkAndEcho", category: "Playback")

    #if os(iOS) && !targetEnvironment(macCatalyst)
    var isCarPlayConnected = false
    private(set) var isCarPlayPlayback = false
    private(set) var pendingCarPlayBookID: UUID?
    private(set) var audioFileRevision = 0
    private(set) var loadedWatchAudioSource: PhoneWatchAudioSource?
    @ObservationIgnored var watchPlaybackCheckpoint: ((UUID, PhoneWatchAudioSource, TimeInterval, Date, Bool) -> Void)?
    #endif

    init(playbackDefaults: UserDefaults = .standard) {
        self.playbackDefaults = playbackDefaults
        launchPlayingBookID = playbackDefaults.string(forKey: Self.playingBookKey).flatMap(UUID.init(uuidString:))
        playbackDefaults.removeObject(forKey: Self.playingBookKey)
        engine.onPlaybackProgress = { [weak self] in self?.savePlaybackProgress() }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        engine.configurePlaybackRateCommand(supportedRates: Self.playbackRates) { [weak self] rate in
            self?.setPlaybackRate(rate)
        }
        #endif
    }

    /// Why the most recent load failed, keyed to the book it failed for.
    /// A failed `switchTo`/`present` used to be silent — the bar just showed
    /// a disabled play button with no explanation and no way to retry.
    private(set) var loadFailureMessage: String?
    private var loadFailureBookID: UUID?

    /// The failure message if the last load failure was for `book`.
    func loadError(for book: Book) -> String? {
        loadFailureBookID == book.id ? loadFailureMessage : nil
    }

    /// True once any book's audio is loaded — drives the library mini-player.
    var hasAudio: Bool { loadedBookID != nil }

    func setPlaybackRate(_ rate: Float) {
        engine.setRate(rate)
        UserDefaults.standard.set(Double(engine.rate), forKey: AppSettings.playbackRateKey)
        disarmShadowing()
    }

    func preservesCurrentBook(backgroundMode: Bool) -> Bool {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if isCarPlayConnected || (isCarPlayPlayback && engine.state == .playing) { return true }
        #endif
        return backgroundMode
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    func playFromCarPlay(book: Book, chapterStart: TimeInterval? = nil) throws -> Bool {
        guard switchTo(book: book, resume: chapterStart == nil, smartRewind: true) else { return false }
        disarmShadowing()
        if let chapterStart { engine.seek(to: chapterStart) }
        if engine.state != .playing { try engine.play() }
        if !isCarPlayPlayback { pendingCarPlayBookID = book.id }
        isCarPlayPlayback = true
        return true
    }

    func finishCarPlayHandoff() {
        pendingCarPlayBookID = nil
    }
    #endif

    // MARK: - Sleep timer

    /// Armed sleep timer, if any. Lives here (not the engine) so it survives
    /// reader pops and works from the lock screen; lives here (not the view)
    /// so a 1 Hz tick exists at all while the bar is off screen.
    private(set) var sleepTarget: SleepTarget?
    /// Wall-clock seconds until the target fires, refreshed at 1 Hz for the
    /// audio bar's pill label.
    private(set) var sleepRemainingSeconds: TimeInterval?
    private var sleepTimer: Timer?

    deinit {
        // App-lifetime object, so this is belt-and-braces — but if ownership
        // ever changes, a repeating timer must not outlive its target. Same
        // isolation argument as `AudioEngine.deinit`.
        MainActor.assumeIsolated {
            sleepTimer?.invalidate()
        }
    }

    func setSleepTimer(minutes: Int) {
        armSleep(.wallClock(Date.now.addingTimeInterval(TimeInterval(minutes) * 60)))
    }

    /// End of chapter: pause when the playhead reaches `time` (audio seconds).
    func setSleepTimer(untilAudioTime time: TimeInterval) {
        armSleep(.audioTime(time))
    }

    func cancelSleepTimer() {
        sleepTimer?.invalidate()
        sleepTimer = nil
        sleepTarget = nil
        sleepRemainingSeconds = nil
    }

    private func armSleep(_ target: SleepTarget) {
        cancelSleepTimer()
        sleepTarget = target
        sleepRemainingSeconds = remaining(of: target)
        // Same pattern as the engine's display timer: `Timer` closures run
        // nonisolated, so hop to the main actor explicitly. `.common` mode
        // keeps the countdown label live during scrolls and curl drags.
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tickSleep() }
        }
        sleepTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tickSleep() {
        guard let target = sleepTarget else { return }
        let left = remaining(of: target)
        guard left > 0 else {
            cancelSleepTimer()
            // Fade rather than cut mid-word; a no-op if already paused
            // (wall-clock deadline reached while the user had paused).
            engine.pause(fadeOver: 3)
            return
        }
        sleepRemainingSeconds = left
    }

    /// Wall-clock seconds until `target` fires. Audio-time targets convert
    /// remaining audio seconds at the current rate.
    private func remaining(of target: SleepTarget) -> TimeInterval {
        switch target {
        case .wallClock(let date):
            return date.timeIntervalSinceNow
        case .audioTime(let time):
            return (time - engine.currentTime) / Double(max(engine.rate, 0.01))
        }
    }

    // MARK: - Shadowing

    /// Shadowing (listen, pause, repeat aloud): when on, the reader's
    /// read-along tick pauses playback at the end of each narrated sentence;
    /// pressing play resumes into the next sentence and re-arms. Lives here
    /// so the audio bar's toggle, the rate menu's disarm, and the reader's
    /// tick share one flag with no extra plumbing. iOS only — it needs the
    /// dense word times WhisperKit produces.
    var shadowingEnabled = false {
        didSet { if !shadowingEnabled { shadowingArmed = nil } }
    }
    /// The sentence the tick is watching; cleared by each shadow pause (and
    /// by the sentence steppers) so the next play re-arms on whatever
    /// sentence the playhead lands in.
    var shadowingArmed: ShadowedSentence?

    /// Rate changes, manual seeks, and chapter picks all switch the mode
    /// off — shadowing that keeps pausing after the user moved elsewhere
    /// reads as broken playback.
    func disarmShadowing() {
        shadowingEnabled = false
    }

    /// Present a book's audio when its reader appears.
    ///
    /// - Same book already loaded: no-op, returns true (re-opening keeps the
    ///   playback position instead of reloading from 0).
    /// - Different book, has an audiobook: load it in *switch* mode (replacing
    ///   whatever played). In *background* mode, only load if nothing is
    ///   playing — an already-playing book keeps going and this reader shows a
    ///   "play this audiobook" affordance instead.
    /// - Text-only book: never disturbs current audio.
    ///
    /// Returns whether the engine now reflects `book`.
    @discardableResult
    func present(book: Book, backgroundMode: Bool) -> Bool {
        guard book.modelContext != nil, !book.isDeleted else { return false }
        if loadedBookID == book.id { return true }
        if preservesCurrentBook(backgroundMode: backgroundMode) && hasAudio { return false }
        return load(book: book, resume: true, smartRewind: true)
    }

    /// Explicit user switch: pressed play on a book whose audio isn't the one
    /// currently loaded (background mode). Replaces the current audio.
    @discardableResult
    func switchTo(book: Book, resume: Bool = true, smartRewind: Bool = false) -> Bool {
        guard book.modelContext != nil, !book.isDeleted else { return false }
        if loadedBookID == book.id { return true }
        return load(book: book, resume: resume, smartRewind: smartRewind)
    }

    /// Whether `book` is the one the engine is currently loaded with — the
    /// gate for read-along, audio-position saving, and live transport UI.
    func isLoaded(_ book: Book) -> Bool { loadedBookID == book.id }

    var hasLaunchPlaybackCandidate: Bool { launchPlayingBookID != nil }

    func resumePlaybackForShortcut(for book: Book) {
        guard launchPlayingBookID == book.id else { return }
        discardLaunchPlayback()
        // A live transport owns its state. If initial reader restoration ran
        // first, only its freshly prepared, untouched playhead can be adjusted.
        if isLoaded(book) {
            guard engine.state == .ready else { return }
            if let saved = book.progress?.savedAudioSeconds, saved > engine.currentTime {
                guard saved < engine.duration - 0.05 else { return }
                let context = progressContext
                progressContext = nil
                engine.seek(to: saved)
                progressContext = context
            }
        } else {
            guard loadedBookID == nil, switchTo(book: book) else { return }
        }
        // Playing at EOF would restart the audiobook from the beginning.
        guard engine.currentTime < engine.duration - 0.05 else { return }
        try? engine.play()
    }

    /// Once the first active-scene restore has run, the live transport owns
    /// playback even if the only action since launch was to load a book.
    func discardLaunchPlayback() { launchPlayingBookID = nil }

    /// Drop the current audio (e.g. the playing book was deleted, or its
    /// audiobook was replaced and must be reloaded fresh).
    func unload(ifBookID id: UUID? = nil) {
        if let id, id != loadedBookID { return }
        cancelSleepTimer()
        disarmShadowing()
        progressContext = nil
        recordPlayingBook(nil)
        engine.stop()
        loadedBookID = nil
        loadedTitle = ""
        loadedAuthor = ""
        loadedCoverData = nil
        #if os(iOS) && !targetEnvironment(macCatalyst)
        isCarPlayPlayback = false
        pendingCarPlayBookID = nil
        loadedWatchAudioSource = nil
        audioFileRevision += 1
        #endif
    }

    private func load(book: Book, resume: Bool, smartRewind: Bool) -> Bool {
        guard let url = book.resolvedAudiobookURL else {
            if book.audiobookFileURL != nil {
                loadFailureMessage = "The audiobook file is missing. Attach it again."
                loadFailureBookID = book.id
            }
            return false
        }
        checkpointPlayingProgress()
        let previousContext = progressContext
        // Load, restore, and publish the new audiobook in one main-actor
        // turn. Its restore seek must not write either book's saved position.
        progressContext = nil
        do {
            try engine.load(url: url)
            // Only a successful load replaces the previous audiobook and its timer.
            if launchPlayingBookID != book.id { recordPlayingBook(nil) }
            cancelSleepTimer()
            disarmShadowing()
            #if os(iOS) && !targetEnvironment(macCatalyst)
            isCarPlayPlayback = false
            pendingCarPlayBookID = nil
            #endif
            loadFailureMessage = nil
            loadFailureBookID = nil
            // Re-apply the persisted playback rate: a fresh engine (app
            // relaunch) is at 1×. `setRate` clamps and no-ops on same-rate.
            let storedRate = UserDefaults.standard.double(forKey: AppSettings.playbackRateKey)
            if storedRate > 0 {
                engine.setRate(Float(storedRate))
            }
            let progress = book.consolidatedProgress()
            if let progress {
                let position = AudioEngine.resumePosition(
                    saved: progress.currentAudioSeconds, lastReadAt: progress.lastReadAt,
                    resume: resume, smartRewind: smartRewind && progress.audioPositionIsImported != true
                )
                if position > 0 { engine.seek(to: position) }
            }
            progressContext = book.modelContext
            loadedBookID = book.id
            loadedTitle = book.title
            loadedAuthor = book.author
            loadedCoverData = book.coverImageData
            engine.setNowPlayingMetadata(
                title: book.title,
                artist: book.author,
                artworkData: book.coverImageData
            )
            #if os(iOS) && !targetEnvironment(macCatalyst)
            loadedWatchAudioSource = PhoneWatchAudioSource(url)
            audioFileRevision += 1
            #endif
            return true
        } catch {
            // Leave whatever was previously loaded untouched on failure (the
            // engine's open-before-touch guarantees its half) — but record
            // why, so the audio bar can say so and offer Retry.
            progressContext = previousContext
            loadFailureMessage = error.localizedDescription
            loadFailureBookID = book.id
            return false
        }
    }

    private func savePlaybackProgress() {
        guard let id = loadedBookID, let context = progressContext,
              let book = context.book(withID: id) else { return }
        recordPlayingBook(engine.state == .playing ? id : nil)
        let progress: ReadingProgress
        if let existing = book.progress ?? book.consolidatedProgress() {
            progress = existing
        } else {
            progress = ReadingProgress(book: book)
            context.insert(progress)
            // SwiftData's inverse can lag behind insertion.
            book.progress = progress
        }
        let position = engine.currentTime
        let listenedAt = Date.now
        if progress.savedAudioSeconds != position {
            progress.currentAudioSeconds = position
            progress.audioPositionRecorded = true
            progress.audioPositionIsImported = false
            progress.positionUpdatedAt = listenedAt
            progress.lastReadAt = listenedAt
            do {
                try context.save()
            } catch {
                Self.logger.error("Could not save audiobook progress: \(error.localizedDescription)")
            }
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let loadedWatchAudioSource {
            watchPlaybackCheckpoint?(id, loadedWatchAudioSource, position, listenedAt, engine.state == .playing)
        }
        #endif
    }

    func checkpointPlayingProgress() {
        if engine.state == .playing { savePlaybackProgress() }
    }

    private func recordPlayingBook(_ id: UUID?) {
        discardLaunchPlayback()
        let value = id?.uuidString
        if playbackDefaults.string(forKey: Self.playingBookKey) != value {
            playbackDefaults.set(value, forKey: Self.playingBookKey)
        }
    }

    /// Move the loaded engine with the database, without treating the restore
    /// as a new transport action (or publishing it to Watch as local playback).
    func applyBackupPlayhead(_ seconds: TimeInterval?, for book: Book) {
        guard isLoaded(book) else { return }
        recordPlayingBook(nil)
        let context = progressContext
        progressContext = nil
        defer { progressContext = context }
        cancelSleepTimer()
        disarmShadowing()
        if engine.state == .playing { engine.pause() }
        if let seconds { engine.seek(to: seconds) }
    }

    #if os(iOS) && !targetEnvironment(macCatalyst)
    func settleWatchCheckpoint(bookID: UUID, source: PhoneWatchAudioSource, after position: TimeInterval) {
        guard loadedBookID == bookID, loadedWatchAudioSource == source, engine.state == .playing,
              engine.currentTime > position + 0.025 else { return }
        // A transport packet can arrive between the engine's periodic
        // callbacks. Record only actual advancement of the local audiobook.
        engine.onPlaybackProgress?()
    }

    func applyWatchPlayhead(_ seconds: TimeInterval, bookID: UUID, source: PhoneWatchAudioSource) {
        guard loadedBookID == bookID, loadedWatchAudioSource == source, source.isCurrent() else { return }
        recordPlayingBook(nil)
        // Engine.seek calls the same persistence hook as a user transport
        // event. Suppress it during a received seek so it cannot echo a
        // remote checkpoint as fresh listening.
        let context = progressContext
        progressContext = nil
        defer { progressContext = context }
        disarmShadowing()
        if engine.state == .playing { engine.pause() }
        if abs(engine.currentTime - seconds) > 0.001 { engine.seek(to: seconds) }
    }
    #endif
}

extension ModelContext {
    @MainActor
    func book(withID id: UUID) -> Book? {
        var descriptor = FetchDescriptor<Book>(predicate: #Predicate<Book> { $0.id == id })
        descriptor.fetchLimit = 1
        guard let book = try? fetch(descriptor).first, book.modelContext != nil, !book.isDeleted else { return nil }
        return book
    }
}

extension Book {
    /// Old builds could insert multiple progress rows before SwiftData updated
    /// the inverse. Resume from the newest row on either screen.
    @MainActor
    func consolidatedProgress() -> ReadingProgress? {
        guard let context = modelContext, let rows = try? savedProgressRows(),
              let latest = rows.first else { return progress }
        for extra in rows.dropFirst() { context.delete(extra) }
        if progress != latest { progress = latest }
        return latest
    }
}
