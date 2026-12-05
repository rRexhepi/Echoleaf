import AVFoundation
import Foundation
import ogg
import opus.file
import vorbis

public enum OggAudiobookConverter {
    private static let chunkFrames = 8192
    private static let aacSampleRates: Set<Double> = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000]

    /// Decode in bounded PCM chunks. Use a higher AAC bitrate for parts
    /// that the stitch export will re-encode.
    public static func convert(
        _ source: URL, to destination: URL, forStitching: Bool = false,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let packet: Data
            do {
                let file = try FileHandle(forReadingFrom: source)
                defer { try? file.close() }
                let header = try file.read(upToCount: 27 + 255 + 8) ?? Data()
                guard header.count >= 27, header.starts(with: Data("OggS".utf8)), header[4] == 0,
                      header[26] > 0, header.count > 27 + Int(header[26]) else {
                    throw AudiobookFileError.unreadable(source.lastPathComponent)
                }
                packet = header.dropFirst(27 + Int(header[26]))
            } catch {
                throw AudiobookFileError.readFailure(error, source: source)
            }
            do {
                if packet.starts(with: Data("OpusHead".utf8)) {
                    try decodeOpus(source, to: destination, forStitching: forStitching, progress: progress)
                } else if packet.starts(with: Data([1]) + Data("vorbis".utf8)) {
                    try decodeVorbis(source, to: destination, forStitching: forStitching, progress: progress)
                } else {
                    throw AudiobookFileError.unsupportedOggCodec(source.lastPathComponent)
                }
            } catch {
                try Task.checkCancellation()
                throw AudiobookFileError.preparationFailure(error, source: source)
            }
        }
        try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
        try Task.checkCancellation()
    }

    private static func decodeVorbis(
        _ source: URL, to destination: URL, forStitching: Bool, progress: (Double) -> Void
    ) throws {
        let name = source.lastPathComponent
        // libvorbisfile stores pointers into OggVorbis_File during decoding.
        let stream = UnsafeMutablePointer<OggVorbis_File>.allocate(capacity: 1)
        stream.initialize(to: OggVorbis_File())
        defer {
            stream.deinitialize(count: 1)
            stream.deallocate()
        }
        guard source.withUnsafeFileSystemRepresentation({ ov_fopen($0, stream) }) == 0 else {
            throw AudiobookFileError.unreadable(name)
        }
        defer { ov_clear(stream) }
        guard let info = ov_info(stream, 0)?.pointee else { throw AudiobookFileError.unreadable(name) }
        for link in 0..<ov_streams(stream) {
            guard let section = ov_info(stream, Int32(link))?.pointee,
                  section.channels == info.channels, section.rate == info.rate else {
                throw AudiobookFileError.unsupportedOggStream(name)
            }
        }
        try writeStream(
            source, to: destination, forStitching: forStitching, sampleRate: Double(info.rate),
            channels: info.channels, totalFrames: ov_pcm_total(stream, -1), progress: progress
        ) { buffer in
            var samples: UnsafeMutablePointer<UnsafeMutablePointer<Float>?>?
            var link: Int32 = 0
            let frames = ov_read_float(stream, &samples, Int32(chunkFrames), &link)
            guard frames > 0, let samples else { return frames }
            for channel in 0..<Int(info.channels) {
                guard let input = samples[channel] else { throw AudiobookFileError.unreadable(name) }
                buffer.floatChannelData![channel].update(from: input, count: frames)
            }
            return frames
        }
    }

    private static func decodeOpus(
        _ source: URL, to destination: URL, forStitching: Bool, progress: (Double) -> Void
    ) throws {
        let name = source.lastPathComponent
        let stream = source.withUnsafeFileSystemRepresentation { path in
            path.flatMap { op_open_file($0, nil) }
        }
        guard let stream else {
            throw AudiobookFileError.unreadable(name)
        }
        defer { op_free(stream) }
        let channels = op_channel_count(stream, 0)
        guard (1...2).contains(channels), (0..<op_link_count(stream)).allSatisfy({
            op_channel_count(stream, $0) == channels
        }) else {
            throw AudiobookFileError.unsupportedOggStream(name)
        }
        var samples = [Float](repeating: 0, count: chunkFrames * Int(channels))
        let sampleCapacity = Int32(samples.count)
        try writeStream(
            source, to: destination, forStitching: forStitching, sampleRate: 48_000,
            channels: channels, totalFrames: op_pcm_total(stream, -1), progress: progress
        ) { buffer in
            let frames = Int(op_read_float(stream, &samples, sampleCapacity, nil))
            guard frames > 0 else { return frames }
            for channel in 0..<Int(channels) {
                let output = buffer.floatChannelData![channel]
                for frame in 0..<frames {
                    output[frame] = samples[frame * Int(channels) + channel]
                }
            }
            return frames
        }
    }

    private static func writeStream(
        _ source: URL, to destination: URL, forStitching: Bool, sampleRate: Double, channels: Int32,
        totalFrames: Int64, progress: (Double) -> Void,
        read: (AVAudioPCMBuffer) throws -> Int
    ) throws {
        let name = source.lastPathComponent
        // Mono and stereo have an unambiguous mapping to Apple's encoder.
        guard (1...2).contains(channels), (8_000...96_000).contains(sampleRate),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: UInt32(channels)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)) else {
            throw AudiobookFileError.unsupportedOggStream(name)
        }
        guard totalFrames > 0 else { throw AudiobookFileError.unreadable(name) }
        // Preserve the source rate with ALAC when AAC cannot represent it.
        let lossless = !aacSampleRates.contains(sampleRate)
        var settings: [String: Any] = [
            AVFormatIDKey: lossless ? kAudioFormatAppleLossless : kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
        ]
        if lossless {
            settings[AVEncoderBitDepthHintKey] = 16
        } else {
            let targetBitRate: Int
            if forStitching {
                targetBitRate = channels == 1 ? 96_000 : 128_000
            } else {
                targetBitRate = channels == 1 ? 64_000 : 96_000
            }
            // Low-rate inputs have less bandwidth and lower encoder limits.
            settings[AVEncoderBitRateKey] = min(targetBitRate, Int(sampleRate) * (channels == 1 ? 2 : 3))
        }
        let output = try AVAudioFile(forWriting: destination, settings: settings)
        var decoded: Int64 = 0
        var reported = 0.0
        while true {
            try Task.checkCancellation()
            let frames = try read(buffer)
            // Skipping a damaged page would shift later samples against the
            // original file's sync-backup timeline.
            guard frames >= 0 else { throw AudiobookFileError.unreadable(name) }
            if frames == 0 { break }
            buffer.frameLength = AVAudioFrameCount(frames)
            try output.write(from: buffer)
            decoded += Int64(frames)
            let fraction = min(1, Double(decoded) / Double(totalFrames))
            if fraction - reported >= 0.01 {
                progress(fraction)
                reported = fraction
            }
        }
        guard decoded > 0 else { throw AudiobookFileError.unreadable(name) }
        try Task.checkCancellation()
        if reported < 1 { progress(1) }
    }
}
