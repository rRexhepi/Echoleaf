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
        #expect(!countdown.tick(position: 1, rate: 1, now: start + .seconds(3600)))
        #expect(countdown.remainingSeconds == 1799.25)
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
        #expect(!countdown.tick(position: 60, rate: 1, now: start + .seconds(100)))
        #expect(countdown.remainingSeconds == 60)

        countdown.playbackChanged(isPlaying: true, now: start + .seconds(110))
        #expect(!countdown.tick(position: 100, rate: 2, now: start + .seconds(130)))
        #expect(countdown.remainingSeconds == 10)
        #expect(countdown.tick(position: 120, rate: 2, now: start + .seconds(140)))
    }
}
