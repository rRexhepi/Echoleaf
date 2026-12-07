import SwiftUI
import UIKit
import XCTest
@testable import InkAndEcho

@MainActor
final class ReaderThemeTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Theme: Decodable {
            let value: String
            let label: String
            let lightPalette: String
            let darkPalette: String
        }

        struct Palette: Decodable {
            let background: String
            let ink: String
            let muted: String
            let line: String
            let accent: String
            let onAccent: String
            let chrome: String
            let wordTint: String
            let wordInk: String
            let sentenceUnderline: String
            let isDark: Bool
        }

        struct Custom: Decodable {
            struct Example: Decodable {
                let name: String
                let storage: String
                let status: String
                let canSave: Bool
                let fixedText: String
                let palette: Palette
            }

            let storageKey: String
            let defaultStorage: String
            let examples: [Example]
            let invalidStorage: [String]
        }

        let themes: [Theme]
        let palettes: [String: Palette]
        let custom: Custom
    }

    func testRuntimeThemesMatchSharedFixtureInBothAppearances() throws {
        let fixture = try loadFixture()
        XCTAssertEqual(ReaderTheme.allCases.map(\.rawValue), fixture.themes.map(\.value))
        XCTAssertEqual(ReaderTheme.allCases.map(\.title), fixture.themes.map(\.label))

        for entry in fixture.themes {
            let theme = try XCTUnwrap(ReaderTheme(rawValue: entry.value))
            for (scheme, key) in [(ColorScheme.light, entry.lightPalette), (.dark, entry.darkPalette)] {
                let actual = ReaderPalette(theme: theme, scheme: scheme)
                let expected = try XCTUnwrap(fixture.palettes[key])
                try assertPalette(actual, matches: expected, name: "\(entry.value) \(scheme)")
            }
        }
    }

    func testRuntimePaletteContrast() {
        for theme in ReaderTheme.allCases {
            for scheme in [ColorScheme.light, .dark] {
                let palette = ReaderPalette(theme: theme, scheme: scheme)
                let paper = UIColor(palette.paper)
                let ink = UIColor(palette.ink)
                XCTAssertGreaterThanOrEqual(contrast(ink, paper), 4.5, "\(theme) \(scheme) body on page")
                XCTAssertGreaterThanOrEqual(contrast(palette.wordInk ?? ink, palette.wordTint), 4.5,
                                            "\(theme) \(scheme) active word on tint")
                XCTAssertGreaterThanOrEqual(contrast(palette.sentenceUnderline, paper), 3,
                                            "\(theme) \(scheme) underline on page")
            }
        }
    }

    func testPreferencesRoundTripSavedValuesAndFallBackToParchment() throws {
        let preferences = ReaderPreferences()
        let defaults = UserDefaults.standard
        let key = "inkandecho.reader.theme"
        let previousValue = defaults.object(forKey: key)
        defer { defaults.set(previousValue, forKey: key) }

        defaults.set("unknownReaderTheme", forKey: key)
        XCTAssertEqual(ReaderPreferences().theme, .paper)
        XCTAssertEqual(defaults.string(forKey: key), "unknownReaderTheme")

        for entry in try loadFixture().themes {
            preferences.theme = try XCTUnwrap(ReaderTheme(rawValue: entry.value))
            XCTAssertEqual(defaults.string(forKey: key), entry.value)
            XCTAssertEqual(ReaderPreferences().theme.rawValue, entry.value)
        }
    }

    func testCustomDraftsMatchFixtureAndProtectContrast() throws {
        let fixture = try loadFixture().custom
        XCTAssertEqual(ReaderCustomTheme.defaultValue.hex, fixture.defaultStorage)
        for entry in fixture.examples {
            let draft = try XCTUnwrap(ReaderCustomTheme(hex: entry.storage.lowercased()))
            XCTAssertEqual(draft.hex, entry.storage, entry.name)
            XCTAssertEqual(draft.status.rawValue, entry.status, entry.name)
            XCTAssertEqual(draft.canSave, entry.canSave, entry.name)
            XCTAssertEqual(draft.fixedText, try XCTUnwrap(UInt32(entry.fixedText, radix: 16)), entry.name)
            let palette = draft.palette
            try assertPalette(palette, matches: entry.palette, name: entry.name)
            let page = UIColor(palette.paper)
            let ink = UIColor(palette.ink)
            let muted = UIColor(palette.muted)
            let accent = UIColor(palette.accent)
            let chrome = UIColor(palette.chrome)
            XCTAssertGreaterThanOrEqual(contrast(ink, page), draft.status == .low ? 3 : 4.5, entry.name)
            XCTAssertGreaterThanOrEqual(contrast(palette.wordTint, page), 1.25, entry.name)
            XCTAssertGreaterThanOrEqual(contrast(palette.wordInk ?? ink, palette.wordTint), 4.5, entry.name)
            XCTAssertGreaterThanOrEqual(contrast(palette.sentenceUnderline, page), 4.5, entry.name)
            XCTAssertGreaterThanOrEqual(contrast(accent, page), 4.5, entry.name)
            XCTAssertGreaterThanOrEqual(contrast(accent, chrome), 4.5, entry.name)
            XCTAssertGreaterThanOrEqual(contrast(ink, chrome), min(4.5, contrast(ink, page)), entry.name)
            XCTAssertGreaterThanOrEqual(contrast(muted, chrome), min(4.5, contrast(muted, page)), entry.name)
        }
        for invalid in fixture.invalidStorage {
            XCTAssertNil(ReaderCustomTheme.load(invalid), invalid)
        }
    }

    func testCustomSwatchDistinguishesUnsetFromAnAppliedDefault() throws {
        let fixture = try loadFixture().custom
        let preferences = ReaderPreferences()
        let defaults = UserDefaults.standard
        let themeKey = "inkandecho.reader.theme"
        let previousTheme = defaults.object(forKey: themeKey)
        let previousColors = defaults.object(forKey: fixture.storageKey)
        defer {
            defaults.set(previousTheme, forKey: themeKey)
            defaults.set(previousColors, forKey: fixture.storageKey)
        }

        defaults.removeObject(forKey: fixture.storageKey)
        XCTAssertNil(preferences.savedCustomTheme)
        XCTAssertEqual(preferences.customTheme, .defaultValue)

        for invalid in fixture.invalidStorage + ["FFFFFF:FFFFFF"] {
            defaults.set(invalid, forKey: fixture.storageKey)
            XCTAssertNil(ReaderPreferences().savedCustomTheme, invalid)
        }

        preferences.applyCustomTheme(.defaultValue)
        XCTAssertEqual(defaults.string(forKey: fixture.storageKey), fixture.defaultStorage)
        XCTAssertEqual(ReaderPreferences().savedCustomTheme, .defaultValue)
    }

    func testCustomPreviewUsesTheReaderFontAndAlreadyScaledSize() async throws {
        let palette = ReaderCustomTheme.defaultValue.palette
        let preview = ReaderCustomThemePreview(palette: palette, font: .atkinson, scaledSize: 38)
        let controller = UIHostingController(rootView: preview.environment(\.dynamicTypeSize, .accessibility2))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        for _ in 0..<20 {
            window.layoutIfNeeded()
            if previewTextView(in: controller.view)?.textStorage.length ?? 0 > 0 { break }
            try await Task.sleep(for: .milliseconds(50))
        }

        let textView = try XCTUnwrap(previewTextView(in: controller.view))
        let text = textView.textStorage.string
        let word = try XCTUnwrap(text.range(of: "garden", options: .backwards))
        let font = try XCTUnwrap(textView.textStorage.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)
        XCTAssertEqual(font.fontName, ReaderFont.atkinson.uiFont(size: 38).fontName)
        XCTAssertEqual(font.pointSize, 38)
        XCTAssertEqual(
            textView.textStorage.attribute(.backgroundColor, at: NSRange(word, in: text).location,
                                           effectiveRange: nil) as? UIColor,
            palette.wordTint
        )
    }

    func testCustomColorsPersistAcrossThemeChangesAndRejectUnreadableDrafts() throws {
        let fixture = try loadFixture().custom
        let preferences = ReaderPreferences()
        let defaults = UserDefaults.standard
        let themeKey = "inkandecho.reader.theme"
        let previousTheme = defaults.object(forKey: themeKey)
        let previousColors = defaults.object(forKey: fixture.storageKey)
        defer {
            defaults.set(previousTheme, forKey: themeKey)
            defaults.set(previousColors, forKey: fixture.storageKey)
        }

        let low = try XCTUnwrap(fixture.examples.first { $0.status == "low" })
        preferences.applyCustomTheme(try XCTUnwrap(ReaderCustomTheme(hex: low.storage)))
        XCTAssertEqual(defaults.string(forKey: themeKey), "custom")
        XCTAssertEqual(defaults.string(forKey: fixture.storageKey), low.storage)
        try assertPalette(ReaderPreferences().palette(scheme: .dark), matches: low.palette, name: low.name)

        preferences.theme = .sage
        let rejected = try XCTUnwrap(fixture.examples.first { !$0.canSave })
        preferences.applyCustomTheme(try XCTUnwrap(ReaderCustomTheme(hex: rejected.storage)))
        XCTAssertEqual(ReaderPreferences().theme, .sage)
        XCTAssertEqual(ReaderPreferences().customTheme.hex, low.storage)

        defaults.set("FFFFFF:FFFFFF", forKey: fixture.storageKey)
        defaults.set("custom", forKey: themeKey)
        XCTAssertEqual(ReaderPreferences().customTheme, .defaultValue)
    }

    private func assertPalette(_ actual: ReaderPalette, matches expected: Fixture.Palette, name: String) throws {
        let ink = UIColor(actual.ink)
        let colors = [
            ("background", UIColor(actual.paper), expected.background),
            ("ink", ink, expected.ink),
            ("muted", UIColor(actual.muted), expected.muted),
            ("line", UIColor(actual.line), expected.line),
            ("accent", UIColor(actual.accent), expected.accent),
            ("onAccent", UIColor(actual.onAccent), expected.onAccent),
            ("chrome", UIColor(actual.chrome), expected.chrome),
            ("wordTint", actual.wordTint, expected.wordTint),
            ("wordInk", actual.wordInk ?? ink, expected.wordInk),
            ("sentenceUnderline", actual.sentenceUnderline, expected.sentenceUnderline)
        ]
        for (token, color, hex) in colors {
            let bytes = try XCTUnwrap(UInt32(hex, radix: 16))
            for (component, shift) in zip(components(color), [24, 16, 8, 0]) {
                XCTAssertEqual(component, Double((bytes >> shift) & 0xFF) / 255, accuracy: 0.00001,
                               "\(name) \(token) \(hex)")
            }
        }
        XCTAssertEqual(actual.isDark, expected.isDark, name)
    }

    private func previewTextView(in view: UIView) -> HighlightableTextView.InnerTextView? {
        if let preview = view as? HighlightableTextView.InnerTextView { return preview }
        return view.subviews.lazy.compactMap { self.previewTextView(in: $0) }.first
    }

    private func loadFixture() throws -> Fixture {
        let file = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "reader-themes", withExtension: "json"))
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file))
    }

    private func components(_ color: UIColor) -> [Double] {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        XCTAssertTrue(color.getRed(&red, green: &green, blue: &blue, alpha: &alpha))
        return [Double(red), Double(green), Double(blue), Double(alpha)]
    }

    private func luminance(_ color: UIColor) -> Double {
        let linear = components(color).prefix(3).map { channel in
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722
    }

    private func contrast(_ first: UIColor, _ second: UIColor) -> Double {
        let a = luminance(first)
        let b = luminance(second)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}
