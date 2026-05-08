import Foundation
import Testing

struct FeatureExpansionSourceTests {
    @Test
    func settingsExposeExpandedTools() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Settings/SettingsToolsSection.swift"),
            encoding: .utf8
        )

        for required in [
            "Diagnostics",
            "SSH Config Import",
            "Health Rules",
            "App Lock",
            "Support Bundle",
            "Snippets",
            "Log Explorer",
            "Processes",
            "Storage Health",
            "Security & Updates",
            "Discovery",
            "Anomalies",
            "Uptime Checks",
            "Docker Logs",
            "Integrations",
            "Widgets & Shortcuts"
        ] {
            #expect(text.contains(required), "Missing settings tool: \(required)")
        }
    }

    @Test
    func appLockUsesLocalAuthenticationAndNoExternalTelemetry() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/ContentGate.swift"),
            encoding: .utf8
        )

        #expect(text.contains("LocalAuthentication"))
        #expect(text.contains("AppLockPolicy"))
        #expect(!text.contains("Sentry"))
    }

    @Test
    func networkStreamingUsesBoundedParser() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Stores/Stores.swift"),
            encoding: .utf8
        )

        #expect(text.contains("NetworkStreamFrameParser"))
        #expect(!text.contains("buffer += chunk"))
    }

    @Test
    func sshExecutorRecordsCommandMetrics() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/RealSSHExecutor.swift"),
            encoding: .utf8
        )

        #expect(text.contains("CommandMetricsRecorder"))
        #expect(text.contains("recordCommandMetric"))
    }

    @Test
    func expandedLinuxMonitorToolsHaveRemoteCollectionHooks() throws {
        let stores = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Stores/Stores.swift"),
            encoding: .utf8
        )
        let helpers = try String(
            contentsOf: SourceHarness.repoFile("Nodex/App/AppViewModel+Helpers.swift"),
            encoding: .utf8
        )
        let settings = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Stores/SettingsState.swift"),
            encoding: .utf8
        )

        for required in [
            "fetchLogExplorer",
            "fetchProcessInspector",
            "fetchStorageHealth",
            "fetchSecurityUpdateReport",
            "fetchAutoDiscoveryReport",
            "runUptimeChecks",
            "fetchIntegrationMetrics",
            "fetchDockerLogExplorer"
        ] {
            #expect(stores.contains(required) || helpers.contains(required) || settings.contains(required), "Missing hook: \(required)")
        }

        #expect(helpers.contains("WidgetSnapshotPolicy"))
        #expect(helpers.contains("ShortcutCatalogPolicy"))
    }
}
