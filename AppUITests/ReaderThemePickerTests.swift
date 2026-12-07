import UIKit
import XCTest

@MainActor
final class ReaderThemePickerTests: XCTestCase {
    private struct Fixture: Decodable {
        struct Theme: Decodable {
            let value: String
            let label: String
        }

        let themes: [Theme]
    }

    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    func testAllThemesFitAndCanBeSelectedAtPhoneWidth() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        let fixtureURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "reader-themes", withExtension: "json"))
        let themes = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: fixtureURL)).themes
        XCTAssertEqual(themes.count, 13)
        XCTAssertEqual(themes.last?.value, "custom")

        for size in [UIContentSizeCategory.large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge] {
            checkPicker(at: size, themes: themes)
            app.terminate()
        }
    }

    func testCustomPaletteSurvivesPresetSelectionAndRelaunch() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue]
        app.launch()
        openPicker()
        expandPicker()

        let custom = app.buttons["reader.theme.custom"]
        let preset = app.buttons["reader.theme.white"]
        let editor = app.navigationBars["Custom Theme"]
        let contrast = app.descendants(matching: .any)["reader.custom.contrast"].firstMatch

        custom.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        choosePreset("slate")
        let savedContrast = contrast.label
        XCTAssertTrue(savedContrast.contains("Good"))
        app.buttons["Apply"].tap()
        XCTAssertTrue(custom.isSelected)

        preset.tap()
        XCTAssertTrue(preset.isSelected)
        app.terminate()
        app.launch()
        openPicker()
        expandPicker()

        XCTAssertTrue(preset.isSelected)
        custom.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(contrast.label, savedContrast)
        app.buttons["Apply"].tap()
        XCTAssertTrue(custom.isSelected)
    }

    private func checkPicker(at size: UIContentSizeCategory, themes: [Fixture.Theme]) {
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", size.rawValue]
        app.launch()
        openPicker()

        let scroll = app.scrollViews["reader.textSettings.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        if !size.isAccessibilityCategory {
            expandPicker()
        }

        let labelSize = UIFontMetrics(forTextStyle: .caption1).scaledValue(
            for: 12, compatibleWith: UITraitCollection(preferredContentSizeCategory: size)
        )
        let labelFont = UIFont.systemFont(ofSize: labelSize)
        for theme in themes {
            let choice = app.buttons["reader.theme.\(theme.value)"]
            for _ in 0..<8 {
                if choice.exists && choice.isHittable && scroll.frame.contains(choice.frame) { break }
                scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.75)).press(
                    forDuration: 0.05,
                    thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5))
                )
            }
            XCTAssertTrue(choice.isHittable, "\(theme.label) at \(size.rawValue)")
            XCTAssertTrue(scroll.frame.contains(choice.frame), "\(theme.label) is clipped at \(size.rawValue)")
            XCTAssertEqual(choice.label, theme.label)
            XCTAssertGreaterThanOrEqual(choice.frame.width, 44)
            XCTAssertGreaterThanOrEqual(choice.frame.height, 44 + labelFont.lineHeight)
            // Space for each whole word at the requested size. A multiword label can wrap between words.
            for word in theme.label.split(separator: " ") {
                let width = (String(word) as NSString).size(withAttributes: [.font: labelFont]).width
                XCTAssertGreaterThanOrEqual(choice.frame.width, ceil(width), "\(word) at \(size.rawValue)")
            }
            if theme.value == "custom" {
                checkCustomEditor(choice, at: size)
            } else if size.isAccessibilityCategory {
                choice.tap()
                XCTAssertTrue(choice.isSelected, "\(theme.label) was not selected at \(size.rawValue)")
            }
        }
    }

    private func expandPicker() {
        let bar = app.navigationBars["Text Settings"]
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).press(
            forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        )
    }

    private func checkCustomEditor(_ choice: XCUIElement, at size: UIContentSizeCategory) {
        choice.tap()
        let editor = app.navigationBars["Custom Theme"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        if size == .large {
            let contrast = app.descendants(matching: .any)["reader.custom.contrast"].firstMatch
            choosePreset("sage")
            let savedContrast = contrast.label
            XCTAssertTrue(savedContrast.contains("Good"))
            app.buttons["Apply"].tap()
            XCTAssertTrue(choice.isSelected)

            choice.tap()
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            choosePreset("slate")
            XCTAssertNotEqual(contrast.label, savedContrast)
            app.buttons["Cancel"].tap()
            XCTAssertTrue(choice.isSelected)

            choice.tap()
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            XCTAssertEqual(contrast.label, savedContrast)
        }
        app.buttons["Cancel"].tap()
    }

    private func choosePreset(_ value: String) {
        app.buttons["reader.custom.startFrom"].tap()
        XCTAssertTrue(app.navigationBars["Start from"].waitForExistence(timeout: 5))
        let option = app.buttons["reader.custom.preset.\(value)"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }

    private func openPicker() {
        let next = app.buttons["Continue"]
        if next.waitForExistence(timeout: 3) {
            for _ in 0..<3 { next.tap() }
            let demo = app.buttons["Try it with a demo book"]
            XCTAssertTrue(demo.waitForExistence(timeout: 5))
            demo.tap()
        } else if app.buttons["library.settings"].isHittable {
            let demo = app.buttons.containing(NSPredicate(format: "label CONTAINS[c] %@", "The Selfish Giant")).firstMatch
            XCTAssertTrue(demo.waitForExistence(timeout: 5))
            demo.tap()
        }

        let typography = app.buttons["Text settings"]
        for _ in 0..<4 {
            if typography.isHittable { break }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.74)).tap()
        }
        XCTAssertTrue(typography.isHittable)
        typography.tap()
        XCTAssertTrue(app.navigationBars["Text Settings"].waitForExistence(timeout: 5))
    }
}
