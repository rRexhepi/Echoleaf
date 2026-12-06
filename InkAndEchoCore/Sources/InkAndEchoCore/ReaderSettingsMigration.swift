import Foundation

public enum ReaderSettingsMigration {
    public static let legacyThemeKey = "inkandecho.theme"
    public static let legacySizeStepKey = "inkandecho.typographyStep"
    public static let paginatedKey = "inkandecho.paginated"
    public static let themeKey = "inkandecho.reader.theme"
    public static let sizeKey = "inkandecho.reader.size"
    public static let sizeRange: ClosedRange<Double> = 14...32

    private static let legacySizes: [Double] = [14, 15, 16, 17, 19, 21, 23, 25]

    public static func defaultSize(isPhone: Bool) -> Double {
        isPhone ? 18 : 19
    }

    public static func migrate(in defaults: UserDefaults) {
        if defaults.object(forKey: themeKey) == nil {
            let theme: String
            switch defaults.string(forKey: legacyThemeKey) {
            case "dark": theme = "dark"
            case "system": theme = "system"
            default: theme = "paper"
            }
            defaults.set(theme, forKey: themeKey)
        }

        if defaults.object(forKey: sizeKey) == nil,
           let step = defaults.object(forKey: legacySizeStepKey) as? Int {
            let clampedStep = min(max(step, 0), legacySizes.count - 1)
            defaults.set(legacySizes[clampedStep], forKey: sizeKey)
        }
    }
}
