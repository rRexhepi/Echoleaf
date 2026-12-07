import SwiftUI
import UIKit

struct ReaderCustomTheme: Equatable {
    enum ContrastStatus: String {
        case good, low, hardToRead

        var label: String {
            switch self {
            case .good: "Good"
            case .low: "Low"
            case .hardToRead: "Hard to read"
            }
        }
    }

    static let storageKey = "inkandecho.reader.customColors"
    static let defaultValue = Self(page: 0xF4EFE6, text: 0x1F1A14)

    var page: UInt32
    var text: UInt32
    var accent: UInt32?

    init(page: UInt32, text: UInt32, accent: UInt32? = nil) {
        self.page = page
        self.text = text
        self.accent = accent
    }

    init?(hex: String) {
        let parts = hex.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let colors = parts.compactMap { part -> UInt32? in
            guard part.utf8.count == 6,
                  part.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
            else { return nil }
            return UInt32(part, radix: 16)
        }
        guard colors.count == parts.count else { return nil }
        self.init(page: colors[0], text: colors[1], accent: colors.count == 3 ? colors[2] : nil)
    }

    init(startingFrom palette: ReaderPalette) {
        self.init(page: Self.rgb(palette.paper), text: Self.rgb(palette.ink), accent: Self.rgb(palette.accent))
    }

    var hex: String {
        [page, text, accent].compactMap { $0 }.map { String(format: "%06X", $0) }.joined(separator: ":")
    }

    static func load(_ hex: String) -> Self {
        guard let theme = Self(hex: hex), theme.canSave else { return defaultValue }
        return theme
    }

    var contrast: Double { Self.contrast(text, page) }

    var status: ContrastStatus {
        let ratio = contrast
        if ratio >= 4.5 { return .good }
        return ratio >= 3 ? .low : .hardToRead
    }

    var canSave: Bool { status != .hardToRead }
    var fixedText: UInt32 { Self.readable(text, against: page) }

    var palette: ReaderPalette {
        let ink = canSave ? text : fixedText
        let isDark = Self.luminance(page) < 0.18
        let neutral = Self.bestInk(against: page)
        let muted = Self.mix(ink, page, by: 25)
        let accentCandidate = accent ?? Self.mix(isDark ? 0xEBC177 : 0x8B5A2B, ink, by: 10)
        let effectiveAccent = Self.readable(accentCandidate, against: page)
        let chrome = Self.mix(page, neutral, by: isDark ? 7 : 4)
        return ReaderPalette(
            paper: page, ink: ink,
            muted: Self.contrast(muted, page) >= min(4.5, Self.contrast(ink, page)) ? muted : ink,
            accent: effectiveAccent,
            chrome: chrome << 8 | 0xF2,
            line: Self.mix(page, ink, by: 24) << 8 | 0xFF,
            word: Self.wordTint(on: page, ink: ink, accent: effectiveAccent),
            underline: Self.readable(Self.mix(effectiveAccent, neutral, by: 12), against: page),
            isDark: isDark
        )
    }

    static func color(_ rgb: UInt32) -> Color {
        Color(uiColor: ReaderPalette.uiColor(rgb))
    }

    static func rgb(_ color: Color) -> UInt32 {
        let native = UIColor(color)
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let converted = native.cgColor.converted(to: sRGB, intent: .relativeColorimetric, options: nil)
        let color = converted.map { UIColor(cgColor: $0) } ?? native
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: nil)
        return [red, green, blue].reduce(0) { rgb, channel in
            (rgb << 8) | UInt32((min(1, max(0, channel)) * 255).rounded())
        }
    }

    private static func channel(_ rgb: UInt32, at shift: Int) -> UInt32 { (rgb >> shift) & 0xFF }

    private static func luminance(_ rgb: UInt32) -> Double {
        let linear = [16, 8, 0].map { shift in
            let value = Double(channel(rgb, at: shift)) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
    }

    private static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        let a = luminance(first)
        let b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func bestInk(against background: UInt32) -> UInt32 {
        contrast(0x000000, background) >= contrast(0xFFFFFF, background) ? 0x000000 : 0xFFFFFF
    }

    private static func mix(_ first: UInt32, _ second: UInt32, by percent: UInt32) -> UInt32 {
        [16, 8, 0].reduce(0) { rgb, shift in
            let mixed = (channel(first, at: shift) * (100 - percent) + channel(second, at: shift) * percent + 50) / 100
            return rgb | (mixed << shift)
        }
    }

    private static func readable(_ candidate: UInt32, against background: UInt32) -> UInt32 {
        let endpoint = bestInk(against: background)
        for percent in UInt32(0)...100 {
            let color = mix(candidate, endpoint, by: percent)
            if contrast(color, background) >= 4.5 { return color }
        }
        return endpoint
    }

    private static func wordTint(on page: UInt32, ink: UInt32, accent: UInt32) -> UInt32 {
        func isDistinctAndReadable(_ tint: UInt32) -> Bool {
            contrast(tint, ink) >= 4.5 && contrast(tint, page) >= 1.25
        }
        for percent: UInt32 in [38, 29, 21, 13, 6] {
            let tint = mix(page, accent, by: percent)
            if isDistinctAndReadable(tint) { return tint }
        }
        let endpoint = bestInk(against: ink)
        for percent in UInt32(12)...100 {
            let tint = mix(page, endpoint, by: percent)
            if isDistinctAndReadable(tint) { return tint }
        }
        for percent in UInt32(6)...100 {
            let tint = mix(page, endpoint, by: percent)
            if contrast(tint, ink) >= 4.5 { return tint }
        }
        return endpoint
    }
}
