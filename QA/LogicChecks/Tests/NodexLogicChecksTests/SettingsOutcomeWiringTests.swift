import Foundation
import Testing

@testable import NodexLogicChecks

/// Issues #55 and #56: the Settings screens use the tested NodexCore policies.
struct SettingsOutcomeWiringTests {
    private static func read(_ path: String) throws -> String {
        try SourceHarness.text(path)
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

    /// A swipe closes the sheet too: the typed password must not outlive it in the screen behind.
    @Test
    func aTypedSudoPasswordLivesOnlyInItsSheet() throws {
        let helpers = try Self.read("Nodex/UI/Common/UIHelpers.swift")
        let sheet = helpers.components(separatedBy: "struct PasswordPromptSheet: View {").last ?? ""
        #expect(sheet.contains("@State private var password = \"\""))
        #expect(!sheet.contains("@Binding"))
        #expect(sheet.contains("if !isAnswered { onCancel() }"))
    }

    @Test
    func detailViewShowsFailedSaveWithRetryAndMonitoringNamesItsScope() throws {
        let detail = try Self.read("Nodex/UI/Screens/Settings/ServerDetailView.swift")
        #expect(detail.contains("saveStatus = .failed"))
        #expect(detail.contains("Button(\"Retry\") { save() }"))
        // Another tab hides the screen too, so going away must not save a half-typed form.
        let disappear = detail.components(separatedBy: ".onDisappear {").dropFirst()
            .map { $0.components(separatedBy: ".alert(").first ?? "" }
        #expect(disappear.count == 1)
        #expect(disappear.allSatisfy { $0.contains("hasUnsavedChanges") && !$0.contains("persist()") && !$0.contains("save()") })
        // Connecting uses the saved server, so both controls save what is on screen first.
        #expect(detail.components(separatedBy: "!saveBeforeConnecting()").count - 1 == 1)
        #expect(detail.contains("guard saveBeforeConnecting() else { return }"))
        // Leaving a server without a password or key asks first when one is stored.
        #expect(detail.contains("Button(\"Save and Delete\", role: .destructive) { persist() }"))
        let monitoring = try Self.read("Nodex/UI/Screens/Settings/SettingsMonitoringSection.swift")
        #expect(monitoring.contains("SettingsScopeLabel.serverTitle(active.displayName)"))
        #expect(monitoring.contains("SettingsScopeLabel.globalTitle"))
    }

    /// Health Rules and Background Checks show a finding in the same colour, because both ask the severity for it.
    /// Each finding also names its severity, so the colour is not the only sign.
    @Test func bothToolsTakeTheColourOfAFindingFromItsSeverity() throws {
        let health = "Nodex/UI/Screens/Settings/Tools/HealthRulesToolView.swift"
        let background = "Nodex/UI/Screens/Settings/Tools/BackgroundChecksView.swift"
        let mapping = try ConnectionLifecycleRuntimeTests.declaration("extension HealthRuleSeverity {", in: health)
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
                import NodexCore
                enum Color: String { case secondary, warning, destructive }
                enum DS { static let textSecondary = Color.secondary, warning = Color.warning, destructive = Color.destructive }
                \(mapping)
                for severity in [HealthRuleSeverity.info, .warning, .critical] { print(severity.rawValue, severity.color) }
                """,
            linkNodexCore: true)
        #expect(output == "info secondary\nwarning warning\ncritical destructive\n")
        for path in [health, background] {
            let view = try SourceHarness.text(path)
            #expect(view.contains("value: finding.severity.rawValue.capitalized"), "\(path)")
            #expect(view.contains("leadingIconColor: finding.severity.color"), "\(path)")
        }
        #expect(try SourceHarness.text(background).contains("color: severity.color"))
    }
}
