import SwiftUI
import InkAndEchoCore

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

extension AnnotationColor {
    /// Saturated swatch — the source of truth for every highlight surface
    /// in the app. Render at `.opacity(0.30)` over text, `.opacity(0.22)`
    /// over paragraph pills, or full opacity in swatches.
    var swatch: Color {
        switch self {
        case .amber: return Color(red: 199/255, green: 151/255, blue: 63/255)
        case .sage:  return Color(red: 155/255, green: 171/255, blue: 142/255)
        case .rose:  return Color(red: 192/255, green: 149/255, blue: 147/255)
        case .slate: return Color(red: 122/255, green: 135/255, blue: 148/255)
        case .plum:  return Color(red: 155/255, green: 126/255, blue: 146/255)
        }
    }
}

enum Theme {
    static let canvas         = adaptive(light: (244, 239, 230), dark: ( 27,  24,  21))
    static let canvasCool     = adaptive(light: (237, 232, 221), dark: ( 21,  18,  15))
    static let canvasDeep     = adaptive(light: (226, 219, 203), dark: ( 14,  12,  10))

    static let ink            = adaptive(light: ( 31,  26,  20), dark: (233, 226, 212))
    static let inkSoft        = adaptive(light: ( 61,  53,  42), dark: (198, 190, 174))
    static let inkMuted       = adaptive(light: (107,  98,  83), dark: (140, 133, 121))

    static let hairline       = adaptive(light: (217, 208, 189), dark: ( 58,  51,  43))
    static let hairlineStrong = adaptive(light: (191, 179, 154), dark: ( 75,  68,  58))

    static let accent         = adaptive(light: (139,  90,  43), dark: (201, 154, 106))
    static let onAccent       = adaptive(light: (251, 247, 238), dark: ( 27,  24,  21))

    /// DESIGN.md `semantic-warning` (#C7973F) — same hue as annot-amber.
    static let warning        = adaptive(light: (199, 151,  63), dark: (199, 151,  63))
}

#if canImport(UIKit)
/// The reading surface and its controls share the same resolved theme.
struct ReaderPalette {
    let paper: Color
    let ink: Color
    let muted: Color
    let accent: Color
    let chrome: Color
    let line: Color
    let onAccent: Color
    let wordTint: UIColor
    let wordInk: UIColor?
    let sentenceUnderline: UIColor
    let isDark: Bool

    init(theme: ReaderTheme, scheme: ColorScheme) {
        let resolved = theme == .system ? (scheme == .dark ? ReaderTheme.dark : .paper) : theme
        switch resolved {
        case .paper, .system:
            self.init(paper: 0xF4EFE6, ink: 0x1F1A14, muted: 0x6B6253, accent: 0x8B5A2B,
                      chrome: 0xF4EFE6, chromeOpacity: 0.94, line: 0x1F1A14, lineOpacity: 0.12,
                      word: 0xEBD39C, underline: 0xA67626)
        case .white:
            self.init(paper: 0xFFFFFF, ink: 0x1A1A1A, muted: 0x5F5F5F, accent: 0x8B5A2B,
                      chrome: 0xFFFFFF, chromeOpacity: 0.94, line: 0x000000, lineOpacity: 0.10,
                      word: 0xF1E2BF, underline: 0x9E6E20)
        case .sepia:
            self.init(paper: 0xEADCC8, ink: 0x2B2118, muted: 0x5E4F40, accent: 0x7A4B22,
                      chrome: 0xEADCC8, chromeOpacity: 0.95, line: 0x2B2118, lineOpacity: 0.14,
                      word: 0xDCC08F, underline: 0x8C5E18)
        case .dark:
            self.init(paper: 0x141210, ink: 0xE6DFD5, muted: 0xA09689, accent: 0xD4A15A,
                      chrome: 0x1C1916, chromeOpacity: 0.95, line: 0xE6DFD5, lineOpacity: 0.14,
                      word: 0x5A4622, wordInk: 0xFFFDF8, underline: 0xE0B05B)
        case .black:
            self.init(paper: 0x000000, ink: 0xDCD5CA, muted: 0x8E867B, accent: 0xD4A15A,
                      chrome: 0x12100E, chromeOpacity: 0.96, line: 0xDCD5CA, lineOpacity: 0.14,
                      word: 0x4A3A1C, wordInk: 0xFFFDF8, underline: 0xE0B05B)
        }
    }

    private init(
        paper: UInt32, ink: UInt32, muted: UInt32, accent: UInt32,
        chrome: UInt32, chromeOpacity: CGFloat, line: UInt32, lineOpacity: CGFloat,
        word: UInt32, wordInk: UInt32? = nil, underline: UInt32
    ) {
        self.paper = Color(uiColor: Self.uiColor(paper))
        self.ink = Color(uiColor: Self.uiColor(ink))
        self.muted = Color(uiColor: Self.uiColor(muted))
        self.accent = Color(uiColor: Self.uiColor(accent))
        self.chrome = Color(uiColor: Self.uiColor(chrome, opacity: chromeOpacity))
        self.line = Color(uiColor: Self.uiColor(line, opacity: lineOpacity))
        self.onAccent = self.paper
        self.wordTint = Self.uiColor(word)
        self.wordInk = wordInk.map { Self.uiColor($0) }
        self.sentenceUnderline = Self.uiColor(underline)
        self.isDark = wordInk != nil
    }

    private static func uiColor(_ rgb: UInt32, opacity: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: opacity
        )
    }
}
#endif

private func adaptive(light: (Int, Int, Int), dark: (Int, Int, Int)) -> Color {
    // Prefer UIKit when available — that covers iOS, iPadOS, AND Mac
    // Catalyst. Catalyst exposes `canImport(AppKit)` as true but most
    // AppKit color types (NSColor in particular) aren't available there,
    // so the AppKit branch can only run on a pure-AppKit macOS target.
    #if canImport(UIKit)
    let lightUI = UIColor(red: CGFloat(light.0)/255, green: CGFloat(light.1)/255, blue: CGFloat(light.2)/255, alpha: 1)
    let darkUI  = UIColor(red: CGFloat(dark.0)/255,  green: CGFloat(dark.1)/255,  blue: CGFloat(dark.2)/255,  alpha: 1)
    return Color(uiColor: UIColor { trait in
        trait.userInterfaceStyle == .dark ? darkUI : lightUI
    })
    #elseif canImport(AppKit)
    let lightNS = NSColor(srgbRed: CGFloat(light.0)/255, green: CGFloat(light.1)/255, blue: CGFloat(light.2)/255, alpha: 1)
    let darkNS  = NSColor(srgbRed: CGFloat(dark.0)/255,  green: CGFloat(dark.1)/255,  blue: CGFloat(dark.2)/255,  alpha: 1)
    return Color(nsColor: NSColor(name: nil) { appearance in
        let darkAppearances: [NSAppearance.Name] = [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark]
        return appearance.bestMatch(from: darkAppearances) != nil ? darkNS : lightNS
    })
    #else
    return Color(red: CGFloat(light.0)/255, green: CGFloat(light.1)/255, blue: CGFloat(light.2)/255)
    #endif
}
