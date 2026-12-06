#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import InkAndEchoCore
import Observation
import OSLog
import SwiftData

/// Owns the iPhone playhead position, including playback from the library,
/// lock screen, or watch. The reader owns the separate text position.
@MainActor
final class PhonePlaybackProgress {
    private weak var audio: AudioCoordinator?
    private let context: ModelContext
    private let logger = Logger(subsystem: "com.rexhep.InkAndEcho", category: "PlaybackProgress")
    private var lastSavedTime: TimeInterval = 0
    private var wasPlaying = false
    private var saveTask: Task<Void, Never>?

    init(audio: AudioCoordinator, context: ModelContext) {
        self.audio = audio
        self.context = context
        observePlayback()
    }

    func restore(_ book: Book, resume: AudioCoordinator.ResumePosition) {
        guard let engine = audio?.engine else { return }
        let bookContext = book.modelContext ?? context
        if bookContext.consolidateReadingProgress(for: book) {
            save(bookContext)
        }
        if resume != .beginning, let progress = book.progress, progress.currentAudioSeconds > 0 {
            let shouldRewind = resume == .smartRewind && Date.now.timeIntervalSince(progress.lastReadAt) >= AudioEngine.smartRewindAfter
            let offset = shouldRewind ? AudioEngine.smartRewindSeconds : 0
            engine.seek(to: max(0, progress.currentAudioSeconds - offset))
        }
        // Opening a book can rewind its playhead before the user actually
        // listens. Persist only after playback or an explicit seek.
        lastSavedTime = engine.currentTime
        wasPlaying = false
    }

    func flush(recordActivity: Bool = false) {
        guard let audio, !audio.isLoadingPhoneBook, let book = audio.loadedPhoneBook,
              audio.engine.state != .idle else { return }
        let time = audio.engine.currentTime
        guard recordActivity || time != lastSavedTime else { return }
        let bookContext = book.modelContext ?? context
        let progress: ReadingProgress
        if let existing = book.progress {
            progress = existing
        } else {
            progress = ReadingProgress(book: book)
            bookContext.insert(progress)
            book.progress = progress
        }
        progress.currentAudioSeconds = time
        progress.lastReadAt = .now
        if save(bookContext) {
            lastSavedTime = time
        }
    }

    private func observePlayback() {
        guard let audio else { return }
        withObservationTracking {
            _ = audio.engine.state
            _ = audio.engine.playheadRevision
            _ = audio.loadedPhoneBook
            _ = audio.isLoadingPhoneBook
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.observePlayback()
                self?.playbackChanged()
            }
        }
    }

    func playbackChanged() {
        guard audio?.isLoadingPhoneBook == false else { return }
        let playing = audio?.engine.state == .playing
        flush(recordActivity: playing && !wasPlaying)
        wasPlaying = playing

        if !playing {
            saveTask?.cancel()
            saveTask = nil
        } else if saveTask == nil {
            saveTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !Task.isCancelled else { return }
                    self.flush()
                }
            }
        }
    }

    @discardableResult
    private func save(_ context: ModelContext) -> Bool {
        do {
            try context.save()
            return true
        } catch {
            logger.error("Saving audiobook position failed: \(error.localizedDescription, privacy: .private)")
            return false
        }
    }
}
#endif
