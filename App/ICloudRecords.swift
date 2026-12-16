import Foundation
import InkAndEchoCore

/// One writer per installation. A record can carry other writers' stamps after
/// a merge. Only an actual local edit advances a field, never a sync pass.
/// A nonce makes the ordering total even for two edits in the same clock tick.
struct CloudField<Value: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    let value: Value
    let date: Date
    private let nonce: UUID
    private let initial: Bool?

    init(_ value: Value, at date: Date, previous: Self? = nil, initial: Bool? = nil) {
        if let previous, previous.value == value {
            self = previous
        } else {
            self.value = value
            self.date = previous.map { max(date, $0.date.addingTimeInterval(0.001)) } ?? date
            nonce = UUID()
            self.initial = initial
        }
    }

    func merged(_ other: Self) -> Self {
        if date != other.date { return date > other.date ? self : other }
        return nonce.uuidString > other.nonce.uuidString ? self : other
    }

    /// An initial import is an observation, not an edit. Prefer an actual
    /// edit to any bootstrap copy, even if the importing clock is ahead.
    /// Older records used addedAt as their initial timestamp.
    func mergedImport(_ other: Self, added: Date, otherAdded: Date, rank: (Value) -> Int) -> Self {
        let first = initial ?? (date == added)
        let second = other.initial ?? (other.date == otherAdded)
        if first != second { return first ? other : self }
        if first && value != other.value {
            let a = rank(value), b = rank(other.value)
            if a != b { return a > b ? self : other }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            if let lhs = try? encoder.encode(value), let rhs = try? encoder.encode(other.value), lhs != rhs {
                return lhs.lexicographicallyPrecedes(rhs) ? other : self
            }
        }
        return merged(other)
    }
}

struct CloudAsset: Codable, Equatable, Sendable {
    let digest: String
    let size: Int64
    var isValid: Bool {
        size >= 0 && digest.utf8.count == 64 && digest.utf8.allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }
}

struct CloudBook: Codable, Equatable, Sendable {
    struct Info: Codable, Equatable, Sendable {
        var title, author: String
        var pages: Int
        var added: Date
        var cover: CloudAsset?
    }

    /// Treat an attachment, its sidecars and alignment as one revision. A
    /// winning file set can never pick up timings for a different recording.
    struct Media: Codable, Equatable, Sendable {
        static let sidecars = ["chapters.json", "audio-original-name.txt", "audio-source.json"]
        var ebook: String?
        var audio: String?
        var duration: Double
        var files: [String: CloudAsset]

        var isValid: Bool {
            var allowed: Set<String> = ["alignment.json"]
            if let ebook {
                guard EBookImporterRegistry.supportedExtensions.contains(ebook), files["book." + ebook] != nil else { return false }
                allowed.insert("book." + ebook)
            }
            if let audio {
                guard AudiobookFormat.supportedExtensions.contains(audio), files["audiobook." + audio] != nil else { return false }
                allowed.insert("audiobook." + audio)
                allowed.formUnion(Self.sidecars)
            }
            return duration >= 0 && (ebook != nil || audio != nil) &&
                files.allSatisfy { allowed.contains($0.key) && $0.value.isValid }
        }

        var recording: CloudAsset? { audio.flatMap { files["audiobook." + $0] } }
    }

    struct Note: Codable, Equatable, Sendable {
        let start, end, kind, color, note: String
        let created: Date
        let updated: Date?
        let sharedID: String?
        let quoteStart, quoteEnd: Int?
    }

    struct Page: Codable, Equatable, Sendable {
        let cfi: String
        let page, word: Int
        let globalWord, count: Int?
    }

    struct Playhead: Codable, Equatable, Sendable {
        let seconds: Double
        let recorded: Bool?
    }

    let id: UUID
    var info: CloudField<Info>
    var media: CloudField<Media>
    var notes: [String: CloudField<Note?>]
    var page: CloudField<Page?>
    // Keep clocks separate by recording. Folding A, B and A in any order
    // must keep the newest playhead for the winning attachment.
    var playheads: [String: CloudField<Playhead?>]
    var playhead: CloudField<Playhead?>? { playheads[media.value.recording?.digest ?? ""] }
    var lastRead, positionDate: Date?

    var isValid: Bool {
        guard media.value.isValid, info.value.cover?.isValid != false,
              notes.keys.allSatisfy({ UUID(uuidString: $0)?.uuidString == $0 }),
              playheads.values.allSatisfy({ ($0.value?.seconds ?? 0) >= 0 }) else { return false }
        if let page = page.value {
            guard (0...Int(Int32.max)).contains(page.page), (-1...Int(Int32.max)).contains(page.word) else { return false }
        }
        return true
    }

    func merged(_ other: CloudBook) -> CloudBook {
        let metadata = info.mergedImport(other.info, added: info.value.added, otherAdded: other.info.value.added) {
            ($0.cover == nil ? 0 : 4) + ($0.pages > 0 ? 1 : 0) +
                ($0.title.isEmpty ? 0 : 1) + ($0.author.isEmpty ? 0 : 1)
        }
        let files = media.mergedImport(other.media, added: info.value.added, otherAdded: other.info.value.added) {
            // Preserve a complete recording and map as one coherent set.
            ($0.ebook == nil ? 0 : 32) + ($0.audio == nil ? 0 : 16) +
                ($0.files["alignment.json"] == nil ? 0 : 8) + $0.files.count
        }
        return CloudBook(
            id: id, info: metadata, media: files,
            notes: notes.merging(other.notes) { $0.merged($1) },
            page: page.merged(other.page), playheads: playheads.merging(other.playheads) { $0.merged($1) },
            lastRead: [lastRead, other.lastRead].compactMap { $0 }.max(),
            positionDate: [positionDate, other.positionDate].compactMap { $0 }.max()
        )
    }
}

/// A distinct field per preference. Never export arbitrary defaults, in
/// particular account consent, migration flags, file paths or playback state.
struct CloudSettings: Codable, Sendable, Equatable {
    // nil is a stamped reset. An absent key has never been observed.
    typealias Fields = [String: CloudField<JSONValue?>]
    var values: Fields = [:]
    var apple: Fields = [:]

    func merged(_ other: Self) -> Self {
        CloudSettings(values: values.merging(other.values) { $0.merged($1) },
                      apple: apple.merging(other.apple) { $0.merged($1) })
    }

    func changes(from local: Self) -> Self {
        Self(values: values.filter { $0.value.value != local.values[$0.key]?.value },
             apple: apple.filter { $0.value.value != local.apple[$0.key]?.value })
    }

    var file: LibraryBackupSettingsFile {
        LibraryBackupSettingsFile(values: values.compactMapValues(\.value),
                                  platform: [LibraryBackupSettings.family: apple.compactMapValues(\.value)])
    }

    static func local(_ file: LibraryBackupSettingsFile, previous: CloudPreferences?, remote: Self, now: Date,
                      seeded: [String: JSONValue] = [:]) -> Self {
        func fields(_ current: [String: JSONValue], _ observed: [String: JSONValue],
                    _ prior: Fields, _ pending: Fields, _ incoming: Fields,
                    derived: [String: JSONValue] = [:]) -> Fields {
            var result = prior
            for key in Set(current.keys).union(observed.keys) {
                let value = current[key]
                if let applying = pending[key], applying.value == value ||
                    (applying.value == nil && derived[key] == value) {
                    // A crash between the defaults write and local receipt.
                    result[key] = applying
                } else if previous != nil, observed[key] == nil || previous?.pending != nil,
                          let generated = derived[key], generated == value {
                    // Pinning the theme or migrating on launch is not an edit.
                    continue
                } else if previous != nil, observed[key] == value {
                    // A normalized or unsupported value may never round-trip.
                    continue
                } else if previous == nil, let restored = incoming[key] {
                    result[key] = value == restored.value ? restored :
                        CloudField(value, at: restored.date.addingTimeInterval(-1))
                } else {
                    let seeded = previous == nil && key == "reader.theme" && value == .string("paper")
                    result[key] = CloudField(value, at: seeded ? .distantPast : now, previous: prior[key])
                }
            }
            return result
        }
        var derived = seeded
        if let pin = previous?.themePin, file.values["reader.theme"] == .string(pin) {
            derived["reader.theme"] = .string(pin)
        }
        return Self(values: fields(file.values, previous?.values ?? [:], previous?.record.values ?? [:],
                                   previous?.pending?.values ?? [:], remote.values, derived: derived),
                    apple: fields(file.platform[LibraryBackupSettings.family] ?? [:], previous?.apple ?? [:],
                                  previous?.record.apple ?? [:], previous?.pending?.apple ?? [:], remote.apple))
    }
}

/// Pair the winning cloud clocks with what this installation can actually
/// represent. A pending receipt is durable before the first defaults write.
struct CloudPreferences: Codable, Equatable, Sendable {
    let record: CloudSettings
    let values, apple: [String: JSONValue]
    let pending: CloudSettings?
    let themePin: String?

    init(_ record: CloudSettings, observed: LibraryBackupSettingsFile, pending: CloudSettings? = nil,
         themePin: String? = nil) {
        self.record = record
        self.values = observed.values
        self.apple = observed.platform[LibraryBackupSettings.family] ?? [:]
        self.pending = pending
        self.themePin = themePin
    }
}
