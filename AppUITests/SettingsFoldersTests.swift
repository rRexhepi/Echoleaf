import XCTest
import UIKit

@MainActor
final class SettingsFoldersTests: XCTestCase {
    private struct ThemeFixture: Decodable {
        struct Palette: Decodable {
            let background: String
            let accent: String
        }

        struct Custom: Decodable {
            struct Example: Decodable {
                let name: String
                let storage: String
                let palette: Palette
            }

            let examples: [Example]
        }

        let palettes: [String: Palette]
        let custom: Custom
    }

    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    func testLibraryAndSettingsUseTheReadingPalette() throws {
        let wide = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = wide ? .landscapeLeft : .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "reader-themes", withExtension: "json"))
        let fixture = try JSONDecoder().decode(ThemeFixture.self, from: Data(contentsOf: url))
        let midnight = try XCTUnwrap(fixture.palettes["midnight"])
        let sage = try XCTUnwrap(fixture.palettes["sage"])
        let custom = try XCTUnwrap(fixture.custom.examples.first { $0.name == "light page with accent override" })

        for (theme, palette) in [("midnight", midnight), ("sage", sage), ("custom", custom.palette)] {
            app.launchArguments = [
                "-inkandecho.hasCompletedOnboarding", "YES",
                "-inkandecho.lastOpenedBookID", "none",
                "-inkandecho.theme", "readingTheme",
                "-inkandecho.reader.theme", theme,
                "-inkandecho.reader.customColors", custom.storage
            ]
            app.launch()

            let paper = try XCTUnwrap(Int(palette.background.prefix(6), radix: 16))
            XCTAssertTrue(control("library.settings").waitForExistence(timeout: 5))
            capture("library-\(theme)")
            try assertBackground(paper, on: app, minimumFraction: 0.45)

            openSettings()
            XCTAssertEqual(folder("appearance").value as? String, "Match reading theme")
            capture("settings-\(theme)")
            try assertBackground(paper, on: control("settings.root"), minimumFraction: 0.25)

            if wide {
                let accent = try XCTUnwrap(Int(palette.accent.prefix(6), radix: 16))
                try assertBackground(accent, on: folder("appearance"), minimumFraction: 0.25)
                folder("reading").tap()
                XCTAssertTrue(control("settings.highlightColor").waitForExistence(timeout: 5))
                try assertBackground(accent, on: folder("reading"), minimumFraction: 0.25)
                folder("appearance").tap()
            } else {
                openFolder("appearance", title: "Appearance")
            }
            XCTAssertTrue(control("settings.theme").isHittable)
            capture("appearance-\(theme)")
            try assertBackground(paper, on: control("settings.page.appearance"), minimumFraction: 0.45)
            app.terminate()
        }
    }

    func testAppearanceSwitchUpdatesOpenSettingsAndPersistsExplicitMatchDevice() throws {
        try requirePhone()
        app.launchArguments = [
            "-inkandecho.hasCompletedOnboarding", "YES",
            "-inkandecho.lastOpenedBookID", "none",
            "-inkandecho.reader.theme", "midnight"
        ]
        app.launch()
        openSettings()
        let original = try XCTUnwrap(folder("appearance").value as? String)
        openFolder("appearance", title: "Appearance")
        choose("Match reading theme", in: "settings.theme")
        try assertBackground(0x14243E, on: control("settings.page.appearance"), minimumFraction: 0.45)
        choose("Light", in: "settings.theme")
        XCTAssertTrue(control("settings.theme").isHittable)
        app.buttons["Done"].tap()
        XCTAssertTrue(control("library.settings").waitForExistence(timeout: 5))
        try assertBackground(0xF4EFE6, on: app, minimumFraction: 0.45)

        openSettings()
        openFolder("appearance", title: "Appearance")
        choose("Match Device", in: "settings.theme")
        app.terminate()
        app.launch()
        openSettings()
        XCTAssertEqual(folder("appearance").value as? String, "Match Device")
        openFolder("appearance", title: "Appearance")
        choose(original, in: "settings.theme")
    }

    func testFiveFoldersSummarizeExistingPreferences() throws {
        try requirePhone()
        app.launchArguments = [
            "-inkandecho.hasCompletedOnboarding", "YES",
            "-inkandecho.theme", "dark",
            "-inkandecho.animationsEnabled", "NO",
            "-inkandecho.defaultHighlightColor", "sage",
            "-inkandecho.readAlongMode", "sentence",
            "-inkandecho.alignmentChoice", "lightFast",
            "-inkandecho.backgroundAudio", "YES"
        ]
        app.launch()
        openSettings()

        let rows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "settings.folder.")
        ).allElementsBoundByIndex
        XCTAssertEqual(rows.map(\.label), ["Appearance", "Reading", "Read-along & Audio", "Support", "About"])
        XCTAssertEqual(folder("appearance").value as? String, "Dark")
        XCTAssertEqual(folder("reading").value as? String, "Sage")
        XCTAssertEqual(folder("audio").value as? String, "Sentence, Light and fast")
        XCTAssertTrue((folder("support").value as? String ?? "").isEmpty)
        let version = folder("about").value as? String ?? ""
        XCTAssertTrue(version.hasPrefix("v"))

        openFolder("appearance", title: "Appearance")
        XCTAssertEqual(control("settings.animations").value as? String, "0")
        XCTAssertTrue(app.staticTexts["Find fonts, text size and reading themes in the reader’s Aa menu."].exists)
        XCTAssertTrue(app.staticTexts[
            "Try Pale Sage or Midnight Blue. Use Match Device to follow your device’s appearance, or choose Custom to make your own theme."
        ].exists)
        back()
        openFolder("audio", title: "Read-along & Audio")
        XCTAssertEqual(control("settings.backgroundAudio").value as? String, "1")
        XCTAssertTrue(app.staticTexts["For older phones that want it quicker; least precise."].exists)
        back()
        openFolder("about", title: "About")
        XCTAssertTrue(app.staticTexts.containing(
            NSPredicate(format: "label CONTAINS %@", version)
        ).firstMatch.exists)
    }

    func testControlsUpdateSummariesAndPersistAfterRelaunch() throws {
        try requirePhone()
        #if !targetEnvironment(simulator)
        throw XCTSkip("Run the preference persistence check on a disposable simulator.")
        #endif
        app.launchArguments = ["-inkandecho.hasCompletedOnboarding", "YES"]
        app.launch()
        openSettings()

        let originalTheme = try XCTUnwrap(folder("appearance").value as? String)
        let originalColor = try XCTUnwrap(folder("reading").value as? String)
        let originalAudio = try XCTUnwrap(folder("audio").value as? String)
            .components(separatedBy: ", ")
        XCTAssertEqual(originalAudio.count, 2)
        let theme = originalTheme == "Dark" ? "Light" : "Dark"
        let color = originalColor == "Rose" ? "Sage" : "Rose"
        let narration = originalAudio[0] == "Sentence" ? "Off" : "Sentence"
        let alignment = originalAudio[1] == "Light and fast" ? "Normal" : "Light and fast"

        openFolder("appearance", title: "Appearance")
        choose(theme, in: "settings.theme")
        let animations = toggle("settings.animations")
        back()
        XCTAssertEqual(folder("appearance").value as? String, theme)

        openFolder("reading", title: "Reading")
        choose(color, in: "settings.highlightColor")
        back()
        XCTAssertEqual(folder("reading").value as? String, color)

        openFolder("audio", title: "Read-along & Audio")
        choose(narration, in: "settings.readAlong")
        choose(alignment, in: "settings.alignment")
        let backgroundAudio = toggle("settings.backgroundAudio")
        back()
        XCTAssertEqual(folder("audio").value as? String, "\(narration), \(alignment)")

        app.terminate()
        app.launch()
        openSettings()

        XCTAssertEqual(folder("appearance").value as? String, theme)
        XCTAssertEqual(folder("reading").value as? String, color)
        XCTAssertEqual(folder("audio").value as? String, "\(narration), \(alignment)")
        openFolder("appearance", title: "Appearance")
        XCTAssertEqual(control("settings.animations").value as? String, animations)
        choose(originalTheme, in: "settings.theme")
        XCTAssertNotEqual(toggle("settings.animations"), animations)
        back()
        openFolder("reading", title: "Reading")
        choose(originalColor, in: "settings.highlightColor")
        back()
        openFolder("audio", title: "Read-along & Audio")
        XCTAssertEqual(control("settings.backgroundAudio").value as? String, backgroundAudio)
        choose(originalAudio[0], in: "settings.readAlong")
        choose(originalAudio[1], in: "settings.alignment")
        XCTAssertNotEqual(toggle("settings.backgroundAudio"), backgroundAudio)
    }

    func testSupportAndAboutActionsAreReachable() throws {
        try requirePhone()
        app.launchArguments = ["-inkandecho.hasCompletedOnboarding", "YES"]
        app.launch()
        openSettings()

        openFolder("support", title: "Support")
        let sources = app.buttons["Where to find books & audiobooks"]
        XCTAssertTrue(sources.isHittable)
        for link in ["Report a problem", "Email the developer", "Privacy Policy"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: link).firstMatch.isHittable)
        }
        sources.tap()
        XCTAssertTrue(app.staticTexts["Where books and audiobooks come from"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        back()
        openFolder("about", title: "About")
        app.buttons["Licences"].tap()
        XCTAssertTrue(app.navigationBars["Licences"].waitForExistence(timeout: 5))
    }

    func testLandscapeIPadKeepsFoldersBesideTheSelectedPage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launchArguments = ["-inkandecho.hasCompletedOnboarding", "YES"]
        app.launch()
        openSettings()

        XCTAssertTrue(control("settings.theme").isHittable)
        XCTAssertTrue(folder("about").isHittable)
        folder("reading").tap()
        XCTAssertTrue(control("settings.highlightColor").waitForExistence(timeout: 5))
        XCTAssertTrue(folder("appearance").isHittable)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(control("library.settings").waitForExistence(timeout: 5))
        XCTAssertFalse(folder("appearance").exists)
    }

    private func requirePhone() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        XCUIDevice.shared.orientation = .portrait
    }

    private func openSettings() {
        let settings = control("library.settings")
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(folder("appearance").waitForExistence(timeout: 5))
    }

    private func folder(_ name: String) -> XCUIElement {
        control("settings.folder.\(name)")
    }

    private func openFolder(_ name: String, title: String) {
        folder(name).tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
    }

    private func back() {
        let backButton = app.navigationBars.buttons.matching(
            NSPredicate(format: "label == %@ AND identifier != %@", "Settings", "library.settings")
        ).firstMatch
        XCTAssertTrue(backButton.isHittable)
        backButton.tap()
        XCTAssertTrue(folder("appearance").waitForExistence(timeout: 5))
    }

    private func control(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }

    private func choose(_ choice: String, in identifier: String) {
        let picker = control(identifier)
        XCTAssertTrue(picker.isHittable)
        picker.tap()
        let option = control(choice)
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
    }

    private func toggle(_ identifier: String) -> String {
        let toggle = control(identifier)
        XCTAssertTrue(toggle.isHittable)
        let value = toggle.value as? String == "1" ? "0" : "1"
        // The SwiftUI switch's accessibility frame includes its label.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, value)
        return value
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
