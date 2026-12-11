import Testing
import InkAndEchoCore

@MainActor
struct SleepCountdownTests {
    @Test func timedPresetCountsElapsedPlaybackRegardlessOfRateOrSeek() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(seconds: 15 * 60, isPlaying: true, now: start)

        #expect(!countdown.tick(position: 700, rate: 2, now: start + .seconds(3)))
        #expect(countdown.remainingSeconds == 897)
        #expect(!countdown.tick(position: 100, rate: 0.5, now: start + .seconds(5)))
        #expect(countdown.remainingSeconds == 895)
    }

    @Test func timedPresetFreezesAtPauseBetweenTicks() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(seconds: 30 * 60, isPlaying: true, now: start)

        countdown.playbackChanged(isPlaying: false, now: start + .milliseconds(750))
        #expect(countdown.remainingSeconds == 1799.25)
        #expect(!countdown.tick(position: 1, rate: 1, now: start + .seconds(1799)))
        #expect(countdown.remainingSeconds == 1799.25)
    }

    /// The watch's offline player reports a buffering stall as not playing
    /// (`wantsPlayback && timeControlStatus == .playing`) and ticks every
    /// second through it, so a stall freezes the budget and opens the
    /// 30-minute paused window like a pause does.
    @Test func bufferingStallCountsAsPausedForTheWatch() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(seconds: 15 * 60, isPlaying: true, now: start)

        countdown.playbackChanged(isPlaying: false, now: start + .seconds(10))
        #expect(!countdown.tick(position: 10, rate: 1, now: start + .seconds(40)))
        #expect(countdown.remainingSeconds == 890)
        countdown.playbackChanged(isPlaying: true, now: start + .seconds(40))
        countdown.playbackChanged(isPlaying: false, now: start + .seconds(50))
        #expect(countdown.remainingSeconds == 880)

        #expect(!countdown.tick(position: 20, rate: 1, now: start + .seconds(50 + 1799)))
        #expect(countdown.remainingSeconds == 880)
        #expect(!countdown.tick(position: 20, rate: 1, now: start + .seconds(50 + 1800)))
        #expect(countdown.target == nil)
        #expect(countdown.remainingSeconds == nil)
    }

    @Test func presetArmedWhilePausedWaitsForPlayAndResumesWithItsRemainingBudget() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(seconds: 15 * 60, isPlaying: false, now: start)
        #expect(!countdown.tick(position: 0, rate: 1, now: start + .seconds(1000)))
        #expect(countdown.remainingSeconds == 900)

        countdown.playbackChanged(isPlaying: true, now: start + .seconds(1000))
        countdown.playbackChanged(isPlaying: false, now: start + .seconds(1020))
        countdown.playbackChanged(isPlaying: true, now: start + .seconds(2000))
        #expect(!countdown.tick(position: 899, rate: 1, now: start + .seconds(2879)))
        #expect(countdown.remainingSeconds == 1)
        #expect(countdown.tick(position: 900, rate: 1, now: start + .seconds(2880)))
        #expect(countdown.remainingSeconds == 0)
    }

    @Test func chapterTargetFollowsPlayheadAndUsesRateForDisplay() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(untilAudioTime: 120, position: 60, rate: 1)
        #expect(countdown.remainingSeconds == 60)

        countdown.playbackChanged(isPlaying: false, now: start + .seconds(1))
        #expect(!countdown.cancelIfPausedTooLong(now: start + .seconds(3600)))
        #expect(!countdown.tick(position: 60, rate: 1, now: start + .seconds(3600)))
        #expect(countdown.remainingSeconds == 60)

        countdown.playbackChanged(isPlaying: true, now: start + .seconds(3610))
        #expect(!countdown.tick(position: 100, rate: 2, now: start + .seconds(3630)))
        #expect(countdown.remainingSeconds == 10)
        #expect(countdown.tick(position: 120, rate: 2, now: start + .seconds(3640)))
    }

    @Test func timedPresetTurnsOffAfterThirtyMinutesPaused() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(seconds: 900, isPlaying: false, now: start)

        #expect(!countdown.tick(position: 0, rate: 1, now: start + .seconds(1799)))
        #expect(countdown.remainingSeconds == 900)
        #expect(!countdown.tick(position: 0, rate: 1, now: start + .seconds(1800)))
        #expect(countdown.target == nil)
        #expect(countdown.remainingSeconds == nil)
    }

    @Test func resumingStartsAFreshPauseWindowOnTheNextPause() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(seconds: 900, isPlaying: false, now: start)
        countdown.playbackChanged(isPlaying: true, now: start + .seconds(1799))
        countdown.playbackChanged(isPlaying: false, now: start + .seconds(1801))

        #expect(!countdown.cancelIfPausedTooLong(now: start + .seconds(3600)))
        #expect(countdown.remainingSeconds == 898)
        #expect(countdown.cancelIfPausedTooLong(now: start + .seconds(3601)))
    }

    @Test func elapsedPauseSurvivesSuspendedTicksAndLateResume() {
        let countdown = SleepCountdown()
        let start = ContinuousClock.now
        countdown.arm(seconds: 900, isPlaying: false, now: start)

        // Foreground reconciliation without any timer ticks in the background.
        #expect(countdown.cancelIfPausedTooLong(now: start + .seconds(1800)))
        #expect(countdown.remainingSeconds == nil)

        countdown.arm(seconds: 900, isPlaying: false, now: start)
        countdown.playbackChanged(isPlaying: true, now: start + .seconds(1800))
        #expect(countdown.target == nil)
    }
}
