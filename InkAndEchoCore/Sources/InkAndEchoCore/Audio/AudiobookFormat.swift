import AVFoundation
import Foundation
import UniformTypeIdentifiers

public enum AudiobookFormat {
    public static let oggExtensions = ["ogg", "oga", "opus"]
    public static let supportedExtensions = [
        "m4b", "m4a", "m4p", "mp3", "wav", "aac", "flac", "mp4", "aiff", "aif", "aifc", "caf",
    ] + oggExtensions

    public static func isAudioFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return supportedExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .audio) == true
    }

    public static func requiresConversion(_ url: URL) -> Bool {
        oggExtensions.contains(url.pathExtension.lowercased())
    }

    public static func validateExtension(_ url: URL) throws {
        guard supportedExtensions.contains(url.pathExtension.lowercased()) else {
            throw AudiobookFileError.unsupportedFormat(url.pathExtension.lowercased())
        }
    }

    /// Ask for explicit protection evidence before probing readability. The
    /// same MP4 extensions can contain either clear or encrypted audio, and
    /// corrupt containers can fail to report any protection status at all.
    public static func checkProtection(of asset: AVURLAsset, reporting source: URL? = nil) async throws {
        let name = (source ?? asset.url).lastPathComponent
        do {
            if try await asset.load(.hasProtectedContent) {
                throw AudiobookFileError.copyProtected(name)
            }
        } catch let error as AudiobookFileError {
            throw error
        } catch {
            try Task.checkCancellation()
            if AudiobookFileError.isProtectionError(error) {
                throw AudiobookFileError.copyProtected(name)
            }
        }
    }

    /// Use the same reader as playback and read some samples so container
    /// metadata alone cannot make an empty or undecodable file attachable.
    public static func readableDuration(of url: URL, reporting source: URL) throws -> Double {
        do {
            let file = try AVAudioFile(forReading: url)
            let duration = Double(file.length) / file.processingFormat.sampleRate
            guard duration.isFinite, duration > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else {
                throw AudiobookFileError.unreadable(source.lastPathComponent)
            }
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else {
                throw AudiobookFileError.unreadable(source.lastPathComponent)
            }
            return duration
        } catch {
            throw AudiobookFileError.readFailure(error, source: source)
        }
    }
}

public enum AudiobookFileError: LocalizedError, Equatable {
    case unsupportedFormat(String)
    case unsupportedOggCodec(String)
    case unsupportedOggStream(String)
    case copyProtected(String)
    case unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            let format = ext.isEmpty ? "This audio format" : ".\(ext) audio"
            let supported = AudiobookFormat.supportedExtensions.map { ".\($0)" }.joined(separator: ", ")
            return "\(format) isn't supported. Choose \(supported)."
        case .unsupportedOggCodec(let name):
            return "“\(name)” uses an unsupported Ogg codec. Ogg files can contain Vorbis or Opus audio."
        case .unsupportedOggStream(let name):
            return "“\(name)” uses an unsupported sample rate or channel layout."
        case .copyProtected(let name):
            return "“\(name)” is copy-protected (DRM), so it can't be played."
        case .unreadable(let name):
            return "“\(name)” can't be read as audio."
        }
    }

    public static func readFailure(_ error: Error, source: URL) -> AudiobookFileError {
        if let error = error as? AudiobookFileError { return error }
        if isProtectionError(error) { return .copyProtected(source.lastPathComponent) }
        return .unreadable(source.lastPathComponent)
    }

    static func isProtectionError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let error = current {
            if error.domain == AVFoundationErrorDomain,
               [AVError.contentIsProtected.rawValue, AVError.contentIsNotAuthorized.rawValue].contains(error.code) {
                return true
            }
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }
}
