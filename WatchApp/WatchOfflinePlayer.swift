import AVFoundation
import MediaPlayer
import Observation
import UIKit

#if os(iOS)
// The iOS test bundle also builds this player to exercise checkpointed stops.
import InkAndEchoCore
#endif

@available(iOS 27, *)
@MainActor
@Observable
final class WatchOfflinePlayer {
    private struct ListeningSession {
        let id = UUID()
        let startedAt = Date.now
    }

    private let player = AVPlayer()
    private(set) var download: WatchInstalledDownload?
    private(set) var position: TimeInterval = 0
    private(set) var wantsPlayback = false
    private(set) var isPlaying = false {
        didSet {
            if isPlaying != oldValue { sleepCountdown.playbackChanged(isPlaying: isPlaying) }
        }
    }
    private(set) var choosingAudioOutput = false
    var errorMessage: String?
    var sentenceMode: Bool?

    private var rate: Float
    private let sleepCountdown = SleepCountdown()
    private var chapterSleepEnd: TimeInterval?
    private var sleepRevision = UUID()
    private var session: ListeningSession?
    private var lastListenedAt: Date?
    private var savedPosition: TimeInterval = 0
    private var lastCheckpoint = ContinuousClock.now
    private var seekID: UUID?
    private var resumeAfterInterruption = false
    private var audioSessionActive = false
    private var audioSessionNeedsConfiguration = true

    @ObservationIgnored private var activation: Task<Void, Never>?
    @ObservationIgnored private var sleepTimer: Timer?
    @ObservationIgnored private var chapterBoundary: Any?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var itemStatus: NSKeyValueObservation?
    @ObservationIgnored private var playerStatus: NSKeyValueObservation?
    @ObservationIgnored private var notifications: [NSObjectProtocol] = []
    @ObservationIgnored private var commandTargets: [(MPRemoteCommand, Any)] = []
    @ObservationIgnored private var nowPlayingArtwork: MPMediaItemArtwork?

    @ObservationIgnored var savePosition: ((WatchAudioIdentity, UUID, Date, Date, TimeInterval) -> Bool)?

    init() {
        let savedRate = UserDefaults.standard.float(forKey: "inkandecho.watch.rate")
        rate = AudiobookControls.rates.contains(savedRate) ? savedRate : 1
        player.automaticallyWaitsToMinimizeStalling = false
        if #available(watchOS 11, *) { player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible }
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main
        ) { @Sendable [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        playerStatus = player.observe(\.timeControlStatus, options: [.new]) { @Sendable [weak self] _, _ in
            Task { @MainActor [weak self] in self?.updatePlaybackStatus() }
        }
        configureRemoteCommands()
        observeAudioSession()
    }

    deinit {
        MainActor.assumeIsolated { sleepTimer?.invalidate() }
    }

    var playback: WatchPlayback? {
        guard let manifest = download?.manifest else { return nil }
        let readAlong: WatchReadAlong
        if manifest.sentenceCues.isEmpty {
            readAlong = .alignmentRequired
        } else if let sentence = manifest.sentence(at: position) {
            readAlong = .sentence(sentence.text)
        } else {
            readAlong = .waitingForNarration
        }
        return WatchPlayback(
            book: manifest.book, artworkID: manifest.transferID, chapter: manifest.chapter(at: position)?.title,
            position: position, duration: manifest.duration, isPlaying: isPlaying, rate: rate,
            sleepRemaining: sleepRemaining, sleepAtChapterEnd: sleepAtChapterEnd,
            canSleepAtChapterEnd: !manifest.chapters.isEmpty && position < manifest.duration,
            readAlong: WatchReadAlong.display(sentenceMode: sentenceMode ?? manifest.sentenceMode, timingState: readAlong)
        )
    }

    func load(_ download: WatchInstalledDownload, at seconds: TimeInterval, play: Bool) {
        if self.download?.manifest.transferID != download.manifest.transferID {
            stop()
            self.download = download
            let data = download.manifest.artwork
            nowPlayingArtwork = data.flatMap(Self.makeArtwork)
            configureItem(url: download.audioURL)
            seek(to: seconds, userInitiated: false)
            setRemoteCommandsEnabled(true)
        }
        if play { start() }
    }

    @discardableResult
    func stop(requiringCheckpoint: Bool = false) -> Bool {
        let saved = pause()
        guard saved || !requiringCheckpoint else { return false }
        cancelSleep()
        seekID = nil
        itemStatus = nil
        player.replaceCurrentItem(with: nil)
        download = nil
        nowPlayingArtwork = nil
        setRemoteCommandsEnabled(false)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        return true
    }

    func perform(_ action: WatchTransport) {
        guard download != nil else { return }
        switch action {
        case .play: start()
        case .pause: pause()
        case .skipBack: skip(by: -Double(AudiobookControls.skipSeconds))
        case .skipForward: skip(by: Double(AudiobookControls.skipSeconds))
        case .rate(let newRate):
            guard AudiobookControls.rates.contains(newRate) else { return }
            rate = newRate
            UserDefaults.standard.set(rate, forKey: "inkandecho.watch.rate")
            if player.rate != 0 { player.rate = rate }
            updateNowPlaying()
        case .sleepMinutes(let minutes):
            guard AudiobookControls.sleepMinutes.contains(minutes) else { return }
            startTimedSleep(minutes: minutes)
        case .sleepEndOfChapter:
            guard let manifest = download?.manifest, !manifest.chapters.isEmpty, position < manifest.duration else { return }
            setChapterSleep(end: manifest.nextChapter(after: position)?.start ?? manifest.duration)
        case .cancelSleep: cancelSleep()
        }
    }

    func seekToChapter(_ chapter: WatchDownloadChapter) {
        seek(to: chapter.start, userInitiated: true)
    }

    func apply(_ peer: WatchListeningPosition) {
        guard download?.manifest.audio == peer.audio else { return }
        pause(record: false)
        session = nil
        seek(to: peer.seconds, userInitiated: false)
    }

    @discardableResult
    func checkpoint() -> Bool {
        samplePosition()
        guard let audio = download?.manifest.audio, let session, let lastListenedAt,
              position != savedPosition else { return true }
        guard savePosition?(audio, session.id, session.startedAt, lastListenedAt, position) == true else { return false }
        savedPosition = position
        lastCheckpoint = .now
        return true
    }

    private func configureItem(url: URL) {
        itemStatus = nil
        let item = AVPlayerItem(url: url)
        item.audioTimePitchAlgorithm = .timeDomain
        player.replaceCurrentItem(with: item)
        let id = ObjectIdentifier(item)
        itemStatus = item.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem.map(ObjectIdentifier.init) == id else { return }
                self.pause()
                self.errorMessage = "This download couldn’t play. Try again or send the audiobook from iPhone again."
            }
        }
    }

    private func start() {
        guard let download, !wantsPlayback else { return }
        errorMessage = nil
        resumeAfterInterruption = false
        wantsPlayback = true
        if player.currentItem?.status == .failed {
            configureItem(url: download.audioURL)
            seek(to: position, userInitiated: false)
        }
        session = ListeningSession()
        lastListenedAt = nil
        if position >= download.manifest.duration - 0.05 { seek(to: 0, userInitiated: false) }
        if audioSessionActive {
            playAfterSeek()
            return
        }
        guard activation == nil else { return }
        choosingAudioOutput = true
        activation = Task { [weak self] in await self?.activateAudio() }
    }

    private func activateAudio() async {
        let audio = AVAudioSession.sharedInstance()
        let activated: Bool
        do {
            if audioSessionNeedsConfiguration {
                try audio.setCategory(.playback, mode: .default, policy: .longFormAudio)
                audioSessionNeedsConfiguration = false
            }
            activated = try await audio.activate(options: [])
        } catch {
            activated = false
        }
        activation = nil
        choosingAudioOutput = false
        audioSessionActive = activated
        guard wantsPlayback else {
            deactivateAudio()
            return
        }
        guard activated else {
            wantsPlayback = false
            errorMessage = "Choose Bluetooth headphones or a Bluetooth speaker, then tap Play to try again."
            updateNowPlaying()
            return
        }
        playAfterSeek()
    }

    private func playAfterSeek() {
        if wantsPlayback && audioSessionActive && seekID == nil { player.playImmediately(atRate: rate) }
        updatePlaybackStatus()
    }

    @discardableResult
    private func pause(record: Bool = true) -> Bool {
        if record { samplePosition() }
        player.pause()
        let saved = !record || checkpoint()
        wantsPlayback = false
        resumeAfterInterruption = false
        deactivateAudio()
        updatePlaybackStatus()
        return saved
    }

    private func deactivateAudio() {
        guard audioSessionActive else { return }
        audioSessionActive = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func skip(by offset: TimeInterval) {
        let current = seekID == nil ? player.currentTime().seconds : position
        seek(to: (current.isFinite ? current : position) + offset, userInitiated: true)
    }

    private func seek(to seconds: TimeInterval, userInitiated: Bool) {
        guard let duration = download?.manifest.duration, seconds.isFinite else { return }
        let target = max(0, min(seconds, duration))
        let id = UUID()
        seekID = id
        position = target
        if userInitiated {
            if !wantsPlayback || session == nil { session = ListeningSession() }
            lastListenedAt = .now
            checkpoint()
            if let chapterSleepEnd, target >= chapterSleepEnd { finishSleep() }
        } else {
            savedPosition = target
            lastListenedAt = nil
        }
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) {
            @Sendable [weak self] finished in
            Task { @MainActor [weak self] in
                guard let self, self.seekID == id else { return }
                self.seekID = nil
                if finished { self.playAfterSeek() }
            }
        }
        updateNowPlaying()
    }

    private func samplePosition() {
        guard seekID == nil, let duration = download?.manifest.duration else { return }
        let current = player.currentTime().seconds
        guard current.isFinite else { return }
        let next = min(duration, max(0, current))
        if wantsPlayback, next > position, (isPlaying || player.rate > 0) {
            lastListenedAt = .now
        }
        if position != next { position = next }
    }

    private func tick() {
        samplePosition()
        if let chapterSleepEnd, position >= chapterSleepEnd { finishSleep() }
        if ContinuousClock.now - lastCheckpoint >= .seconds(5) { checkpoint() }
        if wantsPlayback, let duration = download?.manifest.duration, position >= duration {
            pause()
        }
    }

    private func updatePlaybackStatus() {
        isPlaying = wantsPlayback && player.timeControlStatus == .playing
        updateNowPlaying()
    }

    private var sleepAtChapterEnd: Bool { chapterSleepEnd != nil }

    private var sleepRemaining: TimeInterval? {
        if let chapterSleepEnd { return chapterSleepEnd - position }
        return sleepCountdown.remainingSeconds
    }

    private func startTimedSleep(minutes: Int) {
        cancelSleep()
        sleepCountdown.arm(seconds: TimeInterval(minutes) * 60, isPlaying: isPlaying)
        let timer = Timer(timeInterval: 1, repeats: true) { @Sendable [weak self] _ in
            Task { @MainActor [weak self] in self?.tickTimedSleep() }
        }
        sleepTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tickTimedSleep() {
        if sleepCountdown.tick(position: position, rate: rate) {
            finishSleep()
        } else if sleepCountdown.target == nil {
            sleepTimer?.invalidate()
            sleepTimer = nil
        }
    }

    func expirePausedSleepTimer() {
        if sleepCountdown.cancelIfPausedTooLong() { cancelSleep() }
    }

    private func setChapterSleep(end: TimeInterval) {
        cancelSleep()
        chapterSleepEnd = end
        let revision = sleepRevision
        let time = CMTime(seconds: end, preferredTimescale: 600)
        chapterBoundary = player.addBoundaryTimeObserver(forTimes: [NSValue(time: time)], queue: .main) {
            @Sendable [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.sleepRevision == revision else { return }
                self.finishSleep()
            }
        }
    }

    private func cancelSleep() {
        sleepRevision = UUID()
        chapterSleepEnd = nil
        sleepCountdown.cancel()
        sleepTimer?.invalidate()
        sleepTimer = nil
        if let chapterBoundary { player.removeTimeObserver(chapterBoundary) }
        chapterBoundary = nil
    }

    private func finishSleep() {
        cancelSleep()
        pause()
    }

    private func observeAudioSession() {
        let center = NotificationCenter.default
        notifications.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) {
            @Sendable [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            let options = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                self?.interrupt(type, shouldResume: AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume))
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) {
            @Sendable [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                  reason == .oldDeviceUnavailable || reason == .noSuitableRouteForCategory else { return }
            MainActor.assumeIsolated {
                guard let self, self.audioSessionActive, self.wantsPlayback else { return }
                self.pause()
                self.errorMessage = "Audio output disconnected. Tap Play to choose an output and resume."
            }
        })
        notifications.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) {
            @Sendable [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let download = self.download else { return }
                self.audioSessionActive = false
                self.audioSessionNeedsConfiguration = true
                self.pause()
                self.configureItem(url: download.audioURL)
                self.seek(to: self.position, userInitiated: false)
            }
        })
        notifications.append(center.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: nil, queue: .main) {
            @Sendable [weak self] notification in
            let item = (notification.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let duration = self.download?.manifest.duration,
                      self.player.currentItem.map(ObjectIdentifier.init) == item else { return }
                self.position = duration
                self.lastListenedAt = .now
                self.finishSleep()
            }
        })
    }

    private func interrupt(_ type: AVAudioSession.InterruptionType, shouldResume: Bool) {
        switch type {
        case .began:
            let wasPlaying = wantsPlayback
            audioSessionActive = false
            pause()
            resumeAfterInterruption = wasPlaying
        case .ended:
            let resume = resumeAfterInterruption
            resumeAfterInterruption = false
            if shouldResume && resume { start() }
        @unknown default: break
        }
    }

    private func updateNowPlaying() {
        guard let manifest = download?.manifest else { return }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: manifest.book.title,
            MPMediaItemPropertyArtist: manifest.book.author,
            MPMediaItemPropertyPlaybackDuration: manifest.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? rate : 0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyExternalContentIdentifier: manifest.book.id.uuidString
        ]
        if let nowPlayingArtwork { info[MPMediaItemPropertyArtwork] = nowPlayingArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    nonisolated private static func makeArtwork(_ data: Data) -> MPMediaItemArtwork? {
        guard let image = UIImage(data: data) else { return nil }
        return MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in UIImage(data: data) ?? UIImage() }
    }

    private func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, action: @escaping @MainActor @Sendable (WatchOfflinePlayer) -> Void) {
            let target = command.addTarget { @Sendable [weak self] _ in
                Task { @MainActor [weak self] in
                    if let self, self.download != nil { action(self) }
                }
                return .success
            }
            commandTargets.append((command, target))
        }
        add(center.playCommand) { $0.start() }
        add(center.pauseCommand) { $0.pause() }
        add(center.togglePlayPauseCommand) { if $0.wantsPlayback { $0.pause() } else { $0.start() } }
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: AudiobookControls.skipSeconds)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: AudiobookControls.skipSeconds)]
        add(center.skipBackwardCommand) { $0.perform(.skipBack) }
        add(center.skipForwardCommand) { $0.perform(.skipForward) }
        add(center.previousTrackCommand) { player in
            let current = player.position
            if let chapter = player.download?.manifest.chapter(at: max(0, current - 3)) {
                player.seekToChapter(chapter)
            } else {
                player.perform(.skipBack)
            }
        }
        add(center.nextTrackCommand) { player in
            if let chapter = player.download?.manifest.nextChapter(after: player.position) {
                player.seekToChapter(chapter)
            } else {
                player.perform(.skipForward)
            }
        }
        let rateCommand = center.changePlaybackRateCommand
        rateCommand.supportedPlaybackRates = AudiobookControls.rates.map { NSNumber(value: $0) }
        commandTargets.append((rateCommand, rateCommand.addTarget { @Sendable [weak self] event in
            guard let rate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate else { return .commandFailed }
            Task { @MainActor [weak self] in self?.perform(.rate(rate)) }
            return .success
        }))
        let positionCommand = center.changePlaybackPositionCommand
        commandTargets.append((positionCommand, positionCommand.addTarget { @Sendable [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            Task { @MainActor [weak self] in self?.seek(to: position, userInitiated: true) }
            return .success
        }))
        setRemoteCommandsEnabled(false)
    }

    private func setRemoteCommandsEnabled(_ enabled: Bool) {
        for (command, _) in commandTargets { command.isEnabled = enabled }
    }
}
