import Foundation
import Testing

/// Features that no compiler and no other test would miss if the app stopped using them. Each check names a call in
/// the file that makes it, with comments and string literals blanked: a declaration, a comment or a text that holds
/// the name does not count.
struct FeatureExpansionSourceTests {
    /// One file without comments and strings, never joined with the other parts of a split one: there the
    /// declaration in one part would stand in for the call missing in another.
    private static func code(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8))
    }

    private static func calls(_ name: String, in code: String) -> Int {
        code.components(separatedBy: name).count - code.components(separatedBy: "func " + name).count
    }

    /// A tool without a case of its own would fall through to an empty row.
    @Test
    func everySettingsToolHasARow() throws {
        let list = try ConnectionLifecycleRuntimeTests.declaration(
            "public enum SettingsTool: String", in: "Packages/NodexCore/Sources/NodexCore/SettingsOutcomePolicy.swift")
        let tools = list.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("case ") }
            .flatMap { $0.dropFirst(5).components(separatedBy: ", ") }
        #expect(tools.count >= 15, "the list of tools was not read: \(tools)")
        let path = "Nodex/UI/Screens/Settings/SettingsToolsSection.swift"
        let rows = try #require(try Self.code(path).components(separatedBy: "enum SettingsToolRouteKind").first)
        for tool in tools {
            #expect(rows.contains("case .\(tool):"), "\(tool) has no row in Settings")
        }
        // The Containers tab opens a container's log; a second reader here asked for its name to be typed.
        #expect(!(try SourceScan.stripComments(SourceHarness.text(path))).contains("Docker Logs"))
    }

    @Test
    func appLockUsesLocalAuthenticationAndTheLockScreenRecordsNothing() throws {
        let text = try SourceHarness.text("Nodex/UI/Navigation/ContentGate.swift")

        #expect(text.contains("LocalAuthentication"))
        #expect(text.contains("AppLockState"))
        #expect(!text.contains("Sentry") && !text.contains("Telemetry"))
    }

    /// `AppLockState` only locks if the gate reports every scene change to it.
    @Test
    func appLockReceivesEverySceneChange() throws {
        let callback = SourceScan.stripCommentsAndStrings(try ConnectionLifecycleRuntimeTests.declaration(
            ".onChange(of: scenePhase)", in: "Nodex/UI/Navigation/ContentGate.swift"))
        // The second argument is the new phase. The first would lock the app on its return and unlock it on leaving.
        let start = #"^\.onChange\(of: scenePhase\) \{ _, phase in\s*switch phase \{\s*case \.active:"#
        let opening = try #require(callback.range(of: start, options: .regularExpression), "\(callback)")
        let left = try #require(callback.range(of: "case .inactive, .background:"))
        let others = try #require(callback.range(of: "@unknown default:"))
        try #require(opening.upperBound <= left.lowerBound && left.upperBound <= others.lowerBound)
        #expect(callback[opening.upperBound..<left.lowerBound].contains("if appLock.sceneDidBecomeActive(at: .now) {"))
        #expect(callback[left.upperBound..<others.lowerBound].contains(
            "appLock.sceneDidLeaveActive(toBackground: phase == .background, at: .now)"))
    }

    /// The decisions about polling are tested in NodexCore; a copy in the app would shadow them.
    @Test
    func theAppHasNoPollingPolicyOfItsOwn() throws {
        for url in try SourceScan.swiftFiles(roots: ["Nodex/"]) {
            let text = try String(contentsOf: url, encoding: .utf8)
            for copy in ["enum PollingFreshnessState", "enum PollingLifecyclePolicy"] {
                #expect(!text.contains(copy), "\(url.lastPathComponent) declares \(copy)")
            }
        }
    }

    /// Whatever the probe prints is worth nothing unless the parser knows the same names.
    @Test
    func capabilityProbeAndParserAgreeOnTheMarkers() throws {
        let commands = try SourceScan.stripComments(SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift"))
        let parser = try SourceScan.stripComments(
            SourceHarness.text("Packages/NodexCore/Sources/NodexCore/CapabilityProbeParser.swift"))
        for marker in ["HAS_SYSTEMCTL", "HAS_JOURNALCTL", "HAS_SUDO", "PASSWORDLESS_SUDO", "PACKAGE_MANAGER"] {
            #expect(commands.contains(marker), "the probe does not print \(marker)")
            #expect(parser.contains("\"\(marker)\""), "the parser does not read \(marker)")
        }
    }

    /// The journal is shared only on request.
    @Test
    func supportBundleLeavesTheJournalOutByDefault() throws {
        let tool = try Self.code("Nodex/UI/Screens/Settings/Tools/SupportBundleToolView.swift")
        #expect(tool.contains("@State private var includeJournal = false"))
    }

    private static let wiring: [(file: String, calls: [String])] = [
        // The lists Shortcuts and Siri offer.
        ("Nodex/App/AppViewModel+ServerList.swift", ["updateSystemSurfaceCatalog("]),
        ("Nodex/App/AppViewModel+Services.swift", ["updateServiceShortcutCatalog("]),
        ("Nodex/App/AppViewModel+Docker.swift", ["updateContainerShortcutCatalog("]),
        (
            "Nodex/App/AppViewModel+ShortcutCatalog.swift",
            [
                "NodexShortcutServerCatalogStore.save(", "NodexShortcutServiceCatalogStore.saveServices(",
                "NodexShortcutContainerCatalogStore.saveContainers(",
            ]
        ),
        // What a Shortcut opens.
        ("Nodex/UI/Navigation/RootTabView.swift", ["consumePendingIntentRoute("]),
        ("Nodex/UI/Screens/Services/ServicesView.swift", ["consumePendingServiceRoute("]),
        ("Nodex/UI/Screens/Docker/DockerView.swift", ["consumePendingContainerRoute("]),
        ("Nodex/UI/Screens/Settings/SettingsView.swift", ["consumePendingToolRoute(", "SettingsToolRouteDestination("]),
        // The record of actions, and where it is shown and shared.
        ("Nodex/App/AppViewModel+ServiceActions.swift", ["appendActionTranscript("]),
        ("Nodex/App/AppViewModel+Docker.swift", ["appendActionTranscript(", "ContainerIncidentTimelinePolicy.merge("]),
        ("Nodex/App/AppViewModel+Services.swift", ["ServiceIncidentTimelinePolicy.merge("]),
        (
            "Nodex/UI/Screens/Services/ServiceDetailView.swift",
            [
                "viewModel.recentActionTranscripts(", "viewModel.fetchServiceTimeline(",
                "viewModel.fetchServiceDetails(",
            ]
        ),
        ("Nodex/UI/Screens/Docker/DockerContainerDetailView.swift", ["viewModel.fetchDockerTimeline("]),
        (
            "Nodex/App/AppViewModel+Diagnostics.swift",
            ["SupportBundleAttachmentPolicy.attachments(", "CommandMetricScope.samples("]
        ),
        ("Nodex/Services/SSH/Client/RealSSHExecutor.swift", ["recordCommandMetric("]),
        // The inspection tools and the saved log searches.
        (
            "Nodex/UI/Screens/Settings/Tools/MonitorToolView.swift",
            [
                "settings.fetchLogExplorer(", "settings.fetchProcessInspector(", "settings.fetchStorageHealth(",
                "settings.fetchSecurityUpdateReport(", "settings.fetchAutoDiscoveryReport(",
                "settings.runUptimeChecks(", "settings.fetchIntegrationMetrics(", "settings.saveLogSearch(",
            ]
        ),
        (
            "Nodex/UI/Screens/Docker/DockerLogsView.swift",
            ["viewModel.fetchDockerLogExplorer(", "viewModel.saveLogSearch("]
        ),
        ("Nodex/App/AppViewModel+LogSearch.swift", ["saveSavedLogSearches("]),
        // Alerts the user has dealt with, server groups, container groups and rule packs.
        (
            "Nodex/UI/Common/AlertsView.swift",
            ["viewModel.acknowledgeAlert(", "viewModel.snoozeAlert(", "viewModel.clearAlertOverride("]
        ),
        ("Nodex/UI/Navigation/RootTabShell.swift", ["viewModel.serverSectionsForSwitcher"]),
        ("Nodex/UI/Screens/Docker/DockerView.swift", ["ContainerGroupingPolicy.summarize("]),
        (
            "Nodex/UI/Screens/Settings/Tools/HealthRulesToolView.swift",
            ["HealthRulePackPolicy.suggestedPacks(", "HealthRuleBulkApplyPolicy.availableTargets("]
        ),
        ("Nodex/UI/Screens/Onboarding/OnboardingView.swift", ["OnboardingPreflightPolicy.report("]),
        ("Nodex/Services/SSH/Parsers/Parsers.swift", ["CapabilityProbeParser.parse(", "SystemdServiceStatePolicy.classify("]),
    ]

    @Test
    func everyFeatureIsCalledWhereItRuns() throws {
        for (file, names) in Self.wiring {
            let code = try Self.code(file)
            for name in names {
                #expect(Self.calls(name, in: code) > 0, "\(file) no longer calls \(name)")
            }
        }
    }

    @Test
    func aDeclarationACommentOrATextIsNoCall() {
        let source = """
            func refreshCatalog() {}
            // refreshCatalog()
            let title = "refreshCatalog()"
            """
        #expect(Self.calls("refreshCatalog(", in: SourceScan.stripCommentsAndStrings(source)) == 0)
        #expect(Self.calls("refreshCatalog(", in: SourceScan.stripCommentsAndStrings(source + "\nrefreshCatalog()")) == 1)
    }
}
