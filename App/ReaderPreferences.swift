import InkAndEchoCore
import SwiftUI
import UIKit

enum ReaderTheme: String, CaseIterable, Identifiable {
    case paper, white, sepia, sage, mist, blush, slate, midnight, amberNight, dark, black, system, custom

    var id: String { rawValue }
    var title: String {
        switch self {
        case .paper: "Parchment"
        case .white: "Fresh Snow"
        case .sepia: "Deep Sepia"
        case .sage: "Pale Sage"
        case .mist: "Silver Mist"
        case .blush: "Dusty Rose"
        case .slate: "Blue Slate"
        case .midnight: "Midnight Blue"
        case .amberNight: "Amber Night"
        case .dark: "Warm Charcoal"
        case .black: "Pitch Black"
        case .system: "Match Device"
        case .custom: "Custom"
        }
    }
}

enum ReaderFont: String, CaseIterable, Identifiable {
    case literata, sourceSerif, newYork, atkinson

    var id: String { rawValue }

    var title: String {
        switch self {
        case .literata: "Literata"
        case .sourceSerif: "Source Serif 4"
        case .newYork: "New York"
        case .atkinson: "Atkinson Hyperlegible Next"
        }
    }

    var licenceFolder: String? {
        switch self {
        case .literata: "Literata"
        case .sourceSerif: "SourceSerif4"
        case .newYork: nil
        case .atkinson: "AtkinsonHyperlegibleNext"
        }
    }

    func uiFont(size: CGFloat, italic: Bool = false) -> UIFont {
        #if DEBUG
        _ = Self.validateBundledFonts
        #endif
        if let name = postScriptName(italic: italic), let bundledFont = UIFont(name: name, size: size) {
            return bundledFont
        }

        let system = UIFont.systemFont(ofSize: size)
        var descriptor = system.fontDescriptor
        if self != .atkinson {
            descriptor = descriptor.withDesign(.serif) ?? descriptor
        }
        if italic {
            descriptor = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) ?? descriptor
        }
        return UIFont(descriptor: descriptor, size: size)
    }

    private func postScriptName(italic: Bool) -> String? {
        switch self {
        case .literata: italic ? "Literata-Italic" : "Literata-Regular"
        case .sourceSerif: italic ? "SourceSerif4Italic-Italic" : "SourceSerif4Roman-Regular"
        case .newYork: nil
        case .atkinson: italic ? "AtkinsonHyperlegibleNext-Italic" : "AtkinsonHyperlegibleNext-Regular"
        }
    }

    #if DEBUG
    private static let validateBundledFonts: Void = {
        for font in allCases {
            for italic in [false, true] {
                if let name = font.postScriptName(italic: italic) {
                    assert(UIFont(name: name, size: 18) != nil, "Could not load bundled reader font \(name)")
                }
            }
        }
    }()
    #endif
}

enum ReaderMargins: String, CaseIterable, Identifiable {
    case narrow, normal, wide

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var fraction: CGFloat {
        switch self {
        case .narrow: 0.06
        case .normal: 0.08
        case .wide: 0.12
        }
    }
}

@MainActor
struct ReaderPreferences: DynamicProperty {
    static let sizeRange = ReaderSettingsMigration.sizeRange
    static let lineSpacingOptions: [Double] = [1.2, 1.5, 1.7, 2.0]
    private static let migration: Void = ReaderSettingsMigration.migrate(in: .standard)

    @AppStorage(ReaderSettingsMigration.themeKey) var theme: ReaderTheme = .paper
    @AppStorage(ReaderCustomTheme.storageKey) private var storedCustomColors = ""
    @AppStorage("inkandecho.reader.font") var font: ReaderFont = .literata
    @AppStorage("inkandecho.reader.margins") var margins: ReaderMargins = .normal
    @AppStorage("inkandecho.reader.justify") var justify = false
    @AppStorage("inkandecho.reader.indent") var indent = true
    @AppStorage("inkandecho.reader.dropCap") var dropCap = false
    @AppStorage("inkandecho.reader.lineSpacing") private var storedLineSpacing = 1.5
    @AppStorage(ReaderSettingsMigration.paginatedKey) private var paginated = true
    @AppStorage private var storedSize: Double
    @ScaledMetric(relativeTo: .body) private var bodyScale: CGFloat = 1
    private let defaultSize: Double

    init() {
        Self.migrateIfNeeded()
        #if targetEnvironment(macCatalyst)
        let isPhone = false
        #else
        let isPhone = UIDevice.current.userInterfaceIdiom == .phone
        #endif
        let defaultSize = ReaderSettingsMigration.defaultSize(isPhone: isPhone)
        self.defaultSize = defaultSize
        _storedSize = AppStorage(wrappedValue: defaultSize, ReaderSettingsMigration.sizeKey)
    }

    /// Call during app initialization, before LibraryView can complete onboarding.
    static func migrateIfNeeded() {
        _ = migration
    }

    var savedCustomTheme: ReaderCustomTheme? { ReaderCustomTheme.load(storedCustomColors) }
    var customTheme: ReaderCustomTheme { savedCustomTheme ?? .defaultValue }

    func applyCustomTheme(_ draft: ReaderCustomTheme) {
        guard draft.canSave else { return }
        storedCustomColors = draft.hex
        theme = .custom
    }

    func palette(scheme: ColorScheme) -> ReaderPalette {
        ReaderPalette(theme: theme, scheme: scheme, custom: theme == .custom ? customTheme : .defaultValue)
    }

    var size: Double {
        get { boundedSize(storedSize) }
        nonmutating set { storedSize = boundedSize(newValue) }
    }

    /// Use this size for both the book text and pagination geometry.
    var scaledSize: CGFloat { CGFloat(size) * bodyScale }

    var lineSpacing: Double {
        get { Self.lineSpacingOptions.contains(storedLineSpacing) ? storedLineSpacing : 1.5 }
        nonmutating set { storedLineSpacing = Self.lineSpacingOptions.contains(newValue) ? newValue : 1.5 }
    }

    var scroll: Bool {
        get { !paginated }
        nonmutating set { paginated = !newValue }
    }

    private func boundedSize(_ value: Double) -> Double {
        guard value.isFinite else { return defaultSize }
        return min(max(value, Self.sizeRange.lowerBound), Self.sizeRange.upperBound)
    }
}

/// Observe the scene's appearance above Echoleaf's window-level theme override.
struct ReaderSystemAppearanceObserver: UIViewRepresentable {
    var onChange: (ColorScheme) -> Void

    func makeUIView(context: Context) -> AppearanceView {
        let view = AppearanceView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: AppearanceView, context: Context) {
        view.onChange = onChange
    }

    final class AppearanceView: UIView {
        var onChange: ((ColorScheme) -> Void)?
        private weak var observedScene: UIWindowScene?
        private var registration: (any UITraitChangeRegistration)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            let scene = window?.windowScene
            guard observedScene !== scene else { return }
            if let registration {
                observedScene?.unregisterForTraitChanges(registration)
            }
            observedScene = scene
            registration = scene?.registerForTraitChanges([UITraitUserInterfaceStyle.self]) {
                @MainActor @Sendable [weak self] (_: UIWindowScene, _: UITraitCollection) in
                self?.publishAppearance()
            }
            Task { @MainActor [weak self] in self?.publishAppearance() }
        }

        private func publishAppearance() {
            guard let style = observedScene?.traitCollection.userInterfaceStyle, style != .unspecified else { return }
            onChange?(style == .dark ? .dark : .light)
        }
    }
}
