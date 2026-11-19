import StoreKitTest
import XCTest

final class NodexUITests: XCTestCase {
    private let runtimeConfiguration = UITestRuntimeConfigurationSource()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testPremiumPaywallDisclosesOneTimePriceAndFullAccessTrial() throws {
        let session = try freshStoreKitSession()
        defer { session.clearTransactions() }
        let app = configuredApp(directImport: false)
        try openPremiumPaywall(in: app)

        let unlock = app.buttons["paywall.unlock"]
        XCTAssertTrue(unlock.waitForExistence(timeout: 15))
        XCTAssertTrue(waitForEnabled(unlock, timeout: 15))
        XCTAssertEqual(unlock.label, "Unlock Full Access")
        let price = app.staticTexts["paywall.price"]
        XCTAssertEqual(price.label, "$9.99")
        XCTAssertEqual(app.staticTexts["paywall.purchaseTerms"].label, "One payment. No subscription.")
        XCTAssertEqual(app.staticTexts["paywall.brand"].label, "Nodex")
        XCTAssertEqual(app.staticTexts["paywall.title"].label, "Unlock Full Access")
        XCTAssertTrue(app.buttons["paywall.close"].isHittable)
        XCTAssertFalse(app.buttons["Subscribe"].exists)
        XCTAssertFalse(app.buttons["Manage Existing Subscription"].exists)
        XCTAssertTrue(app.staticTexts["paywall.trialDisclosure"].waitForExistence(timeout: 10))
        XCTAssertTrue(waitForEnabled(app.buttons["paywall.startTrial"], timeout: 15))
        let pinnedUnlockFrame = unlock.frame
        let pinnedTrialFrame = app.buttons["paywall.startTrial"].frame
        let initialScreenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        initialScreenshot.name = "nodex-lifetime-trial-paywall"
        initialScreenshot.lifetime = .keepAlways
        add(initialScreenshot)

        let afterTrialDisclosure = scrollToElement(
            in: app,
            identifier: "paywall.afterTrialDisclosure",
            fallbackLabel: "The trial ends automatically. Core diagnostics remain free. Container and service controls, and CSV export require Full Access. Your saved data stays on your device.",
            timeout: 10
        )
        let trialButton = app.buttons["paywall.startTrial"]
        XCTAssertTrue(afterTrialDisclosure.isHittable)
        XCTAssertTrue(trialButton.isEnabled)
        XCTAssertEqual(trialButton.label, "Start 7-day Free Trial")
        XCTAssertTrue(trialButton.isHittable)
        XCTAssertTrue(unlock.isHittable)
        XCTAssertGreaterThanOrEqual(trialButton.frame.minY, unlock.frame.maxY)
        XCTAssertEqual(unlock.frame.minY, pinnedUnlockFrame.minY, accuracy: 1)
        XCTAssertEqual(trialButton.frame.minY, pinnedTrialFrame.minY, accuracy: 1)
        XCTAssertEqual(
            app.staticTexts["paywall.trialDisclosure"].label,
            "Try the entire app free for 7 days"
        )
        XCTAssertEqual(
            app.staticTexts["paywall.afterTrialDisclosure"].label,
            "The trial ends automatically. Core diagnostics remain free. Container and service controls, and CSV export require Full Access. Your saved data stays on your device."
        )
        XCTAssertEqual(app.staticTexts["paywall.trialChargeDisclosure"].label, "The 7-day trial ends automatically with no charge. Afterwards, container and service controls and CSV export need Full Access.")
        XCTAssertTrue(app.staticTexts["paywall.brand"].isHittable)
        XCTAssertTrue(price.isHittable)
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = "nodex-lifetime-trial-paywall-details"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        tap(app.buttons["paywall.close"])
        XCTAssertFalse(app.buttons["paywall.unlock"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.buttons["settings.restorePurchases"].exists)
    }

    @MainActor
    func testFreeTrialCanUpgradeToRestorableLifetimeUnlock() throws {
        let session = try freshStoreKitSession()
        defer { session.clearTransactions() }
        let app = configuredApp(directImport: false)
        try openPremiumPaywall(in: app)
        let startTrial = scrollToElement(
            in: app,
            identifier: "paywall.startTrial",
            fallbackLabel: "Start 7-day Free Trial",
            timeout: 15
        )
        XCTAssertTrue(waitForEnabled(startTrial, timeout: 15))
        tap(startTrial)
        XCTAssertTrue(app.staticTexts["Full-access trial"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["settings.manageLegacySubscription"].exists)

        tap(scrollToElement(
            in: app,
            identifier: "settings.unlockPremium",
            fallbackLabel: "Unlock Premium",
            timeout: 10
        ))
        XCTAssertTrue(app.staticTexts["paywall.trialStatus"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["paywall.trialStatus"].label.hasPrefix("Full-access trial ends "))
        XCTAssertFalse(app.buttons["paywall.startTrial"].exists)
        let unlock = app.buttons["paywall.unlock"]
        XCTAssertTrue(waitForEnabled(unlock, timeout: 15))
        tap(unlock)
        XCTAssertTrue(app.staticTexts["Premium unlocked"].waitForExistence(timeout: 15))

        // The launch fixture resets app preferences, while the StoreKit purchase survives.
        app.terminate()
        launchIntoDemoMode(app)
        openRootTab("Settings", in: app)
        _ = scrollToElement(
            in: app,
            identifier: "settings.restorePurchases",
            fallbackLabel: "Restore Purchases",
            timeout: 15
        )
        XCTAssertTrue(app.staticTexts["Premium unlocked"].exists)
        tap(app.buttons["settings.restorePurchases"])
        XCTAssertFalse(app.alerts["Purchases"].waitForExistence(timeout: 2))
        XCTAssertTrue(app.staticTexts["Premium unlocked"].exists)
        XCTAssertFalse(app.buttons["settings.manageLegacySubscription"].exists)
        XCTAssertFalse(app.buttons["settings.unlockPremium"].exists)
    }

    @MainActor
    func testExpiredTrialCannotRestartAfterAppResetOrRestore() async throws {
        let session = try freshStoreKitSession()
        defer { session.clearTransactions() }
        try await session.buyProduct(
            identifier: "com.magrathean.nodex.trial7days",
            options: [.purchaseDate(Date().addingTimeInterval(-8 * 24 * 60 * 60))]
        )
        let app = configuredApp(directImport: false)
        try openPremiumPaywall(in: app)
        XCTAssertTrue(app.staticTexts["paywall.trialStatus"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["paywall.trialStatus"].label, "Your 7-day trial has ended")
        XCTAssertFalse(app.buttons["paywall.startTrial"].exists)
        tap(app.buttons["paywall.restore"])
        XCTAssertTrue(app.staticTexts["paywall.purchaseError"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.staticTexts["paywall.purchaseError"].label, "No Premium unlock or active trial was found.")
        XCTAssertFalse(app.buttons["paywall.startTrial"].exists)
        XCTAssertTrue(app.buttons["paywall.unlock"].isEnabled)
    }

    @MainActor
    private func freshStoreKitSession() throws -> SKTestSession {
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.clearTransactions()
        session.disableDialogs = true
        session.locale = Locale(identifier: "en_US")
        session.storefront = "USA"
        return session
    }

    @MainActor
    private func openPremiumPaywall(in app: XCUIApplication) throws {
        app.launchArguments.append("-NODEX_UI_TEST_STOREKIT")
        launchIntoDemoMode(app)
        openRootTab("Settings", in: app)
        let restore = scrollToElement(
            in: app,
            identifier: "settings.restorePurchases",
            fallbackLabel: "Restore Purchases",
            timeout: 15
        )
        XCTAssertTrue(restore.exists)
        let unlock = app.buttons["settings.unlockPremium"]
        if !unlock.exists, app.staticTexts["Premium unlocked"].exists {
            throw XCTSkip("StoreKit UI checks require a Debug or Dev build with the UI test purchase override enabled.")
        }
        XCTAssertTrue(unlock.waitForExistence(timeout: 10))
        scrollIntoViewIfNeeded(unlock, in: app)
        tap(unlock)
        XCTAssertTrue(app.buttons["paywall.unlock"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func waitForEnabled(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let predicate = NSPredicate(format: "exists == true AND enabled == true")
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }

    @MainActor
    func testDemoModeShowsMainTabs() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)

        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 10).exists)
        XCTAssertTrue(waitForRootTab("Network", in: app, timeout: 2).exists)
        XCTAssertTrue(waitForRootTab("Services", in: app, timeout: 2).exists)
        XCTAssertTrue(waitForRootTab("Docker", in: app, timeout: 2).exists)
        XCTAssertTrue(waitForRootTab("Settings", in: app, timeout: 2).exists)

        XCTAssertTrue(app.staticTexts["Live"].waitForExistence(timeout: 10))
        app.scrollViews.firstMatch.swipeDown()
        openRootTab("Network", in: app)
        app.scrollViews.firstMatch.swipeDown()
        openRootTab("Docker", in: app)
        XCTAssertTrue(app.staticTexts["nginx-proxy"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["redis-cache"].exists)
        openRootTab("Overview", in: app)
        XCTAssertTrue(app.staticTexts["Live"].waitForExistence(timeout: 5))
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
        tap(back)
        XCTAssertTrue(app.buttons["onboarding.tryDemo"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testDemoSearchCanBeCleared() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)

        for (tab, placeholder) in [("Services", "Search services"), ("Docker", "Search containers")] {
            openRootTab(tab, in: app)
            let search = app.textFields[placeholder]
            XCTAssertTrue(search.waitForExistence(timeout: 10))
            tap(search)
            search.typeText("no-matching-nodex-item")
            let clear = app.buttons["Clear search"]
            XCTAssertTrue(clear.waitForExistence(timeout: 5))
            tap(clear)
            XCTAssertTrue((search.value as? String) == placeholder || (search.value as? String) == "")
            XCTAssertFalse(clear.exists)
            dismissKeyboardIfPresent(in: app)
        }
    }

    @MainActor
    func testPollIntervalControlsAnnounceAndChangeValue() throws {
        let app = configuredApp(directImport: false)
        launchIntoDemoMode(app)
        openRootTab("Settings", in: app)
        let increase = scrollToElement(
            in: app,
            identifier: "Increase poll interval",
            fallbackLabel: "Increase poll interval",
            timeout: 15
        )
        let decrease = app.buttons["Decrease poll interval"]
        XCTAssertTrue(decrease.exists)
        let initialValue = increase.value as? String
        XCTAssertNotNil(initialValue)
        tap(increase)
        XCTAssertNotEqual(increase.value as? String, initialValue)
        tap(decrease)
        XCTAssertEqual(increase.value as? String, initialValue)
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
        XCTAssertTrue(app.staticTexts["CPU Usage"].waitForExistence(timeout: 5))
        tap(app.buttons["1h"])
        XCTAssertTrue(app.staticTexts["Summary (1h)"].waitForExistence(timeout: 5))
        tap(app.buttons["24h"])
        XCTAssertTrue(app.staticTexts["Summary (24h)"].waitForExistence(timeout: 5))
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

        fillAuthenticationDetails(in: app, username: "bolyki")

        tap(waitForChoiceButton(in: app, title: "Later", timeout: 5))

        tap(waitForPrimaryButton(in: app, title: "Continue", timeout: 5))

        let settingsTab = waitForRootTab("Settings", in: app, timeout: 10)
        XCTAssertTrue(settingsTab.exists)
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

        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 30).exists)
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

    /// Connects to the live host via SSH key through the real onboarding flow,
    /// then captures a screenshot of every primary screen so the rendered live
    /// data can be verified visually (most data screens have no a11y IDs to
    /// assert against).
    @MainActor
    func testLiveConnectedScreenshotTour() throws {
        let live = try requireLiveSSHConfiguration(
            "Set NODEX_UI_TEST_LIVE_HOST/USERNAME to run the live screenshot tour."
        )
        let app = configuredApp()
        app.launch()

        liveConnectViaKey(app, live)

        XCTAssertTrue(waitForRootTab("Overview", in: app, timeout: 30).exists)
        // Feature polls have staggered initial delays (services ~10s); tap
        // Refresh to fetch immediately, then settle so the screenshot shows
        // populated live data rather than the empty initial state.
        settleConnectedScreen(in: app, seconds: 7)
        liveSaveScreenshot("tour-01-overview")

        for tab in ["Network", "Services", "Docker", "Settings"] {
            openRootTab(tab, in: app)
            // Services/Docker feature polls carry a ~10s initial delay and can
            // lag further under host CPU contention; give them generous time.
            settleConnectedScreen(in: app, seconds: (tab == "Services" || tab == "Docker") ? 24 : 7)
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
            "Set NODEX_UI_TEST_LIVE_HOST/USERNAME to run the live password test."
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

        let app = configuredApp()
        app.launch()
        let sudoPassword = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_SUDO_PASSWORD")
        let useSavedSudo = runtimeConfigurationValue(forKey: "NODEX_UI_TEST_LIVE_USE_SAVED_SUDO") == "1"
        openLiveFixtureService(service, in: app, live: live, includeSudoPassword: useSavedSudo)

        let restart = scrollToElement(in: app, identifier: "Restart", fallbackLabel: "Restart", timeout: 15)
        tap(restart)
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

        let app = configuredApp()
        app.launch()
        openLiveFixtureService(service, in: app, live: live, includeSudoPassword: false)

        let restart = scrollToElement(in: app, identifier: "Restart", fallbackLabel: "Restart", timeout: 15)
        tap(restart)
        let prompt = app.staticTexts["Enter Sudo Password"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 10))
        let passwordField = app.secureTextFields["Password"]
        XCTAssertTrue(passwordField.waitForExistence(timeout: 5))
        tap(passwordField)
        app.typeText("definitely-wrong-nodex-test")
        dismissKeyboardIfPresent(in: app)
        tap(app.buttons["Execute"])
        XCTAssertTrue(app.staticTexts["Failed"].waitForExistence(timeout: 25), "Wrong sudo password was accepted")
        liveSaveScreenshot("sudo-wrong-password-\(live.name)")
    }

    @MainActor
    private func openLiveFixtureService(
        _ service: String,
        in app: XCUIApplication,
        live: LiveSSHTestConfiguration,
        includeSudoPassword: Bool = true
    ) {
        liveConnectViaKey(app, live, includeSudoPassword: includeSudoPassword)
        openRootTab("Services", in: app)
        settleConnectedScreen(in: app, seconds: 12)

        let search = app.textFields["Search services"]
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
    private func configuredApp(directImport: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments += UITestLaunchConfiguration(directKeyImport: directImport).arguments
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

    private func keyFixture() -> UITestKeyFixture? {
        UITestKeyFixture.load(read: runtimeConfigurationValue(forKey:))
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
            if let scrollable = scrollCandidates.first(where: { $0.exists }) {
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
        let status = app.otherElements["onboarding.authStatus"]

        repeat {
            if trustButton.exists {
                tap(trustButton)
                continue
            }

            if trustButtonByTitle.exists {
                tap(trustButtonByTitle)
                continue
            }

            if identified.exists, identified.isEnabled, element(identified, matchesTitle: "Continue") {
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
                        // Apostrophe-insensitive: match "supported yet" so a straight (U+0027)
                        // vs curly (U+2019) apostrophe can never silently break the fast-fail.
                        || label.localizedCaseInsensitiveContains("supported yet")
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
            if let scrollable = scrollCandidates.first(where: { $0.exists }) {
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
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 16))
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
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
