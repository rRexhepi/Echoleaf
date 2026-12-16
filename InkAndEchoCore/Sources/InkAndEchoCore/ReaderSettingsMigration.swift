import Foundation

public enum ReaderSettingsMigration {
    public static let legacyThemeKey = "inkandecho.theme"
    public static let legacySizeStepKey = "inkandecho.typographyStep"
    public static let paginatedKey = "inkandecho.paginated"
    public static let themeKey = "inkandecho.reader.theme"
    public static let sizeKey = "inkandecho.reader.size"
    public static let sizeRange: ClosedRange<Double> = 14...32

    private static let onboardingCompletedKey = "inkandecho.hasCompletedOnboarding"
    private static let legacySizes: [Double] = [14, 15, 16, 17, 19, 21, 23, 25]

    public static func defaultSize(isPhone: Bool) -> Double {
        isPhone ? 18 : 19
    }

    public static func migrate(in defaults: UserDefaults) {
        migrateTheme(in: defaults)

        if defaults.object(forKey: sizeKey) == nil,
           let step = defaults.object(forKey: legacySizeStepKey) as? Int {
            let clampedStep = min(max(step, 0), legacySizes.count - 1)
            defaults.set(legacySizes[clampedStep], forKey: sizeKey)
        }
    }

    /// Stores the reader theme in use when none is stored yet. Leaves the
    /// text size alone.
    public static func migrateTheme(in defaults: UserDefaults) {
        guard defaults.object(forKey: themeKey) == nil else { return }
        defaults.set(derivedTheme(in: defaults), forKey: themeKey)
    }

    static func derivedTheme(in defaults: UserDefaults) -> String {
        let theme: String
        switch defaults.string(forKey: legacyThemeKey) {
        case "light": theme = "paper"
        case "dark": theme = "dark"
        case .some: theme = "system"
        case nil:
            let existingInstall = defaults.bool(forKey: onboardingCompletedKey)
                || defaults.object(forKey: legacySizeStepKey) != nil
                || defaults.object(forKey: paginatedKey) != nil
            theme = existingInstall ? "system" : "paper"
        }
        return theme
    }
}
