import AVFoundation
import Foundation
import Testing
@testable import InkAndEchoCore

@Suite("Apple import formats")
struct AudiobookFormatTests {
    @Test func clearM4PIsReadable() async throws {
        let source = try fixture("clear", "m4p")
        try await AudiobookFormat.checkProtection(of: AVURLAsset(url: source))
        #expect(try AudiobookFormat.readableDuration(of: source, reporting: source) > 0)
    }

    @Test func protectedM4BUsesTheDRMMessage() async throws {
        let source = try fixture("protected", "m4b")
        let error = AudiobookFileError.copyProtected("protected.m4b")
        await #expect(throws: error) {
            try await AudiobookFormat.checkProtection(of: AVURLAsset(url: source))
        }
        #expect(error.localizedDescription.contains("copy-protected (DRM)"))
        let nested = NSError(domain: AVFoundationErrorDomain, code: AVError.unknown.rawValue, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: AVFoundationErrorDomain, code: AVError.contentIsProtected.rawValue),
        ])
        #expect(AudiobookFileError.readFailure(nested, source: source) == error)
    }

    @Test(arguments: ["m4b", "m4p"])
    func damagedMP4AudioUsesTheUnreadableMessage(ext: String) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appendingPathComponent("damaged.\(ext)")
        try Data("Invalid audio".utf8).write(to: source)
        try await AudiobookFormat.checkProtection(of: AVURLAsset(url: source))
        let error = AudiobookFileError.unreadable(source.lastPathComponent)
        #expect(throws: error) {
            try AudiobookFormat.readableDuration(of: source, reporting: source)
        }
        #expect(error.localizedDescription.contains("can't be read"))
    }

    @Test func unsupportedAudioNamesTheFormatAndAlternatives() {
        let source = URL(fileURLWithPath: "/book.WMA")
        let error = AudiobookFileError.unsupportedFormat("wma")
        #expect(throws: error) { try AudiobookFormat.validateExtension(source) }
        #expect(error.localizedDescription.contains(".wma audio isn't supported"))
        for ext in AudiobookFormat.supportedExtensions {
            #expect(error.localizedDescription.contains(".\(ext)"))
            #expect(AudiobookFormat.isAudioFile(URL(fileURLWithPath: "/Book.\(ext.uppercased())")))
        }
    }

    @Test func distinguishesUnavailableFilesAndStorageErrors() {
        let source = URL(fileURLWithPath: "/missing.m4b")
        let missing = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileReadNoSuchFile.rawValue)
        #expect(AudiobookFileError.readFailure(missing, source: source) == .sourceUnavailable("missing.m4b"))
        let disk = NSError(domain: AVFoundationErrorDomain, code: AVError.exportFailed.rawValue, userInfo: [
            NSUnderlyingErrorKey: POSIXError(.ENOSPC),
        ])
        #expect(AudiobookFileError.isOutOfStorage(disk))
        #expect(AudiobookFileError.readFailure(disk, source: source) == .storageFull)
    }

    @Test(arguments: ["scriv", "SCRIVX", "docx", ""])
    func unsupportedEbooksNameTheSupportedFormats(ext: String) {
        let message = EBookImporterRegistry.unsupportedFormatMessage(for: ext)
        #expect(message.contains("aren't supported") || message.contains("isn't supported"))
        #expect(message.contains("Scrivener") == EBookImporterRegistry.scrivenerExtensions.contains(ext.lowercased()))
        for accepted in EBookImporterRegistry.supportedExtensions {
            #expect(message.contains(".\(accepted)"))
            #expect(EBookImporterRegistry.importer(forExtension: accepted.uppercased()) != nil)
            #expect(EBookImporterRegistry.storedExtension(forSource: accepted) != nil)
        }
    }

    @Test(arguments: ["ogg", "opus"], [true, false])
    func convertsOggToCompactAAC(ext: String, forStitching: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture("tone", ext)
        let output = directory.appendingPathComponent("converted.m4a")
        try await OggAudiobookConverter.convert(source, to: output, forStitching: forStitching) { _ in }
        let duration = try AudiobookFormat.readableDuration(of: output, reporting: source)
        let assetDuration = try await AVURLAsset(url: output).load(.duration)
        #expect(abs(duration - 0.5) < 0.001)
        #expect(abs(assetDuration.seconds - duration) < 0.001)
        let reader = try AVAudioFile(forReading: output)
        #expect(reader.processingFormat.channelCount == (ext == "ogg" ? 2 : 1))
        #expect(reader.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
    }

    @Test(arguments: [true, false])
    func unusualSampleRateUsesALACWithoutResampling(forStitching: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture("high-rate", "ogg")
        let output = directory.appendingPathComponent("converted.m4a")
        try await OggAudiobookConverter.convert(source, to: output, forStitching: forStitching) { _ in }
        let reader = try AVAudioFile(forReading: output)
        #expect(reader.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatAppleLossless)
        #expect(reader.processingFormat.sampleRate == 96_000)
        #expect(reader.length == 48_000)
    }

    @Test func distinguishesUnsupportedAndCorruptOggInputs() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appendingPathComponent("converted.m4a")
        let corrupt = directory.appendingPathComponent("truncated.ogg")
        let input = try Data(contentsOf: fixture("tone", "ogg"))
        try input.prefix(100).write(to: corrupt)
        let cases: [(URL, AudiobookFileError, String)] = [
            (try fixture("flac", "ogg"), .unsupportedOggCodec("flac.ogg"), "Ogg files can contain Vorbis or Opus audio"),
            (try fixture("surround", "opus"), .unsupportedOggStream("surround.opus"), "unsupported sample rate or channel layout"),
            (corrupt, .unreadable("truncated.ogg"), "can't be read as audio"),
        ]
        for (source, error, message) in cases {
            await #expect(throws: error) {
                try await OggAudiobookConverter.convert(source, to: output) { _ in }
            }
            #expect(error.localizedDescription.contains(message))
            #expect(!FileManager.default.fileExists(atPath: output.path))
        }
    }

    @Test func conversionWriteFailureHasPreparationMessage() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture("tone", "opus")
        let output = directory.appendingPathComponent("missing/converted.m4a")
        let error = AudiobookFileError.preparationFailed("tone.opus")
        await #expect(throws: error) {
            try await OggAudiobookConverter.convert(source, to: output) { _ in }
        }
        #expect(error.localizedDescription.contains("couldn't be prepared for playback"))
        #expect(AudiobookFileError.preparationFailure(POSIXError(.ENOSPC), source: source) == .storageFull)
    }

    @Test func conversionChecksForCancellationBetweenChunks() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture("tone", "opus")
        let output = directory.appendingPathComponent("incoming.m4a")
        let (progress, events) = AsyncStream<Void>.makeStream()
        let resumeDecoding = DispatchSemaphore(value: 0)
        let conversion = Task {
            defer { events.finish() }
            try await OggAudiobookConverter.convert(source, to: output) { fraction in
                if fraction < 1 {
                    events.yield()
                    resumeDecoding.wait()
                }
            }
        }
        for await _ in progress {
            conversion.cancel()
            resumeDecoding.signal()
            break
        }
        await #expect(throws: CancellationError.self) { try await conversion.value }
    }

    private func fixture(_ name: String, _ ext: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Resources/AudioFormats"))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
}
