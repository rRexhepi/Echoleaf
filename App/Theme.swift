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
    /// The theme's bookmark: the spine ribbon, margin marks, rows and the filled top-bar button.
    var bookmark: ReaderBookmarkStyle

    var colorScheme: ColorScheme { isDark ? .dark : .light }
    var interfaceStyle: UIUserInterfaceStyle { isDark ? .dark : .light }

    init(theme: ReaderTheme, scheme: ColorScheme, custom: ReaderCustomTheme = .defaultValue) {
        let resolved = theme == .system ? (scheme == .dark ? ReaderTheme.dark : .paper) : theme
        switch resolved {
        case .paper, .system:
            self.init(paper: 0xF4EFE6, ink: 0x1F1A14, muted: 0x6B6253, accent: 0x8B5A2B,
                      chrome: 0xF4EFE6F0, line: 0x1F1A141F,
                      word: 0xEBD39C, underline: 0xA67626)
        case .white:
            self.init(paper: 0xFFFFFF, ink: 0x1A1A1A, muted: 0x5F5F5F, accent: 0x8B5A2B,
                      chrome: 0xFFFFFFF0, line: 0x0000001A,
                      word: 0xF1E2BF, underline: 0x9E6E20)
        case .sepia:
            self.init(paper: 0xEADCC8, ink: 0x2B2118, muted: 0x5E4F40, accent: 0x7A4B22,
                      chrome: 0xEADCC8F2, line: 0x2B211824,
                      word: 0xDCC08F, underline: 0x8C5E18)
        case .sage:
            self.init(paper: 0xE0EADB, ink: 0x202A22, muted: 0x465849, accent: 0x42603C,
                      chrome: 0xDAE6D4F2, line: 0xBCCDB7FF,
                      word: 0xC8B4D5, underline: 0x6B527D)
        case .mist:
            self.init(paper: 0xE2E7EC, ink: 0x212936, muted: 0x4C5867, accent: 0x3B566E,
                      chrome: 0xDCE2E8F2, line: 0xBFC8D1FF,
                      word: 0xA9BDCF, underline: 0x4B677D)
        case .blush:
            self.init(paper: 0xF1E2E6, ink: 0x34242B, muted: 0x69515B, accent: 0x804C5D,
                      chrome: 0xECDDE1F2, line: 0xD8BBC4FF,
                      word: 0xD7AAB8, underline: 0x8C4C64)
        case .slate:
            self.init(paper: 0x363E49, ink: 0xEBE6DB, muted: 0xC3C4C6, accent: 0xF0C174,
                      chrome: 0x3F4854F2, line: 0x58616DFF,
                      word: 0x715932, underline: 0xF4C779, isDark: true)
        case .midnight:
            self.init(paper: 0x14243E, ink: 0xDEEBFA, muted: 0xACBED7, accent: 0xEBC177,
                      chrome: 0x1D2E49F2, line: 0x3A4D6DFF,
                      word: 0x6C532E, underline: 0xEFC478, isDark: true)
        case .amberNight:
            self.init(paper: 0x2A170B, ink: 0xF4C986, muted: 0xCFAB7A, accent: 0xF9CB7D,
                      chrome: 0x342011F2, line: 0x563C26FF,
                      word: 0x694A21, underline: 0xFFD382, isDark: true)
        case .dark:
            self.init(paper: 0x141210, ink: 0xE6DFD5, muted: 0xA09689, accent: 0xD4A15A,
                      chrome: 0x1C1916F2, line: 0xE6DFD524,
                      word: 0x5A4622, underline: 0xE0B05B, isDark: true)
        case .black:
            self.init(paper: 0x000000, ink: 0xDCD5CA, muted: 0x8E867B, accent: 0xD4A15A,
                      chrome: 0x12100EF5, line: 0xDCD5CA24,
                      word: 0x4A3A1C, underline: 0xE0B05B, isDark: true)
        case .custom:
            self = custom.palette
        }
        if let entry = ReaderBookmarkStyle.builtIn(resolved) {
            bookmark = ReaderBookmarkStyle(
                tip: entry.tip, color: entry.swatch.rgb, colorName: entry.swatch.name,
                finish: entry.finish, paper: bookmark.paper
            )
        }
    }

    init(
        paper: UInt32, ink: UInt32, muted: UInt32, accent: UInt32,
        chrome: UInt32, line: UInt32,
        word: UInt32, wordInk: UInt32? = nil, underline: UInt32, isDark: Bool = false
    ) {
        self.paper = Color(uiColor: Self.uiColor(paper))
        self.ink = Color(uiColor: Self.uiColor(ink))
        self.muted = Color(uiColor: Self.uiColor(muted))
        self.accent = Color(uiColor: Self.uiColor(accent))
        self.chrome = Color(uiColor: Self.uiColor(chrome >> 8, alpha: chrome & 0xFF))
        self.line = Color(uiColor: Self.uiColor(line >> 8, alpha: line & 0xFF))
        self.onAccent = self.paper
        self.wordTint = Self.uiColor(word)
        self.wordInk = (wordInk ?? (isDark ? ink : nil)).map { Self.uiColor($0) }
        self.sentenceUnderline = Self.uiColor(underline)
        self.isDark = isDark
        self.bookmark = ReaderBookmarkStyle(tip: .forked, color: accent, colorName: "Accent", finish: .silk, paper: paper)
    }

    static func uiColor(_ rgb: UInt32, alpha: UInt32 = 0xFF) -> UIColor {
        UIColor(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: CGFloat(alpha) / 255
        )
    }
}

extension View {
    func readerAppearance(_ palette: ReaderPalette) -> some View {
        environment(\.colorScheme, palette.colorScheme)
            .foregroundStyle(palette.ink)
            .tint(palette.accent)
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
