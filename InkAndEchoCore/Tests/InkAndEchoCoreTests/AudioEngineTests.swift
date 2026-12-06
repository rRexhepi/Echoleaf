import AVFoundation
import Testing
@testable import InkAndEchoCore

@MainActor
@Suite("AudioEngine")
struct AudioEngineTests {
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let frames: AVAudioFrameCount = 48_000
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(frames), channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData)
        for channel in 0..<Int(format.channelCount) {
            samples[channel].initialize(repeating: 0, count: Int(frames))
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }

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
}
