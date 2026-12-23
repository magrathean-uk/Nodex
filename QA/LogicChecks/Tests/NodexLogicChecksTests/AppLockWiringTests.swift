import Foundation
import Testing

/// Wiring guards for App Lock. The decisions are tested by calling NodexCore (`AppLockStateTests`).
struct AppLockWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8))
    }

    private func body(of function: String, in code: String) throws -> String {
        let start = try #require(code.range(of: "func \(function)("))
        let end = try #require(code.range(of: "\n    }\n", range: start.upperBound..<code.endIndex))
        return String(code[start.lowerBound..<end.upperBound])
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

    /// The switch stores true only after the device authenticated the user, so a device without a passcode can never
    /// lock its owner out, and the gate does not ask a second time.
    @Test func appLockTurnsOnOnlyAfterOneAuthentication() throws {
        let tools = try source("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        let start = try #require(tools.range(of: "func setAppLock("))
        let body = String(tools[start.lowerBound...].prefix(1_400))
        let check = try #require(body.range(of: "canEvaluatePolicy(.deviceOwnerAuthentication"))
        let ask = try #require(body.range(of: "evaluatePolicy(", range: check.upperBound..<body.endIndex))
        let success = try #require(body.range(of: "if success {", range: ask.upperBound..<body.endIndex))
        let on = try #require(body.range(of: "enabled = true"))
        #expect(success.lowerBound < on.lowerBound)
        #expect(!tools.contains("isOn: $enabled)\n                            .labelsHidden()\n                            .accessibilityLabel(AppLockCopy"))

        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        let change = try #require(gate.range(of: "appLock.setEnabled(enabled)"))
        let handler = String(gate[change.upperBound...].prefix(300))
        #expect(handler.contains("appLock.unlock(at: .now)"))
        #expect(!handler.contains("authenticateAppLock()\n            } else"))
    }

    @Test func theCoverHasItsOwnWindowAndHidesTheContentBeneath() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        #expect(gate.contains("windowLevel = .alert + 1"))
        #expect(gate.contains("appWindow.accessibilityElementsHidden = true"))
        #expect(gate.contains(".accessibilityHidden(appLock.isCovered)"))
        #expect(gate.contains(".disabled(appLock.isLocked)"))
    }
}
