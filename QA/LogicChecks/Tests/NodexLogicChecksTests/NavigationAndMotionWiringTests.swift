import Foundation
import Testing

/// Wiring guards for #42, #57 and #59. The decisions are tested by calling NodexCore (`RootNavigationPolicyTests`).
struct NavigationAndMotionWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
    }

    @Test func tabContainerHasOneStructureAtEveryWidth() throws {
        let shell = try source("Nodex/UI/Navigation/RootTabShell.swift")
        #expect(!shell.contains("horizontalSizeClass"))
        #expect(shell.contains(".tabViewStyle(.sidebarAdaptable)"))
        #expect(!shell.contains(".tint(DS.accentPrimary)"))
    }

    @Test func refreshBusyStateIsScopedToServerAndTab() throws {
        let shell = try source("Nodex/UI/Navigation/RootTabShell.swift")
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        #expect(shell.contains("ScopedBusyTracker") && shell.contains("isBusy(server:"))
        #expect(root.contains("ScopedBusyTracker"))
        #expect(!root.contains("isToolbarRefreshing ="))
    }

    @Test func tabsUseSharedDestinationWording() throws {
        let tab = try source("Nodex/UI/Navigation/RootTab.swift")
        #expect(tab.contains("RootDestination"))
        let written = try SourceScan.stripComments(SourceHarness.text("Nodex/UI/Navigation/RootTab.swift"))
        #expect(!Self.namesASymbol(written))
    }

    /// The names and symbols of the tabs come from `RootDestination`, not from strings of the app's own.
    private static func namesASymbol(_ code: String) -> Bool { code.contains("gearshape") }

    @Test func aSymbolNamedInTheTabsIsFound() throws {
        let old = try SourceScan.stripComments("case .settings: return \"gearshape.fill\"")
        #expect(Self.namesASymbol(old))
    }

    @Test func overviewOrderComesFromThePolicyAndShowsReadingsFirst() throws {
        let view = try source("Nodex/UI/Screens/Dashboard/OverviewView.swift")
        #expect(view.contains("OverviewLayoutPolicy.order("))
        // The list is built from that order alone, and the tools and fleet sections are drawn by it.
        #expect(view.contains("ForEach(sections, id:"))
        #expect(view.contains("case .fleet: FleetBoardSection("))
    }

    /// The board is the one list that names a server in trouble, so its rows lead to that server.
    @Test func fleetBoardRowsOpenTheirServer() throws {
        let board = try source("Nodex/UI/Screens/Dashboard/OverviewFleetSnapshot.swift")
        #expect(board.components(separatedBy: "action: { openServer(exception.serverID) }").count == 3)
        #expect(board.contains("action: { openServer(server.id) }"))
        let view = try source("Nodex/UI/Screens/Dashboard/OverviewView.swift")
        #expect(view.contains("switchServerAndReconnect(id)"))
    }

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

    @Test func idleRowsAndRevealsCarryNoPerpetualOrStaleMotion() throws {
        let docker = try source("Nodex/UI/Screens/Docker/DockerView.swift")
        let start = try #require(docker.range(of: "struct StatusPulseDot"))
        let dot = String(docker[start.lowerBound...].prefix(700))
        #expect(!dot.contains("symbolEffect"))
        let reveal = try source("Nodex/Core/DesignSystem/DesignSystem.swift")
        #expect(reveal.contains("pending?.cancel()") && reveal.contains("Task.isCancelled"))
        #expect(!reveal.contains(".blur("))
    }

    @Test func globalAccentMatchesTheTokenAccent() throws {
        let accent = try SourceHarness.text("Nodex/App/Assets.xcassets/AccentColor.colorset/Contents.json")
        let token = try SourceHarness.text("Nodex/App/Assets.xcassets/AccentPrimary.colorset/Contents.json")
        #expect(accent == token)
    }
}
