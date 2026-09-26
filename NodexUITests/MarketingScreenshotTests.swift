import Foundation
import XCTest

@MainActor
final class MarketingScreenshotTests: XCTestCase {
    private let runtimeConfiguration = UITestRuntimeConfigurationSource()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testMarketingScreenshots() throws {
        let outputDirectory = try screenshotDirectory()
        try resetOutputDirectory(outputDirectory)

        try captureOnboardingShots(to: outputDirectory)
        try captureDemoShots(to: outputDirectory)
        try assertNoExactDuplicateScreenshots(in: outputDirectory)
    }

    private func captureOnboardingShots(to outputDirectory: URL) throws {
        let app = configuredApp(directImport: true)
        XCUIDevice.shared.orientation = .portrait
        launchIntoStableOnboarding(app)

        _ = waitForPrimaryButton(in: app, title: "Get Started", timeout: 10)
        try saveScreenshot(named: "01-onboarding-welcome", to: outputDirectory)

        tap(waitForPrimaryButton(in: app, title: "Get Started", timeout: 10))

        fillConnectionDetails(in: app)
        try saveScreenshot(named: "02-onboarding-details", to: outputDirectory)

        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 10))

        waitFor(app.staticTexts["Authentication"], timeout: 10)
        fillAuthenticationDetails(in: app)
        if keyFixture() != nil {
            tap(app.buttons["onboarding.importKey"])
            let importedKey = app.descendants(matching: .any)
                .matching(identifier: "onboarding.importedKey")
                .firstMatch
            waitFor(importedKey, timeout: 10)
        }
        settleAfterTabTransition()
        try saveScreenshot(named: "03-onboarding-auth", to: outputDirectory)
        app.terminate()
    }

    private func captureDemoShots(to outputDirectory: URL) throws {
        let app = configuredApp(directImport: false)
        XCUIDevice.shared.orientation = .portrait
        launchIntoDemoMode(app)

        waitFor(app.staticTexts["Demo Server"], timeout: 15)
        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 10).exists)
        try saveScreenshot(named: "04-overview", to: outputDirectory)

        tapRootTab("Network", in: app)
        settleAfterTabTransition()
        try saveScreenshot(named: "05-network", to: outputDirectory)

        tapRootTab("Services", in: app)
        settleAfterTabTransition()
        try saveScreenshot(named: "06-services", to: outputDirectory)

        tapRootTab("Docker", in: app)
        settleAfterTabTransition()
        try saveScreenshot(named: "07-docker", to: outputDirectory)

        tapRootTab("Settings", in: app)
        settleAfterTabTransition()
        try saveScreenshot(named: "08-settings", to: outputDirectory)

        let metricsHistory = scrollToElement(
            in: app,
            identifier: "settings.metricsHistory",
            fallbackLabel: "Metrics History",
            timeout: 10
        )
        tap(metricsHistory)
        settleAfterTabTransition()
        waitForHistoryData(in: app, timeout: 10)
        try saveScreenshot(named: "09-history", to: outputDirectory)

        app.terminate()
    }

    private func configuredApp(directImport: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += UITestLaunchConfiguration(directKeyImport: directImport).arguments
        if let fixture = keyFixture() {
            app.launchEnvironment["NODEX_UI_TEST_KEY_NAME"] = fixture.name
            app.launchEnvironment["NODEX_UI_TEST_KEY_TEXT"] = fixture.text
        }
        return app
    }

    private func runtimeConfigurationValue(forKey key: String) -> String? {
        runtimeConfiguration.value(forKey: key)
    }

    private func keyFixture() -> UITestKeyFixture? {
        UITestKeyFixture.load(read: runtimeConfigurationValue(forKey:))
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

        scrollIntoViewIfNeeded(app.textFields["onboarding.port"], in: app)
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

    private func assertNoExactDuplicateScreenshots(in directory: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )
        .filter { $0.pathExtension == "png" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

        XCTAssertEqual(files.count, 9, "Every screen in the tour must produce a screenshot")
        var seen: [Data: String] = [:]
        for file in files {
            let data = try Data(contentsOf: file)
            if let first = seen[data] {
                XCTFail("Duplicate screenshot data: \(first) and \(file.lastPathComponent)")
            } else {
                seen[data] = file.lastPathComponent
            }
        }
    }

    private func saveScreenshot(named name: String, to directory: URL) throws {
        let screenshot = XCUIScreen.main.screenshot()
        let destination = directory.appendingPathComponent(name).appendingPathExtension("png")
        try screenshot.pngRepresentation.write(to: destination, options: .atomic)
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func waitFor(_ element: XCUIElement, timeout: TimeInterval) {
        XCTAssertTrue(element.waitForExistence(timeout: timeout))
    }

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

        XCTFail("Missing primary button \(title)")
        return identified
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

        let continueButton = app.toolbars.buttons["Continue"]
        if continueButton.exists {
            continueButton.tap()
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

    private func scrollToElement(
        in app: XCUIApplication,
        identifier: String,
        fallbackLabel: String,
        timeout: TimeInterval
    ) -> XCUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        let scrollables = [
            app.tables.firstMatch,
            app.collectionViews.firstMatch,
            app.scrollViews.firstMatch
        ]

        repeat {
            let identified = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
            if identified.exists, identified.isHittable {
                return identified
            }

            let labeled = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label == %@", fallbackLabel))
                .firstMatch
            if labeled.exists, labeled.isHittable {
                return labeled
            }

            if let scrollable = scrollables.first(where: { $0.exists }) {
                scrollable.swipeUp()
            } else {
                app.swipeUp()
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline

        XCTFail("Missing visible UI element \(identifier)")
        return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func tapRootTab(_ title: String, in app: XCUIApplication) {
        let candidate = waitForRootTab(title, in: app, timeout: 10)
        guard candidate.exists else {
            XCTFail("Missing root tab \(title)")
            return
        }
        if candidate.isHittable {
            candidate.tap()
        } else {
            candidate.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
    }

    private func waitForRootTab(
        _ title: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> XCUIElement {
        let predicate = NSPredicate(format: "label == %@", title)
        let tabBarButton = app.tabBars.buttons.matching(predicate).firstMatch
        let rootButton = app.buttons.matching(predicate).firstMatch
        let rootText = app.staticTexts.matching(predicate).firstMatch
        let deadline = Date().addingTimeInterval(timeout)

        repeat {
            if tabBarButton.exists {
                return tabBarButton
            }

            if rootButton.exists {
                return rootButton
            }

            if rootText.exists {
                return rootText
            }

            if let bottomCandidate = bottomAlignedElement(matching: predicate, in: app) {
                return bottomCandidate
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline

        return tabBarButton
    }

    private func bottomAlignedElement(
        matching predicate: NSPredicate,
        in app: XCUIApplication
    ) -> XCUIElement? {
        let bottomStart = app.frame.maxY * 0.72
        let queries = [
            app.buttons.matching(predicate),
            app.otherElements.matching(predicate),
            app.staticTexts.matching(predicate)
        ]

        for query in queries {
            for index in 0..<query.count {
                let candidate = query.element(boundBy: index)
                if candidate.exists, candidate.frame.minY >= bottomStart {
                    return candidate
                }
            }
        }

        return nil
    }

    private func waitForHistoryData(in app: XCUIApplication, timeout: TimeInterval) {
        let populatedPoints = app.descendants(matching: .any).matching(
            NSPredicate(format: "label MATCHES %@", ".*[1-9][0-9]*( data)? points.*")
        ).firstMatch
        let emptyState = app.staticTexts["No data available"]
        let deadline = Date().addingTimeInterval(timeout)

        repeat {
            if populatedPoints.exists, !emptyState.exists {
                return
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline

        XCTFail("History screenshot is missing demo metric data.\n\(app.debugDescription)")
    }

    private func launchIntoStableOnboarding(_ app: XCUIApplication) {
        app.launch()
        if app.buttons["onboarding.tryDemo"].waitForExistence(timeout: 10)
            || waitForRootTab("Overview", in: app, timeout: 2).exists
        {
            return
        }

        app.terminate()
        app.launch()
    }

    private func launchIntoDemoMode(_ app: XCUIApplication) {
        launchIntoStableOnboarding(app)
        if !waitForRootTab("Overview", in: app, timeout: 1).exists {
            tap(app.buttons["onboarding.tryDemo"])
        }
        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 12).exists)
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
