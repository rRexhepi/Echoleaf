import Foundation
import Observation

@MainActor
@Observable
public final class SleepCountdown {
    public enum Target: Equatable {
        /// A budget of elapsed seconds that counts down only during playback.
        case playbackTime
        /// A playhead position in audio seconds, independent of playback rate.
        case audioTime(TimeInterval)
    }

    public private(set) var target: Target?
    /// Seconds left at the latest tick or playback transition.
    public private(set) var remainingSeconds: TimeInterval?
    @ObservationIgnored private var lastPlaybackSample: ContinuousClock.Instant?

    public init() {}

    public func arm(seconds: TimeInterval, isPlaying: Bool, now: ContinuousClock.Instant = .now) {
        target = .playbackTime
        remainingSeconds = seconds
        lastPlaybackSample = isPlaying ? now : nil
    }

    public func arm(untilAudioTime end: TimeInterval, position: TimeInterval, rate: Float) {
        target = .audioTime(end)
        remainingSeconds = chapterSecondsLeft(end: end, position: position, rate: rate)
        lastPlaybackSample = nil
    }

    public func cancel() {
        target = nil
        remainingSeconds = nil
        lastPlaybackSample = nil
    }

    public func playbackChanged(isPlaying: Bool, now: ContinuousClock.Instant = .now) {
        guard target == .playbackTime else { return }
        countPlayback(until: now)
        lastPlaybackSample = isPlaying ? now : nil
    }

    /// Update the displayed budget and report whether the target was reached.
    public func tick(position: TimeInterval, rate: Float, now: ContinuousClock.Instant = .now) -> Bool {
        switch target {
        case .playbackTime:
            countPlayback(until: now)
        case .audioTime(let end):
            remainingSeconds = chapterSecondsLeft(end: end, position: position, rate: rate)
        case nil:
            return false
        }
        return (remainingSeconds ?? 0) <= 0
    }

    private func countPlayback(until now: ContinuousClock.Instant) {
        guard let lastPlaybackSample, let remainingSeconds else { return }
        let elapsed = (now - lastPlaybackSample).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        self.remainingSeconds = max(0, remainingSeconds - seconds)
        self.lastPlaybackSample = now
    }

    private func chapterSecondsLeft(end: TimeInterval, position: TimeInterval, rate: Float) -> TimeInterval {
        (end - position) / Double(max(rate, 0.01))
    }
}
