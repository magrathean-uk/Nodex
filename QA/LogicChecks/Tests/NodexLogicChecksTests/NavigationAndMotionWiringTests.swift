import Foundation
import Testing

/// Wiring guards for #42, #57 and #59. The decisions are tested by calling NodexCore (`RootNavigationPolicyTests`).
struct NavigationAndMotionWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8))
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
        #expect(!tab.contains("gearshape"))
    }

    @Test func overviewOrderComesFromThePolicyAndShowsReadingsFirst() throws {
        let view = try source("Nodex/UI/Screens/Dashboard/OverviewView.swift")
        #expect(view.contains("OverviewLayoutPolicy.order("))
        #expect(!view.contains("fleetSnapshotSection\n            metricsGrid"))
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
        let accent = try String(contentsOf: SourceHarness.repoFile("Nodex/App/Assets.xcassets/AccentColor.colorset/Contents.json"), encoding: .utf8)
        let token = try String(contentsOf: SourceHarness.repoFile("Nodex/App/Assets.xcassets/AccentPrimary.colorset/Contents.json"), encoding: .utf8)
        #expect(accent == token)
    }
}
