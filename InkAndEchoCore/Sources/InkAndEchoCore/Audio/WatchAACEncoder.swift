import AVFoundation
import Foundation

/// Streams audiobook audio into a small, seekable AAC-LC file for Apple Watch.
public enum WatchAACEncoder {
    public static let sampleRate = 24_000
    public static let bitRate = 32_000

    public struct Output: Sendable {
        public let duration: TimeInterval
        public let byteCount: UInt64
    }

    public enum EncodingError: LocalizedError {
        case noAudio
        case cannotRead
        case cannotWrite
        case outputExists

        public var errorDescription: String? {
            switch self {
            case .noAudio: "This file has no playable audiobook audio."
            case .cannotRead: "Echoleaf couldn’t read the audiobook for Apple Watch."
            case .cannotWrite: "Echoleaf couldn’t create the Apple Watch audio file."
            case .outputExists: "An Apple Watch audio file already exists at the destination."
            }
        }
    }

    public static func encode(
        from source: URL, to destination: URL,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> Output {
        try Task.checkCancellation()
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { throw EncodingError.outputExists }
        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0,
              let track = try await asset.loadTracks(withMediaType: .audio).first else { throw EncodingError.noAudio }

        let reader = try AVAssetReader(asset: asset)
        let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        pcm.alwaysCopiesSampleData = false
        guard reader.canAdd(pcm) else { throw EncodingError.cannotRead }
        reader.add(pcm)

        try Task.checkCancellation()
        let writer = try AVAssetWriter(outputURL: destination, fileType: .m4a)
        var complete = false
        defer {
            if !complete {
                if reader.status == .reading { reader.cancelReading() }
                if writer.status == .writing { writer.cancelWriting() }
                try? files.removeItem(at: destination)
            }
        }
        let aac = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: bitRate,
            AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant
        ])
        guard writer.canAdd(aac) else { throw EncodingError.cannotWrite }
        writer.add(aac)
        guard writer.startWriting() else { throw writer.error ?? EncodingError.cannotWrite }
        writer.startSession(atSourceTime: .zero)
        guard reader.startReading() else { throw reader.error ?? EncodingError.cannotRead }

        var lastReport = ContinuousClock.now
        progress(0)
        while let sample = pcm.copyNextSampleBuffer() {
            try Task.checkCancellation()
            while !aac.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? EncodingError.cannotWrite }
                try await Task.sleep(for: .milliseconds(1))
            }
            guard aac.append(sample) else { throw writer.error ?? EncodingError.cannotWrite }
            let now = ContinuousClock.now
            if now - lastReport >= .milliseconds(250) {
                let seconds = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                if seconds.isFinite { progress(min(0.99, max(0, seconds / duration))) }
                lastReport = now
            }
        }
        try Task.checkCancellation()
        guard reader.status == .completed else { throw reader.error ?? EncodingError.cannotRead }
        aac.markAsFinished()
        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else { throw writer.error ?? EncodingError.cannotWrite }
        let encodedDuration = try await AVURLAsset(url: destination).load(.duration).seconds
        let bytes = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard encodedDuration.isFinite, encodedDuration > 0, bytes > 0 else { throw EncodingError.cannotWrite }
        complete = true
        progress(1)
        return Output(duration: encodedDuration, byteCount: UInt64(bytes))
    }
}
