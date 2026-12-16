import Foundation

/// Maps this device's preferences to `settings.json` and back (section 6).
/// What this build cannot apply is kept and written out again by the next
/// backup, so a round trip through this device loses nothing.
public enum LibraryBackupSettings {
    public static let family = "apple"

    /// The value a canonical key takes from the device and gives back.
    typealias Codec = (read: @Sendable (Any) -> JSONValue?, write: @Sendable (JSONValue) -> Any?)

    struct Mapping {
        let canonical: String
        let deviceKey: String
        let read: @Sendable (Any) -> JSONValue?
        let write: @Sendable (JSONValue) -> Any?
    }

    static func names(_ pairs: [(String, String)]) -> Codec {
        let toCanonical = Dictionary(uniqueKeysWithValues: pairs.map { ($0.1, $0.0) })
        let toDevice = Dictionary(uniqueKeysWithValues: pairs)
        return (
            { ($0 as? String).flatMap { toCanonical[$0] }.map(JSONValue.string) },
            { $0.stringValue.flatMap { toDevice[$0] } }
        )
    }

    static func same(_ values: [String]) -> Codec {
        names(values.map { ($0, $0) })
    }

    static let bool: Codec = (
        { value in (value as? NSNumber).flatMap { CFGetTypeID($0) == CFBooleanGetTypeID() ? JSONValue.bool($0.boolValue) : nil } },
        { $0.boolValue }
    )

    static func number(_ accepts: @escaping @Sendable (Double) -> Bool) -> Codec {
        (
            { value in
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite else { return nil }
                return .number(number.doubleValue)
            },
            { value in value.numberValue.flatMap { accepts($0) ? $0 : nil } }
        )
    }

    static func mapping(_ canonical: String, _ deviceKey: String,
                        _ codec: Codec) -> Mapping {
        Mapping(canonical: canonical, deviceKey: deviceKey, read: codec.read, write: codec.write)
    }

    static let lineSpacings: [Double] = [1.2, 1.5, 1.7, 2.0]

    /// The canonical table for the Apple family. `reader.customColors`
    /// is checked by the caller's parser.
    static func mappings(canApplyCustomColors: @escaping @Sendable (String) -> Bool) -> [Mapping] {
        [
            mapping("appearance.mode", "inkandecho.theme",
                    names([("reading", "readingTheme"), ("light", "light"), ("dark", "dark"), ("system", "matchDevice")])),
            mapping("reader.theme", "inkandecho.reader.theme", same([
                "paper", "white", "sepia", "sage", "mist", "blush", "slate", "midnight", "amberNight", "dark",
                "black", "system", "custom",
            ])),
            Mapping(
                canonical: "reader.customColors", deviceKey: "inkandecho.reader.customColors",
                read: { ($0 as? String).map(JSONValue.string) },
                write: { $0.stringValue.flatMap { canApplyCustomColors($0) ? $0 : nil } }
            ),
            mapping("reader.font", "inkandecho.reader.font", same(["literata", "sourceSerif", "newYork", "atkinson"])),
            mapping("reader.size", "inkandecho.reader.size", number { ReaderSettingsMigration.sizeRange.contains($0) }),
            mapping("reader.lineSpacing", "inkandecho.reader.lineSpacing", number { lineSpacings.contains($0) }),
            mapping("reader.margins", "inkandecho.reader.margins", same(["narrow", "normal", "wide"])),
            mapping("reader.twoPages", "inkandecho.reader.twoPages",
                    names([("auto", "Auto"), ("always", "Always"), ("never", "Never")])),
            mapping("reader.justify", "inkandecho.reader.justify", bool),
            mapping("reader.indent", "inkandecho.reader.indent", bool),
            mapping("reader.dropCap", "inkandecho.reader.dropCap", bool),
            Mapping(
                canonical: "reader.scroll", deviceKey: ReaderSettingsMigration.paginatedKey,
                read: { bool.read($0).flatMap { $0.boolValue.map { JSONValue.bool(!$0) } } },
                write: { $0.boolValue.map { !$0 } }
            ),
            mapping("readAlong.mode", "inkandecho.readAlongMode", same(["off", "word", "sentence"])),
            mapping("alignment.choice", "inkandecho.alignmentChoice", same(AlignmentChoice.allCases.map(\.rawValue))),
            // AudioEngine.minRate...maxRate, which the Flutter half accepts too.
            mapping("playback.rate", "inkandecho.playbackRate", number { $0 >= 0.5 && $0 <= 2.0 }),
            mapping("annotations.defaultColor", "inkandecho.defaultHighlightColor",
                    same(AnnotationColor.allCases.map(\.rawValue))),
        ]
    }

    /// Raw keys of this family's own section, with the check a value must pass.
    static let platformKeys: [String: @Sendable (Any) -> Bool] = [
        "inkandecho.backgroundAudio": { bool.read($0) != nil },
        "inkandecho.animationsEnabled": { bool.read($0) != nil },
        "inkandecho.showDuoCover": { bool.read($0) != nil },
        "inkandecho.librarySort": { ["lastRead", "added", "title"].contains($0 as? String ?? "") },
    ]

    // MARK: - The kept store

    struct Kept: Codable, Equatable {
        struct Value: Codable, Equatable {
            var value: JSONValue
            var deviceValueAtRestore: JSONValue?

            func encode(to encoder: any Encoder) throws {
                var values = encoder.container(keyedBy: CodingKeys.self)
                try values.encode(value, forKey: .value)
                try values.encodeIfPresent(deviceValueAtRestore, forKey: .deviceValueAtRestore)
            }
        }

        var values: [String: Value] = [:]
        var platform: [String: [String: JSONValue]] = [:]

        init() {}

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            values = (try? container.decodeIfPresent([String: Value].self, forKey: .values)) ?? [:]
            platform = (try? container.decodeIfPresent([String: [String: JSONValue]].self, forKey: .platform)) ?? [:]
        }

        private enum CodingKeys: String, CodingKey { case values, platform }
    }

    static func kept(in defaults: UserDefaults) -> Kept {
        guard let raw = defaults.string(forKey: LibraryBackup.keptSettingsKey),
              let kept = try? JSONDecoder().decode(Kept.self, from: Data(raw.utf8)) else { return Kept() }
        return kept
    }

    static func store(_ kept: Kept, in defaults: UserDefaults) {
        guard let data = try? LibraryBackup.encoder().encode(kept) else { return }
        defaults.set(String(decoding: data, as: UTF8.self), forKey: LibraryBackup.keptSettingsKey)
    }

    // MARK: - Export and apply

    /// What the next backup writes: every key present on the device, kept
    /// values the user has not changed since, and the other family's keys.
    public static func export(
        from defaults: UserDefaults, canApplyCustomColors: @escaping @Sendable (String) -> Bool
    ) -> LibraryBackupSettingsFile {
        let kept = kept(in: defaults)
        var file = LibraryBackupSettingsFile()
        var known = Set<String>()
        for mapping in mappings(canApplyCustomColors: canApplyCustomColors) {
            known.insert(mapping.canonical)
            let device = defaults.object(forKey: mapping.deviceKey).flatMap(mapping.read)
            if let entry = kept.values[mapping.canonical], device == entry.deviceValueAtRestore {
                file.values[mapping.canonical] = entry.value
            } else if let device {
                file.values[mapping.canonical] = device
            }
        }
        for (key, entry) in kept.values where !known.contains(key) {
            file.values[key] = entry.value
        }
        var own: [String: JSONValue] = kept.platform[family] ?? [:]
        for (key, accepts) in platformKeys {
            if let value = defaults.object(forKey: key), accepts(value), let json = JSONValue(propertyList: value) {
                own[key] = json
            }
        }
        if !own.isEmpty { file.platform[family] = own }
        for (other, keys) in kept.platform where other != family && !keys.isEmpty {
            file.platform[other] = keys
        }
        return file
    }

    /// Only an explicit sync reset can remove a preference. Use the same
    /// allowlist as a manual restore, including for platform-specific keys.
    public static func resetSynced(_ keys: Set<String>, apple: Set<String>, in defaults: UserDefaults) {
        guard !keys.isEmpty || !apple.isEmpty else { return }
        var kept = kept(in: defaults)
        let old = kept
        for mapping in mappings(canApplyCustomColors: { _ in false }) where keys.contains(mapping.canonical) {
            defaults.removeObject(forKey: mapping.deviceKey)
        }
        for key in keys { kept.values[key] = nil }
        for key in apple {
            if platformKeys[key] != nil { defaults.removeObject(forKey: key) }
            kept.platform[family]?[key] = nil
        }
        if kept != old { store(kept, in: defaults) }
    }

    /// The only additional value produced by applying this file. Sync
    /// records it before writing defaults so recovery can recognize the pin.
    public static func themePin(for file: LibraryBackupSettingsFile, in defaults: UserDefaults) -> String? {
        guard let mode = file.values["appearance.mode"],
              defaults.object(forKey: ReaderSettingsMigration.themeKey) == nil else { return nil }
        let table = mappings(canApplyCustomColors: { _ in false })
        guard table.first(where: { $0.canonical == "appearance.mode" })?.write(mode) != nil,
              file.values["reader.theme"].flatMap({ value in
                  table.first(where: { $0.canonical == "reader.theme" })?.write(value)
              }) == nil else { return nil }
        return ReaderSettingsMigration.derivedTheme(in: defaults)
    }

    /// Applies what this build knows and keeps the rest. A key absent from
    /// the backup is left as it is. Writing through `UserDefaults` updates
    /// every `@AppStorage` view that reads the key.
    public static func apply(
        _ file: LibraryBackupSettingsFile, to defaults: UserDefaults,
        canApplyCustomColors: @escaping @Sendable (String) -> Bool
    ) {
        var kept = kept(in: defaults)
        let table = Dictionary(
            uniqueKeysWithValues: mappings(canApplyCustomColors: canApplyCustomColors).map { ($0.canonical, $0) }
        )
        // Restoring the app appearance must not change how the reader looks:
        // an unset reader theme is derived from the appearance key, so the
        // theme in use is pinned before that key is written, unless the
        // backup carries a reader theme of its own.
        if let pin = themePin(for: file, in: defaults) {
            defaults.set(pin, forKey: ReaderSettingsMigration.themeKey)
            // The pin is not the user's change: an earlier restore's kept reader theme stays kept.
            kept.values["reader.theme"]?.deviceValueAtRestore =
                defaults.string(forKey: ReaderSettingsMigration.themeKey).map(JSONValue.string)
        }
        for (key, value) in file.values {
            if let mapping = table[key], let raw = mapping.write(value) {
                defaults.set(raw, forKey: mapping.deviceKey)
                kept.values[key] = nil
            } else {
                let device = table[key].flatMap { mapping in defaults.object(forKey: mapping.deviceKey).flatMap(mapping.read) }
                kept.values[key] = .init(value: value, deviceValueAtRestore: device)
            }
        }
        for (other, keys) in file.platform {
            if other == family {
                for (key, value) in keys {
                    if let accepts = platformKeys[key], let raw = value.propertyList, accepts(raw) {
                        defaults.set(raw, forKey: key)
                        kept.platform[family]?[key] = nil
                    } else {
                        // A key this build does not know, or a value it cannot
                        // use (a newer build's sort order): kept, never dropped.
                        kept.platform[family, default: [:]][key] = value
                    }
                }
            } else {
                kept.platform[other, default: [:]].merge(keys) { _, new in new }
            }
        }
        kept.platform = kept.platform.filter { !$0.value.isEmpty }
        store(kept, in: defaults)
    }
}
