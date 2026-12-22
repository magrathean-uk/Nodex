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

    @Test func theCoverHasItsOwnWindowAndHidesTheContentBeneath() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        #expect(gate.contains("windowLevel = .alert + 1"))
        #expect(gate.contains("appWindow.accessibilityElementsHidden = true"))
        #expect(gate.contains(".accessibilityHidden(appLock.isCovered)"))
        #expect(gate.contains(".disabled(appLock.isLocked)"))
    }
}
