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

        let themes: [Theme]
        let palettes: [String: Palette]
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
                                       "\(entry.value) \(scheme) \(token) \(hex)")
                    }
                }
                XCTAssertEqual(actual.isDark, expected.isDark, "\(entry.value) \(scheme)")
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
