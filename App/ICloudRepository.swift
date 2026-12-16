import Foundation
import InkAndEchoCore

/// A per-installation ledger records the last *local* observation. It is
/// excluded from device backups and scoped to the account that granted access.
/// The iCloud directory has immutable, SHA-256 addressed assets, one small
/// manifest per (book, installation), and permanent explicit deletion markers.
struct CloudRepository: Sendable {
    let drive: CloudDrive
    let ledger: URL
    let writer: UUID
    var now: @Sendable () -> Date = { Date.now }

    func previous<T: Decodable>(_ name: String, as type: T.Type) throws -> T? {
        let url = ledger.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }

    func save<T: Encodable>(_ value: T, _ name: String) throws {
        try drive.check()
        try saveLocal(value, name)
    }

    // Once the local transaction begins, its receipt must survive even if
    // sync is switched off. Never touch the cloud in this method.
    func saveLocal<T: Encodable>(_ value: T, _ name: String) throws {
        try JSONEncoder().encode(value).write(to: ledger.appendingPathComponent(name), options: .atomic)
    }

    struct Listing: Sendable {
        var groups: [UUID: Set<String>] = [:]
        var assets: [UUID: Set<String>] = [:]
        var settings: Set<String> = []
        var removed: Set<UUID> = []
        var cloud: CloudDrive.Index

        init(_ index: CloudDrive.Index) {
            cloud = index
            for name in index.names {
                let file = name as NSString
                let base = file.deletingPathExtension
                if file.pathExtension == "gone", let id = UUID(uuidString: base), id.uuidString == base {
                    removed.insert(id)
                } else if file.pathExtension == "asset" {
                    let key = String(base.prefix(36))
                    if let id = UUID(uuidString: key), base.hasPrefix(id.uuidString + "_") {
                        assets[id, default: []].insert(name)
                    }
                } else if file.pathExtension == "echo" {
                    let pair = base.components(separatedBy: "_")
                    guard pair.count == 2, UUID(uuidString: pair[1])?.uuidString == pair[1] else { continue }
                    if pair[0] == "settings" { settings.insert(name) }
                    if let id = UUID(uuidString: pair[0]), id.uuidString == pair[0] {
                        groups[id, default: []].insert(name)
                    }
                }
            }
        }
    }

    func list(_ discovered: Set<String>) throws -> Listing {
        try drive.check()
        try FileManager.default.createDirectory(at: ledger, withIntermediateDirectories: true)
        return Listing(try drive.index(discovered: discovered))
    }

    /// A missing book, file, manifest or even a completely empty recovered
    /// SwiftData store is never evidence of deletion. Only an explicit Remove
    /// action publishes a marker. Reimport gets a new Book UUID.
    func deletion(_ id: UUID, requested: Bool, listing: Listing) throws -> Bool {
        let marker = id.uuidString + ".gone"
        if listing.removed.contains(id) {
            try drive.request([marker])
            let _: UUID = try drive.read(marker, merge: { left, _ in left }, validate: { $0 == id })
        } else if requested {
            try drive.publish(id, as: marker)
        } else { return false }
        return true
    }

    func retire(_ id: UUID, listing: Listing) throws -> Bool {
        // Never retire content before the tombstone has reached iCloud.
        if drive.ubiquitous {
            let marker = drive.root.appendingPathComponent(id.uuidString + ".gone")
            guard try marker.resourceValues(forKeys: [.ubiquitousItemIsUploadedKey]).ubiquitousItemIsUploaded == true
            else { return false }
        }
        for name in (listing.groups[id] ?? []).union(listing.assets[id] ?? []) {
            try drive.remove(name)
        }
        try? FileManager.default.removeItem(at: ledger.appendingPathComponent(id.uuidString))
        return true
    }

    func settings(_ file: LibraryBackupSettingsFile, names: Set<String>,
                  seeded: [String: JSONValue] = [:]) throws -> (CloudSettings, CloudSettings, Bool) {
        try drive.request(names)
        var remote = CloudSettings()
        for name in names.sorted() {
            let next: CloudSettings = try drive.read(name, merge: { $0.merged($1) }, validate: { _ in true })
            remote = remote.merged(next)
        }
        let old = try previous("preferences", as: CloudPreferences.self)
        let local = CloudSettings.local(file, previous: old, remote: remote, now: now(), seeded: seeded)
        let observation = CloudPreferences(local, observed: file)
        if old != observation { try save(observation, "preferences") }
        let result = local.merged(remote)
        if result != remote { try drive.publish(result, as: "settings_\(writer.uuidString).echo") }
        return (local, result, result != remote)
    }

    struct Change: Sendable {
        var published = false
        var deferred = false
        var issue: CloudIssue?
        var install: CloudInstall?
    }

    func prepare(_ id: UUID, snapshot: CloudSnapshot?, names: Set<String>, deferInstall: Bool) throws -> Change {
        try drive.check()
        let key = id.uuidString
        let previous = try previous(key, as: CloudObservation.self)
        let local = try snapshot?.observe(previous: previous, now: now())
        if let local, local != previous { try save(local, key) }

        try drive.request(names)
        var remote: CloudBook?
        for name in names.sorted() {
            let next: CloudBook = try drive.read(name, merge: { $0.merged($1) }, validate: { $0.id == id && $0.isValid })
            remote = remote?.merged(next) ?? next
        }

        var change = Change()
        var result = remote
        if let snapshot, let local {
            let book = local.record
            result = book.merged(remote ?? book)
            // A local checkpoint is useful even when an open reader prevents
            // installing the incoming edits. Publish only what we have here.
            if result != remote || book == result {
                change.issue = try ensureAssets(book, snapshot: snapshot, stats: local.stats)
                if result != remote {
                    try drive.publish(book, as: "\(key)_\(writer.uuidString).echo")
                    change.published = true
                }
            }
            if book == result && local.stats.count == book.media.value.files.count { return change }
        }
        guard let result else { return change }
        guard !deferInstall else {
            change.deferred = true
            return change
        }
        change.install = try stage(result, local: local, snapshot: snapshot)
        return change
    }

    private func ensureAssets(_ record: CloudBook, snapshot: CloudSnapshot,
                              stats: [String: CloudFingerprint]) throws -> CloudIssue? {
        var issue: CloudIssue?
        for (name, source) in snapshot.sources where stats[name] != nil {
            guard let asset = record.media.value.files[name] else { throw CloudIssue.changed }
            issue = try drive.upload(asset, for: record.id, from: source) ?? issue
        }
        if let asset = record.info.value.cover, let data = snapshot.cover {
            issue = try drive.upload(asset, for: record.id, data: data) ?? issue
        }
        return issue
    }

    private func stage(_ record: CloudBook, local: CloudObservation?, snapshot: CloudSnapshot?) throws -> CloudInstall {
        let fm = FileManager.default
        let directory = CloudJournal.stage(in: ledger)
        let files = record.media.value.files.filter { name, asset in
            local?.record.media.value.files[name] != asset || local?.stats[name] == nil
        }
        let needsCover = record.info.value.cover != local?.record.info.value.cover
        var assets = Set(files.values.map { CloudDrive.name($0, for: record.id) })
        if needsCover, let cover = record.info.value.cover {
            guard cover.size <= 64 * 1024 * 1024 else { throw CloudIssue.invalid }
            assets.insert(CloudDrive.name(cover, for: record.id))
        }
        try drive.request(assets)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        do {
            for (name, asset) in files {
                try drive.download(asset, for: record.id, to: directory.appendingPathComponent(name))
            }
            var data = snapshot?.cover
            if needsCover {
                data = nil
                if let cover = record.info.value.cover {
                    let url = directory.appendingPathComponent("cover")
                    try drive.download(cover, for: record.id, to: url)
                    data = try Data(contentsOf: url)
                }
            }
            return CloudInstall(record: record, local: local, stage: directory, replacements: Set(files.keys), cover: data)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
    }
}
