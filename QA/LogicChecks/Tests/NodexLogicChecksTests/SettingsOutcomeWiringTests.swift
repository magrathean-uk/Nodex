import Foundation
import Testing

@testable import NodexLogicChecks

/// Issues #55 and #56: the Settings screens use the tested NodexCore policies.
struct SettingsOutcomeWiringTests {
    private static func read(_ path: String) throws -> String {
        try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
    }

    private static let tools = "Nodex/UI/Screens/Settings/SettingsToolsSection.swift"

    @Test
    func importPreviewIsTiedToTheCurrentTextAndReportsThreeOutcomes() throws {
        let ui = try Self.read(Self.tools)
        #expect(ui.contains("session.currentCandidates(for: rawConfig)"))
        #expect(ui.contains("session.parse(rawConfig)"))
        #expect(ui.contains("summary.message"))
        let vm = try Self.read("Nodex/App/AppViewModel+Helpers.swift")
        #expect(vm.contains("SSHConfigImportPolicy.plan("))
        #expect(vm.contains("isDemoMode: isDemoMode"))
    }

    @Test
    func toolsAreGroupedAndDirectRoutesStillOpenTheirDestinations() throws {
        let ui = try Self.read(Self.tools)
        #expect(ui.contains("ForEach(SettingsToolGroup.allCases"))
        for destination in ["MonitorToolView(kind: .logs, settings: settings, initialAutoRun: route.autoRun)",
                            "HealthRulesToolView(settings: settings, initialAutoRun: route.autoRun)",
                            "MonitorToolView(kind: .uptime, settings: settings, initialAutoRun: route.autoRun)",
                            "SupportBundleToolView("] {
            #expect(ui.contains(destination), "\(destination)")
        }
        #expect(ui.contains("HistoryView()"))
    }

    @Test
    func onlyTheRunningSnippetShowsProgressAndLongOutputUsesOneFullScreen() throws {
        let ui = try Self.read(Self.tools)
        #expect(ui.contains("SnippetProgressPolicy.isBusy(rowID: snippet.id, runningID: runningSnippetID)"))
        #expect(!ui.contains("if isRunning { ProgressView()"))
        #expect(ui.contains("ToolOutputCard("))
        #expect(ui.components(separatedBy: "ToolFullOutputView(title:").count - 1 == 1)
    }

    @Test
    func detailViewShowsFailedSaveWithRetryAndMonitoringNamesItsScope() throws {
        let detail = try Self.read("Nodex/UI/Screens/Settings/ServerDetailView.swift")
        #expect(detail.contains("saveStatus = .failed"))
        #expect(detail.contains("Button(\"Retry\") { persist() }"))
        let monitoring = try Self.read("Nodex/UI/Screens/Settings/SettingsMonitoringSection.swift")
        #expect(monitoring.contains("SettingsScopeLabel.serverTitle(active.displayName)"))
        #expect(monitoring.contains("SettingsScopeLabel.globalTitle"))
    }
}
