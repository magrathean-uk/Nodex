import Foundation
import Testing

/// Wiring guards for App Lock. The decisions are tested by calling NodexCore (`AppLockStateTests`).
struct AppLockWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
    }

    private func body(of function: String, in code: String) throws -> String {
        let start = try #require(code.range(of: "func \(function)("))
        let braces = try #require(SourceScan.braces(in: code.unicodeScalars, from: start.upperBound))
        return String(code[start.lowerBound...braces.upperBound])
    }

    @Test func aQueuedRouteStaysQueuedUnderTheCover() throws {
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        let consume = try body(of: "consumePendingIntentRoute", in: root)
        let held = try #require(consume.range(of: "guard !appLock.isCovered"))
        let taken = try #require(consume.range(of: "NodexIntentRouteStore.consume()"))
        #expect(held.lowerBound < taken.lowerBound)
        #expect(root.components(separatedBy: "NodexIntentRouteStore.consume()").count == 2)
    }

    /// Shortcut routes can act on a server, so a refusal discards them; an opened alert waits for the retry.
    @Test func aCancelledPromptKeepsOnlyAnOpenedAlert() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        let unlock = try body(of: "authenticateAppLock", in: gate)
        let cancelled = try #require(unlock.range(of: "case .userCancel:"))
        let failed = try #require(unlock.range(of: "case .authenticationFailed:"))
        let others = try #require(unlock.range(of: "default:"))
        try #require(cancelled.upperBound < failed.lowerBound && failed.upperBound < others.lowerBound)

        let onCancel = unlock[cancelled.upperBound..<failed.lowerBound]
        #expect(onCancel.contains("dropQueuedAction()"))
        let drop = try body(of: "dropQueuedAction", in: gate)
        #expect(drop.contains("if let route = NodexIntentRouteStore.consume(), route.alertFindingID != nil {"))
        #expect(drop.components(separatedBy: "NodexIntentRouteStore.queue(route)").count == 2)

        let onFailure = unlock[failed.upperBound..<others.lowerBound]
        #expect(onFailure.contains("_ = NodexIntentRouteStore.consume()"))
        #expect(!onFailure.contains("NodexIntentRouteStore.queue("))
    }

    /// Whoever queued a Shortcut and left the locked app never unlocked it, so the next unlock must not run it.
    @Test func leavingTheLockedAppDropsAQueuedAction() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        let drop = try #require(gate.range(of: "if phase == .background, appLock.isLocked { dropQueuedAction() }"))
        let leave = try #require(gate.range(of: "appLock.sceneDidLeaveActive("))
        #expect(drop.lowerBound < leave.lowerBound)
    }

    /// The timer that ends the session in the background must not run on while the user unlocks.
    @Test func theSessionIsKeptWhileUnlocking() throws {
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        let keep = try #require(root.range(of: "viewModel.cancelBackgroundDisconnect()"))
        let held = try #require(root.range(of: "if appLock.isCovered { isActivationHeld = true }"))
        #expect(keep.lowerBound < held.lowerBound)
    }

    /// Command-R reaches the window beneath the cover.
    @Test func refreshIsOffWhileLocked() throws {
        let shell = try source("Nodex/UI/Navigation/RootTabShell.swift")
        #expect(shell.contains(".disabled(isRefreshing || appLock.isLocked)"))
    }

    @Test func launchAndReturnConnectOnlyAfterTheCoverClears() throws {
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        #expect(root.contains(".task(id: appLock.isCovered) { if !appLock.isCovered { resumeAfterCover() } }"))
        #expect(root.contains("if appLock.isCovered { isActivationHeld = true } else { handleActivation() }"))
        // One definition and one call each, so no other path starts them under the cover.
        #expect(root.components(separatedBy: "handleInitialTask()").count == 3)
        #expect(root.components(separatedBy: "resumeAfterCover()").count == 3)
        #expect(root.components(separatedBy: "viewModel.sceneDidBecomeActive()").count == 2)
    }

    @Test func hostKeyDecisionsAreNeitherShownNorAnsweredWhileLocked() throws {
        let prompts = try source("Nodex/UI/Navigation/HostKeyPromptPresentation.swift")
        #expect(prompts.contains("get: { appLock.isLocked ? nil : hostKeyPromptCenter.activePrompt }"))
        #expect(prompts.contains("get: { appLock.isLocked ? nil : hostKeyPromptCenter.activeMismatch }"))
        #expect(prompts.contains("if !appLock.isLocked, newValue == nil"))
        #expect(prompts.contains("if !appLock.isLocked { hostKeyPromptCenter.clearMismatch() }"))
    }

    /// The switch stores either value only after the device authenticated the user: a device without a passcode can
    /// never lock its owner out, nobody else can turn the lock off, and the gate does not ask a second time.
    @Test func appLockChangesOnlyAfterOneAuthentication() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        let request = try body(of: "request", in: gate)
        let check = try #require(request.range(of: "canEvaluatePolicy(.deviceOwnerAuthentication"))
        let ask = try #require(request.range(of: ".evaluatePolicy(.deviceOwnerAuthentication"))
        #expect(check.lowerBound < ask.lowerBound)
        #expect(request.contains("let failure = success ? nil : Failure("))

        let tools = try source("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        let change = try body(of: "setAppLock", in: tools)
        let asked = try #require(change.range(of: "DeviceOwnerCheck.request("))
        let confirmed = try #require(
            change.range(of: "guard let failure else {", range: asked.upperBound..<change.endIndex))
        let stored = try #require(change.range(of: " enabled = newValue"))
        #expect(confirmed.lowerBound < stored.lowerBound)
        #expect(change.components(separatedBy: " enabled = ").count == 2)
        #expect(tools.contains("set: { setAppLock($0) }"))

        let observed = try #require(gate.range(of: ".onChange(of: appLockEnabled)"))
        let end = try #require(gate.range(of: ".onAppear {", range: observed.upperBound..<gate.endIndex))
        let handler = gate[observed.upperBound..<end.lowerBound]
        #expect(handler.contains("appLock.setEnabled(enabled, at: .now)"))
        #expect(!handler.contains("authenticateAppLock()") && !handler.contains("unlock("))
    }

    /// Another window's change can reach a window only when it returns; the lock must know before it decides.
    @Test func aReturningWindowReadsTheSettingFirst() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        let read = try #require(gate.range(of: "appLock.setEnabled(appLockEnabled, at: .now)"))
        let decide = try #require(gate.range(of: "appLock.sceneDidBecomeActive(at: .now)"))
        #expect(read.lowerBound < decide.lowerBound)
    }

    /// The store screen lies outside the cover, so it asks for the device's owner itself.
    @Test func replacingTheStoreAsksForTheOwnerWhenAppLockIsOn() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        let start = try body(of: "startNewStore", in: gate)
        let off = try #require(start.range(of: "guard appLockEnabled else {"))
        let ask = try #require(start.range(of: "DeviceOwnerCheck.request("))
        #expect(off.lowerBound < ask.lowerBound)
        #expect(start.components(separatedBy: "onStartNewStore()").count == 3)
        #expect(gate.components(separatedBy: "onStartNewStore()").count == 3)
    }

    @Test func theCoverHasItsOwnWindowAndHidesTheContentBeneath() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        #expect(gate.contains("windowLevel = .alert + 1"))
        #expect(gate.contains("appWindow.accessibilityElementsHidden = true"))
        #expect(gate.contains(".accessibilityHidden(appLock.isCovered)"))
        #expect(gate.contains(".disabled(appLock.isLocked)"))
    }
}
