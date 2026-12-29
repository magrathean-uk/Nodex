import Foundation
import Testing

/// Wiring guards for #38 and #39. The decisions are tested by calling NodexCore (`MonitoringContextPolicyTests`).
struct MonitoringContextWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
    }

    @Test func monitoringRootsShareOneServerAndAgeTitle() throws {
        for path in [
            "Nodex/UI/Screens/Network/NetworkView.swift", "Nodex/UI/Screens/Services/ServicesView.swift",
            "Nodex/UI/Screens/Docker/DockerView.swift", "Nodex/UI/Screens/Dashboard/OverviewView.swift",
        ] {
            #expect(try source(path).contains(".monitoringTitle("), "\(path)")
        }
        let model = try source("Nodex/App/AppViewModel.swift")
        #expect(model.contains("MonitoringContextPolicy.subtitle"))
        // The pushed CPU, memory and disk screens show the same line: a plain title hides an old reading.
        let details = try source("Nodex/UI/Screens/Dashboard/OverviewDetails.swift")
        #expect(details.components(separatedBy: ".monitoringTitle(").count == 4)
        #expect(!details.contains(".navigationTitle("))
    }

    @Test func switchingClearsLatencyAndCountdownUsesTheDeadline() throws {
        let helpers = try source("Nodex/App/AppViewModel+Helpers.swift")
        let start = try #require(helpers.range(of: "func resetLiveData()"))
        #expect(String(helpers[start.lowerBound...].prefix(700)).contains("lastPingLatency = nil"))
        let connection = try source("Nodex/App/AppViewModel+Connection.swift")
        #expect(connection.contains("reconnectDeadline = Date()"))
    }

    @Test func overlayHasNoFixedDelayAndOnlyObservedSteps() throws {
        let overlay = try source("Nodex/UI/Navigation/InitialSyncOverlay.swift")
        #expect(!overlay.contains("minimumVisibleDuration"))
        #expect(!overlay.contains("shouldCompleteAfterMaxWait"))
        #expect(overlay.contains("InitialSyncPolicy.shouldReveal"))
        #expect(overlay.contains("InitialSyncPolicy.optionalStep"))
        #expect(overlay.contains("ScrollView"))
        // The dates of a success, not of an attempt.
        #expect(overlay.contains("succeededAt: viewModel.lastServicesListed"))
        #expect(overlay.contains("succeededAt: viewModel.publicIPRecord.fetchedAt"))
    }

    /// The stall is one change of state per attempt; how long it takes is in `InitialSyncStallTests`.
    @Test func overlayWaitsOnceForTheStallInsteadOfCountingSeconds() throws {
        let overlay = try SourceScan.stripComments(source("Nodex/UI/Navigation/InitialSyncOverlay.swift"))
        let task = try #require(overlay.range(of: ".task(id: startDate) {"))
        let body = overlay[task.upperBound...].prefix { $0 != "}" }
        #expect(body.contains("hasStalled = false"), "a new attempt starts afresh")
        #expect(overlay.contains("if await InitialSyncPolicy.waitForStall(attemptStart: startDate) { hasStalled = true }"))
        #expect(overlay.components(separatedBy: "hasStalled = true").count == 2)
        for timer in ["while ", "Task.sleep", "Timer", "TimelineView"] { #expect(!overlay.contains(timer)) }
    }

    /// Each iPad window has a phase of its own; one that closes must not stop monitoring in the others.
    @Test func onlyTheAppsPhaseStopsMonitoring() throws {
        let app = try source("Nodex/App/NodexApp.swift")
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        for call in ["viewModel.sceneDidEnterBackground()", "viewModel.sceneDidBecomeInactive()"] {
            #expect(app.contains(call))
            #expect(!root.contains(call))
        }
        // A window that opens while the app is active gets no change of phase.
        #expect(root.contains("if scenePhase == .active { viewModel.screensAreInFront() }"))
    }

    @Test func staleCompletionCannotDismissANewAttempt() throws {
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        #expect(root.contains("guard attempt == initialSyncAttempt"))
        #expect(root.contains("onChange(of: viewModel.selectedServerID)"))
    }
}
