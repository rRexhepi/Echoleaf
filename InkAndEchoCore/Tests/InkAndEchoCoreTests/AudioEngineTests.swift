import AVFoundation
import MediaPlayer
import Testing
@testable import InkAndEchoCore

@MainActor
@Suite("AudioEngine", .serialized)
struct AudioEngineTests {
    private let sampleRate = 48_000.0

    @Test func startsIdle() {
        let engine = AudioEngine()
        #expect(engine.state == .idle)
        #expect(engine.rate == 1.0)
        #expect(engine.currentTime == 0)
        #expect(engine.duration == 0)
    }

    @Test func setRateClampsToBounds() {
        let engine = AudioEngine()
        engine.setRate(5.0)
        #expect(engine.rate == AudioEngine.maxRate)

        engine.setRate(0.1)
        #expect(engine.rate == AudioEngine.minRate)

        engine.setRate(1.25)
        #expect(engine.rate == 1.25)
    }

    @Test func playFailsWhenNotLoaded() {
        let engine = AudioEngine()
        #expect(throws: AudioEngineError.notLoaded) {
            try engine.play()
        }
    }

    @Test func savedPositionsRewindAtTheThresholdAndNeverBelowZero() {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(AudioEngine.resumePosition(
            saved: 20, lastReadAt: now - 299, resume: true, smartRewind: true, now: now
        ) == 20)
        #expect(AudioEngine.resumePosition(
            saved: 20, lastReadAt: now - 300, resume: true, smartRewind: true, now: now
        ) == 12)
        #expect(AudioEngine.resumePosition(
            saved: 5, lastReadAt: now - 300, resume: true, smartRewind: true, now: now
        ) == 0)
        #expect(AudioEngine.resumePosition(
            saved: 20, lastReadAt: now - 300, resume: true, smartRewind: false, now: now
        ) == 20)
        #expect(AudioEngine.resumePosition(
            saved: 20, lastReadAt: now, resume: false, smartRewind: true, now: now
        ) == 0)
    }

    @Test func failedLoadPreservesLoadedAudioAndPlayhead() throws {
        let url = try makeAudioFile(seconds: 1)
        defer { try? FileManager.default.removeItem(at: url) }

        let engine = AudioEngine()
        var reported: [TimeInterval] = []
        engine.onPlaybackProgress = { [weak engine] in
            if let engine { reported.append(engine.currentTime) }
        }
        try engine.load(url: url)
        #expect(reported.isEmpty)
        engine.seek(to: 0.5)

        #expect(throws: (any Error).self) { try engine.load(url: url.appendingPathExtension("missing")) }
        #expect(engine.state == .ready)
        #expect(engine.duration == 1)
        #expect(engine.currentTime == 0.5)
        engine.seek(to: 0.75)
        #expect(reported == [0.5, 0.75])
    }

    @Test func pauseAndResumeKeepNowPlayingAndTheAudioGraphInSync() async throws {
        let url = try makeAudioFile(seconds: 10)
        let center = MPNowPlayingInfoCenter.default()
        let previousInfo = center.nowPlayingInfo
        let (engine, graph) = try makePlaybackEngine()
        defer {
            engine.stop()
            center.nowPlayingInfo = previousInfo
            try? FileManager.default.removeItem(at: url)
        }
        try engine.load(url: url)
        engine.setNowPlayingMetadata(title: "Test audiobook", artist: "Test author", artworkData: nil)
        engine.setRate(1.25)
        engine.seek(to: 2)
        #expect(!graph.isRunning)

        try engine.play()
        #expect(engine.state == .playing)
        #expect(graph.isRunning)
        try expectNowPlaying(rate: 1.25, defaultRate: 1.25, elapsed: 2)
        try await requirePlaybackAdvance(engine, graph: graph, from: 2)

        engine.pause()
        let pausedAt = engine.currentTime
        #expect(engine.state == .paused)
        #expect(!graph.isRunning)
        try expectNowPlaying(rate: 0, defaultRate: 1.25, elapsed: pausedAt)

        engine.setRate(1.5)
        #expect(engine.currentTime == pausedAt)
        try expectNowPlaying(rate: 0, defaultRate: 1.5, elapsed: pausedAt)

        try engine.play()
        #expect(engine.state == .playing)
        #expect(graph.isRunning)
        try expectNowPlaying(rate: 1.5, defaultRate: 1.5, elapsed: pausedAt)
        try await requirePlaybackAdvance(engine, graph: graph, from: pausedAt)

        engine.seek(to: engine.duration)
        #expect(engine.state == .paused)
        #expect(!graph.isRunning)
        try expectNowPlaying(rate: 0, defaultRate: 1.5, elapsed: engine.duration)
        try engine.play()
        #expect(engine.currentTime == 0)
        #expect(graph.isRunning)
    }

    @Test func remotePauseAndPlayStopAndRestartTheAudioGraph() async throws {
        let url = try makeAudioFile(seconds: 10)
        let (engine, graph) = try makePlaybackEngine()
        var playingChanges: [Bool] = []
        engine.onPlayingChanged = { playingChanges.append($0) }
        defer {
            engine.stop()
            try? FileManager.default.removeItem(at: url)
        }
        try engine.load(url: url)

        await engine.performRemotePlaybackCommand(.play).value
        #expect(engine.state == .playing)
        #expect(playingChanges == [true])
        #expect(graph.isRunning)
        try await requirePlaybackAdvance(engine, graph: graph, from: 0)

        await engine.performRemotePlaybackCommand(.pause).value
        let pausedAt = engine.currentTime
        #expect(engine.state == .paused)
        #expect(playingChanges == [true, false])
        #expect(!graph.isRunning)

        await engine.performRemotePlaybackCommand(.play).value
        #expect(engine.state == .playing)
        #expect(playingChanges == [true, false, true])
        #expect(graph.isRunning)
        #expect(abs(engine.currentTime - pausedAt) < 0.25)
        try await requirePlaybackAdvance(engine, graph: graph, from: pausedAt)
    }

    private func expectNowPlaying(rate: Double, defaultRate: Double, elapsed: TimeInterval) throws {
        let info = try #require(MPNowPlayingInfoCenter.default().nowPlayingInfo)
        #expect(info[MPNowPlayingInfoPropertyPlaybackRate] as? Double == rate)
        #expect(info[MPNowPlayingInfoPropertyDefaultPlaybackRate] as? Double == defaultRate)
        #expect(info[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == elapsed)
    }

    private func makePlaybackEngine() throws -> (AudioEngine, AVAudioEngine) {
        let graph = AVAudioEngine()
        let engine = AudioEngine(engine: graph)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        // Exercise the real graph without requiring an audio output device in CI.
        try graph.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
        return (engine, graph)
    }

    private func requirePlaybackAdvance(_ engine: AudioEngine, graph: AVAudioEngine, from position: TimeInterval) async throws {
        let frames = graph.manualRenderingMaximumFrameCount
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: graph.manualRenderingFormat, frameCapacity: frames))
        for _ in 0..<2 {
            let status = try graph.renderOffline(frames, to: buffer)
            try #require(status == .success)
        }
        let deadline = ContinuousClock.now + .seconds(3)
        while engine.currentTime <= position, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(engine.currentTime > position)
        #expect(engine.currentTime - position < 1)
    }

    private func makeAudioFile(seconds: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        let frames = AVAudioFrameCount(sampleRate * Double(seconds))
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData)
        for channel in 0..<Int(format.channelCount) {
            samples[channel].initialize(repeating: 0, count: Int(frames))
        }
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        try file.write(from: buffer)
        return url
    }
}
