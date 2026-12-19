import Foundation
import Testing

/// Wiring guards for #38 and #39. The decisions are tested by calling NodexCore (`MonitoringContextPolicyTests`).
struct MonitoringContextWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8))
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
    }

    @Test func staleCompletionCannotDismissANewAttempt() throws {
        let root = try source("Nodex/UI/Navigation/RootTabView.swift")
        #expect(root.contains("guard attempt == initialSyncAttempt"))
        #expect(root.contains("onChange(of: viewModel.selectedServerID)"))
    }
}
