import AVFoundation
import Foundation
import Testing
@testable import InkAndEchoCore

struct WatchAACEncoderTests {
    @Test func encodesStereoInputAsWatchMonoAAC() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let output = fixture.directory.appendingPathComponent("watch.m4a")
        let encoded = try await WatchAACEncoder.encode(from: fixture.source, to: output)
        let file = try AVAudioFile(forReading: output)
        #expect(file.fileFormat.channelCount == 1)
        #expect(file.fileFormat.sampleRate == Double(WatchAACEncoder.sampleRate))
        #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
        #expect(abs(encoded.duration - 1) < 0.10)
        let bytes = try #require(output.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(encoded.byteCount == UInt64(bytes))
    }

    @Test func cancellationRemovesPartialAudio() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let output = fixture.directory.appendingPathComponent("cancelled.m4a")
        let encode = Task {
            try await WatchAACEncoder.encode(from: fixture.source, to: output) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { try await encode.value }
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    @Test func existingDestinationIsPreserved() async throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let output = fixture.directory.appendingPathComponent("existing.m4a")
        let existing = Data("original".utf8)
        try existing.write(to: output)
        await #expect(throws: WatchAACEncoder.EncodingError.outputExists) {
            try await WatchAACEncoder.encode(from: fixture.source, to: output)
        }
        #expect(try Data(contentsOf: output) == existing)
    }

    private func makeFixture() throws -> (directory: URL, source: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let source = directory.appendingPathComponent("stereo.wav")
        let frames: AVAudioFrameCount = 48_000
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(frames), channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try #require(buffer.floatChannelData)
        for index in 0..<Int(frames) {
            samples[0][index] = 0.25 * sin(Float(index) * 0.12)
            samples[1][index] = 0.25 * cos(Float(index) * 0.10)
        }
        let file = try AVAudioFile(forWriting: source, settings: format.settings)
        try file.write(from: buffer)
        return (directory, source)
    }
}
