import Foundation
import Testing
@testable import InkAndEchoCore

struct ReaderSettingsMigrationTests {
    @Test func appAppearanceDefaultsToReadingTheme() throws {
        try withDefaults { defaults in
            let preference = AppAppearancePreference.self
            preference.migrate(in: defaults)

            #expect(defaults.object(forKey: preference.storageKey) == nil)
            #expect(preference.defaultValue == .readingTheme)
            #expect(preference.allCases == [.readingTheme, .light, .dark, .matchDevice])
        }
    }

    @Test func appAppearanceMigratesLegacySystemButKeepsExplicitMatchDevice() throws {
        try withDefaults { defaults in
            let preference = AppAppearancePreference.self
            defaults.set("system", forKey: preference.storageKey)

            ReaderSettingsMigration.migrate(in: defaults)
            preference.migrate(in: defaults)

            #expect(defaults.string(forKey: ReaderSettingsMigration.themeKey) == "system")
            #expect(defaults.string(forKey: preference.storageKey) == preference.readingTheme.rawValue)

            defaults.set(preference.matchDevice.rawValue, forKey: preference.storageKey)
            ReaderSettingsMigration.migrate(in: defaults)
            preference.migrate(in: defaults)

            #expect(defaults.string(forKey: ReaderSettingsMigration.themeKey) == "system")
            #expect(defaults.string(forKey: preference.storageKey) == preference.matchDevice.rawValue)
        }
    }

    @Test(arguments: ["light", "dark"])
    func appAppearancePreservesExplicitBrightness(_ raw: String) throws {
        try withDefaults { defaults in
            let preference = AppAppearancePreference.self
            defaults.set(raw, forKey: preference.storageKey)
            preference.migrate(in: defaults)

            #expect(defaults.string(forKey: preference.storageKey) == raw)
        }
    }

    @Test(arguments: ["light", "dark", "system"])
    func copiesExplicitLegacyAppearanceWithoutChangingAppTheme(_ legacy: String) throws {
        try withDefaults { defaults in
            let keys = ReaderSettingsMigration.self
            defaults.set(legacy, forKey: keys.legacyThemeKey)

            keys.migrate(in: defaults)

            #expect(defaults.string(forKey: keys.themeKey) == (legacy == "light" ? "paper" : legacy))
            #expect(defaults.string(forKey: keys.legacyThemeKey) == legacy)
        }
    }

    @Test(arguments: [14.0, 15, 16, 17, 19, 21, 23, 25].enumerated().map { ($0.offset, $0.element) })
    func convertsStoredSizeSteps(_ step: Int, _ size: Double) throws {
        try withDefaults { defaults in
            let keys = ReaderSettingsMigration.self
            defaults.set(step, forKey: keys.legacySizeStepKey)

            keys.migrate(in: defaults)

            #expect(defaults.double(forKey: keys.sizeKey) == size)
        }
    }

    @Test func freshInstallKeepsDeviceSizeAndIndependentPaperDefault() throws {
        try withDefaults { defaults in
            let keys = ReaderSettingsMigration.self
            keys.migrate(in: defaults)
            defaults.set(true, forKey: "inkandecho.hasCompletedOnboarding")
            defaults.set("dark", forKey: keys.legacyThemeKey)
            keys.migrate(in: defaults)

            #expect(defaults.string(forKey: keys.themeKey) == "paper")
            #expect(defaults.object(forKey: keys.sizeKey) == nil)
            #expect(defaults.object(forKey: keys.paginatedKey) == nil)
            #expect(keys.defaultSize(isPhone: true) == 18)
            #expect(keys.defaultSize(isPhone: false) == 19)
        }
    }

    @Test func existingInstallWithoutExplicitAppThemeKeepsSystem() throws {
        try withDefaults { defaults in
            let keys = ReaderSettingsMigration.self
            defaults.set(true, forKey: "inkandecho.hasCompletedOnboarding")

            keys.migrate(in: defaults)

            #expect(defaults.string(forKey: keys.themeKey) == "system")
            #expect(defaults.object(forKey: keys.legacyThemeKey) == nil)
            #expect(defaults.object(forKey: keys.sizeKey) == nil)
        }
    }

    @Test func existingReaderWithOnlyLegacySizeKeepsSystem() throws {
        try withDefaults { defaults in
            let keys = ReaderSettingsMigration.self
            defaults.set(3, forKey: keys.legacySizeStepKey)

            keys.migrate(in: defaults)

            #expect(defaults.string(forKey: keys.themeKey) == "system")
            #expect(defaults.double(forKey: keys.sizeKey) == 17)
        }
    }

    @Test func preservesExistingReaderOverridesAndScrollChoice() throws {
        try withDefaults { defaults in
            let keys = ReaderSettingsMigration.self
            defaults.set("dark", forKey: keys.legacyThemeKey)
            defaults.set(2, forKey: keys.legacySizeStepKey)
            defaults.set(false, forKey: keys.paginatedKey)
            defaults.set("sepia", forKey: keys.themeKey)
            defaults.set(30.0, forKey: keys.sizeKey)

            keys.migrate(in: defaults)

            #expect(defaults.string(forKey: keys.themeKey) == "sepia")
            #expect(defaults.double(forKey: keys.sizeKey) == 30)
            #expect(defaults.object(forKey: keys.paginatedKey) as? Bool == false)
        }
    }

    private func withDefaults(_ body: (UserDefaults) -> Void) throws {
        let name = "ReaderSettingsMigrationTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        body(defaults)
    }
}
