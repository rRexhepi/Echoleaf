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
    func convertsOggToReadableM4A(ext: String, lossless: Bool) async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try fixture("tone", ext)
        let output = directory.appendingPathComponent("converted.m4a")
        try await OggAudiobookConverter.convert(source, to: output, lossless: lossless) { _ in }
        let duration = try AudiobookFormat.readableDuration(of: output, reporting: source)
        #expect(abs(duration - 0.5) < 0.05)
        let reader = try AVAudioFile(forReading: output)
        #expect(reader.processingFormat.channelCount == (ext == "ogg" ? 2 : 1))
        #expect(reader.fileFormat.streamDescription.pointee.mFormatID == (lossless ? kAudioFormatAppleLossless : kAudioFormatMPEG4AAC))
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
            try await OggAudiobookConverter.convert(source, to: output, lossless: false) { fraction in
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
