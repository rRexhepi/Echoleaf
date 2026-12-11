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

    func testAllTabsFitAtDefaultTextSize() throws {
        try requirePhoneAutomation()
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.large.rawValue,
            "-inkandecho.reader.theme", "midnight",
            "-inkandecho.reader.customColors", "F0F6FB:1D3046:31728A",
            "-inkandecho.reader.size", "18",
            "-inkandecho.theme", "readingTheme"
        ]
        launchReader()
        openPicker()

        let orderedTabs = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH 'reader.settings.tab.'")
        ).allElementsBoundByIndex
        XCTAssertEqual(orderedTabs.map(\.label), ["Themes", "Text", "Layout"])
        try selectTab("themes")
        capture("aa-themes")
        let themes = try fixtureThemes()
        let presetTiles = themes.dropLast().map { app.buttons["reader.theme.\($0.value)"] }
        for (theme, tile) in zip(themes, presetTiles) {
            assertFits(tile)
            XCTAssertEqual(tile.label, theme.label)
            XCTAssertGreaterThanOrEqual(tile.frame.width, 44)
            XCTAssertGreaterThanOrEqual(tile.frame.height, 44)
        }
        XCTAssertEqual(Set(presetTiles.map { $0.frame.midX }).count, 4)
        assertFits(app.buttons["reader.theme.custom"])
        assertFits(app.buttons["reader.theme.custom.edit"])

        try selectTab("text")
        capture("aa-text")
        for font in ["literata", "sourceSerif", "newYork", "atkinson"] {
            assertFits(app.buttons["reader.settings.font.\(font)"])
        }
        for spacing in ["1.2", "1.5", "1.7", "2.0"] {
            assertFits(app.buttons[spacing])
        }

        try selectTab("layout")
        capture("aa-layout")
        for margin in ["Narrow", "Normal", "Wide"] {
            assertFits(app.buttons[margin])
        }
        let toggles = ["justify", "indent", "dropCap", "scroll"]
            .map { element("reader.settings.layout.\($0)") }
        for toggle in toggles { assertFits(toggle) }
        XCTAssertEqual(toggles.map { $0.frame.minY }, toggles.map { $0.frame.minY }.sorted())

        app.buttons["reader.settings.close"].tap()
        XCTAssertTrue(tab("layout").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["reader.settings.open"].exists)
    }

    func testLargestTextSizeKeepsEveryTabReachable() throws {
        try requirePhoneAutomation()
        app.launchArguments = [
            "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue,
            "-inkandecho.reader.settingsTab", "unknown"
        ]
        launchReader()
        openPicker()
        XCTAssertTrue(tab("themes").isSelected)
        XCTAssertTrue(app.buttons["reader.settings.size.increase"].isHittable)
        XCTAssertTrue(app.buttons["reader.settings.size.decrease"].isHittable)
        for theme in try fixtureThemes() {
            let tile = app.buttons["reader.theme.\(theme.value)"]
            reveal(tile)
            XCTAssertEqual(tile.label, theme.label)
        }
        XCTAssertTrue(app.buttons["reader.settings.close"].isHittable)
        app.terminate()

        app.launchArguments = ["-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        launchReader()
        openPicker()
        try selectTab("text")
        reveal(app.buttons["reader.settings.font.atkinson"])
        reveal(element("reader.settings.lineSpacing"))
        try selectTab("layout")
        reveal(element("reader.settings.margins"))
        reveal(element("reader.settings.layout.scroll"))
    }

    func testEscapeDismissesReadingSettings() throws {
        try requireHardwareKeyboard()
        launchReader()
        openPicker()
        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        XCTAssertTrue(tab("themes").waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["reader.settings.open"].exists)
    }

    func testEscapeClosesCustomEditorBeforeReadingSettings() throws {
        try requireHardwareKeyboard()
        launchReader()
        openPicker()
        try selectTab("themes")
        let edit = app.buttons["reader.theme.custom.edit"]
        (edit.exists ? edit : app.buttons["reader.theme.custom"]).tap()
        let editor = app.navigationBars["Custom Theme"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))

        app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])

        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        XCTAssertTrue(tab("themes").isSelected)
    }

    func testBookmarkCustomizerNamesShapeColorAndFinish() throws {
        try requirePhoneAutomation()
        app.launchArguments = [
            "-inkandecho.reader.theme", "custom",
            "-inkandecho.reader.customColors", "F4EFE6:1F1A14:8B5A2B",
            "-inkandecho.theme", "readingTheme"
        ]
        launchReader()
        openPicker()
        try selectTab("themes")
        let edit = app.buttons["reader.theme.custom.edit"]
        (edit.exists ? edit : app.buttons["reader.theme.custom"]).tap()
        XCTAssertTrue(app.navigationBars["Custom Theme"].waitForExistence(timeout: 5))

        // VoiceOver hears each choice by name, and which one is chosen.
        let preview = element("reader.custom.bookmark.preview")
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, "Bookmark: Forked, Accent, Silk")
        let gilt = app.buttons["reader.custom.bookmark.finish.gilt"]
        for _ in 0..<4 where !gilt.isHittable { app.swipeUp() }
        XCTAssertEqual(gilt.label, "Gilt finish")
        XCTAssertGreaterThanOrEqual(gilt.frame.height, 44)
        XCTAssertEqual(app.buttons["reader.custom.bookmark.finish.silk"].label, "Silk finish")
        XCTAssertTrue(app.buttons["reader.custom.bookmark.finish.silk"].isSelected)
        let leaf = app.buttons["reader.custom.bookmark.shape.leaf"]
        XCTAssertEqual(leaf.label, "Leaf shape")
        let oxblood = app.buttons["reader.custom.bookmark.color.8E2F2A"]
        XCTAssertEqual(oxblood.label, "Oxblood color")
        XCTAssertEqual(app.buttons["reader.custom.bookmark.color.accent"].label, "Match accent color")

        gilt.tap()
        leaf.tap()
        oxblood.tap()
        XCTAssertTrue(gilt.isSelected)
        XCTAssertFalse(app.buttons["reader.custom.bookmark.finish.silk"].isSelected)
        XCTAssertTrue(leaf.isSelected)
        XCTAssertTrue(oxblood.isSelected)
        // The form drops the preview row once it scrolls away.
        for _ in 0..<4 where !preview.exists { app.swipeDown() }
        XCTAssertEqual(preview.label, "Bookmark: Leaf, Oxblood, Gilt")
    }

    private func requireHardwareKeyboard() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("Simulator Escape did not dismiss the reading settings presentations. Verify this with a hardware keyboard.")
        #endif
    }

    func testSelectedTabAndSizeSurviveClosingAndRelaunching() throws {
        try requirePhoneAutomation()
        launchReader()
        openPicker()
        let originalTab = try XCTUnwrap(["themes", "text", "layout"].first { tab($0).isSelected })
        try selectTab("layout")

        let increase = app.buttons["reader.settings.size.increase"]
        let decrease = app.buttons["reader.settings.size.decrease"]
        let size = element("reader.settings.size")
        let previousValue = try XCTUnwrap(size.value as? String)
        let movedUp = increase.isEnabled
        if movedUp { increase.tap() } else { decrease.tap() }
        let updatedValue = try XCTUnwrap(size.value as? String)
        XCTAssertNotEqual(previousValue, updatedValue)

        app.buttons["reader.settings.close"].tap()
        openPicker()
        XCTAssertTrue(tab("layout").isSelected)
        XCTAssertEqual(size.value as? String, updatedValue)
        app.terminate()
        launchReader()
        openPicker()
        XCTAssertTrue(tab("layout").isSelected)
        XCTAssertEqual(size.value as? String, updatedValue)

        if movedUp { decrease.tap() } else { increase.tap() }
        XCTAssertEqual(size.value as? String, previousValue)
        try selectTab(originalTab)
    }

    func testSizeStepperDisablesAtExistingLimits() throws {
        try requirePhoneAutomation()
        for (size, limit) in [(14, "decrease"), (32, "increase")] {
            app.launchArguments = ["-inkandecho.reader.size", "\(size)"]
            launchReader()
            openPicker()
            XCTAssertEqual(element("reader.settings.size").value as? String, "\(size) points")
            XCTAssertFalse(app.buttons["reader.settings.size.\(limit)"].isEnabled)
            app.terminate()
        }
    }

    func testUnsetCustomOpensEditorAndCancelKeepsTheCurrentPreset() throws {
        try requirePhoneAutomation()
        app.launchArguments = [
            "-inkandecho.reader.customColors", "invalid",
            "-inkandecho.reader.theme", "paper"
        ]
        launchReader()
        openPicker()
        try selectTab("themes")
        XCTAssertFalse(app.buttons["reader.theme.custom.edit"].exists)
        app.buttons["reader.theme.custom"].tap()
        XCTAssertTrue(app.navigationBars["Custom Theme"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(tab("themes").isSelected)
        XCTAssertTrue(app.buttons["reader.theme.paper"].isSelected)
    }

    func testSavedCustomCanBeReappliedOrEditedAfterRelaunch() throws {
        try requirePhoneAutomation()
        launchReader()
        openPicker()
        try selectTab("themes")

        let custom = app.buttons["reader.theme.custom"]
        let edit = app.buttons["reader.theme.custom.edit"]
        let preset = app.buttons["reader.theme.white"]
        let editor = app.navigationBars["Custom Theme"]
        let contrast = element("reader.custom.contrast")

        (edit.exists ? edit : custom).tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        choosePreset("slate")
        let savedContrast = contrast.label
        XCTAssertTrue(savedContrast.contains("Good"))
        app.buttons["Apply"].tap()
        XCTAssertTrue(tab("themes").isSelected)
        XCTAssertTrue(custom.isSelected)

        preset.tap()
        XCTAssertTrue(preset.isSelected)
        app.terminate()
        launchReader()
        openPicker()
        XCTAssertTrue(tab("themes").isSelected)
        XCTAssertTrue(preset.isSelected)
        custom.tap()
        XCTAssertTrue(custom.isSelected)
        XCTAssertFalse(editor.exists)

        edit.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(contrast.label, savedContrast)
        choosePreset("sage")
        XCTAssertNotEqual(contrast.label, savedContrast)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(tab("themes").isSelected)
        XCTAssertTrue(custom.isSelected)
        edit.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertEqual(contrast.label, savedContrast)
        app.buttons["Cancel"].tap()
    }

    private func fixtureThemes() throws -> [Fixture.Theme] {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "reader-themes", withExtension: "json"))
        let themes = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url)).themes
        XCTAssertEqual(themes.count, 13)
        XCTAssertEqual(themes.last?.value, "custom")
        return themes
    }

    private func requirePhoneAutomation() throws {
        try XCTSkipUnless(
            UIDevice.current.userInterfaceIdiom == .phone,
            "The iPad Simulator's reader entry was unstable under XCTest. The iPad Aa popover has manual coverage."
        )
    }

    private func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func tab(_ name: String) -> XCUIElement {
        app.buttons["reader.settings.tab.\(name)"]
    }

    private func selectTab(_ name: String) throws {
        let choice = tab(name)
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        XCTAssertTrue(choice.isSelected)
    }

    private func assertFits(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(item.isHittable, "Control is unavailable", file: file, line: line)
        let viewport = app.scrollViews["reader.textSettings.scroll"].frame.insetBy(dx: -1, dy: -1)
        XCTAssertTrue(viewport.contains(item.frame), "\(item.label) is clipped", file: file, line: line)
    }

    private func reveal(_ item: XCUIElement) {
        let scroll = app.scrollViews["reader.textSettings.scroll"]
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        for _ in 0..<12 {
            if item.exists && item.isHittable && scroll.frame.intersects(item.frame) { return }
            scroll.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(item.isHittable)
    }

    private func choosePreset(_ value: String) {
        app.buttons["reader.custom.startFrom"].tap()
        XCTAssertTrue(app.navigationBars["Start from"].waitForExistence(timeout: 5))
        let option = app.buttons["reader.custom.preset.\(value)"]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }

    private func launchReader() {
        XCUIDevice.shared.orientation = .portrait
        if UIDevice.current.userInterfaceIdiom == .pad, !app.launchArguments.contains("-inkandecho.paginated") {
            // Keep the same page tap available in a wide window without relying on the curl gesture zones.
            app.launchArguments += ["-inkandecho.paginated", "NO"]
        }
        app.launch()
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

        let typography = app.buttons["reader.settings.open"]
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        for x in [0.50, 0.72, 0.28, 0.62] where !typography.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: tablet ? 0.41 : 0.49)).tap()
        }
        if !typography.exists, tablet {
            app.typeKey(XCUIKeyboardKey.escape.rawValue, modifierFlags: [])
        }
        XCTAssertTrue(typography.waitForExistence(timeout: 5))
        if tablet {
            // The transparent popover anchor overlaps Aa and can throw off
            // XCTest's hittability query even though a user can tap Aa.
            let frame = typography.frame
            let bounds = app.frame
            app.coordinate(withNormalizedOffset: CGVector(
                dx: (frame.midX - bounds.minX) / bounds.width,
                dy: (frame.midY - bounds.minY) / bounds.height
            )).tap()
        } else {
            typography.tap()
        }
        XCTAssertTrue(tab("themes").waitForExistence(timeout: 5))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
