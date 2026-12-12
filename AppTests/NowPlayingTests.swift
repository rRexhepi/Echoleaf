import AVFoundation
import InkAndEchoCore
import MediaPlayer
import SwiftData
import SwiftUI
import UIKit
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
    private var clock = ContinuousClock.now
    private var audio: AudioCoordinator!
    private var cleanUp: (() -> Void)?

    override func setUp() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let audio = AudioCoordinator(playbackDefaults: defaults, sleepNow: { [unowned self] in clock })
        let url = try makeAudioFile()
        let center = MPNowPlayingInfoCenter.default()
        let previousInfo = center.nowPlayingInfo
        #if targetEnvironment(macCatalyst)
        let previousState = center.playbackState
        #endif
        cleanUp = {
            audio.unload()
            center.nowPlayingInfo = previousInfo
            #if targetEnvironment(macCatalyst)
            center.playbackState = previousState
            #endif
            try? FileManager.default.removeItem(at: url)
        }
        try audio.engine.load(url: url)
        self.audio = audio
    }

    override func tearDown() async throws {
        cleanUp?()
        cleanUp = nil
        audio = nil
    }

    func testTimedSleepFollowsPlaybackWhenArmedPlayingOrPaused() throws {
        try audio.engine.play()
        audio.setSleepTimer(minutes: 15)
        clock += .seconds(5)
        audio.engine.pause()

        XCTAssertEqual(audio.sleepRemainingSeconds, 895)
        clock += .seconds(10)
        audio.tickSleep()
        XCTAssertEqual(audio.sleepRemainingSeconds, 895)

        audio.setSleepTimer(minutes: 15)
        clock += .seconds(10)
        audio.tickSleep()
        XCTAssertEqual(audio.sleepRemainingSeconds, 900)

        try audio.engine.play()
        clock += .seconds(5)
        audio.tickSleep()
        XCTAssertEqual(audio.sleepRemainingSeconds, 895)
    }

    func testThirtyMinutesPausedTurnsTheTimerOffAtTheNextTick() throws {
        let ticks = try armAndPauseAfterFiveSeconds()

        clock += .seconds(30 * 60)
        audio.tickSleep()

        assertSleepIsOff(ticks)
    }

    func testThirtyMinutesPausedTurnsTheTimerOffWhenTheLibraryMountsActive() throws {
        let ticks = try armAndPauseAfterFiveSeconds()
        clock += .seconds(30 * 60)

        // No tick runs while the app is suspended. The library's scene-phase
        // hook must reconcile the paused preset as soon as the scene is active,
        // so keep the real 1 Hz tick from firing while the run loop spins.
        ticks.fireDate = .distantFuture
        let phase = ScenePhaseBox(.active)
        let window = try hostLibrary(phase: phase)
        defer { window.isHidden = true }
        waitForPhaseHistory([.active], phase, window)

        waitUntilSleepIsOff(ticks, window)
    }

    func testThirtyMinutesPausedTurnsTheTimerOffWhenTheLibraryReturnsToTheForeground() throws {
        let ticks = try armAndPauseAfterFiveSeconds()
        ticks.fireDate = .distantFuture
        let phase = ScenePhaseBox(.active)
        let window = try hostLibrary(phase: phase)
        defer { window.isHidden = true }
        waitForPhaseHistory([.active], phase, window)
        XCTAssertEqual(audio.sleepRemainingSeconds, 895, "the first activation must not expire a fresh pause")

        waitForPhaseHistory([.active, .background], phase, window)
        clock += .seconds(30 * 60)
        XCTAssertEqual(audio.sleepTarget, .playbackTime)

        waitForPhaseHistory([.active, .background, .active], phase, window)

        waitUntilSleepIsOff(ticks, window)
    }

    func testResumingAtTwentyNineMinutesFiftyNineKeepsTheTimeLeft() throws {
        let ticks = try armAndPauseAfterFiveSeconds()

        clock += .seconds(30 * 60 - 1)
        audio.expirePausedSleepTimer()
        audio.tickSleep()
        XCTAssertNotNil(audio.sleepTarget)
        XCTAssertEqual(audio.sleepRemainingSeconds, 895)

        try audio.engine.play()
        clock += .seconds(5)
        audio.tickSleep()
        XCTAssertEqual(audio.sleepTarget, .playbackTime)
        XCTAssertEqual(audio.sleepRemainingSeconds, 890)
        XCTAssertTrue(ticks.isValid)
        XCTAssertIdentical(sleepTicks, ticks)
    }

    /// Arms 15 minutes while playing, plays 5 s, pauses, and returns the
    /// coordinator's 1 Hz tick timer.
    private func armAndPauseAfterFiveSeconds() throws -> Timer {
        try audio.engine.play()
        audio.setSleepTimer(minutes: 15)
        clock += .seconds(5)
        audio.engine.pause()
        XCTAssertEqual(audio.sleepRemainingSeconds, 895)
        let ticks = try XCTUnwrap(sleepTicks)
        XCTAssertTrue(ticks.isValid)
        return ticks
    }

    /// Hosts the real library in a window of the test app's scene, with
    /// `phase` standing in for the scene phase SwiftUI would report.
    private func hostLibrary(phase: ScenePhaseBox) throws -> UIWindow {
        let container = try ModelContainer(
            for: Schema(versionedSchema: InkAndEchoSchemaV4.self),
            configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
        )
        let alignment = AlignmentCoordinator(store: nil)
        let library = LibraryView(alignment: alignment, audio: audio)
            .environment(alignment as AlignmentCoordinator?)
            .environment(audio)
            .environment(TipJar())
        let root = ScenePhaseHost(phase: phase, content: library).modelContainer(container)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: root)
        window.isHidden = false
        return window
    }

    /// Sets the last phase of `expected` and waits until the probe beside
    /// the library has seen SwiftUI deliver exactly that history. A phase
    /// already delivered (the mount's initial one) satisfies the wait as is.
    private func waitForPhaseHistory(
        _ expected: [ScenePhase], _ phase: ScenePhaseBox, _ window: UIWindow, line: UInt = #line
    ) {
        if let next = expected.last, phase.value != next { phase.value = next }
        spin(window) { phase.delivered == expected }
        XCTAssertEqual(phase.delivered, expected, "SwiftUI did not deliver this phase history", line: line)
    }

    /// Waits until the library's hook has turned the timer off, then checks
    /// that Off is complete.
    private func waitUntilSleepIsOff(_ ticks: Timer, _ window: UIWindow, line: UInt = #line) {
        spin(window) { audio.sleepTarget == nil }
        assertSleepIsOff(ticks, line: line)
    }

    /// Lets SwiftUI lay out and deliver updates for at most two seconds, or
    /// until `done` holds.
    private func spin(_ window: UIWindow, until done: () -> Bool) {
        let deadline = Date.now + 2
        while Date.now < deadline, !done() {
            window.layoutIfNeeded()
            RunLoop.main.run(until: .now + 0.01)
        }
    }

    /// Off means no target and no time left (the audio bar's "Sleep · off"),
    /// and the 1 Hz tick timer is stopped rather than left running.
    private func assertSleepIsOff(_ ticks: Timer, line: UInt = #line) {
        XCTAssertNil(audio.sleepTarget, line: line)
        XCTAssertNil(audio.sleepRemainingSeconds, line: line)
        XCTAssertFalse(ticks.isValid, "the sleep tick timer kept running", line: line)
        XCTAssertNil(sleepTicks, line: line)
    }

    /// The coordinator's private tick timer, read by reflection so the test
    /// needs no app-code seam. `@Observable` stores it as `_sleepTimer`.
    private var sleepTicks: Timer? {
        let child = Mirror(reflecting: audio!).children.first { $0.label == "_sleepTimer" }
        XCTAssertNotNil(child, "AudioCoordinator no longer stores _sleepTimer")
        return child?.value as? Timer
    }
}

@MainActor
@Observable
private final class ScenePhaseBox {
    var value: ScenePhase
    /// Every phase the hosted views were handed, in order.
    @ObservationIgnored var delivered: [ScenePhase] = []
    init(_ value: ScenePhase) { self.value = value }
}

private struct ScenePhaseHost<Content: View>: View {
    let phase: ScenePhaseBox
    let content: Content

    var body: some View {
        content
            .background(ScenePhaseProbe(phase: phase))
            .environment(\.scenePhase, phase.value)
    }
}

/// Reads the scene phase from the same environment as the library and
/// records each delivery the way the library's own hook receives it.
private struct ScenePhaseProbe: View {
    let phase: ScenePhaseBox
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Color.clear.onChange(of: scenePhase, initial: true) { _, new in
            phase.delivered.append(new)
        }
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
