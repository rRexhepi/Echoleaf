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
    var bookmarkTip: ReaderBookmarkStyle.Tip = .forked
    /// nil matches the accent.
    var bookmarkColor: UInt32?
    var bookmarkFinish: ReaderBookmarkStyle.Finish = .silk

    init(
        page: UInt32, text: UInt32, accent: UInt32? = nil,
        bookmarkTip: ReaderBookmarkStyle.Tip = .forked, bookmarkColor: UInt32? = nil,
        bookmarkFinish: ReaderBookmarkStyle.Finish = .silk
    ) {
        self.page = page
        self.text = text
        self.accent = accent
        self.bookmarkTip = bookmarkTip
        self.bookmarkColor = bookmarkColor
        self.bookmarkFinish = bookmarkFinish
    }

    /// `PAGE:TEXT[:ACCENT]`, then `/tip/color/finish` when the bookmark is not
    /// the default (color is `accent` or six hex digits). Themes saved before
    /// the bookmark existed have no suffix and get the default bookmark; an
    /// unreadable bookmark part falls back to its default alone.
    init?(hex: String) {
        let sections = hex.split(separator: "/", omittingEmptySubsequences: false)
        let parts = sections[0].split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let colors = parts.compactMap(Self.hexColor)
        guard colors.count == parts.count else { return nil }
        self.init(page: colors[0], text: colors[1], accent: colors.count == 3 ? colors[2] : nil)
        // A later build may add sections: read the first three and keep the
        // string itself unchanged until the user edits the theme.
        if sections.count >= 4 {
            bookmarkTip = ReaderBookmarkStyle.Tip(rawValue: String(sections[1])) ?? .forked
            bookmarkColor = Self.hexColor(sections[2])
            bookmarkFinish = ReaderBookmarkStyle.Finish(rawValue: String(sections[3])) ?? .silk
        }
    }

    private static func hexColor(_ part: Substring) -> UInt32? {
        guard part.utf8.count == 6,
              part.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) })
        else { return nil }
        return UInt32(part, radix: 16)
    }

    init(startingFrom palette: ReaderPalette) {
        self.init(page: Self.rgb(palette.paper), text: Self.rgb(palette.ink), accent: Self.rgb(palette.accent))
    }

    var hex: String {
        let colors = [page, text, accent].compactMap { $0 }.map { String(format: "%06X", $0) }.joined(separator: ":")
        guard bookmarkTip != .forked || bookmarkColor != nil || bookmarkFinish != .silk else { return colors }
        let color = bookmarkColor.map { String(format: "%06X", $0) } ?? "accent"
        return [colors, bookmarkTip.rawValue, color, bookmarkFinish.rawValue].joined(separator: "/")
    }

    /// The bookmark as drawn on this theme's page. Match accent uses the accent the palette shows.
    func bookmarkStyle(accent shownAccent: UInt32) -> ReaderBookmarkStyle {
        let name = bookmarkColor.map { rgb in
            ReaderBookmarkStyle.swatches.first { $0.rgb == rgb }?.name ?? "Custom color"
        } ?? "Accent"
        return ReaderBookmarkStyle(
            tip: bookmarkTip, color: bookmarkColor ?? shownAccent, colorName: name,
            finish: bookmarkFinish, paper: page
        )
    }

    static func load(_ hex: String) -> Self? {
        guard let theme = Self(hex: hex), theme.canSave else { return nil }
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
        let mutedCandidate = Self.mix(ink, page, by: 25)
        let muted = Self.contrast(mutedCandidate, page) >= min(4.5, Self.contrast(ink, page)) ? mutedCandidate : ink
        let accentCandidate = accent ?? Self.mix(isDark ? 0xEBC177 : 0x8B5A2B, ink, by: 10)
        let effectiveAccent = Self.readable(accentCandidate, against: page)
        let chrome = Self.chrome(on: page, ink: ink, muted: muted, accent: effectiveAccent, isDark: isDark)
        let word = Self.wordColors(on: page, ink: ink, accent: effectiveAccent)
        var palette = ReaderPalette(
            paper: page, ink: ink, muted: muted,
            accent: effectiveAccent,
            chrome: chrome << 8 | 0xF2,
            line: Self.mix(page, ink, by: 24) << 8 | 0xFF,
            word: word.tint,
            wordInk: word.ink == ink ? nil : word.ink,
            underline: Self.readable(Self.mix(effectiveAccent, neutral, by: 12), against: page),
            isDark: isDark
        )
        palette.bookmark = bookmarkStyle(accent: effectiveAccent)
        return palette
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

    static func luminance(_ rgb: UInt32) -> Double {
        let linear = [16, 8, 0].map { shift in
            let value = Double(channel(rgb, at: shift)) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
    }

    static func contrast(_ first: UInt32, _ second: UInt32) -> Double {
        let a = luminance(first)
        let b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static func bestInk(against background: UInt32) -> UInt32 {
        contrast(0x000000, background) >= contrast(0xFFFFFF, background) ? 0x000000 : 0xFFFFFF
    }

    static func mix(_ first: UInt32, _ second: UInt32, by percent: UInt32) -> UInt32 {
        [16, 8, 0].reduce(0) { rgb, shift in
            let mixed = (channel(first, at: shift) * (100 - percent) + channel(second, at: shift) * percent + 50) / 100
            return rgb | (mixed << shift)
        }
    }

    /// The candidate moved toward black or white just far enough to reach the minimum contrast.
    static func readable(_ candidate: UInt32, against background: UInt32, minimum: Double = 4.5) -> UInt32 {
        let endpoint = bestInk(against: background)
        for percent in UInt32(0)...100 {
            let color = mix(candidate, endpoint, by: percent)
            if contrast(color, background) >= minimum { return color }
        }
        return endpoint
    }

    private static func chrome(on page: UInt32, ink: UInt32, muted: UInt32, accent: UInt32, isDark: Bool) -> UInt32 {
        let endpoint = bestInk(against: page)
        let bodyMinimum = min(4.5, contrast(ink, page))
        let mutedMinimum = min(4.5, contrast(muted, page))
        for percent in stride(from: isDark ? 7 : 4, through: 0, by: -1) {
            let color = mix(page, endpoint, by: UInt32(percent))
            if contrast(accent, color) >= 4.5,
               contrast(ink, color) >= bodyMinimum,
               contrast(muted, color) >= mutedMinimum {
                return color
            }
        }
        return page
    }

    private static func wordColors(on page: UInt32, ink: UInt32, accent: UInt32) -> (tint: UInt32, ink: UInt32) {
        for percent: UInt32 in [38, 29, 21, 13, 6] {
            let tint = mix(page, accent, by: percent)
            if contrast(tint, ink) >= 4.5, contrast(tint, page) >= 1.25 { return (tint, ink) }
        }
        // The accent itself meets 4.5:1, so the search can repair the word's ink on a visible tint.
        for percent in UInt32(38)..<100 {
            let tint = mix(page, accent, by: percent)
            if contrast(tint, page) >= 1.25 { return (tint, readable(ink, against: tint)) }
        }
        return (accent, readable(ink, against: accent))
    }
}
