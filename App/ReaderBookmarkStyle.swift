import SwiftUI
import UIKit

/// How a reading theme's bookmarks look: the ribbon's end, its colour and its
/// finish, resolved against the page so every colour keeps 3:1.
struct ReaderBookmarkStyle: Equatable {
    enum Tip: String, CaseIterable, Identifiable {
        case forked, pointed, straight, leaf

        var id: String { rawValue }
        var title: String {
            switch self {
            case .forked: "Forked"
            case .pointed: "Pointed"
            case .straight: "Straight"
            case .leaf: "Leaf"
            }
        }
    }

    enum Finish: String, CaseIterable, Identifiable {
        case silk, flat, gilt

        var id: String { rawValue }
        var title: String {
            switch self {
            case .silk: "Silk"
            case .flat: "Flat"
            case .gilt: "Gilt"
            }
        }
    }

    struct Swatch: Identifiable, Equatable {
        let name: String
        let rgb: UInt32
        var id: UInt32 { rgb }
    }

    struct Stop: Equatable {
        let rgb: UInt32
        let location: CGFloat
    }

    static let oxblood = Swatch(name: "Oxblood", rgb: 0x8E2F2A)
    static let navy = Swatch(name: "Navy", rgb: 0x2E4A7A)
    static let leather = Swatch(name: "Saddle Leather", rgb: 0x7A4B22)
    static let forest = Swatch(name: "Forest", rgb: 0x42603C)
    static let slateBlue = Swatch(name: "Slate Blue", rgb: 0x3B566E)
    static let berry = Swatch(name: "Berry", rgb: 0x804C5D)
    static let paleGold = Swatch(name: "Gold", rgb: 0xF0C174)
    static let gold = Swatch(name: "Gold", rgb: 0xEBC177)
    static let copper = Swatch(name: "Copper", rgb: 0xD08A3E)
    static let antiqueGold = Swatch(name: "Antique Gold", rgb: 0xD4A15A)
    static let dimAmber = Swatch(name: "Dim Amber", rgb: 0xB8873F)

    /// The colours the Custom theme offers beside its own accent.
    static let swatches: [Swatch] = [oxblood, navy, leather, forest, slateBlue, berry, gold, copper]

    let tip: Tip
    let finish: Finish
    /// The colour as drawn: the chosen one, moved just far enough to keep 3:1 on the page.
    let color: UInt32
    /// What VoiceOver calls the colour.
    let colorName: String
    let paper: UInt32

    init(tip: Tip, color: UInt32, colorName: String, finish: Finish, paper: UInt32) {
        self.tip = tip
        self.finish = finish
        self.color = ReaderCustomTheme.readable(color, against: paper, minimum: Self.minimumContrast)
        self.colorName = colorName
        self.paper = paper
    }

    static let minimumContrast = 3.0

    /// The built-in themes' bookmarks. Match Device follows the theme it shows; Custom has its own.
    static func builtIn(_ theme: ReaderTheme) -> (tip: Tip, swatch: Swatch, finish: Finish)? {
        switch theme {
        case .paper: (.forked, oxblood, .silk)
        case .white: (.forked, navy, .silk)
        case .sepia: (.straight, leather, .flat)
        case .sage: (.leaf, forest, .silk)
        case .mist: (.pointed, slateBlue, .silk)
        case .blush: (.pointed, berry, .silk)
        case .slate: (.straight, paleGold, .gilt)
        case .midnight: (.forked, gold, .gilt)
        case .amberNight: (.straight, copper, .flat)
        case .dark: (.forked, antiqueGold, .flat)
        case .black: (.pointed, dimAmber, .flat)
        case .system, .custom: nil
        }
    }

    /// The style a theme draws. Match Device follows Parchment or Warm Charcoal, as its colours do.
    static func resolve(_ theme: ReaderTheme, scheme: ColorScheme, custom: ReaderCustomTheme = .defaultValue) -> Self {
        let shown = theme == .system ? (scheme == .dark ? ReaderTheme.dark : .paper) : theme
        let palette = ReaderPalette(theme: shown, scheme: scheme, custom: custom)
        let paper = ReaderCustomTheme.rgb(palette.paper)
        if let entry = builtIn(shown) {
            return Self(tip: entry.tip, color: entry.swatch.rgb, colorName: entry.swatch.name, finish: entry.finish, paper: paper)
        }
        return Self(tip: .forked, color: ReaderCustomTheme.rgb(palette.accent), colorName: "Accent", finish: .silk, paper: paper)
    }

    var uiColor: UIColor { ReaderPalette.uiColor(color) }
    var swiftUIColor: Color { Color(uiColor: uiColor) }

    /// Spoken as "Forked, Oxblood, Silk".
    var accessibilityDescription: String { "\(tip.title), \(colorName), \(finish.title)" }

    /// Gradient stops across the ribbon's width, leading to trailing. Increase
    /// Contrast and Reduce Transparency draw every finish flat. Each stop keeps
    /// 3:1 against the page.
    func stops(plain: Bool = false) -> [Stop] {
        let shape: [(shade: Int, location: CGFloat)]
        switch plain ? .flat : finish {
        case .flat:
            return [Stop(rgb: color, location: 0)]
        case .silk:
            // A soft sheen a little left of centre.
            shape = [(-14, 0), (0, 0.24), (22, 0.40), (0, 0.62), (-22, 1)]
        case .gilt:
            // Metal: two bright bands and dark folds.
            shape = [(-34, 0), (42, 0.18), (0, 0.34), (-20, 0.52), (30, 0.70), (-34, 1)]
        }
        let light: UInt32 = finish == .gilt ? 0xFFF3D0 : 0xFFFFFF
        return shape.map { step in
            let toward = step.shade < 0 ? 0x000000 : light
            let mixed = ReaderCustomTheme.mix(color, toward, by: UInt32(abs(step.shade)))
            return Stop(rgb: ReaderCustomTheme.readable(mixed, against: paper, minimum: Self.minimumContrast),
                        location: step.location)
        }
    }

    /// The stitch on a straight end and the vein on a leaf: the colour pulled toward the page.
    var detail: UInt32 { ReaderCustomTheme.mix(color, paper, by: 60) }
}
