import XCTest

@MainActor
final class SettingsFoldersTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        continueAfterFailure = false
    }

    func testFiveFoldersSummarizeExistingPreferences() {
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
        XCTAssertEqual(app.switches["settings.animations"].value as? String, "0")
        back()
        openFolder("audio", title: "Read-along & Audio")
        XCTAssertEqual(app.switches["settings.backgroundAudio"].value as? String, "1")
        XCTAssertTrue(app.staticTexts["For older phones that want it quicker; least precise."].exists)
        back()
        openFolder("about", title: "About")
        XCTAssertTrue(app.staticTexts[version].exists)
    }

    func testControlsUpdateSummariesAndPersistAfterRelaunch() {
        app.launchArguments = ["-inkandecho.hasCompletedOnboarding", "YES"]
        app.launch()
        openSettings()

        openFolder("appearance", title: "Appearance")
        let theme = choose("settings.theme", options: ["Dark", "Light"])
        let animations = toggle("settings.animations")
        back()
        XCTAssertEqual(folder("appearance").value as? String, theme)

        openFolder("reading", title: "Reading")
        let color = choose("settings.highlightColor", options: ["Rose", "Sage"])
        back()
        XCTAssertEqual(folder("reading").value as? String, color)

        openFolder("audio", title: "Read-along & Audio")
        let narration = choose("settings.readAlong", options: ["Sentence", "Off"])
        let alignment = choose("settings.alignment", options: ["Light and fast", "Normal"])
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
        XCTAssertEqual(app.switches["settings.animations"].value as? String, animations)
        back()
        openFolder("audio", title: "Read-along & Audio")
        XCTAssertEqual(app.switches["settings.backgroundAudio"].value as? String, backgroundAudio)
    }

    func testSupportAndAboutActionsAreReachable() {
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
        XCTAssertTrue(app.staticTexts["Finding books"].waitForExistence(timeout: 5))
        app.buttons["Done"].lastMatch.tap()
        back()
        openFolder("about", title: "About")
        app.buttons["Licences"].tap()
        XCTAssertTrue(app.navigationBars["Licences"].waitForExistence(timeout: 5))
    }

    private func openSettings() {
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        XCTAssertTrue(folder("appearance").waitForExistence(timeout: 5))
    }

    private func folder(_ name: String) -> XCUIElement {
        app.descendants(matching: .any)["settings.folder.\(name)"].firstMatch
    }

    private func openFolder(_ name: String, title: String) {
        folder(name).tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
    }

    private func back() {
        app.navigationBars.buttons["Settings"].tap()
        XCTAssertTrue(folder("appearance").waitForExistence(timeout: 5))
    }

    private func choose(_ identifier: String, options: [String]) -> String {
        let picker = app.descendants(matching: .any)[identifier].firstMatch
        XCTAssertTrue(picker.isHittable)
        let choice = picker.value as? String == options[0] ? options[1] : options[0]
        picker.tap()
        let option = app.buttons[choice].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        option.tap()
        return choice
    }

    private func toggle(_ identifier: String) -> String {
        let control = app.switches[identifier]
        XCTAssertTrue(control.isHittable)
        let value = control.value as? String == "1" ? "0" : "1"
        control.tap()
        XCTAssertEqual(control.value as? String, value)
        return value
    }
}
