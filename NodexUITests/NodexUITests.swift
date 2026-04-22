import XCTest

final class NodexUITests: XCTestCase {
    private let runtimeConfigPath = "/tmp/nodex-ui-test-config.plist"

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testDemoModeShowsMainTabs() throws {
        let app = configuredApp(directImport: false)
        launchIntoStableOnboarding(app)
        if !app.tabBars.buttons["Overview"].exists {
            tap(waitForTryDemo(in: app))
        }

        XCTAssertTrue(app.tabBars.buttons["Overview"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.tabBars.buttons["Network"].exists)
        XCTAssertTrue(app.tabBars.buttons["Services"].exists)
        XCTAssertTrue(app.tabBars.buttons["Docker"].exists)
        XCTAssertTrue(app.tabBars.buttons["Settings"].exists)
    }

    @MainActor
    func testDemoModeSettingsToolsOpen() throws {
        let app = configuredApp(directImport: false)
        launchIntoStableOnboarding(app)
        if !app.tabBars.buttons["Overview"].exists {
            tap(waitForTryDemo(in: app))
        }

        openRootTab("Settings", in: app)

        let metricsHistory = waitForElement(
            in: app,
            identifier: "settings.metricsHistory",
            fallbackLabel: "Metrics History",
            timeout: 10
        )
        tap(metricsHistory)
        XCTAssertTrue(app.navigationBars.staticTexts["History"].waitForExistence(timeout: 10))
        navigateBack(in: app)

        let knownHosts = waitForElement(
            in: app,
            identifier: "settings.knownHosts",
            fallbackLabel: "Known Hosts",
            timeout: 10
        )
        tap(knownHosts)
        XCTAssertTrue(app.navigationBars.staticTexts["Known Hosts"].waitForExistence(timeout: 10))
        navigateBack(in: app)

        let sshKeys = waitForElement(
            in: app,
            identifier: "SSH Keys",
            fallbackLabel: "SSH Keys",
            timeout: 10
        )
        tap(sshKeys)
        XCTAssertTrue(app.navigationBars.staticTexts["SSH Key Library"].waitForExistence(timeout: 10))
    }

    @MainActor
    func testOnboardingSaveForLaterRoutesToSettings() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        tap(
            waitForElement(
                in: app,
                identifier: "onboarding.primary",
                fallbackLabel: "Get Started",
                timeout: 10
            )
        )

        fillConnectionDetails(
            in: app,
            name: "Later Server",
            host: "example.invalid",
            port: "40022"
        )

        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 5))

        fillAuthenticationDetails(in: app, username: "bolyki")

        tap(waitForChoiceButton(in: app, title: "Later", timeout: 5))

        tap(waitForPrimaryButton(in: app, title: "Save for Later", timeout: 5))

        let settingsTab = app.tabBars.buttons["Settings"]
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 10))
        let selectedValue = settingsTab.value as? String
        XCTAssertTrue(settingsTab.isSelected || selectedValue?.localizedCaseInsensitiveContains("selected") == true)
    }

    @MainActor
    func testOnboardingCreatesServerAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration(
            "Set NODEX_UI_TEST_LIVE_HOST and NODEX_UI_TEST_LIVE_USERNAME to run live Nodex onboarding."
        )

        let app = configuredApp()
        app.launch()

        tap(
            waitForElement(
                in: app,
                identifier: "onboarding.primary",
                fallbackLabel: "Get Started",
                timeout: 10
            )
        )

        fillConnectionDetails(
            in: app,
            name: live.name,
            host: live.host,
            port: live.port
        )

        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 5))

        fillAuthenticationDetails(in: app, username: live.username)

        tap(waitForChoiceButton(in: app, title: "SSH Key", timeout: 5))

        let importButton = app.buttons["onboarding.importKey"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()

        let importedKey = app.otherElements["onboarding.importedKey"]
        let removeKeyButton = app.buttons["onboarding.removeKey"]
        let importStatus = app.otherElements["onboarding.authStatus"]
        let importReady =
            importedKey.waitForExistence(timeout: 5)
                || removeKeyButton.waitForExistence(timeout: 5)

        if !importReady, importStatus.exists {
            XCTFail("Key import failed: \(importStatus.label)")
        }
        XCTAssertTrue(importReady)

        tap(waitForPrimaryButton(in: app, title: "Test Connection", timeout: 5))

        tap(waitForConnectedPrimaryButton(in: app, timeout: 50))

        XCTAssertTrue(app.tabBars.buttons["Overview"].waitForExistence(timeout: 30))
        XCTAssertTrue(
            app.staticTexts[live.name].waitForExistence(timeout: 10)
                || app.buttons["Switch Server"].waitForExistence(timeout: 5)
                || app.buttons["Refresh"].waitForExistence(timeout: 5)
        )

        openRootTab("Network", in: app)
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Switch Server"].waitForExistence(timeout: 5))

        openRootTab("Services", in: app)
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Switch Server"].waitForExistence(timeout: 5))

        openRootTab("Docker", in: app)
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Switch Server"].waitForExistence(timeout: 5))

        openRootTab("Settings", in: app)
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Switch Server"].waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.staticTexts[live.name].waitForExistence(timeout: 5)
                || app.staticTexts[live.host].waitForExistence(timeout: 5)
        )
    }

    @MainActor
    private func configuredApp(directImport: Bool = true) -> XCUIApplication {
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

    private func requireLiveSSHConfiguration(_ message: String) throws -> LiveSSHTestConfiguration {
        guard let configuration = LiveSSHTestConfiguration.load(read: runtimeConfigurationValue(forKey:)) else {
            throw XCTSkip(message)
        }
        return configuration
    }

    @MainActor
    private func launchIntoStableOnboarding(_ app: XCUIApplication) {
        app.launch()
        if app.buttons["onboarding.tryDemo"].waitForExistence(timeout: 10)
            || app.buttons["Overview"].waitForExistence(timeout: 2)
        {
            return
        }

        app.terminate()
        app.launch()
    }

    @MainActor
    private func waitForTryDemo(in app: XCUIApplication) -> XCUIElement {
        return waitForElement(
            in: app,
            identifier: "onboarding.tryDemo",
            fallbackLabel: "Try Demo",
            timeout: 10
        )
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

    @MainActor
    private func fillConnectionDetails(
        in app: XCUIApplication,
        name: String,
        host: String,
        port: String
    ) {
        let nameField = app.textFields["onboarding.serverName"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.clearAndTypeText(name)
        dismissKeyboardIfPresent(in: app)

        let hostField = app.textFields["onboarding.host"]
        XCTAssertTrue(hostField.exists)
        scrollIntoViewIfNeeded(hostField, in: app)
        hostField.clearAndTypeText(host)
        dismissKeyboardIfPresent(in: app)

        let portField = app.textFields["onboarding.port"]
        XCTAssertTrue(portField.exists)
        scrollIntoViewIfNeeded(portField, in: app)
        portField.clearAndTypeText(port)
        dismissKeyboardIfPresent(in: app)
    }

    @MainActor
    private func fillAuthenticationDetails(in app: XCUIApplication, username: String) {
        let usernameField = app.textFields["onboarding.username"]
        XCTAssertTrue(usernameField.waitForExistence(timeout: 5))
        scrollIntoViewIfNeeded(usernameField, in: app)
        usernameField.clearAndTypeText(username)
        dismissKeyboardIfPresent(in: app)
    }

    @MainActor
    private func waitForElement(
        in app: XCUIApplication,
        identifier: String,
        fallbackLabel: String? = nil,
        timeout: TimeInterval
    ) -> XCUIElement {
        let identifierMatch = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if identifierMatch.waitForExistence(timeout: timeout) {
            return identifierMatch
        }

        if let fallbackLabel {
            let candidates = [
                app.buttons[fallbackLabel],
                app.otherElements[fallbackLabel],
                app.staticTexts[fallbackLabel],
                app.segmentedControls.buttons[fallbackLabel]
            ]

            for candidate in candidates where candidate.waitForExistence(timeout: 1) {
                return candidate
            }
        }

        XCTContext.runActivity(named: "App hierarchy") { activity in
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "UI Debug Description"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }

        XCTFail("Missing UI element '\(identifier)'")
        return identifierMatch
    }

    @MainActor
    private func waitForPrimaryButton(
        in app: XCUIApplication,
        title: String,
        timeout: TimeInterval
    ) -> XCUIElement {
        let identified = app.descendants(matching: .any).matching(identifier: "onboarding.primary").firstMatch
        let fallback = app.buttons[title]
        let deadline = Date().addingTimeInterval(timeout)

        repeat {
            if identified.exists, identified.isEnabled, element(identified, matchesTitle: title) {
                return identified
            }

            if fallback.exists, fallback.isEnabled {
                return fallback
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline

        XCTContext.runActivity(named: "App hierarchy") { activity in
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "UI Debug Description"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }

        XCTFail("Missing primary button titled '\(title)'")
        return identified
    }

    @MainActor
    private func waitForConnectedPrimaryButton(
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> XCUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        let identified = app.buttons["onboarding.primary"]
        let titled = app.buttons["Finish & Connect"]
        let trustButton = app.buttons["knownHostsPrompt.trust"]
        let status = app.otherElements["onboarding.authStatus"]

        repeat {
            if trustButton.exists {
                tap(trustButton)
                continue
            }

            if identified.exists, identified.isEnabled, element(identified, matchesTitle: "Finish & Connect") {
                return identified
            }

            if titled.exists, titled.isEnabled {
                return titled
            }

            if status.exists {
                let label = status.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if
                    !label.isEmpty,
                    label != "Connecting…",
                    label.hasPrefix("Failed:")
                        || label.localizedCaseInsensitiveContains("isn't supported yet")
                {
                    XCTFail("Live auth did not complete: \(label)")
                    return status
                }
            }

            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline

        XCTContext.runActivity(named: "App hierarchy") { activity in
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "UI Debug Description"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }

        XCTFail("Live auth did not reach 'Finish & Connect'")
        return status
    }

    @MainActor
    private func waitForChoiceButton(
        in app: XCUIApplication,
        title: String,
        timeout: TimeInterval
    ) -> XCUIElement {
        let candidates = [
            app.buttons[title],
            app.otherElements[title]
        ]

        for candidate in candidates where candidate.waitForExistence(timeout: timeout) {
            return candidate
        }

        XCTContext.runActivity(named: "App hierarchy") { activity in
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "UI Debug Description"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }

        XCTFail("Missing choice button '\(title)'")
        return candidates[0]
    }

    @MainActor
    private func tap(_ element: XCUIElement) {
        XCTAssertTrue(element.exists)

        if element.isHittable {
            element.tap()
            return
        }

        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    @MainActor
    private func openRootTab(_ title: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[title]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tap(tab)
    }

    @MainActor
    private func navigateBack(in app: XCUIApplication) {
        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        tap(backButton)
    }

    @MainActor
    private func dismissKeyboardIfPresent(in app: XCUIApplication) {
        let toolbarDone = app.toolbars.buttons["Done"]
        if toolbarDone.waitForExistence(timeout: 0.5) {
            toolbarDone.tap()
            return
        }

        let keyboardDone = app.keyboards.buttons["Done"]
        if keyboardDone.waitForExistence(timeout: 0.5) {
            keyboardDone.tap()
            return
        }

        let returnButtons = ["Return", "return"]
        for title in returnButtons {
            let button = app.keyboards.buttons[title]
            if button.waitForExistence(timeout: 0.2) {
                button.tap()
                return
            }
        }
    }

    @MainActor
    private func scrollIntoViewIfNeeded(_ element: XCUIElement, in app: XCUIApplication) {
        guard !element.isHittable else { return }

        for _ in 0..<3 {
            app.swipeUp()
            if element.isHittable {
                return
            }
        }
    }

    @MainActor
    private func element(_ element: XCUIElement, matchesTitle title: String) -> Bool {
        if element.label == title {
            return true
        }

        if let value = element.value as? String, value == title {
            return true
        }

        return false
    }
}

private extension XCUIElement {
    @MainActor
    func clearAndTypeText(_ text: String) {
        focusForTyping()

        if let stringValue = value as? String, !stringValue.isEmpty {
            let deleteSequence = String(repeating: XCUIKeyboardKey.delete.rawValue, count: stringValue.count)
            typeText(deleteSequence)
        }

        typeText(text)
    }

    @MainActor
    private func focusForTyping() {
        if waitForKeyboardFocus(timeout: 0.5) {
            return
        }

        for _ in 0..<3 {
            tap()
            if waitForKeyboardFocus(timeout: 0.5) {
                return
            }

            coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            if waitForKeyboardFocus(timeout: 0.5) {
                return
            }
        }
    }

    @MainActor
    private func waitForKeyboardFocus(timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "hasKeyboardFocus == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: self)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
