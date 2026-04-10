import Foundation
import XCTest

@MainActor
final class MarketingScreenshotTests: XCTestCase {
    private let runtimeConfigPath = "/tmp/nodex-ui-test-config.plist"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testMarketingScreenshots() throws {
        let outputDirectory = try screenshotDirectory()
        try resetOutputDirectory(outputDirectory)

        captureOnboardingShots(to: outputDirectory)
        captureDemoShots(to: outputDirectory)
    }

    private func captureOnboardingShots(to outputDirectory: URL) {
        guard keyFixture() != nil else { return }
        let app = configuredApp(directImport: true)
        XCUIDevice.shared.orientation = .portrait
        app.launch()

        waitFor(app.buttons["onboarding.primary"], timeout: 10)
        try? saveScreenshot(named: "01-onboarding-welcome", to: outputDirectory)

        tap(app.buttons["onboarding.primary"])

        fillConnectionDetails(in: app)
        tap(app.buttons["onboarding.primary"])

        waitFor(app.staticTexts["Authentication"], timeout: 10)
        fillAuthenticationDetails(in: app)
        tap(app.buttons["onboarding.importKey"])

        let importedKey = app.descendants(matching: .any)
            .matching(identifier: "onboarding.importedKey")
            .firstMatch
        waitFor(importedKey, timeout: 10)
        try? saveScreenshot(named: "02-onboarding-details", to: outputDirectory)

        try? saveScreenshot(named: "03-onboarding-auth", to: outputDirectory)
        app.terminate()
    }

    private func captureDemoShots(to outputDirectory: URL) {
        let app = configuredApp(directImport: false)
        XCUIDevice.shared.orientation = .portrait
        app.launch()

        waitFor(app.buttons["onboarding.tryDemo"], timeout: 10)
        tap(app.buttons["onboarding.tryDemo"])

        waitFor(app.staticTexts["Demo Server"], timeout: 15)
        waitFor(app.buttons["Overview"], timeout: 10)
        try? saveScreenshot(named: "04-overview", to: outputDirectory)

        tapRootTab("Network", in: app)
        settleAfterTabTransition()
        try? saveScreenshot(named: "05-network", to: outputDirectory)

        tapRootTab("Services", in: app)
        settleAfterTabTransition()
        try? saveScreenshot(named: "06-services", to: outputDirectory)

        tapRootTab("Docker", in: app)
        settleAfterTabTransition()
        try? saveScreenshot(named: "07-docker", to: outputDirectory)

        tapRootTab("Settings", in: app)
        settleAfterTabTransition()
        try? saveScreenshot(named: "08-settings", to: outputDirectory)

        tap(app.buttons["settings.metricsHistory"])
        settleAfterTabTransition()
        try? saveScreenshot(named: "09-history", to: outputDirectory)

        app.terminate()
    }

    private func configuredApp(directImport: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        var arguments = [
            "-NODEX_UI_TESTING",
            "-NODEX_UI_TEST_RESET",
            "-ApplePersistenceIgnoreState",
            "YES"
        ]
        if directImport {
            arguments.append("-NODEX_UI_TEST_DIRECT_KEY_IMPORT")
        }
        app.launchArguments += arguments
        if let fixture = keyFixture() {
            app.launchEnvironment["NODEX_UI_TEST_KEY_NAME"] = fixture.name
            app.launchEnvironment["NODEX_UI_TEST_KEY_TEXT"] = fixture.text
        }
        return app
    }

    private func runtimeConfigurationValue(forKey key: String) -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let value = environment[key], !value.isEmpty {
            return value
        }

        guard
            let data = FileManager.default.contents(atPath: runtimeConfigPath),
            let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
            let dictionary = plist as? [String: String]
        else {
            return nil
        }

        return dictionary[key]
    }

    private func keyFixture() -> (name: String, text: String)? {
        if let inlineText = normalizedFixtureValue(runtimeConfigurationValue(forKey: "NODEX_UI_TEST_KEY_TEXT")) {
            return (
                name: normalizedFixtureValue(runtimeConfigurationValue(forKey: "NODEX_UI_TEST_KEY_NAME"))
                    ?? "ui-test-key",
                text: inlineText
            )
        }

        guard
            let rawPath = normalizedFixtureValue(runtimeConfigurationValue(forKey: "NODEX_UI_TEST_KEY_PATH"))
        else {
            return nil
        }

        let url = URL(fileURLWithPath: rawPath)
        guard
            let text = try? String(contentsOf: url, encoding: .utf8),
            let normalizedText = normalizedFixtureValue(text)
        else {
            return nil
        }

        return (
            name: normalizedFixtureValue(runtimeConfigurationValue(forKey: "NODEX_UI_TEST_KEY_NAME"))
                ?? url.lastPathComponent,
            text: normalizedText
        )
    }

    private func normalizedFixtureValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func fillConnectionDetails(in app: XCUIApplication) {
        let nameField = app.textFields["onboarding.serverName"]
        scrollIntoViewIfNeeded(nameField, in: app)
        tap(nameField)
        app.typeText("Demo Server")
        dismissKeyboardIfPresent(in: app)

        let hostField = app.textFields["onboarding.host"]
        scrollIntoViewIfNeeded(hostField, in: app)
        tap(hostField)
        app.typeText("demo.nodex.app")
        dismissKeyboardIfPresent(in: app)

        let portField = app.textFields["onboarding.port"]
        scrollIntoViewIfNeeded(portField, in: app)
        tap(portField)
        app.typeText("22")
        dismissKeyboardIfPresent(in: app)
    }

    private func fillAuthenticationDetails(in app: XCUIApplication) {
        let usernameField = app.textFields["onboarding.username"]
        scrollIntoViewIfNeeded(usernameField, in: app)
        tap(usernameField)
        app.typeText("demo")
        dismissKeyboardIfPresent(in: app)

        let sshKeyButton = waitForChoiceButton(in: app, title: "SSH Key", timeout: 10)
        tap(sshKeyButton)
    }

    private func screenshotDirectory() throws -> URL {
        guard let homePath = ProcessInfo.processInfo.environment["HOME"], !homePath.isEmpty else {
            throw NSError(domain: "NodexMarketingScreenshots", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Missing HOME environment variable."
            ])
        }

        let home = URL(fileURLWithPath: homePath)
        let family = UIDevice.current.userInterfaceIdiom == .pad ? "iPad13" : "iPhone17ProMax"
        return home
            .appendingPathComponent("Desktop", isDirectory: true)
            .appendingPathComponent("NodexScreenshots", isDirectory: true)
            .appendingPathComponent(family, isDirectory: true)
    }

    private func resetOutputDirectory(_ directory: URL) throws {
        try? FileManager.default.removeItem(at: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func saveScreenshot(named name: String, to directory: URL) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let destination = directory.appendingPathComponent(name).appendingPathExtension("png")
        try screenshot.pngRepresentation.write(to: destination, options: .atomic)
    }

    private func waitFor(_ element: XCUIElement, timeout: TimeInterval) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout))
    }

    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.waitForExistence(timeout: 10))
        element.tap()
    }

    private func dismissKeyboardIfPresent(in app: XCUIApplication) {
        let doneButton = app.buttons["Done"]
        if doneButton.exists {
            doneButton.tap()
            return
        }

        let returnKey = app.keyboards.buttons["Return"]
        if returnKey.exists {
            returnKey.tap()
        }
    }

    private func scrollIntoViewIfNeeded(_ element: XCUIElement, in app: XCUIApplication) {
        if element.isHittable {
            return
        }

        let scrollables = [
            app.tables.firstMatch,
            app.collectionViews.firstMatch,
            app.scrollViews.firstMatch
        ].filter { $0.exists }

        for _ in 0..<10 {
            if element.isHittable {
                return
            }
            if let scrollable = scrollables.first {
                scrollable.swipeUp()
            } else {
                app.swipeUp()
            }
        }

        XCTAssertTrue(element.waitForExistence(timeout: 5))
    }

    private func tapRootTab(_ title: String, in app: XCUIApplication) {
        let predicate = NSPredicate(format: "label == %@", title)
        let candidates = [
            app.tabBars.buttons.matching(predicate).firstMatch,
            app.buttons.matching(predicate).firstMatch,
            app.staticTexts.matching(predicate).firstMatch
        ]

        for candidate in candidates where candidate.waitForExistence(timeout: 2) {
            if candidate.isHittable {
                candidate.tap()
            } else {
                candidate.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
            return
        }

        XCTFail("Missing root tab \(title)")
    }

    private func settleAfterTabTransition() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.8))
    }

    private func waitForChoiceButton(
        in app: XCUIApplication,
        title: String,
        timeout: TimeInterval
    ) -> XCUIElement {
        let candidates = [
            app.buttons[title],
            app.otherElements[title],
            app.segmentedControls.buttons[title]
        ]

        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for candidate in candidates where candidate.exists {
                return candidate
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline

        XCTFail("Missing choice button \(title)")
        return candidates[0]
    }
}
