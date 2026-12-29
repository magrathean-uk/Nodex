import XCTest

final class NodexUITests: XCTestCase {
    private let runtimeConfiguration = UITestRuntimeConfigurationSource()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testDemoModeShowsMainTabs() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)

        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 10).exists)
        XCTAssertTrue(waitForRootTab("Network", in: app, timeout: 2).exists)
        XCTAssertTrue(waitForRootTab("Services", in: app, timeout: 2).exists)
        XCTAssertTrue(waitForRootTab("Containers", in: app, timeout: 2).exists)
        XCTAssertTrue(waitForRootTab("Settings", in: app, timeout: 2).exists)

        XCTAssertTrue(waitForLiveReadings(in: app, timeout: 10))
        app.swipeDown()
        openRootTab("Network", in: app)
        app.swipeDown()
        openRootTab("Containers", in: app)
        XCTAssertTrue(app.staticTexts["nginx-proxy"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["redis-cache"].exists)
        openRootTab("Overview", in: app)
        XCTAssertTrue(waitForLiveReadings(in: app, timeout: 5))
        XCTAssertFalse(app.staticTexts["Negotiating SSH session."].exists)
    }

    @MainActor
    func testOnboardingWithAccessibilityTextSize() throws {
        let app = configuredApp(directImport: false)
        app.launchArguments += [
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        app.launch()
        let start = waitForPrimaryButton(in: app, title: "Get Started", timeout: 10)
        XCTAssertTrue(start.isHittable)
        let demo = app.buttons["onboarding.tryDemo"]
        XCTAssertTrue(demo.isHittable)
        XCTAssertLessThanOrEqual(start.frame.maxY, demo.frame.minY)
        let welcome = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        welcome.name = "accessibility-onboarding-welcome"
        welcome.lifetime = .keepAlways
        add(welcome)
        tap(start)
        XCTAssertTrue(app.textFields["onboarding.serverName"].waitForExistence(timeout: 5))
        let details = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        details.name = "accessibility-onboarding-details"
        details.lifetime = .keepAlways
        add(details)
    }

    /// Every text of a volume row stays inside its row and clear of the others at the largest text size, in the disk
    /// detail and in Overview. Run it on the narrowest screen: the width of the app is in the activity log.
    @MainActor
    func testVolumeRowsFitAtTheLargestTextSize() throws {
        // One failed screen must not hide the measurement of the other.
        continueAfterFailure = true
        let app = configuredApp(directImport: false)
        app.launchArguments += [
            "-NODEX_UI_TEST_WIDE_CAPACITIES",
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityXXXL",
        ]
        launchIntoDemoMode(app)

        let disk = scrollToElement(in: app, identifier: "overview.reading.disk", fallbackLabel: "Disk", timeout: 28)
        // The row can be tapped before the first poll, when the detail would open without a volume.
        XCTAssertTrue(waitForPercentage("overview.reading.disk", in: app, timeout: 30), "Disk shows no measured value")
        tap(disk)
        XCTAssertTrue(waitForScreenTitle("Disk Detail", in: app, timeout: 10))
        assertVolumeRowFits(in: app, screen: "disk-detail")
        navigateBack(in: app)
        XCTAssertTrue(disk.waitForExistence(timeout: 5))
        assertVolumeRowFits(in: app, screen: "overview")
    }

    @MainActor
    private func assertVolumeRowFits(in app: XCUIApplication, screen: String) {
        let capacityLabel = "1023 GiB / 1023 GiB"
        let capacity = scrollToElement(in: app, identifier: capacityLabel, fallbackLabel: capacityLabel, timeout: 28)
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "accessibility-storage-\(screen)"
        picture.lifetime = .keepAlways
        add(picture)

        let row = app.cells.containing(NSPredicate(format: "label == %@", capacityLabel)).firstMatch
        guard capacity.exists, row.exists else { return XCTFail("\(screen): no volume row with \(capacityLabel)") }
        let bounds = row.frame
        let texts = row.staticTexts.allElementsBoundByIndex.map { (label: $0.label, frame: $0.frame) }
        let measured = texts.map { "\($0.label): \($0.frame)" }.joined(separator: "\n")
        XCTContext.runActivity(named: "\(screen): app \(app.frame.width) pt wide, row \(bounds)\n\(measured)") { _ in }

        for expected in ["/", "100%", "ext4", capacityLabel] {
            XCTAssertTrue(texts.contains { $0.label == expected }, "\(screen): the row does not show \(expected)")
        }
        for (index, text) in texts.enumerated() {
            // Frames are rounded to pixels, so a point of tolerance on each side.
            XCTAssertTrue(
                bounds.insetBy(dx: -1, dy: -1).contains(text.frame),
                "\(screen): \(text.label) at \(text.frame) leaves its row \(bounds)")
            for other in texts[(index + 1)...] {
                XCTAssertFalse(
                    text.frame.insetBy(dx: 1, dy: 1).intersects(other.frame.insetBy(dx: 1, dy: 1)),
                    "\(screen): \(text.label) overlaps \(other.label)")
            }
        }
    }

    @MainActor
    func testOnboardingBackPreservesConnectionDetails() throws {
        let app = configuredApp(directImport: false)
        app.launch()
        tap(waitForPrimaryButton(in: app, title: "Get Started", timeout: 10))
        fillConnectionDetails(in: app, name: "Saved draft", host: "example.invalid", port: "2222")
        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 5))
        let back = app.buttons["onboarding.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        tap(back)
        XCTAssertEqual(app.textFields["onboarding.serverName"].value as? String, "Saved draft")
        XCTAssertEqual(app.textFields["onboarding.host"].value as? String, "example.invalid")
        XCTAssertEqual(app.textFields["onboarding.port"].value as? String, "2222")
        tap(back)
        XCTAssertTrue(app.buttons["onboarding.tryDemo"].waitForExistence(timeout: 5))
    }

    /// The list filters while the search has a text, and shows its rows again once the text is cleared. Each row is the
    /// first of its list: the keyboard stays, and a row below it might not exist.
    @MainActor
    func testDemoSearchCanBeCleared() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)

        for (tab, placeholder, demoRow, noMatches) in [
            ("Services", "Search services", "ssh.service", "No matches"),
            ("Containers", "Search containers", "redis-cache", "No matching containers"),
        ] {
            openRootTab(tab, in: app)
            let search = app.searchFields[placeholder]
            XCTAssertTrue(search.waitForExistence(timeout: 10))
            let row = element(containing: demoRow, in: app)
            let emptyState = element(containing: noMatches, in: app)
            XCTAssertTrue(row.waitForExistence(timeout: 15), "\(tab) does not list \(demoRow)")
            XCTAssertFalse(emptyState.exists, "\(tab) reports no matches without a search")
            tap(search)
            search.typeText("no-matching-nodex-item")
            XCTAssertTrue(emptyState.waitForExistence(timeout: 5), "\(tab) does not say that nothing matches")
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "\(tab) still lists \(demoRow) during the search")
            let clear = search.buttons["Clear text"]
            XCTAssertTrue(clear.waitForExistence(timeout: 5))
            tap(clear)
            XCTAssertTrue((search.value as? String) == placeholder || (search.value as? String) == "")
            XCTAssertTrue(clear.waitForNonExistence(timeout: 3))
            XCTAssertTrue(row.waitForExistence(timeout: 5), "\(tab) does not list \(demoRow) after clearing")
            XCTAssertTrue(emptyState.waitForNonExistence(timeout: 5), "\(tab) still reports no matches after clearing")
            // End the search session so the tab bar comes back before the next tab.
            let closeSearch = app.navigationBars.buttons["Close"]
            if closeSearch.exists {
                tap(closeSearch)
            } else {
                dismissKeyboardIfPresent(in: app)
            }
        }
    }

    @MainActor
    func testPollIntervalControlsAnnounceAndChangeValue() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)
        openRootTab("Settings", in: app)
        _ = scrollToElement(
            in: app,
            identifier: "settings.pollInterval",
            fallbackLabel: "Poll interval",
            timeout: 15
        )
        // The system stepper: its value carries the interval; its two buttons step it.
        let stepper = app.steppers.matching(identifier: "settings.pollInterval").firstMatch
        let increase = stepper.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] 'Increment' OR identifier CONTAINS[c] 'Increment'")
        ).firstMatch
        let decrease = stepper.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] 'Decrement' OR identifier CONTAINS[c] 'Decrement'")
        ).firstMatch
        if !increase.exists || !decrease.exists || !stepper.exists {
            XCTContext.runActivity(named: "Stepper hierarchy") { activity in
                let attachment = XCTAttachment(string: app.debugDescription)
                attachment.lifetime = .keepAlways
                activity.add(attachment)
            }
        }
        XCTAssertTrue(stepper.exists)
        XCTAssertTrue(increase.exists)
        XCTAssertTrue(decrease.exists)
        // The demo server polls every 2 seconds, and one step is one second.
        assertValue(of: stepper, becomes: "2 seconds")
        tap(increase)
        assertValue(of: stepper, becomes: "3 seconds")
        tap(decrease)
        assertValue(of: stepper, becomes: "2 seconds")
    }

    /// The exact text that VoiceOver reads as the value of the control.
    @MainActor
    private func assertValue(of element: XCUIElement, becomes expected: String) {
        let becomes = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@", expected), object: element)
        XCTAssertEqual(
            XCTWaiter.wait(for: [becomes], timeout: 3), .completed,
            "The value is \(String(describing: element.value)) and not \(expected)")
    }

    @MainActor
    func testDemoModeSettingsToolsOpen() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)

        openRootTab("Settings", in: app)

        let metricsHistory = scrollToElement(
            in: app,
            identifier: "settings.metricsHistory",
            fallbackLabel: "Metrics History",
            timeout: 10
        )
        tap(metricsHistory)
        XCTAssertTrue(waitForScreenTitle("History", in: app, timeout: 10))
        XCTAssertTrue(app.buttons["1h"].waitForExistence(timeout: 5))
        tap(app.buttons["1h"])
        tap(app.buttons["24h"])
        XCTAssertTrue(app.buttons["7d"].waitForExistence(timeout: 5))
        navigateBack(in: app)

        let knownHosts = scrollToElement(
            in: app,
            identifier: "settings.knownHosts",
            fallbackLabel: "Known Hosts",
            timeout: 10
        )
        tap(knownHosts)
        XCTAssertTrue(waitForScreenTitle("Known Hosts", in: app, timeout: 10))
        navigateBack(in: app)

        let tmuxWorkspace = scrollToElement(
            in: app,
            identifier: "settings.tmuxWorkspace",
            fallbackLabel: "tmux Workspace",
            timeout: 10
        )
        tap(tmuxWorkspace)
        XCTAssertTrue(waitForScreenTitle("tmux Workspace", in: app, timeout: 10))
        XCTAssertTrue(app.buttons["Enable"].waitForExistence(timeout: 5))
        tap(app.buttons["Enable"])
        XCTAssertTrue(app.buttons["Disable"].waitForExistence(timeout: 5))
        navigateBack(in: app)

        let sshKeys = scrollToElement(
            in: app,
            identifier: "SSH Keys",
            fallbackLabel: "SSH Keys",
            timeout: 10
        )
        tap(sshKeys)
        XCTAssertTrue(waitForScreenTitle("SSH Key Library", in: app, timeout: 10))
    }

    @MainActor
    func testOnboardingSaveForLaterRoutesToSettings() throws {
        let app = configuredApp(directImport: false)
        app.launch()

        tap(waitForPrimaryButton(in: app, title: "Get Started", timeout: 10))

        fillConnectionDetails(
            in: app,
            name: "Later Server",
            host: "example.invalid",
            port: "40022"
        )

        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 5))

        fillAuthenticationDetails(in: app, username: "alice")

        tap(waitForChoiceButton(in: app, title: "Later", timeout: 5))

        tap(waitForPrimaryButton(in: app, title: "Save without connecting", timeout: 5))

        let settingsTab = waitForRootTab("Settings", in: app, timeout: 10)
        XCTAssertTrue(settingsTab.exists)
        let selectedValue = settingsTab.value as? String
        XCTAssertTrue(settingsTab.isSelected || selectedValue?.localizedCaseInsensitiveContains("selected") == true)
        assertLaterServerIsSaved(in: app)

        // What the first launch showed must also have reached the store.
        app.terminate()
        app.launchArguments = UITestLaunchConfiguration(directKeyImport: false, resetsState: false).arguments
        app.launch()
        openRootTab("Settings", in: app)
        assertLaterServerIsSaved(in: app)
    }

    /// Settings lists the server with the address that was typed, and its form holds the same.
    @MainActor
    private func assertLaterServerIsSaved(in app: XCUIApplication) {
        XCTAssertTrue(element(containing: "Later Server", in: app).waitForExistence(timeout: 10))
        let address = element(containing: "example.invalid:40022", in: app)
        XCTAssertTrue(address.waitForExistence(timeout: 5), "Settings does not list the server with its address")
        scrollIntoViewIfNeeded(address, in: app)
        tap(address)
        for value in ["example.invalid", "40022"] {
            let field = app.textFields.matching(NSPredicate(format: "value == %@", value)).firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), "The saved server does not show \(value)")
        }
    }

    @MainActor
    private func element(containing text: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    @MainActor
    func testOnboardingCreatesServerAgainstLiveSSHWhenConfigured() throws {
        let live = try requireLiveSSHConfiguration(
            "Set NODEX_UI_TEST_LIVE_HOST and NODEX_UI_TEST_LIVE_USERNAME to run live Nodex onboarding."
        )

        let app = try configuredApp(importing: XCTUnwrap(live.key))
        app.launch()

        tap(waitForPrimaryButton(in: app, title: "Get Started", timeout: 10))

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

        let importedKey = app.descendants(matching: .any).matching(identifier: "onboarding.importedKey").firstMatch
        let removeKeyButton = app.buttons["onboarding.removeKey"]
        let importStatus = app.descendants(matching: .any)["onboarding.authStatus"]
        let importReady =
            importedKey.waitForExistence(timeout: 5)
                || removeKeyButton.waitForExistence(timeout: 5)

        if !importReady, importStatus.exists {
            XCTFail("Key import failed: \(importStatus.label)")
        }
        XCTAssertTrue(importReady)

        tap(waitForPrimaryButton(in: app, title: "Test Connection", timeout: 5))

        tap(waitForConnectedPrimaryButton(in: app, timeout: 50))

        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 30).exists)
        XCTAssertTrue(
            app.staticTexts[live.name].waitForExistence(timeout: 10)
                || app.buttons["Switch Server"].waitForExistence(timeout: 5)
                || app.buttons["Refresh"].waitForExistence(timeout: 5)
        )
        assertOverviewShowsLiveReadings(in: app)

        openRootTab("Network", in: app)
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Switch Server"].waitForExistence(timeout: 5))
        assertRowAppears("network.interface", in: app, timeout: 30)

        openRootTab("Services", in: app)
        XCTAssertTrue(app.buttons["Refresh"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Switch Server"].waitForExistence(timeout: 5))
        assertRowAppears("services.row", in: app, timeout: 45)

        openRootTab("Containers", in: app)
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

    /// The checks of the live run against simulated data: they must be able to pass, and find the rows they look for.
    @MainActor
    func testDemoModeShowsReadings() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)
        assertOverviewShowsLiveReadings(in: app)
        openRootTab("Network", in: app)
        assertRowAppears("network.interface", in: app, timeout: 10)
        openRootTab("Services", in: app)
        assertRowAppears("services.row", in: app, timeout: 15)
    }

    /// The state and the readings that Overview shows once the server has answered. The buttons of the screens
    /// are there without any reading, so they say nothing about the commands or the parsers.
    @MainActor
    private func assertOverviewShowsLiveReadings(in app: XCUIApplication) {
        let live = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == 'Live' OR label CONTAINS 'Live · '"))
            .firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 30), "Overview never became live")
        for (identifier, title) in [
            ("overview.reading.cpu", "CPU"), ("overview.reading.memory", "Memory"), ("overview.reading.disk", "Disk"),
        ] {
            _ = scrollToElement(in: app, identifier: identifier, fallbackLabel: title, timeout: 10)
            XCTAssertTrue(waitForPercentage(identifier, in: app, timeout: 30), "\(title) shows no measured value")
        }
    }

    /// Whether the row shows a number that was just measured, and not an old one, that it is waiting or that it has
    /// nothing to show. The identifier can be on the row and on parts of it, so their texts are read together.
    @MainActor
    private func waitForPercentage(_ identifier: String, in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let rows = app.descendants(matching: .any).matching(identifier: identifier)
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            var texts: [String] = []
            for row in rows.allElementsBoundByIndex where row.exists {
                texts += [row.label, row.value as? String ?? ""]
                for text in row.staticTexts.allElementsBoundByIndex where text.exists { texts.append(text.label) }
            }
            if UITestOutcomeRules.isCurrentPercentage(texts) { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        } while Date() < deadline
        return false
    }

    /// Waits for a row that a poll brings, looks for it further down the list, and fails without one.
    @MainActor
    private func assertRowAppears(_ identifier: String, in app: XCUIApplication, timeout: TimeInterval) {
        let row = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        if row.waitForExistence(timeout: timeout) { return }
        _ = scrollToElement(in: app, identifier: identifier, fallbackLabel: identifier, timeout: 10)
    }

    /// A picture tool, not a check: it connects to the live host and captures every primary screen for a person to
    /// look at. It runs only when asked for, so that a live run does not count it among the passed tests.
    @MainActor
    func testLiveConnectedScreenshotTour() throws {
        guard runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_TOUR") == "1" else {
            throw XCTSkip("Set NODEX_UI_TEST_LIVE_TOUR=1 to capture the live screens. This proves nothing by itself.")
        }
        let live = try requireLiveSSHConfiguration(
            "Set NODEX_UI_TEST_LIVE_HOST/USERNAME to run the live screenshot tour."
        )
        let app = try configuredApp(importing: XCTUnwrap(live.key))
        app.launch()

        liveConnectViaKey(app, live)

        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 30).exists)
        // Feature polls have staggered initial delays (services ~10s); tap
        // Refresh to fetch immediately, then settle so the screenshot shows
        // populated live data rather than the empty initial state.
        settleConnectedScreen(in: app, seconds: 7)
        liveSaveScreenshot("tour-01-overview")

        for tab in ["Network", "Services", "Containers", "Settings"] {
            openRootTab(tab, in: app)
            // Services/Docker feature polls carry a ~10s initial delay and can
            // lag further under host CPU contention; give them generous time.
            settleConnectedScreen(in: app, seconds: (tab == "Services" || tab == "Containers") ? 24 : 7)
            liveSaveScreenshot("tour-\(tab.lowercased())")
        }

        // Best-effort sub-screen (no failure if not reachable).
        openRootTab("Settings", in: app)
        if tapByLabelIfPresent("Health Rules", in: app, timeout: 6) {
            RunLoop.current.run(until: Date().addingTimeInterval(2.0))
            liveSaveScreenshot("tour-healthrules")
        }
    }

    @MainActor
    private func settleConnectedScreen(in app: XCUIApplication, seconds: TimeInterval) {
        let refresh = app.buttons["Refresh"]
        if refresh.waitForExistence(timeout: 3), refresh.isHittable {
            tap(refresh)
        }
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// Connects to the live host using PASSWORD auth (the key path is covered
    /// by the onboarding test). Requires NODEX_UI_TEST_LIVE_PASSWORD.
    @MainActor
    func testLiveConnectWithPasswordAuth() throws {
        let live = try requireLiveSSHConfiguration(
            "Set NODEX_UI_TEST_LIVE_HOST/USERNAME to run the live password test.",
            requiresKey: false
        )
        guard let password = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_PASSWORD") else {
            throw XCTSkip("Set NODEX_UI_TEST_LIVE_PASSWORD to run the live password test.")
        }

        let app = configuredApp(directImport: false)
        app.launch()

        tap(waitForPrimaryButton(in: app, title: "Get Started", timeout: 10))
        fillConnectionDetails(in: app, name: live.name, host: live.host, port: live.port)
        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 5))
        fillAuthenticationDetails(in: app, username: live.username)

        tap(waitForChoiceButton(in: app, title: "Password", timeout: 5))
        let passwordField = app.secureTextFields["onboarding.password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        scrollIntoViewIfNeeded(passwordField, in: app)
        passwordField.tap()
        app.typeText(password)
        dismissKeyboardIfPresent(in: app)

        tap(waitForPrimaryButton(in: app, title: "Test Connection", timeout: 5))
        tap(waitForConnectedPrimaryButton(in: app, timeout: 50))
        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 30).exists)
        assertOverviewShowsLiveReadings(in: app)
        liveSaveScreenshot("password-01-overview")
    }

    /// Runs a real privileged systemd action on an isolated VM fixture.
    /// The host-side matrix also compares the unit's invocation ID before
    /// and after this test, so a green UI status alone is not the sole proof.
    @MainActor
    func testLiveSudoRestartsFixtureService() throws {
        let live = try requireLiveSSHConfiguration(
            "Set NODEX_UI_TEST_LIVE_HOST/USERNAME to run the live sudo test."
        )
        guard let service = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_SUDO_SERVICE") else {
            throw XCTSkip("Set NODEX_UI_TEST_LIVE_SUDO_SERVICE to run the live sudo test.")
        }

        let app = try configuredApp(importing: XCTUnwrap(live.key))
        app.launch()
        let sudoPassword = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_SUDO_PASSWORD")
        let useSavedSudo = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_USE_SAVED_SUDO") == "1"
        openLiveFixtureService(service, in: app, live: live, includeSudoPassword: useSavedSudo)

        let restart = scrollToElement(in: app, identifier: "Restart", fallbackLabel: "Restart", timeout: 15)
        tap(restart)
        confirmRestart(in: app)
        if let sudoPassword, !useSavedSudo {
            XCTAssertTrue(app.staticTexts["Enter Sudo Password"].waitForExistence(timeout: 10))
            let passwordField = app.secureTextFields["Password"]
            XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
            tap(passwordField)
            app.typeText(sudoPassword)
            dismissKeyboardIfPresent(in: app)
            tap(app.buttons["Execute"])
        }
        let success = scrollToElement(in: app, identifier: "Success", fallbackLabel: "Success", timeout: 45)
        XCTAssertTrue(success.isHittable, "Sudo restart did not succeed")
        liveSaveScreenshot("sudo-restart-\(live.name)")
    }

    @MainActor
    func testLiveSudoRejectsWrongPassword() throws {
        let live = try requireLiveSSHConfiguration(
            "Set NODEX_UI_TEST_LIVE_HOST/USERNAME to run the live sudo test."
        )
        guard let service = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_SUDO_SERVICE"),
              runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_REQUIRE_SUDO_PASSWORD") == "1"
        else {
            throw XCTSkip("Requires a password-protected sudo fixture service.")
        }

        let app = try configuredApp(importing: XCTUnwrap(live.key))
        app.launch()
        openLiveFixtureService(service, in: app, live: live, includeSudoPassword: false)

        let restart = scrollToElement(in: app, identifier: "Restart", fallbackLabel: "Restart", timeout: 15)
        tap(restart)
        confirmRestart(in: app)
        let prompt = app.staticTexts["Enter Sudo Password"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        let passwordField = app.secureTextFields["Password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        tap(passwordField)
        app.typeText("definitely-wrong-nodex-test")
        dismissKeyboardIfPresent(in: app)
        tap(app.buttons["Execute"])
        // The result chip sits in Command Output below the fold of the lazy list, as Success does.
        let failed = scrollToElement(in: app, identifier: "Failed", fallbackLabel: "Failed", timeout: 45)
        XCTAssertTrue(failed.exists, "Wrong sudo password was accepted")
        liveSaveScreenshot("sudo-wrong-password-\(live.name)")
        let rows = commandOutputRows(in: app)
        XCTAssertTrue(
            UITestOutcomeRules.showsWrongPassword(forAction: "Restart", rows: rows),
            "Restart did not fail because of the password: \(rows)")
    }

    /// The texts of each row that carries the Failed chip.
    @MainActor
    private func commandOutputRows(in app: XCUIApplication) -> [[String]] {
        app.cells.containing(NSPredicate(format: "label == %@", "Failed")).allElementsBoundByIndex.map { row in
            row.staticTexts.allElementsBoundByIndex.map { $0.label }
        }
    }

    /// Restart asks first. The dialog's button carries the same name as the row that opened it and comes after it.
    @MainActor
    private func confirmRestart(in app: XCUIApplication) {
        let question = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] %@", "interrupts what it is serving")
        ).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 5), "Restart ran without asking")
        let buttons = app.buttons.matching(NSPredicate(format: "label == %@", "Restart")).allElementsBoundByIndex
        guard let confirm = buttons.last(where: { $0.isHittable }) else {
            XCTFail("The restart dialog has no button")
            return
        }
        tap(confirm)
    }

    @MainActor
    private func openLiveFixtureService(
        _ service: String,
        in app: XCUIApplication,
        live: LiveSSHTestConfiguration,
        includeSudoPassword: Bool = true
    ) {
        liveConnectViaKey(app, live, includeSudoPassword: includeSudoPassword)
        // Let onboarding hand over to the main interface before switching tabs, as the tour does.
        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 30).exists)
        settleConnectedScreen(in: app, seconds: 3)
        openRootTab("Services", in: app)
        settleConnectedScreen(in: app, seconds: 12)

        // Services opens on Failed when the host has a failed unit; search every unit.
        tap(waitForChoiceButton(in: app, title: "All", timeout: 10))

        let search = app.searchFields["Search services"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        tap(search)
        search.typeText(service)
        dismissKeyboardIfPresent(in: app)

        let serviceRow = app.buttons.matching(
            NSPredicate(format: "label CONTAINS[c] %@", service)
        ).firstMatch
        XCTAssertTrue(serviceRow.waitForExistence(timeout: 20), "Fixture service was not listed")
        tap(serviceRow)
        XCTAssertTrue(waitForScreenTitle(service, in: app, timeout: 10))
    }

    @MainActor
    private func liveConnectViaKey(
        _ app: XCUIApplication,
        _ live: LiveSSHTestConfiguration,
        includeSudoPassword: Bool = true
    ) {
        tap(waitForPrimaryButton(in: app, title: "Get Started", timeout: 10))
        fillConnectionDetails(in: app, name: live.name, host: live.host, port: live.port)
        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 5))
        fillAuthenticationDetails(in: app, username: live.username)
        tap(waitForChoiceButton(in: app, title: "SSH Key", timeout: 5))

        let importButton = app.buttons["onboarding.importKey"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 5))
        importButton.tap()
        let importedKey = app.descendants(matching: .any).matching(identifier: "onboarding.importedKey").firstMatch
        _ = importedKey.waitForExistence(timeout: 5) || app.buttons["onboarding.removeKey"].waitForExistence(timeout: 5)

        if includeSudoPassword,
           let sudoPassword = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_SUDO_PASSWORD")
        {
            let sudoField = app.secureTextFields["onboarding.sudoPassword"]
            XCTAssertTrue(sudoField.waitForExistence(timeout: 5))
            scrollIntoViewIfNeeded(sudoField, in: app)
            sudoField.tap()
            app.typeText(sudoPassword)
            dismissKeyboardIfPresent(in: app)
        }

        tap(waitForPrimaryButton(in: app, title: "Test Connection", timeout: 5))
        tap(waitForConnectedPrimaryButton(in: app, timeout: 50))
    }

    @MainActor
    private func liveSaveScreenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    @discardableResult
    private func tapByLabelIfPresent(_ label: String, in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for candidate in [app.buttons[label], app.staticTexts[label], app.otherElements[label]]
            where candidate.exists && candidate.isHittable {
                tap(candidate)
                return true
            }
            app.swipeUp()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        } while Date() < deadline
        return false
    }

    @MainActor
    private func configuredApp(directImport: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += UITestLaunchConfiguration(directKeyImport: directImport).arguments
        return app
    }

    /// For a sign-in with a key: hands over the one that the live configuration has already read and checked, so
    /// that it is not read again and cannot go missing in between.
    @MainActor
    private func configuredApp(importing key: UITestKeyFixture) -> XCUIApplication {
        let app = configuredApp(directImport: true)
        app.launchEnvironment.merge(UITestLaunchConfiguration.environment(importing: key)) { $1 }
        return app
    }

    /// Skips without a live setting, and fails when a live run was asked for but cannot start.
    private func requireLiveSSHConfiguration(
        _ message: String, requiresKey: Bool = true
    ) throws -> LiveSSHTestConfiguration {
        if let problem = runtimeConfiguration.problem { throw problem }
        guard
            let configuration = try LiveSSHTestConfiguration.load(
                requiresKey: requiresKey, read: runtimeConfigurationValue(forKey:))
        else {
            throw XCTSkip(message)
        }
        return configuration
    }

    @MainActor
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

    @MainActor
    private func launchIntoDemoMode(_ app: XCUIApplication) {
        launchIntoStableOnboarding(app)
        if !waitForRootTab("Overview", in: app, timeout: 1).exists {
            tap(waitForTryDemo(in: app))
        }
        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 12).exists)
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
        runtimeConfiguration.value(forKey: key)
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
        portField.replaceCurrentText(with: port)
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

    /// While readings arrive, the line under Overview's title starts with "Live"; no card repeats it.
    @MainActor
    private func waitForLiveReadings(in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Live · '"))
            .firstMatch.waitForExistence(timeout: timeout)
    }

    @MainActor
    private func waitForScreenTitle(_ title: String, in app: XCUIApplication, timeout: TimeInterval) -> Bool {
        app.staticTexts[title].waitForExistence(timeout: timeout)
            || app.navigationBars.staticTexts[title].waitForExistence(timeout: 1)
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
    private func scrollToElement(
        in app: XCUIApplication,
        identifier: String,
        fallbackLabel: String,
        timeout: TimeInterval
    ) -> XCUIElement {
        let scrollCandidates = [
            app.scrollViews.firstMatch,
            app.collectionViews.firstMatch,
            app.tables.firstMatch
        ]
        let identified = app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        let labeled = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", fallbackLabel))
            .firstMatch
        // Snapshot and gesture latency varies with simulator load. A wall-clock
        // deadline can expire during a swipe before its result is inspected.
        let maximumScrolls = max(1, min(14, Int(ceil(timeout / 2))))

        for scrollCount in 0...maximumScrolls {
            let identifiedExists = identified.exists
            if identifiedExists, identified.isHittable {
                return identified
            }

            let labeledExists = !identifiedExists && labeled.exists
            if labeledExists, labeled.isHittable {
                return labeled
            }

            guard scrollCount < maximumScrolls else { break }
            if let scrollable = scrollCandidates.first(where: { $0.exists && $0.isHittable }) {
                let target = identifiedExists ? identified : (labeledExists ? labeled : nil)
                if let target, target.frame.midY < scrollable.frame.midY {
                    scrollable.swipeDown()
                } else {
                    scrollable.swipeUp()
                }
            } else {
                app.swipeUp()
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }

        XCTContext.runActivity(named: "App hierarchy") { activity in
            let attachment = XCTAttachment(string: app.debugDescription)
            attachment.name = "UI Debug Description"
            attachment.lifetime = .keepAlways
            activity.add(attachment)
        }

        XCTFail("Missing visible UI element '\(identifier)'")
        return app.descendants(matching: .any).matching(identifier: identifier).firstMatch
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

    /// Answers the question about the host key and returns the button that ends a successful sign-in. After a reset
    /// it fails when that question never came.
    @MainActor
    private func waitForConnectedPrimaryButton(
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> XCUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        let identified = app.buttons["onboarding.primary"]
        let titled = app.buttons["Continue"]
        let trustButton = app.buttons["knownHostsPrompt.trust"]
        let trustButtonByTitle = app.buttons["Trust"]
        let status = app.descendants(matching: .any)["onboarding.authStatus"]
        var promptWasAnswered = false
        func assertHostTrustWasProved() {
            let problem = UITestOutcomeRules.hostTrustProblem(
                launchArguments: app.launchArguments, promptWasAnswered: promptWasAnswered)
            XCTAssertNil(problem)
        }

        repeat {
            if trustButton.exists {
                tap(trustButton)
                promptWasAnswered = true
                continue
            }

            if trustButtonByTitle.exists {
                tap(trustButtonByTitle)
                promptWasAnswered = true
                continue
            }

            if identified.exists, identified.isEnabled, element(identified, matchesTitle: "Continue") {
                assertHostTrustWasProved()
                return identified
            }

            if titled.exists, titled.isEnabled {
                assertHostTrustWasProved()
                return titled
            }

            if status.exists {
                let label = status.label.trimmingCharacters(in: .whitespacesAndNewlines)
                if
                    !label.isEmpty,
                    label != "Connecting…",
                    label.hasPrefix("Failed:")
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

        XCTFail("Live auth did not reach 'Continue'")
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
        let tab = waitForRootTab(title, in: app, timeout: 10)
        XCTAssertTrue(tab.exists)
        tap(tab)
    }

    @MainActor
    private func waitForRootTab(
        _ title: String,
        in app: XCUIApplication,
        timeout: TimeInterval
    ) -> XCUIElement {
        let predicate = NSPredicate(format: "label == %@", title)
        let tabBarButton = app.tabBars.buttons.matching(predicate).firstMatch
        let deadline = Date().addingTimeInterval(timeout)

        repeat {
            if tabBarButton.exists {
                return tabBarButton
            }

            if let bottomCandidate = bottomAlignedElement(matching: predicate, in: app) {
                return bottomCandidate
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        } while Date() < deadline

        return tabBarButton
    }

    @MainActor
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

        let toolbarContinue = app.toolbars.buttons["Continue"]
        if toolbarContinue.waitForExistence(timeout: 0.5) {
            toolbarContinue.tap()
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

        let scrollCandidates = [
            app.scrollViews.firstMatch,
            app.collectionViews.firstMatch,
            app.tables.firstMatch
        ]

        for _ in 0..<14 {
            if let scrollable = scrollCandidates.first(where: { $0.exists && $0.isHittable }) {
                scrollable.swipeUp()
            } else {
                app.swipeUp()
            }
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
        moveCaretToEnd()

        if
            let stringValue = value as? String,
            !stringValue.isEmpty,
            stringValue != placeholderValue
        {
            let deleteSequence = String(repeating: XCUIKeyboardKey.delete.rawValue, count: stringValue.count)
            typeText(deleteSequence)
        }

        typeText(text)
    }

    @MainActor
    func replaceCurrentText(with text: String) {
        focusForTyping()
        // Select the current value so typing replaces it wherever the caret landed.
        doubleTap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        typeText(text)
        if (value as? String) != text {
            moveCaretToEnd()
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 16))
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            typeText(text)
        }
        XCTAssertEqual(value as? String, text, "Could not replace the field value")
    }

    /// Onboarding fields are trailing-aligned, so a tap near the middle leaves the caret before the
    /// text and deletes do nothing. Tap the trailing edge so deletes clear the existing value.
    @MainActor
    private func moveCaretToEnd() {
        coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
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
