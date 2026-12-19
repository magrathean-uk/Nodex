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
        let lines = [
            RedactionLogic.redactedSSHLogMessage("password=topsecret token=abc123"),
            RedactionLogic.redactedSSHLogMessage("-----BEGIN OPENSSH PRIVATE KEY-----\nabc\n-----END OPENSSH PRIVATE KEY-----"),
            RedactionLogic.redactedSSHLogMessage("host=alpha.local")
        ]

        #expect(lines[0] == "password=[redacted] token=[redacted]")
        #expect(lines[1] == "[redacted private key]")
        #expect(lines[2] == "host=alpha.local")
    }

    @Test
    func sshLoggingRoutesThroughRedaction() throws {
        let diagnosticLog = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHDiagnosticLog.swift"),
            encoding: .utf8
        )
        let diagnostic = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHDiagnostic.swift"),
            encoding: .utf8
        )

        #expect(diagnosticLog.contains("redactedSSHLogMessage("))
        #expect(diagnostic.contains("redactedSSHLogMessage("))
    }

    @Test
    func trustPromptCleanupUsesCancellationAwareQueue() throws {
        var state = HostKeyPromptQueueState()
        let active = PromptEnvelope(host: "alpha")
        let queued = PromptEnvelope(host: "beta")

        state.enqueue(active)
        state.enqueue(queued)
        state.respond(to: active.id)

        #expect(state.activePrompt == queued)
        #expect(state.queuedPrompts.isEmpty)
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
        let hostKeyPresentation = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/HostKeyPromptPresentation.swift"),
            encoding: .utf8
        )
        let diagnostics = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHDiagnostic.swift"),
            encoding: .utf8
        )

        // Host key wording is shared by onboarding and reconnect (#53) and lives in NodexCore.
        let confirmation = try String(
            contentsOf: SourceHarness.repoFile("Packages/NodexCore/Sources/NodexCore/OnboardingStatusPolicy.swift"),
            encoding: .utf8
        )
        #expect(prompt.contains("HostKeyConfirmationText.newIdentityTitle"))
        #expect(prompt.contains("HostKeyConfirmationText.verification"))
        #expect(confirmation.contains("before trusting it."))
        #expect(settingsTools.contains("Known Hosts"))
        #expect(settingsTools.contains("Trusted host keys"))
        #expect(onboarding.contains(".hostKeyPromptPresentation()"))
        #expect(confirmation.contains("no longer matches what was trusted"))
        #expect(hostKeyPresentation.contains("HostKeyConfirmationText.changedMessage("))
        #expect(hostKeyPresentation.contains("Remove saved host key"))
        #expect(diagnostics.contains("Connection refused — host key not accepted."))
        #expect(diagnostics.contains("Tap the server again and approve the host key when prompted."))
    }


    @Test
    func sshCoreHasFocusedRuntimeBoundaries() throws {
        let executor = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/RealSSHExecutor.swift"),
            encoding: .utf8
        )
        let auth = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHAuthenticationCoordinator.swift"),
            encoding: .utf8
        )
        let hostKey = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/HostKeyVerifier.swift"),
            encoding: .utf8
        )
        let commandRunner = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHDirectCommandRunner.swift"),
            encoding: .utf8
        )

        #expect(executor.split(separator: "\n").count < 650)
        #expect(executor.contains("SSHAuthenticationCoordinator.createDelegate"))
        #expect(executor.contains("HostKeyVerifier(server:"))
        #expect(auth.contains("final class AuthAttemptTracker"))
        #expect(hostKey.contains("final class HostKeyVerifier"))
        #expect(commandRunner.contains("func runDirectCommand"))
    }

    @Test
    func rootNavigationShellHasDedicatedComponents() throws {
        let root = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/RootTabView.swift"),
            encoding: .utf8
        )
        let shell = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/RootTabShell.swift"),
            encoding: .utf8
        )
        let overlay = try String(
            contentsOf: SourceHarness.repoFile("Nodex/UI/Navigation/InitialSyncOverlay.swift"),
            encoding: .utf8
        )

        // Raised from 180 for the server-bound intent routing (#35) and the first-connection attempt handling (#39).
        #expect(root.split(separator: "\n").count < 250)
        #expect(root.contains("RootTabShell("))
        #expect(root.contains("hostKeyPromptPresentation()"))
        #expect(shell.contains("struct RootTabShell"))
        #expect(shell.contains("RootTabToolbar"))
        #expect(overlay.contains("struct InitialSyncOverlay"))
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

}
