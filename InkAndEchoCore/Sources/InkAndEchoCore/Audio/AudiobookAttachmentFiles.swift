import Darwin
import Foundation

/// Installs a prepared audiobook and its sidecars beside the ebook. The caller
/// persists its book updates inside the same synchronous rollback boundary.
public enum AudiobookAttachmentFiles {
    private static let preparationPrefix = "attach-preparing-"

    public static func preparationDirectory(in bookDirectory: URL) -> URL {
        bookDirectory.appendingPathComponent(preparationPrefix + UUID().uuidString, isDirectory: true)
    }

    /// Only preparation directories can be discarded here. A rollback
    /// directory may contain the last copy of the previous attachment.
    public static func discardAbandonedPreparations(in bookDirectory: URL, keeping active: Set<URL>) {
        let files = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        let directory = bookDirectory.resolvingSymlinksInPath()
        guard let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys)) else { return }
        let activeNames = Set(active.map(\.lastPathComponent))
        for entry in entries {
            let name = entry.lastPathComponent
            guard name.hasPrefix(preparationPrefix),
                  UUID(uuidString: String(name.dropFirst(preparationPrefix.count))) != nil,
                  !activeNames.contains(name),
                  let values = try? entry.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink == false else { continue }
            try? files.removeItem(at: entry)
        }
    }

    /// Retire older audio after the new attachment has been committed.
    public static func removeSupersededAudio(beside attachedAudio: URL) {
        let files = FileManager.default
        let directory = attachedAudio.deletingLastPathComponent().resolvingSymlinksInPath()
        guard let entries = try? files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        let name = attachedAudio.lastPathComponent
        // APFS can retain the old casing when rename replaces an entry.
        // Prefer the exact name so a separate legacy file can still be retired.
        let exactNameIsListed = entries.contains { $0.lastPathComponent == name }
        for entry in entries where entry.lastPathComponent.hasPrefix("audiobook.") {
            let entryName = entry.lastPathComponent
            let isAttached = exactNameIsListed ? entryName == name : entryName.caseInsensitiveCompare(name) == .orderedSame
            if !isAttached { try? files.removeItem(at: entry) }
        }
    }

    public static func install(
        audio: URL, at destination: URL, sidecars: [(source: URL?, destination: URL)],
        persist: () throws -> Void
    ) throws {
        try Task.checkCancellation()
        let files = FileManager.default
        let backup = destination.deletingLastPathComponent()
            .appendingPathComponent("attach-backup-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: backup, withIntermediateDirectories: false)
        var discardBackup = true
        defer { if discardBackup { try? files.removeItem(at: backup) } }

        let oldAudio = backup.appendingPathComponent(destination.lastPathComponent)
        let replacingAudio = files.fileExists(atPath: destination.path)
        if replacingAudio { try files.linkItem(at: destination, to: oldAudio) }

        var retired: [(original: URL, backup: URL)] = []
        var installed: [URL] = []
        var installedAudio = false
        do {
            // Retire old alignment and source metadata before replacing the
            // audio so a process exit cannot pair them with the new file.
            for (_, original) in sidecars where files.fileExists(atPath: original.path) {
                let saved = backup.appendingPathComponent(original.lastPathComponent)
                try files.moveItem(at: original, to: saved)
                retired.append((original, saved))
            }
            try renameItem(from: audio, to: destination)
            installedAudio = true
            for (source, target) in sidecars {
                guard let source else { continue }
                try files.moveItem(at: source, to: target)
                installed.append(target)
            }
            try persist()
        } catch {
            do {
                if installedAudio {
                    if replacingAudio {
                        try renameItem(from: oldAudio, to: destination)
                    } else {
                        try files.removeItem(at: destination)
                    }
                }
                for target in installed.reversed() { try files.removeItem(at: target) }
                for (original, saved) in retired.reversed() { try files.moveItem(at: saved, to: original) }
            } catch {
                // Keep available originals on disk if the filesystem also
                // refuses the rollback.
                discardBackup = false
                throw error
            }
            throw error
        }
    }

    private static func renameItem(from source: URL, to destination: URL) throws {
        let result = source.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation { destinationPath in
                Darwin.rename(sourcePath, destinationPath)
            }
        }
        if result != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
