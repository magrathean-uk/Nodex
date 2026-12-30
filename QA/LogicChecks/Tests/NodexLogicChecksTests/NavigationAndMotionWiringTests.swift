import Foundation
import Testing

/// Wiring guards for #42, #57 and #59. The decisions are tested by calling NodexCore (`RootNavigationPolicyTests`).
struct NavigationAndMotionWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
    }

    @Test func refreshBusyStateIsScopedToServerAndTab() throws {
        let shell = try source("Nodex/UI/Navigation/RootTabShell.swift")
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        #expect(shell.contains("ScopedBusyTracker") && shell.contains("isBusy(server:"))
        #expect(root.contains("ScopedBusyTracker"))
        #expect(!root.contains("isToolbarRefreshing ="))
    }

    /// The names and symbols of the tabs come from `RootDestination`, not from strings of the app's own.
    private static func namesASymbol(_ code: String) -> Bool { code.contains("gearshape") }

    /// Every group card has a clock of its own, so only the summary card may put a whole board together.
    @Test func fleetGroupCardsReadOnlyTheirOwnGroup() throws {
        let board = try source("Nodex/UI/Screens/Dashboard/OverviewFleetSnapshot.swift")
        #expect(board.components(separatedBy: "index.board(").count == 2)
        let cards = try #require(board.range(of: "ForEach(groupIDs, id: \\.self)"))
        #expect(board[cards.upperBound...].contains("index.group("))
        #expect(!board[cards.upperBound...].contains("index.board("))
        // Low Power Mode and heat change the interval without a redraw, so both clocks read it at every tick.
        let live = "now: context.date, pollInterval: viewModel.configuredPollInterval,"
        #expect(board.components(separatedBy: live).count == 3)
    }

    /// The short readings of the other servers go through the gate, ask the user nothing and never use sudo.
    @Test func fleetCheckUsesTheGateWithoutPromptsOrSudo() throws {
        let check = try source("Nodex/App/AppViewModel+FleetCheck.swift")
        #expect(check.contains("AppViewModel.signInAndRead(") && !check.lowercased().contains("sudo"))
        #expect(check.contains("sshClient.heldRefusal(for: server.id)") && check.contains("applySignIn(reading, to: host)"))
        let shared = "Nodex/App/AppViewModel+BackgroundAlerts.swift"
        let signIn = try ConnectionLifecycleRuntimeTests.declaration("nonisolated static func signInAndRead(", in: shared)
        #expect(signIn.contains("client.backgroundReading("))
        let reading = try SourceScan.stripComments(
            ConnectionLifecycleRuntimeTests.declaration("func backgroundReading(", in: shared))
        #expect(reading.contains("HostKeyTrustMode.$mayPrompt.withValue(false)"))
        #expect(reading.contains("try await gated(host)"))
        #expect(reading.contains("plan.privilege == .user") && !reading.lowercased().contains("sudo"))
        let apply = try ConnectionLifecycleRuntimeTests.declaration("func applySignIn(", in: shared)
        #expect(apply.contains("sshClient.hold(host.id, after: failure)"))
        let view = try source("Nodex/UI/Screens/Dashboard/OverviewView.swift")
        #expect(view.contains("scenePhase == .active && !appLock.isCovered"))
    }
}
