import Foundation
import Testing
@testable import InkAndEchoCore

@Suite("Library backup merge, settings and pending entries")
struct LibraryBackupMergeTests {
    private let cases: [String: Any]

    init() throws {
        cases = try LibraryBackupFixtures.json("merge-cases.json")
    }

    // MARK: - merge-cases.json: annotations

    /// Paragraphs long enough for every anchor the vectors use.
    private let segments = [
        TextSegment(id: "chapter-1", text: [
            "Alpha beta gamma delta epsilon zeta.",
            "Eta theta iota kappa lambda mu.",
            "Nu xi omicron pi rho sigma.",
            "Tau upsilon phi chi psi omega.",
        ].joined(separator: "\n\n")),
        TextSegment(id: "chapter-2", text: "One two three four five six."),
    ]

    private func paragraph(_ segment: String, _ index: Int) -> String? {
        segments.first { $0.id == segment }.flatMap { ReadAlongText.paragraphs(in: $0.text).dropFirst(index).first }
    }

    private func annotation(_ json: [String: Any]) throws -> BackupAnnotation {
        let anchor = try #require(json["anchor"] as? String).split(separator: "/")
        let range = anchor[2].split(separator: "-").compactMap { Int($0) }
        let segment = String(anchor[0])
        let index = try #require(Int(anchor[1]))
        let text = paragraph(segment, index) ?? "missing paragraph text"
        let utf16 = Array(text.utf16)
        let quote = range[1] <= utf16.count ? String(utf16CodeUnits: Array(utf16[range[0]..<range[1]]), count: range[1] - range[0]) : "zz"
        let shared = SharedAnnotation(
            id: try #require(json["id"] as? String), kind: try #require(AnnotationKind(rawValue: json["kind"] as? String ?? "")),
            color: try #require(AnnotationColor(rawValue: json["color"] as? String ?? "")), note: json["note"] as? String,
            quote: quote, segmentId: segment, paragraphIndex: index, quoteStart: range[0], quoteEnd: range[1],
            createdAt: try #require(WireDate.parse(json["createdAt"] as? String ?? ""))
        )
        return BackupAnnotation(shared, updatedAt: (json["updatedAt"] as? String).flatMap(WireDate.parse))
    }

    private struct Row: Equatable {
        let id: String
        let kind: AnnotationKind
        let color: AnnotationColor
        let note: String?
        let anchor: String
        let createdAt: Date
        let updatedAt: Date?

        init(_ item: BackupAnnotation) {
            id = item.shared.id
            kind = item.shared.kind
            color = item.shared.color
            note = item.shared.note
            anchor = "\(item.shared.segmentId)/\(item.shared.paragraphIndex)/\(item.shared.quoteStart ?? -1)-\(item.shared.quoteEnd ?? -1)"
            createdAt = item.shared.createdAt
            updatedAt = item.updatedAt
        }
    }

    /// Runs the plan on a local list and applies it as the app does.
    private func merge(local: [BackupAnnotation], incoming: [BackupAnnotation], sameBook: Bool = true) -> [BackupAnnotation] {
        let plan = LibraryBackupMerge.planAnnotations(
            incoming: incoming, malformed: 0,
            local: local.map {
                .init(exchangeID: $0.shared.id, kind: $0.shared.kind, color: $0.shared.color, note: $0.shared.note,
                      createdAt: $0.shared.createdAt, updatedAt: $0.updatedAt)
            },
            localShared: local.map(\.shared), segments: segments, sameBook: sameBook
        )
        var result = local
        for update in plan.updates {
            guard let at = result.firstIndex(where: { $0.shared.id == update.exchangeID }) else { continue }
            result[at].shared.kind = update.kind
            result[at].shared.color = update.color
            result[at].shared.note = update.note
            result[at].updatedAt = update.updatedAt
        }
        return result + plan.additions
    }

    @Test func annotationVectors() throws {
        let vectors = try #require(cases["annotations"] as? [[String: Any]])
        #expect(vectors.count == 9)
        for vector in vectors {
            let id = vector["id"] as? String ?? "?"
            let local = try (vector["local"] as? [[String: Any]] ?? []).map(annotation)
            let incoming = try (vector["incoming"] as? [[String: Any]] ?? []).map(annotation)
            let want = try (vector["expect"] as? [[String: Any]] ?? []).map(annotation)
            let got = merge(local: local, incoming: incoming)
            #expect(Set(got.map(\.shared.id)) == Set(want.map(\.shared.id)), "\(id)")
            for row in want {
                #expect(got.first { $0.shared.id == row.shared.id }.map(Row.init) == Row(row), "\(id)")
            }
        }
    }

    @Test func malformedIncomingItemsAreCountedNotFatal() throws {
        let plan = LibraryBackupMerge.planAnnotations(
            incoming: [], malformed: 2, local: [], localShared: [], segments: segments, sameBook: true
        )
        #expect(plan.summary.unplaced == 2)
        #expect(plan.additions.isEmpty)
    }

    // MARK: - places

    @Test func placeVectors() throws {
        let vectors = try #require(cases["places"] as? [[String: Any]])
        #expect(vectors.count == 6)
        for vector in vectors {
            let id = vector["id"] as? String ?? "?"
            let incoming = try #require(vector["incoming"] as? [String: Any])
            let theirs = SyncBackup.Progress(
                wordIndex: try #require(incoming["wordIndex"] as? Int), audioSeconds: incoming["audioSeconds"] as? Double,
                percent: 0, updatedAt: try #require(WireDate.parse(incoming["updatedAt"] as? String ?? ""))
            )
            let localJSON = vector["local"] as? [String: Any]
            let local = localJSON.map {
                LibraryBackupMerge.LocalPlace(wordIndex: $0["wordIndex"] as? Int, audioSeconds: $0["audioSeconds"] as? Double)
            }
            let choice = try #require(LibraryBackupMerge.PlacesChoice(rawValue: vector["choice"] as? String ?? ""))
            let decision = LibraryBackupMerge.placeDecision(
                sameWordList: vector["sameWordList"] as? Bool ?? false, local: local, incoming: theirs, wordCount: 100
            )
            if let shown = vector["choiceShown"] as? Bool { #expect((decision == .differ) == shown, "\(id)") }
            // Which place wins. The stored timestamp is checked through the
            // real restore path in LibraryBackupAppTests.testPlaceVectorsThroughTheRestore.
            let want = vector["expect"] as? [String: Any]
            let kept = localJSON?["wordIndex"] as? Int
            let winner = decision.takesBackup(choice) ? theirs.wordIndex : kept
            #expect(winner == want?["wordIndex"] as? Int, "\(id)")
        }
    }

    @Test func aPlaceKnownToBePastTheStartIsNeverTakenOver() {
        let theirs = SyncBackup.Progress(wordIndex: 40, audioSeconds: nil, percent: 40, updatedAt: .now)
        let older = LibraryBackupMerge.LocalPlace(wordIndex: 0, audioSeconds: 0, pastStart: true)
        #expect(LibraryBackupMerge.placeDecision(sameWordList: true, local: older, incoming: theirs, wordCount: 100) == .differ)
        let start = LibraryBackupMerge.LocalPlace(wordIndex: 0, audioSeconds: 0)
        #expect(LibraryBackupMerge.placeDecision(sameWordList: true, local: start, incoming: theirs, wordCount: 100) == .take)
    }

    @Test func placesCompareAfterClampingToTheLocalWordCount() {
        let far = SyncBackup.Progress(wordIndex: 500, audioSeconds: nil, percent: 100, updatedAt: .now)
        #expect(LibraryBackupMerge.placeDecision(sameWordList: true, local: .init(wordIndex: 100, audioSeconds: nil), incoming: far, wordCount: 100) == .same)
        #expect(LibraryBackupMerge.placeDecision(sameWordList: true, local: .init(wordIndex: 0, audioSeconds: 12), incoming: far, wordCount: 100) == .differ)
        #expect(LibraryBackupMerge.placeDecision(sameWordList: true, local: .init(wordIndex: 3, audioSeconds: nil), incoming: nil, wordCount: 100) == .skip)
    }

    // MARK: - matching

    @Test func matchingVectors() async throws {
        let vectors = try #require(cases["matching"] as? [[String: Any]])
        #expect(vectors.count == 9)
        for vector in vectors {
            let id = vector["id"] as? String ?? "?"
            let backupJSONs = try #require((vector["backupBooks"] as? [[String: Any]]) ?? (vector["backup"] as? [String: Any]).map { [$0] })
            let backups = backupJSONs.enumerated().map { index, json in
                LibraryBackupBook(
                    key: "k\(index)", title: json["title"] as? String ?? "", author: json["author"] as? String ?? "",
                    addedAt: nil, lastReadAt: nil, wordListSha256: json["wordList"] as? String ?? "",
                    ebookFileSha256: json["ebookFileSha256"] as? String, ebookExtension: "epub", audio: nil,
                    hasSync: false, coverExtension: nil
                )
            }
            let localJSON = try #require(vector["local"] as? [[String: Any]])
            var wordLists: [String: String] = [:]
            let local = localJSON.enumerated().map { index, json in
                let localID = json["id"] as? String ?? "local-\(index)"
                wordLists[localID] = json["wordList"] as? String
                return LibraryBackupMerge.LocalBook(
                    id: localID, title: json["title"] as? String ?? "", author: json["author"] as? String ?? "",
                    ebookFileSha256: json["ebookFileSha256"] as? String,
                    ebookSourceSha256: json["ebookSourceSha256"] as? String,
                    lastRead: (json["lastRead"] as? String).flatMap(WireDate.parse),
                    addedAt: (json["addedAt"] as? String).flatMap(WireDate.parse) ?? .distantPast
                )
            }
            var parsed: [String] = []
            let matches = try await LibraryBackupMerge.match(backups, local: local) { book in
                parsed.append(book.id)
                return wordLists[book.id]
            }
            let want = vector["expect"] as? String ?? ""
            if want == "no match" {
                #expect(matches.isEmpty, "\(id)")
            } else if want.hasPrefix("both merge into ") {
                let target = String(want.dropFirst("both merge into ".count).prefix { $0 != " " })
                #expect(backups.map { matches[$0.key] } == backups.map { _ in target }, "\(id)")
            } else if local.contains(where: { $0.id == want }) {
                #expect(matches["k0"] == want, "\(id)")
            } else {
                #expect(matches["k0"] == local.first?.id, "\(id)")
                if want.contains("place and sync skipped") {
                    let sameWordList = wordLists[local[0].id] == backups[0].wordListSha256
                    #expect(!sameWordList, "\(id)")
                    let place = SyncBackup.Progress(wordIndex: 4, audioSeconds: nil, percent: 4, updatedAt: .now)
                    #expect(LibraryBackupMerge.placeDecision(sameWordList: sameWordList, local: nil, incoming: place, wordCount: 100) == .skip)
                }
            }
            // A book is parsed only after the title and author prefilter.
            for localID in parsed {
                let book = try #require(local.first { $0.id == localID })
                #expect(backups.contains { LibraryBackupMerge.normalized(book.title) == LibraryBackupMerge.normalized($0.title) }, "\(id)")
            }
        }
    }

    // MARK: - sync (S1 to S3)

    private func syncFixture() throws -> SyncBackup {
        try SyncBackup.decode(Data(contentsOf: try #require(Bundle.module.url(
            forResource: "sync-backup.inkecho-sync", withExtension: "json", subdirectory: "Resources"
        ))))
    }

    private func audio(_ contents: String = "fixture audio") throws -> (URL, TranscriptCache, URL) {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        let url = directory.appendingPathComponent("audiobook.m4b")
        try Data(contents.utf8).write(to: url)
        return (url, TranscriptCache(directory: directory.appendingPathComponent("cache")), directory)
    }

    @Test func syncVectors() throws {
        let vectors = try #require(cases["sync"] as? [[String: Any]])
        let backup = try syncFixture()
        let input = AlignmentInput(segments: [
            TextSegment(id: "chapter-1", text: "Call me Ishmael."),
            TextSegment(id: "appendix-🌿", text: "Café\u{2009}déjà\u{00A0}vu."),
        ])
        for vector in vectors {
            let id = vector["id"] as? String ?? "?"
            let want = try #require(vector["expect"] as? [String: Any])
            let hasAudio = vector["hasAudio"] as? Bool ?? true
            let verifies = vector["audioVerifies"] as? Bool ?? true
            let (url, cache, directory) = try audio(verifies ? "fixture audio" : "other audio")
            defer { try? FileManager.default.removeItem(at: directory) }
            let digest = try sha256(ofFileAt: url)
            let key = try #require(TranscriptCache.key(audioSHA256: digest, model: "openai_whisper-base.en"))
            if vector["cacheHasEntry"] as? Bool == true {
                try cache.write([AudioWord(text: "mine", startSeconds: 0, endSeconds: 1, confidence: 1)], key: key)
            }
            if !hasAudio || !verifies {
                // S2: the input that makes the app keep the sync waiting is a
                // recording that does not verify (or none). The waiting entry itself
                // is checked by LibraryBackupAppTests (testAudioThatDoesNotVerify...,
                // testFailedArchiveAudioAttachKeepsTheSyncWaiting).
                #expect((want["pending"] as? [String: Any])?["stage"] as? String == "waitingForAudio", "\(id)")
                if hasAudio {
                    #expect(throws: SyncBackupError.audioMismatch) { try backup.verifiedAudioDigest(at: url) }
                    #expect(throws: SyncBackupError.audioMismatch) { try backup.cacheTranscriptIfMissing(forAudioAt: url, cache: cache) }
                    #expect(cache.load(key: key) == nil, "\(id): nothing is cached for audio that does not verify")
                }
                continue
            }
            if vector["localAlignment"] as? Bool == true {
                let written = try backup.cacheTranscriptIfMissing(forAudioAt: url, cache: cache)
                #expect(written == want["cacheWritten"] as? Bool, "\(id)")
                if vector["cacheHasEntry"] as? Bool == true {
                    #expect(cache.load(key: key)?.map(\.text) == ["mine"], "\(id)")
                }
                #expect(want["alignment"] as? String == "local")
            } else {
                let restored = try backup.restore(forAudioAt: url, input: input, cache: cache)
                #expect(restored.alignment.words == backup.alignment.words, "\(id)")
                #expect((cache.load(key: key) != nil) == (want["cacheWritten"] as? Bool), "\(id)")
            }
        }
    }

    // MARK: - settings (applied-settings.json)

    private func freshDefaults() -> (UserDefaults, String) {
        let name = "library-backup-\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    private func dataOnlySettings() throws -> LibraryBackupSettingsFile {
        let reader = try LibraryBackupReader(url: LibraryBackupFixtures.url("data-only.echoleaf-backup"))
        return try #require(try reader.settings())
    }

    private func same(_ stored: Any?, _ json: Any) -> Bool {
        switch json {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            return (stored as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue == number.boolValue } ?? false
        case let number as NSNumber:
            return (stored as? NSNumber).map { CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue == number.doubleValue } ?? false
        case let string as String:
            return stored as? String == string
        default:
            return false
        }
    }

    private let anyCustomColors: @Sendable (String) -> Bool = { $0.split(separator: "/").first?.split(separator: ":").count ?? 0 >= 2 }

    @Test func appliesAndKeepsWhatAppliedSettingsSays() throws {
        let fixture = try LibraryBackupFixtures.json("applied-settings.json")
        let applied = try #require(fixture["appliedOnApple"] as? [String: Any])
        let kept = try #require(fixture["keptOnApple"] as? [String: Any])
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        LibraryBackupSettings.apply(try dataOnlySettings(), to: defaults, canApplyCustomColors: anyCustomColors)
        for (key, value) in applied {
            #expect(same(defaults.object(forKey: key), value), "\(key)")
        }
        let raw = try #require(defaults.string(forKey: LibraryBackup.keptSettingsKey))
        let stored = try #require(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? NSDictionary)
        #expect(stored == kept as NSDictionary)
        // The flutter section is never applied here.
        #expect(defaults.object(forKey: "inkandecho.pageTurnMode") == nil)
    }

    @Test func absentKeysAreUntouchedAndUnappliableValuesKeepTheDevicesValue() throws {
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        defaults.set(1.5, forKey: "inkandecho.reader.lineSpacing")
        defaults.set("sage", forKey: "inkandecho.defaultHighlightColor")
        let file = LibraryBackupSettingsFile(values: ["reader.lineSpacing": .number(1.6), "reader.margins": .string("wide")])
        LibraryBackupSettings.apply(file, to: defaults, canApplyCustomColors: anyCustomColors)
        #expect(defaults.double(forKey: "inkandecho.reader.lineSpacing") == 1.5)
        #expect(defaults.string(forKey: "inkandecho.defaultHighlightColor") == "sage")
        #expect(defaults.string(forKey: "inkandecho.reader.margins") == "wide")

        // The next backup writes the kept value while the device is unchanged...
        var export = LibraryBackupSettings.export(from: defaults, canApplyCustomColors: anyCustomColors)
        #expect(export.values["reader.lineSpacing"] == .number(1.6))
        #expect(export.values["annotations.defaultColor"] == .string("sage"))
        // ...and the device's own value once the user changes it.
        defaults.set(2.0, forKey: "inkandecho.reader.lineSpacing")
        export = LibraryBackupSettings.export(from: defaults, canApplyCustomColors: anyCustomColors)
        #expect(export.values["reader.lineSpacing"] == .number(2.0))
    }

    /// Restoring the app appearance never changes how the reader looks: on a
    /// device whose reader theme is still unset, the theme in use is pinned
    /// first, so a later migration cannot read the restored appearance as it.
    @Test(arguments: [
        (legacy: String?.none, onboarded: false, mode: "dark"),
        (legacy: String?.none, onboarded: true, mode: "dark"),
        (legacy: "light", onboarded: false, mode: "dark"),
        (legacy: "dark", onboarded: false, mode: "light"),
        (legacy: "light", onboarded: false, mode: "reading"),
        (legacy: String?.none, onboarded: true, mode: "system"),
    ])
    func restoringTheAppearanceKeepsTheReaderThemeInUse(legacy: String?, onboarded: Bool, mode: String) throws {
        let (expectedDefaults, expectedName) = freshDefaults()
        let (defaults, name) = freshDefaults()
        defer {
            UserDefaults().removePersistentDomain(forName: expectedName)
            UserDefaults().removePersistentDomain(forName: name)
        }
        for target in [expectedDefaults, defaults] {
            if let legacy { target.set(legacy, forKey: "inkandecho.theme") }
            if onboarded { target.set(true, forKey: "inkandecho.hasCompletedOnboarding") }
        }
        ReaderSettingsMigration.migrate(in: expectedDefaults)
        let inUse = try #require(expectedDefaults.string(forKey: ReaderSettingsMigration.themeKey))

        LibraryBackupSettings.apply(
            LibraryBackupSettingsFile(values: ["appearance.mode": .string(mode)]),
            to: defaults, canApplyCustomColors: anyCustomColors
        )
        let deviceValue = ["reading": "readingTheme", "system": "matchDevice"][mode] ?? mode
        #expect(defaults.string(forKey: "inkandecho.theme") == deviceValue)
        #expect(defaults.string(forKey: ReaderSettingsMigration.themeKey) == inUse)
        ReaderSettingsMigration.migrate(in: defaults)
        #expect(defaults.string(forKey: ReaderSettingsMigration.themeKey) == inUse)
    }

    /// The single exception pins the reader theme only: the old text size
    /// step is not this restore's to migrate.
    @Test func restoringTheAppearanceLeavesTheReaderSizeAlone() throws {
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        defaults.set(3, forKey: ReaderSettingsMigration.legacySizeStepKey)
        LibraryBackupSettings.apply(
            LibraryBackupSettingsFile(values: ["appearance.mode": .string("dark")]),
            to: defaults, canApplyCustomColors: anyCustomColors
        )
        #expect(defaults.object(forKey: ReaderSettingsMigration.sizeKey) == nil)
        #expect(defaults.string(forKey: ReaderSettingsMigration.themeKey) != nil)
    }

    @Test func aBackupThatCarriesTheReaderThemeStillSetsIt() throws {
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        LibraryBackupSettings.apply(
            LibraryBackupSettingsFile(values: ["appearance.mode": .string("dark"), "reader.theme": .string("sepia")]),
            to: defaults, canApplyCustomColors: anyCustomColors
        )
        ReaderSettingsMigration.migrate(in: defaults)
        #expect(defaults.string(forKey: ReaderSettingsMigration.themeKey) == "sepia")
    }

    @Test func aRestoreWithoutTheAppearanceLeavesTheReaderThemeUnset() throws {
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        LibraryBackupSettings.apply(
            LibraryBackupSettingsFile(values: ["reader.margins": .string("wide")]),
            to: defaults, canApplyCustomColors: anyCustomColors
        )
        #expect(defaults.object(forKey: ReaderSettingsMigration.themeKey) == nil)
    }

    /// A reader theme kept for a newer build survives a later restore that
    /// pins the theme in use (section 6).
    @Test func pinningTheReaderThemeKeepsAnEarlierKeptReaderTheme() throws {
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        for values: [String: JSONValue] in [["reader.theme": .string("aurora")], ["appearance.mode": .string("dark")]] {
            LibraryBackupSettings.apply(LibraryBackupSettingsFile(values: values),
                                        to: defaults, canApplyCustomColors: anyCustomColors)
        }
        #expect(defaults.object(forKey: ReaderSettingsMigration.themeKey) != nil)
        #expect(LibraryBackupSettings.export(from: defaults, canApplyCustomColors: anyCustomColors)
            .values["reader.theme"] == .string("aurora"))
        // ...and the device's own value once the user changes it.
        defaults.set("sepia", forKey: ReaderSettingsMigration.themeKey)
        #expect(LibraryBackupSettings.export(from: defaults, canApplyCustomColors: anyCustomColors)
            .values["reader.theme"] == .string("sepia"))
    }

    /// The player runs 0.5 to 2: a rate outside that is kept, not applied.
    @Test func aPlaybackRateThePlayerCannotRunIsKeptNotApplied() throws {
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        defaults.set(1.25, forKey: "inkandecho.playbackRate")
        for rate in [3.0, 0.25, 4.0] {
            LibraryBackupSettings.apply(LibraryBackupSettingsFile(values: ["playback.rate": .number(rate)]),
                                        to: defaults, canApplyCustomColors: anyCustomColors)
            #expect(defaults.double(forKey: "inkandecho.playbackRate") == 1.25, "\(rate)")
            #expect(LibraryBackupSettings.export(from: defaults, canApplyCustomColors: anyCustomColors)
                .values["playback.rate"] == .number(rate))
        }
        for rate in [0.5, 2.0] {
            LibraryBackupSettings.apply(LibraryBackupSettingsFile(values: ["playback.rate": .number(rate)]),
                                        to: defaults, canApplyCustomColors: anyCustomColors)
            #expect(defaults.double(forKey: "inkandecho.playbackRate") == rate)
        }
    }

    @Test func keptSettingsSurviveARestoreThenBackupThenAnotherRestore() throws {
        let (first, firstName) = freshDefaults()
        let (second, secondName) = freshDefaults()
        defer {
            UserDefaults().removePersistentDomain(forName: firstName)
            UserDefaults().removePersistentDomain(forName: secondName)
        }
        let original = try dataOnlySettings()
        LibraryBackupSettings.apply(original, to: first, canApplyCustomColors: anyCustomColors)
        let exported = LibraryBackupSettings.export(from: first, canApplyCustomColors: anyCustomColors)
        #expect(exported.values["reader.futureKnob"] == original.values["reader.futureKnob"])
        #expect(exported.values["reader.customColors"] == .string("F4EFE6:1F1A14:B05A2A/leaf/accent/gilt/futurefield"))
        #expect(exported.platform["flutter"] == original.platform["flutter"])
        #expect(exported.platform["apple"] == original.platform["apple"])
        for (key, value) in original.values where key != "reader.futureKnob" {
            #expect(exported.values[key] == value, "\(key)")
        }

        // A later restore of another backup replaces kept keys one by one and keeps the rest.
        LibraryBackupSettings.apply(exported, to: second, canApplyCustomColors: anyCustomColors)
        LibraryBackupSettings.apply(
            LibraryBackupSettingsFile(values: ["reader.otherFuture": .bool(true)], platform: ["flutter": ["inkandecho.swipeToFlipEnabled": .bool(false)]]),
            to: second, canApplyCustomColors: anyCustomColors
        )
        let again = LibraryBackupSettings.export(from: second, canApplyCustomColors: anyCustomColors)
        #expect(again.values["reader.futureKnob"] == original.values["reader.futureKnob"])
        #expect(again.values["reader.otherFuture"] == .bool(true))
        #expect(again.platform["flutter"] == ["inkandecho.pageTurnMode": .string("slide"), "inkandecho.swipeToFlipEnabled": .bool(false)])
    }

    @Test func exportWritesOnlyKeysPresentAndNeverDeviceOnlyKeys() {
        let (defaults, name) = freshDefaults()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        defaults.set(false, forKey: "inkandecho.paginated")
        defaults.set(true, forKey: "inkandecho.hasCompletedOnboarding")
        defaults.set("2026-12-12T10:00:00.000Z", forKey: LibraryBackup.lastBackupKey)
        let export = LibraryBackupSettings.export(from: defaults, canApplyCustomColors: anyCustomColors)
        #expect(export.values == ["reader.scroll": .bool(true)])
        #expect(export.platform.isEmpty)
    }

    // MARK: - pending entries

    private func sample() throws -> PendingBackupEntry {
        try JSONDecoder().decode(PendingBackupEntry.self, from: Data(contentsOf: LibraryBackupFixtures.url("pending-sample.json")))
    }

    @Test func pendingSampleRoundTripsAndIsFoundByEitherHash() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        let entry = try sample()
        #expect(entry.stage == .waitingForEbook && entry.placesChoice == .keepMine && entry.bookId == nil)
        let reencoded = try JSONSerialization.jsonObject(with: LibraryBackup.encoder().encode(entry)) as? NSDictionary
        #expect(reencoded == (try LibraryBackupFixtures.json("pending-sample.json")) as NSDictionary)

        let state = LibraryBackupState(place: .init(wordIndex: 4, audioSeconds: nil, percent: 28, updatedAt: .now))
        let item = try store.save(entry, state: state, syncData: nil, cover: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
        #expect(item.folder.lastPathComponent == entry.fingerprint.wordListSha256)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: item.folder.path)) == ["pending.json", "state.json", "cover.png"])
        #expect(store.waitingForEbook(wordListSha256: entry.fingerprint.wordListSha256, ebookFileSha256: nil).count == 1)
        #expect(store.waitingForEbook(wordListSha256: String(repeating: "0", count: 64), ebookFileSha256: entry.fingerprint.ebookFileSha256).count == 1)
        #expect(store.waitingForEbook(wordListSha256: String(repeating: "0", count: 64), ebookFileSha256: nil).isEmpty)
        #expect(item.state().place?.wordIndex == 4)
    }

    @Test func aSecondBackupMergesNewerEditsAndKeepsTheFirstSync() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        let base = try sample()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func note(_ id: String, _ text: String, updated: Date?) -> BackupAnnotation {
            BackupAnnotation(SharedAnnotation(
                id: id, kind: .note, color: .amber, note: text, quote: "Some", segmentId: "chapter-1",
                paragraphIndex: 0, quoteStart: 0, quoteEnd: 4, createdAt: t0
            ), updatedAt: updated)
        }
        try store.save(base, state: .init(annotations: [note("a", "old", updated: t0.addingTimeInterval(10)), note("b", "kept", updated: nil)],
                                          place: .init(wordIndex: 9, audioSeconds: nil, percent: 50, updatedAt: t0.addingTimeInterval(100))),
                       syncData: Data("first".utf8), cover: nil)
        var later = base
        later.backupCreatedAt = base.backupCreatedAt.addingTimeInterval(60)
        later.placesChoice = .useBackup
        let item = try store.save(later, state: .init(annotations: [note("a", "new", updated: t0.addingTimeInterval(20)), note("c", "added", updated: nil)],
                                                      place: .init(wordIndex: 3, audioSeconds: nil, percent: 20, updatedAt: t0.addingTimeInterval(50))),
                                  syncData: Data("second".utf8), cover: nil)
        let state = item.state()
        #expect(state.annotations.map(\.shared.id) == ["a", "b", "c"])
        #expect(state.annotations[0].shared.note == "new")
        #expect(state.place?.wordIndex == 9)
        #expect(try item.syncData() == Data("first".utf8))
        #expect(item.entry.placesChoice == .useBackup)
        #expect(store.all().count == 1)
    }

    @Test func mergingKeepsAnUnreadableSync() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        let entry = try sample()
        let item = try store.save(entry, state: .init(), syncData: nil, cover: nil)
        try FileManager.default.createSymbolicLink(at: item.syncURL, withDestinationURL: item.syncURL)

        #expect(throws: LibraryBackupError.pendingFromNewerVersion) {
            try store.save(entry, state: .init(), syncData: Data("replacement".utf8), cover: nil)
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: item.syncURL.path) == item.syncURL.path)
    }

    @Test func movingToAudioKeepsAnUnreadableSync() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        let item = try store.save(sample(), state: .init(), syncData: nil, cover: nil)
        try FileManager.default.createSymbolicLink(at: item.syncURL, withDestinationURL: item.syncURL)

        #expect(throws: (any Error).self) {
            try store.waitForAudio(item, bookID: UUID().uuidString, reason: nil)
        }
        #expect(store.all().map(\.entry.stage) == [.waitingForEbook])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: item.syncURL.path) == item.syncURL.path)
    }

    @Test func entriesApplyOldestFirstAndTurnIntoWaitingForAudio() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        var older = try sample()
        older.fingerprint = .init(wordListSha256: String(repeating: "1", count: 64), ebookFileSha256: String(repeating: "f", count: 64))
        older.backupCreatedAt = Date(timeIntervalSince1970: 1_700_000_000)
        var newer = try sample()
        newer.fingerprint.ebookFileSha256 = String(repeating: "f", count: 64)
        try store.save(newer, state: .init(), syncData: nil, cover: nil)
        try store.save(older, state: .init(), syncData: Data("sync".utf8), cover: nil)
        let found = store.waitingForEbook(wordListSha256: newer.fingerprint.wordListSha256, ebookFileSha256: String(repeating: "f", count: 64))
        #expect(found.map(\.entry.backupCreatedAt) == [older.backupCreatedAt, newer.backupCreatedAt])

        let bookID = UUID()
        let waiting = try store.waitForAudio(found[0], bookID: bookID.uuidString, reason: nil)
        #expect(waiting.folder.lastPathComponent == "book-\(bookID.uuidString.lowercased())")
        #expect(try store.waitingForAudio(bookID: bookID.uuidString)?.syncData() == Data("sync".utf8))
        #expect(store.all().count == 2)
        store.remove(found[1])
        #expect(store.all().map(\.entry.stage) == [.waitingForAudio])
        store.removeAll()
        #expect(store.all().isEmpty)
    }

    @Test func unsafeFolderNamesAreRefused() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        var entry = try sample()
        entry.fingerprint.wordListSha256 = "../escape"
        #expect(throws: LibraryBackupError.notValid) { try store.save(entry, state: nil, syncData: nil, cover: nil) }
        entry.stage = .waitingForAudio
        entry.bookId = "../../x"
        #expect(throws: LibraryBackupError.notValid) { try store.save(entry, state: nil, syncData: nil, cover: nil) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func aFolderThisBuildCannotReadIsLeftAlone() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        let entry = try sample()
        let folder = directory.appendingPathComponent(entry.fingerprint.wordListSha256, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let later = Data(#"{"pendingVersion":2,"stage":"waitingForSomethingNew","title":"Fixture Two"}"#.utf8)
        try later.write(to: folder.appendingPathComponent("pending.json"))
        try Data("later sync".utf8).write(to: folder.appendingPathComponent("sync.inkecho-sync.json"))
        #expect(store.all().isEmpty)
        #expect(throws: LibraryBackupError.self) {
            try store.save(entry, state: LibraryBackupState(), syncData: Data("mine".utf8), cover: nil)
        }
        #expect(try Data(contentsOf: folder.appendingPathComponent("pending.json")) == later)
        #expect(try Data(contentsOf: folder.appendingPathComponent("sync.inkecho-sync.json")) == Data("later sync".utf8))
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [folder.lastPathComponent])
    }

    @Test func anEntryWithAnUnreadableStateIsNeverOverwritten() throws {
        let directory = try LibraryBackupFixtures.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PendingBackupStore(root: directory)
        let entry = try sample()
        let first = try store.save(entry, state: .init(place: .init(wordIndex: 4, audioSeconds: nil, percent: 28, updatedAt: .now)),
                                   syncData: nil, cover: nil)
        let later = Data("{ damaged".utf8)
        try later.write(to: first.stateURL)
        #expect(throws: LibraryBackupError.pendingFromNewerVersion) {
            try store.save(entry, state: LibraryBackupState(), syncData: nil, cover: nil)
        }
        #expect(throws: LibraryBackupError.pendingFromNewerVersion) {
            try store.save(entry, state: nil, syncData: nil, cover: nil)
        }
        #expect(try Data(contentsOf: first.stateURL) == later)
    }
}
