import Foundation

public enum AppAppearancePreference: String, CaseIterable, Identifiable, Sendable {
    case readingTheme
    case light
    case dark
    case matchDevice

    public static let storageKey = ReaderSettingsMigration.legacyThemeKey
    public static let defaultValue: Self = .readingTheme

    public var id: String { rawValue }

    public static func migrate(in defaults: UserDefaults) {
        // Only older versions write "system". A later explicit Match Device
        // uses its own value and will survive subsequent launches.
        if defaults.string(forKey: storageKey) == "system" {
            defaults.set(defaultValue.rawValue, forKey: storageKey)
        }
    }
}
