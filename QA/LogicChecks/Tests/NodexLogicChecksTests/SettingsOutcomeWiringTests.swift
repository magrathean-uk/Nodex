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
        for destination in ["MonitorToolView(kind: .logs, settings: settings, autoRunServerID: autoRunServerID)",
                            "HealthRulesToolView(settings: settings, autoRunServerID: autoRunServerID)",
                            "MonitorToolView(kind: .uptime, settings: settings, autoRunServerID: autoRunServerID)",
                            "SupportBundleToolView("] {
            #expect(ui.contains(destination), "\(destination)")
        }
        #expect(ui.contains("HistoryView()"))
    }

    /// Issue #219: the uptime form starts anew for each server, and an edit is saved only for the server of its list.
    @Test
    func theUptimeFormAndItsEditsBelongToTheServerOfTheList() throws {
        let tool = try Self.read("Nodex/UI/Screens/Settings/Tools/MonitorToolView.swift")
        let form = tool.components(separatedBy: "UptimeCheckEditor(list: uptimeList").dropFirst()
        #expect(form.count == 1)
        #expect(form.allSatisfy { $0.prefix(120).contains(".id(uptimeList.serverID)") })
        #expect(tool.contains("guard UptimeCheckStore.save(list, selectedServerID: settings.selectedServerID) else { return }"))
        #expect(tool.components(separatedBy: "UptimeCheckStore.save(").count - 1 == 1)
        let editor = try Self.read("Nodex/UI/Screens/Settings/Tools/UptimeCheckEditor.swift")
        #expect(editor.contains("save(list.adding(check))"))
        #expect(editor.contains("save(list.removing(check))"))
    }

    @Test
    func onlyTheRunningSnippetShowsProgressAndLongOutputUsesOneFullScreen() throws {
        let ui = try Self.read(Self.tools)
        #expect(ui.contains("if runs.isBusy(rowID: snippet.id) {"))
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

    /// Issue #272: name and target can be the same on two uptime rows, so the row also shows the expected status.
    @Test
    func uptimeRowsShowTheExpectedStatus() throws {
        let editor = try Self.read("Nodex/UI/Screens/Settings/Tools/UptimeCheckEditor.swift")
        let row = try #require(editor.components(separatedBy: "CardRow(").dropFirst().first)
        #expect(row.prefix(200).contains("value: check.typeSummary"))
    }

    /// A report that cannot be shared stays on screen with the reason, also for VoiceOver, and the next success
    /// offers it again. Runs the screen's own code around the real folder, tracker and policy.
    @Test
    func aDiagnosticsReportThatCannotBeSharedSaysWhy() throws {
        let view = "Nodex/UI/Screens/Settings/Tools/DiagnosticsToolView.swift"
        let body = try ConnectionLifecycleRuntimeTests.declaration("var body: some View", in: view)
        #expect(body.contains("ShareLink(item: url)"))
        #expect(body.contains("Text(problem)"))
        let change = try ConnectionLifecycleRuntimeTests.declaration(
            ".onChange(of: settings.selectedServerID) { _, serverID in", in: view)
        let onChange = try #require(change.components(separatedBy: "serverID in").last).dropLast()

        let program = """
            import NodexCore

            enum AccessibilityNotification {
                nonisolated(unsafe) static var spoken: [String] = []
                struct Announcement {
                    let text: String
                    init(_ text: String) { self.text = text }
                    func post() { AccessibilityNotification.spoken.append(text) }
                }
            }

            let base = FileManager.default.temporaryDirectory
                .appendingPathComponent("nodex-diagnostics-test-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            // A file where the folder should be refuses every write.
            let blocked = base.appendingPathComponent("blocked")
            try Data().write(to: blocked)

            enum ExportFolder {
                nonisolated(unsafe) static var temporary = NodexCore.ExportFolder(root: base)
            }

            @MainActor final class Settings {
                var selectedServerID: UUID? = UUID()
                var text = "invented report"
                var whilePreparing: () -> Void = {}
                func localDiagnosticsReport() async -> String {
                    let output = text
                    await Task.yield()
                    whilePreparing()
                    return output
                }
            }

            @MainActor final class Screen {
                let settings = Settings()
                var report = ""
                var reportAt: Date?
                var share: ReportShare?
                var isWorking = false
                var requests = ShareRequestTracker()

                \(try ConnectionLifecycleRuntimeTests.declaration("private func clearReport()", in: view))
                \(try ConnectionLifecycleRuntimeTests.declaration("private func generate() async", in: view))

                func run() async { await generate() }
                func select(_ serverID: UUID?) {
                    settings.selectedServerID = serverID
                    \(onChange)
                }
            }

            func check(_ condition: Bool, _ what: String) {
                guard !condition else { return }
                print("FAILED: \\(what)")
                try? FileManager.default.removeItem(at: base)
                exit(1)
            }

            let screen = Screen()
            let writable = ExportFolder.temporary
            let refusing = NodexCore.ExportFolder(root: blocked)
            func spoken() -> [String] { AccessibilityNotification.spoken }

            await screen.run()
            check(screen.share?.url != nil && screen.share?.problem == nil, "a report can be shared")
            check(spoken().isEmpty, "a success announces no problem")

            ExportFolder.temporary = refusing
            await screen.run()
            check(screen.report == "invented report" && screen.reportAt != nil, "the text stays visible")
            check(screen.share == .notWritten && screen.share?.url == nil, "the earlier file is not offered")
            check(spoken() == [ReportShare.notWritten.problem], "the failure is announced once")
            check(!screen.isWorking, "a failure ends the progress")

            ExportFolder.temporary = writable
            screen.settings.text = "second invented report"
            screen.settings.whilePreparing = { check(screen.share == nil, "a new run clears the message") }
            await screen.run()
            screen.settings.whilePreparing = {}
            let url = screen.share?.url
            check(url != nil && screen.share?.problem == nil, "a later success restores sharing")
            check(try url.map { try String(contentsOf: $0, encoding: .utf8) } == "second invented report", "with its own text")
            check(spoken().count == 1, "and is not announced as a failure")

            screen.select(nil)
            check(screen.report.isEmpty && screen.share == nil, "another selection clears the report")
            await screen.run()
            check(!screen.report.isEmpty && screen.share == .noServer, "without a server the text is still shown")
            check(spoken().last == ReportShare.noServer.problem && spoken().count == 2, "and the reason is announced")

            // Switching while a report is prepared drops it, whether or not its write would have failed.
            for folder in [writable, refusing] {
                ExportFolder.temporary = folder
                screen.select(UUID())
                screen.settings.whilePreparing = { screen.select(UUID()) }
                await screen.run()
                check(screen.report.isEmpty && screen.share == nil && !screen.isWorking, "a switch drops the report")
                check(spoken().count == 2, "a dropped report announces nothing")
            }
            try FileManager.default.removeItem(at: base)
            print("ok")
            """
        #expect(try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true).hasSuffix("ok\n"))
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
