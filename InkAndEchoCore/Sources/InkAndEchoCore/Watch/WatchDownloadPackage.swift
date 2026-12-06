import CryptoKit
import Foundation

public struct WatchStagedDownload: Sendable {
    public let manifest: WatchDownloadManifest
    fileprivate let directoryURL: URL
}

public struct WatchInstalledDownload: Equatable, Sendable {
    public let manifest: WatchDownloadManifest
    public let directoryURL: URL

    public var audioURL: URL { directoryURL.appendingPathComponent("audio.m4a") }
}

/// One immutable file: eight-byte magic, big-endian UInt32 version and JSON length, JSON, then AAC in its M4A container.
public enum WatchDownloadPackage {
    public enum PackageError: Error, Equatable {
        case invalidHeader
        case unsupportedVersion
        case invalidManifest
        case transferMismatch
        case audioMismatch
        case generationMismatch
        case invalidAudioLength
        case checksumMismatch
        case destinationExists
    }

    private static let magic = Data("ECHOWPKG".utf8)
    private static let version: UInt32 = 1
    private static let maxManifestBytes = 32 * 1_048_576
    private static let chunkBytes = 1_048_576
    private static let stagedPrefix = ".installing-"
    private static let removedPrefix = ".removed-"

    public static func inspectAudio(
        at url: URL, checkCancellation: @Sendable () throws -> Void = {}
    ) throws -> (byteCount: Int64, sha256: String) {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let length = try input.seekToEnd()
        guard let byteCount = Int64(exactly: length), byteCount > 0 else { throw PackageError.invalidAudioLength }
        try input.seek(toOffset: 0)
        let sha256 = try streamAudio(input, into: nil, byteCount: byteCount, checkCancellation: checkCancellation)
        return (byteCount, sha256)
    }

    public static func write(
        manifest: WatchDownloadManifest, audioURL: URL, to destination: URL,
        checkCancellation: @Sendable () throws -> Void = {}
    ) throws {
        try checkCancellation()
        let json = try encodeManifest(manifest)
        let parent = destination.deletingLastPathComponent()
        let manager = FileManager.default
        guard !manager.fileExists(atPath: destination.path) else { throw PackageError.destinationExists }
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(".package-\(UUID().uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        let temporary = staging.appendingPathComponent("package")
        var prefix = magic
        for value in [version.bigEndian, UInt32(json.count).bigEndian] {
            var value = value
            withUnsafeBytes(of: &value) { prefix.append(contentsOf: $0) }
        }
        try prefix.write(to: temporary, options: .withoutOverwriting)

        let input = try FileHandle(forReadingFrom: audioURL)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: temporary)
        defer { try? output.close() }
        _ = try output.seekToEnd()
        try output.write(contentsOf: json)
        let sha256 = try streamAudio(
            input, into: output, byteCount: manifest.audioByteCount, checkCancellation: checkCancellation
        )
        guard sha256 == manifest.audioSHA256 else { throw PackageError.checksumMismatch }
        try output.synchronize()
        try output.close()
        try checkCancellation()
        try manager.moveItem(at: temporary, to: destination)
    }

    public static func readManifest(from package: URL) throws -> WatchDownloadManifest {
        let input = try FileHandle(forReadingFrom: package)
        defer { try? input.close() }
        return try readHeader(from: input).manifest
    }

    public static func stage(
        from package: URL, in root: URL, expectedTransferID: UUID? = nil,
        expectedAudio: WatchAudioIdentity? = nil, expectedGeneration: UInt64? = nil,
        checkCancellation: @Sendable () throws -> Void = {},
        progress: @Sendable (Double) -> Void = { _ in }
    ) throws -> WatchStagedDownload {
        try checkCancellation()
        let input = try FileHandle(forReadingFrom: package)
        defer { try? input.close() }
        let (manifest, json) = try readHeader(from: input)
        if let expectedTransferID, expectedTransferID != manifest.transferID { throw PackageError.transferMismatch }
        if let expectedAudio, expectedAudio != manifest.audio { throw PackageError.audioMismatch }
        if let expectedGeneration, expectedGeneration != manifest.generation { throw PackageError.generationMismatch }

        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let directory = root.appendingPathComponent(stagedPrefix + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            let audio = directory.appendingPathComponent("audio.m4a")
            try Data().write(to: audio, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: audio)
            defer { try? output.close() }
            let sha256 = try streamAudio(
                input, into: output, byteCount: manifest.audioByteCount,
                checkCancellation: checkCancellation, progress: progress
            )
            guard sha256 == manifest.audioSHA256 else { throw PackageError.checksumMismatch }
            try output.synchronize()
            try output.close()
            try checkCancellation()
            let manifestFile = directory.appendingPathComponent("manifest.json")
            try json.write(to: manifestFile, options: .withoutOverwriting)
            try checkCancellation()
            return WatchStagedDownload(manifest: manifest, directoryURL: directory)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    /// Call after the serialized final cancellation and generation check. The directory rename publishes both files together.
    public static func commit(_ staged: WatchStagedDownload) throws -> WatchInstalledDownload {
        let root = staged.directoryURL.deletingLastPathComponent()
        let destination = root.appendingPathComponent(staged.manifest.transferID.uuidString, isDirectory: true)
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            let existing = try readInstalled(at: destination)
            guard existing.manifest == staged.manifest else { throw PackageError.destinationExists }
            discard(staged)
            return existing
        }
        try manager.moveItem(at: staged.directoryURL, to: destination)
        return WatchInstalledDownload(manifest: staged.manifest, directoryURL: destination)
    }

    public static func discard(_ staged: WatchStagedDownload) {
        try? FileManager.default.removeItem(at: staged.directoryURL)
    }

    public static func installed(in root: URL) throws -> [WatchInstalledDownload] {
        try directories(in: root)
            .compactMap { directory in
                let name = directory.lastPathComponent
                guard UUID(uuidString: name) != nil else { return nil }
                return try? readInstalled(at: root.appendingPathComponent(name, isDirectory: true))
            }
            .sorted { $0.manifest.generation > $1.manifest.generation }
    }

    public static func remove(_ download: WatchInstalledDownload) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: download.directoryURL.path) else { return }
        let root = download.directoryURL.deletingLastPathComponent()
        let trash = root.appendingPathComponent(removedPrefix + UUID().uuidString, isDirectory: true)
        try manager.moveItem(at: download.directoryURL, to: trash)
        try? manager.removeItem(at: trash)
    }

    /// Reclaim work interrupted by a crash. Call on launch before starting any new install.
    public static func cleanInterruptedInstalls(in root: URL) throws {
        for directory in try directories(in: root) {
            if directory.lastPathComponent.hasPrefix(stagedPrefix) || directory.lastPathComponent.hasPrefix(removedPrefix) {
                try FileManager.default.removeItem(at: directory)
            }
        }
    }

    private static func directories(in root: URL) throws -> [URL] {
        do {
            return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
    }

    private static func encodeManifest(_ manifest: WatchDownloadManifest) throws -> Data {
        try manifest.validate()
        let json = try JSONEncoder().encode(manifest)
        guard json.count <= maxManifestBytes else { throw PackageError.invalidManifest }
        return json
    }

    private static func decodeManifest(_ data: Data) throws -> WatchDownloadManifest {
        guard let manifest = try? JSONDecoder().decode(WatchDownloadManifest.self, from: data) else {
            throw PackageError.invalidManifest
        }
        try manifest.validate()
        return manifest
    }

    private static func readHeader(from input: FileHandle) throws -> (manifest: WatchDownloadManifest, json: Data) {
        guard let prefix = try input.read(upToCount: 16), prefix.count == 16, prefix.prefix(8) == magic else {
            throw PackageError.invalidHeader
        }
        let packageVersion = prefix[8..<12].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard packageVersion == version else { throw PackageError.unsupportedVersion }
        let manifestBytes = Int(prefix[12..<16].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) })
        guard (1...maxManifestBytes).contains(manifestBytes),
              let data = try input.read(upToCount: manifestBytes), data.count == manifestBytes else {
            throw PackageError.invalidHeader
        }
        let manifest = try decodeManifest(data)
        let audioOffset = UInt64(prefix.count + data.count)
        let length = try input.seekToEnd()
        guard length >= audioOffset, length - audioOffset == UInt64(manifest.audioByteCount) else {
            throw PackageError.invalidAudioLength
        }
        try input.seek(toOffset: audioOffset)
        return (manifest, data)
    }

    private static func readInstalled(at directory: URL) throws -> WatchInstalledDownload {
        let manifestFile = directory.appendingPathComponent("manifest.json")
        let input = try FileHandle(forReadingFrom: manifestFile)
        defer { try? input.close() }
        let length = try input.seekToEnd()
        guard length > 0, length <= UInt64(maxManifestBytes) else { throw PackageError.invalidManifest }
        try input.seek(toOffset: 0)
        guard let json = try input.read(upToCount: Int(length)), json.count == length else {
            throw PackageError.invalidManifest
        }
        let manifest = try decodeManifest(json)
        guard UUID(uuidString: directory.lastPathComponent) == manifest.transferID else {
            throw PackageError.transferMismatch
        }
        let installed = WatchInstalledDownload(manifest: manifest, directoryURL: directory)
        let audio = try installed.audioURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard audio.isRegularFile == true, audio.fileSize.map(Int64.init) == manifest.audioByteCount else {
            throw PackageError.invalidAudioLength
        }
        return installed
    }

    private static func streamAudio(
        _ input: FileHandle, into output: FileHandle?, byteCount: Int64,
        checkCancellation: @Sendable () throws -> Void,
        progress: @Sendable (Double) -> Void = { _ in }
    ) throws -> String {
        var hash = SHA256()
        var remaining = byteCount
        while remaining > 0 {
            try checkCancellation()
            let requested = Int(min(Int64(chunkBytes), remaining))
            guard let data = try input.read(upToCount: requested), !data.isEmpty else {
                throw PackageError.invalidAudioLength
            }
            try output?.write(contentsOf: data)
            hash.update(data: data)
            remaining -= Int64(data.count)
            progress(Double(byteCount - remaining) / Double(byteCount))
        }
        guard (try input.read(upToCount: 1))?.isEmpty != false else { throw PackageError.invalidAudioLength }
        try checkCancellation()
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
