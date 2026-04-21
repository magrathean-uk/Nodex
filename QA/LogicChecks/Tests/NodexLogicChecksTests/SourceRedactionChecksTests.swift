import Foundation
import Testing
@testable import NodexLogicChecks

struct SourceRedactionChecksTests {
    @Test
    func keychainAccessibilityUsesWhenUnlockedThisDeviceOnly() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Models.swift"),
            encoding: .utf8
        )

        #expect(text.contains("kSecAttrAccessibleWhenUnlockedThisDeviceOnly"))
        #expect(!text.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
    }

    @Test
    func redactionHelperScrubsSecretBearingStrings() throws {
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/Core/Utils/Logging.swift"],
            program: """
            import Foundation

            print(redactedSSHLogMessage("password=topsecret token=abc123"))
            print(redactedSSHLogMessage("-----BEGIN OPENSSH PRIVATE KEY-----\\nabc\\n-----END OPENSSH PRIVATE KEY-----"))
            print(redactedSSHLogMessage("host=alpha.local"))
            """
        )

        let lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        #expect(lines[0] == "password=[redacted] token=[redacted]")
        #expect(lines[1] == "[redacted private key]")
        #expect(lines[2] == "host=alpha.local")
    }

    @Test
    func sshLoggingRoutesThroughRedaction() throws {
        let executor = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/RealSSHExecutor.swift"),
            encoding: .utf8
        )
        let diagnostic = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHDiagnostic.swift"),
            encoding: .utf8
        )

        #expect(executor.contains("redactedSSHLogMessage("))
        #expect(diagnostic.contains("redactedSSHLogMessage("))
    }

    @Test
    func trustPromptCleanupUsesCancellationAwareQueue() throws {
        let trustStore = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Stores/HostKeyTrustStore.swift"),
            encoding: .utf8
        )

        #expect(trustStore.contains("withTaskCancellationHandler"))
        #expect(trustStore.contains("continuations.removeValue(forKey:"))
        #expect(trustStore.contains("advancePromptQueueIfNeeded()"))
    }

    @Test
    func trustCopyUsesAuditLanguageAndKnownHostsStatusRow() throws {
        let prompt = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Settings/HostKeyTrustPromptView.swift"),
            encoding: .utf8
        )
        let settingsTools = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Settings/SettingsToolsSection.swift"),
            encoding: .utf8
        )
        let onboarding = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Onboarding/OnboardingView.swift"),
            encoding: .utf8
        )
        let rootTabs = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/RootTabView.swift"),
            encoding: .utf8
        )
        let diagnostics = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHDiagnostic.swift"),
            encoding: .utf8
        )

        #expect(prompt.contains("Verify Host Key"))
        #expect(prompt.contains("Only trust the new key if you verified it on the server."))
        #expect(settingsTools.contains("Known Hosts"))
        #expect(settingsTools.contains("Trusted host keys"))
        #expect(onboarding.contains("no longer matches what was previously trusted"))
        #expect(onboarding.contains("Remove saved host key"))
        #expect(rootTabs.contains("no longer matches what was previously trusted"))
        #expect(rootTabs.contains("Remove saved host key"))
        #expect(diagnostics.contains("Connection refused — host key not accepted."))
        #expect(diagnostics.contains("Tap the server again and approve the host key when prompted."))
    }

    @Test
    func knownHostsAuditUsesSwiftDataPersistence() throws {
        let persistentModels = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Data/PersistentModels.swift"),
            encoding: .utf8
        )
        let dataContainer = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Data/DataContainer.swift"),
            encoding: .utf8
        )
        let trustStore = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Models/Stores/HostKeyTrustStore.swift"),
            encoding: .utf8
        )

        #expect(persistentModels.contains("KnownHostTrustEventRecord"))
        #expect(dataContainer.contains("KnownHostTrustEventRecord.self"))
        #expect(trustStore.contains("FetchDescriptor<KnownHostTrustEventRecord>"))
        #expect(trustStore.contains("recentAuditEvents("))
        #expect(trustStore.contains("context.insert(record)"))
    }

    @Test
    func premiumSurfacesRouteThroughFeatureGates() throws {
        let contentGate = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/ContentGate.swift"),
            encoding: .utf8
        )
        let docker = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Docker/DockerView.swift"),
            encoding: .utf8
        )
        let services = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/Services/ServicesView.swift"),
            encoding: .utf8
        )
        let history = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Screens/History/HistoryView.swift"),
            encoding: .utf8
        )

        #expect(contentGate.contains("enum PremiumFeature"))
        #expect(contentGate.contains("enum PremiumFeatureAccessPolicy"))
        #expect(docker.contains(".dockerOverview"))
        #expect(docker.contains(".dockerActions"))
        #expect(services.contains(".serviceActions"))
        #expect(history.contains(".historyExport"))
    }
}
