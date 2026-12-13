import SwiftUI
import XCTest
@testable import InkAndEcho

@MainActor
final class ReaderBookmarkStyleTests: XCTestCase {
    private typealias Style = ReaderBookmarkStyle

    func testEachThemeHasItsBookmark() {
        let expected: [(ReaderTheme, Style.Tip, UInt32, Style.Finish)] = [
            (.paper, .forked, 0x8E2F2A, .silk),
            (.white, .forked, 0x2E4A7A, .silk),
            (.sepia, .straight, 0x7A4B22, .flat),
            (.sage, .leaf, 0x42603C, .silk),
            (.mist, .pointed, 0x3B566E, .silk),
            (.blush, .pointed, 0x804C5D, .silk),
            (.slate, .straight, 0xF0C174, .gilt),
            (.midnight, .forked, 0xEBC177, .gilt),
            (.amberNight, .straight, 0xD08A3E, .flat),
            (.dark, .forked, 0xD4A15A, .flat),
            (.black, .pointed, 0xB8873F, .flat),
        ]
        for (theme, tip, color, finish) in expected {
            let style = ReaderPalette(theme: theme, scheme: .light).bookmark
            XCTAssertEqual(style.tip, tip, theme.title)
            XCTAssertEqual(style.color, color, theme.title)
            XCTAssertEqual(style.finish, finish, theme.title)
        }
        XCTAssertEqual(ReaderPalette(theme: .system, scheme: .light).bookmark, ReaderPalette(theme: .paper, scheme: .light).bookmark)
        XCTAssertEqual(ReaderPalette(theme: .system, scheme: .dark).bookmark, ReaderPalette(theme: .dark, scheme: .dark).bookmark)

        // Custom at its default: Forked, the accent it shows, Silk.
        let custom = ReaderCustomTheme.defaultValue
        let style = ReaderPalette(theme: .custom, scheme: .light, custom: custom).bookmark
        XCTAssertEqual(style.tip, .forked)
        XCTAssertEqual(style.color, ReaderCustomTheme.rgb(custom.palette.accent))
        XCTAssertEqual(style.finish, .silk)
        XCTAssertEqual(style.accessibilityDescription, "Forked, Accent, Silk")
        XCTAssertEqual(ReaderPalette(theme: .paper, scheme: .light).bookmark.accessibilityDescription, "Forked, Oxblood, Silk")
    }

    func testEveryBookmarkColorKeepsThreeToOneOnItsPage() {
        func assertReadable(_ style: Style, _ label: String, line: UInt = #line) {
            XCTAssertGreaterThanOrEqual(ReaderCustomTheme.contrast(style.color, style.paper), 3, label, line: line)
            for plain in [false, true] {
                for stop in style.stops(plain: plain) {
                    XCTAssertGreaterThanOrEqual(ReaderCustomTheme.contrast(stop.rgb, style.paper), 3, "\(label) stop", line: line)
                }
            }
        }
        let themes = ReaderTheme.allCases.filter { $0 != .custom }
        for theme in themes {
            for scheme in [ColorScheme.light, .dark] {
                assertReadable(ReaderPalette(theme: theme, scheme: scheme).bookmark, theme.title)
            }
        }
        // Every customizer colour, in every finish, on every built-in paper and a mid-grey custom page.
        var papers = themes.map { ReaderCustomTheme.rgb(ReaderPalette(theme: $0, scheme: .light).paper) }
        papers.append(0x777777)
        for paper in papers {
            for swatch in Style.swatches {
                for finish in Style.Finish.allCases {
                    let style = Style(tip: .forked, color: swatch.rgb, colorName: swatch.name, finish: finish, paper: paper)
                    assertReadable(style, "\(swatch.name) on \(String(format: "%06X", paper))")
                }
            }
        }
        // Increase Contrast and Reduce Transparency draw one flat colour.
        XCTAssertEqual(ReaderPalette(theme: .midnight, scheme: .light).bookmark.stops(plain: true).count, 1)
        XCTAssertGreaterThan(ReaderPalette(theme: .midnight, scheme: .light).bookmark.stops().count, 1)
    }

    func testCustomThemesSavedBeforeBookmarksParseToTheDefaults() throws {
        for stored in ["F4EFE6:1F1A14", "14243E:DEEBFA:EBC177"] {
            let theme = try XCTUnwrap(ReaderCustomTheme.load(stored), stored)
            XCTAssertEqual(theme.bookmarkTip, .forked)
            XCTAssertNil(theme.bookmarkColor)
            XCTAssertEqual(theme.bookmarkFinish, .silk)
            // Saved again unchanged, so the old format is still what a default bookmark writes.
            XCTAssertEqual(theme.hex, stored)
        }
        XCTAssertNil(ReaderCustomTheme(hex: "F4EFE6"))
        XCTAssertNil(ReaderCustomTheme(hex: "F4EFE6:XYZ123/leaf/accent/gilt"))
        // A later build's extra sections are ignored and the first three
        // still read (library backup FORMAT.md section 12).
        let later = try XCTUnwrap(ReaderCustomTheme(hex: "F4EFE6:1F1A14/leaf/42603C/gilt/extra"))
        XCTAssertEqual(later.bookmarkTip, .leaf)
        XCTAssertEqual(later.bookmarkColor, 0x42603C)
        XCTAssertEqual(later.bookmarkFinish, .gilt)
        // A suffix with too few parts is ignored whole; the colours still load.
        for stored in ["F4EFE6:1F1A14/leaf/42603C", "F4EFE6:1F1A14/leaf"] {
            let theme = try XCTUnwrap(ReaderCustomTheme(hex: stored), stored)
            XCTAssertEqual(theme.page, 0xF4EFE6, stored)
            XCTAssertEqual(theme.bookmarkTip, .forked, stored)
            XCTAssertNil(theme.bookmarkColor, stored)
            XCTAssertEqual(theme.bookmarkFinish, .silk, stored)
        }
        // An unreadable bookmark part falls back to its own default only.
        let partial = try XCTUnwrap(ReaderCustomTheme(hex: "F4EFE6:1F1A14/ribbon/42603C/velvet"))
        XCTAssertEqual(partial.bookmarkTip, .forked)
        XCTAssertEqual(partial.bookmarkColor, 0x42603C)
        XCTAssertEqual(partial.bookmarkFinish, .silk)
    }

    func testCustomizerChoicesRoundTrip() throws {
        var theme = ReaderCustomTheme(page: 0x14243E, text: 0xDEEBFA, accent: 0xEBC177)
        theme.bookmarkTip = .leaf
        theme.bookmarkColor = 0x42603C
        theme.bookmarkFinish = .gilt
        XCTAssertEqual(theme.hex, "14243E:DEEBFA:EBC177/leaf/42603C/gilt")
        let loaded = try XCTUnwrap(ReaderCustomTheme.load(theme.hex))
        XCTAssertEqual(loaded, theme)

        theme.bookmarkColor = nil
        theme.bookmarkTip = .straight
        theme.bookmarkFinish = .flat
        XCTAssertEqual(theme.hex, "14243E:DEEBFA:EBC177/straight/accent/flat")
        XCTAssertEqual(try XCTUnwrap(ReaderCustomTheme.load(theme.hex)), theme)

        // The palette draws what was chosen; forest on midnight is lifted to 3:1.
        theme.bookmarkColor = 0x42603C
        let style = ReaderPalette(theme: .custom, scheme: .dark, custom: theme).bookmark
        XCTAssertEqual(style.tip, .straight)
        XCTAssertEqual(style.finish, .flat)
        XCTAssertEqual(style.colorName, "Forest")
        XCTAssertNotEqual(style.color, 0x42603C)
        XCTAssertGreaterThanOrEqual(ReaderCustomTheme.contrast(style.color, 0x14243E), 3)
        theme.bookmarkColor = 0x123456
        XCTAssertEqual(ReaderPalette(theme: .custom, scheme: .dark, custom: theme).bookmark.colorName, "Custom color")
    }
}

@MainActor
final class ReaderCustomBookmarkPickerTests: XCTestCase {
    /// A pale pick on a white page is drawn darker, but the picker keeps showing what was chosen,
    /// so a live drag does not snap to the repaired color and the adjustment notice stays visible.
    func testPickerShowsTheChosenColorNotTheRepairedOne() {
        let chosen: UInt32 = 0xEEEEEE
        let style = ReaderBookmarkStyle(tip: .forked, color: chosen, colorName: "Custom", finish: .silk, paper: 0xFFFFFF)
        XCTAssertNotEqual(style.color, chosen, "the test needs a pick that gets repaired")
        let shown = ReaderCustomThemeSheet.bookmarkPickerColor(chosen: chosen, style: style)
        XCTAssertEqual(ReaderCustomTheme.rgb(shown), chosen)
    }

    func testPickerFallsBackToTheDrawnColorWhenNothingIsChosen() {
        let style = ReaderBookmarkStyle(tip: .forked, color: 0x8E2F2A, colorName: "Accent", finish: .silk, paper: 0xFFFFFF)
        XCTAssertEqual(ReaderCustomTheme.rgb(ReaderCustomThemeSheet.bookmarkPickerColor(chosen: nil, style: style)), style.color)
    }
}
