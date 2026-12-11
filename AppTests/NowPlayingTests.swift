import AVFoundation
import InkAndEchoCore
import MediaPlayer
import XCTest
@testable import InkAndEcho

#if !targetEnvironment(macCatalyst)
import CarPlay
import UIKit

@MainActor
final class CarPlayPlaybackRateTests: XCTestCase {
    private let locale = Locale(identifier: "en_US_POSIX")

    func testEveryRateHasADisplaySizedLabel() {
        let rates = AudioCoordinator.playbackRates
        let labels = ["0.5×", "0.75×", "1×", "1.25×", "1.5×", "2×"]
        XCTAssertEqual(rates.count, labels.count)
        for scale: CGFloat in [2, 3] {
            for (rate, label) in zip(rates, labels) {
                let image = CarPlayPlaybackRateControl.renderRate(rate, scale: scale, locale: locale)
                XCTAssertEqual(image.accessibilityLabel, "Playback speed \(label)")
                XCTAssertEqual(image.scale, scale)
                XCTAssertEqual(image.renderingMode, .alwaysTemplate)
                XCTAssertEqual(image.size, CPNowPlayingButtonMaximumImageSize)
            }
        }
    }

    func testOneTapCyclesToTheNextRateAndWraps() throws {
        let audio = try makeAudioCoordinator()
        let rates = AudioCoordinator.playbackRates
        let previousRate = UserDefaults.standard.object(forKey: AppSettings.playbackRateKey)
        defer { UserDefaults.standard.set(previousRate, forKey: AppSettings.playbackRateKey) }
        audio.engine.setRate(try XCTUnwrap(rates.first))
        let control = CarPlayPlaybackRateControl(audio: audio, scale: 2) {}

        for expectedRate in rates.dropFirst() + rates.prefix(1) {
            control.cycleRate()
            XCTAssertEqual(audio.engine.rate, expectedRate)
        }
    }

    func testAChangedRateRedrawsWhilePausedWithZeroLiveRate() async throws {
        let audio = try makeAudioCoordinator()
        let url = try makeAudioFile()
        let center = MPNowPlayingInfoCenter.default()
        let previousInfo = center.nowPlayingInfo
        defer {
            audio.engine.stop()
            center.nowPlayingInfo = previousInfo
            try? FileManager.default.removeItem(at: url)
        }
        try audio.engine.load(url: url)
        audio.engine.setNowPlayingMetadata(title: "Test audiobook", artist: "Test author", artworkData: nil)
        try audio.engine.play()
        audio.engine.pause()
        audio.engine.setRate(1.25)
        XCTAssertEqual(audio.engine.state, .paused)
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)

        let redraw = expectation(description: "Playback speed button redraws when the engine rate changes")
        let control = CarPlayPlaybackRateControl(audio: audio, scale: 2, locale: locale) { redraw.fulfill() }
        let original = try XCTUnwrap(control.button.image)
        XCTAssertEqual(control.button.accessibilityLabel, "Playback speed 1.25×")
        let originalPixels = try XCTUnwrap(original.pngData())

        audio.engine.setRate(1.5)
        let result = await XCTWaiter.fulfillment(of: [redraw], timeout: 2)
        XCTAssertEqual(result, .completed)
        let updated = try XCTUnwrap(control.button.image)
        XCTAssertEqual(control.button.accessibilityLabel, "Playback speed 1.5×")
        XCTAssertNotEqual(try XCTUnwrap(updated.pngData()), originalPixels)
        XCTAssertEqual(center.nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 0)
    }

    private func makeAudioCoordinator() throws -> AudioCoordinator {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "CarPlayPlaybackRateTests"))
        return AudioCoordinator(playbackDefaults: defaults)
    }
}
#else
@MainActor
final class CatalystNowPlayingTests: XCTestCase {
    func testNowPlayingStateFollowsTheTransport() throws {
        let url = try makeAudioFile()
        let engine = AudioEngine()
        let center = MPNowPlayingInfoCenter.default()
        let previousInfo = center.nowPlayingInfo
        let previousState = center.playbackState
        defer {
            engine.stop()
            center.nowPlayingInfo = previousInfo
            center.playbackState = previousState
            try? FileManager.default.removeItem(at: url)
        }

        try engine.load(url: url)
        engine.setNowPlayingMetadata(title: "Test audiobook", artist: "Test author", artworkData: nil)
        XCTAssertEqual(center.playbackState, .paused)
        try engine.play()
        XCTAssertEqual(center.playbackState, .playing)
        engine.pause()
        XCTAssertEqual(center.playbackState, .paused)
        try engine.play()
        XCTAssertEqual(center.playbackState, .playing)
        engine.stop()
        XCTAssertEqual(center.playbackState, .stopped)
        XCTAssertNil(center.nowPlayingInfo)
    }
}
#endif

@MainActor
final class AudioCoordinatorSleepTimerTests: XCTestCase {
    func testTimedSleepFollowsPlaybackWhenArmedPlayingOrPaused() throws {
        var now = ContinuousClock.now
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let audio = AudioCoordinator(playbackDefaults: defaults, sleepNow: { now })
        let url = try makeAudioFile()
        let center = MPNowPlayingInfoCenter.default()
        let previousInfo = center.nowPlayingInfo
        #if targetEnvironment(macCatalyst)
        let previousState = center.playbackState
        #endif
        defer {
            audio.unload()
            center.nowPlayingInfo = previousInfo
            #if targetEnvironment(macCatalyst)
            center.playbackState = previousState
            #endif
            try? FileManager.default.removeItem(at: url)
        }

        try audio.engine.load(url: url)
        try audio.engine.play()
        audio.setSleepTimer(minutes: 15)
        now += .seconds(5)
        audio.engine.pause()

        XCTAssertEqual(audio.sleepRemainingSeconds, 895)
        now += .seconds(10)
        audio.tickSleep()
        XCTAssertEqual(audio.sleepRemainingSeconds, 895)

        audio.setSleepTimer(minutes: 15)
        now += .seconds(10)
        audio.tickSleep()
        XCTAssertEqual(audio.sleepRemainingSeconds, 900)

        try audio.engine.play()
        now += .seconds(5)
        audio.tickSleep()
        XCTAssertEqual(audio.sleepRemainingSeconds, 895)
    }
}

private func makeAudioFile() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
    let frames: AVAudioFrameCount = 48_000
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(frames), channels: 2))
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let samples = try XCTUnwrap(buffer.floatChannelData)
    for channel in 0..<Int(format.channelCount) {
        samples[channel].initialize(repeating: 0, count: Int(frames))
    }
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
    return url
}
