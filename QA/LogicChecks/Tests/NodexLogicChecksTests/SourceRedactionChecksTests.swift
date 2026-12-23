import Foundation
import Testing
@testable import NodexLogicChecks

struct SourceRedactionChecksTests {
    @Test
    func keychainAccessibilityUsesWhenUnlockedThisDeviceOnly() throws {
        let text = try SourceHarness.text("Nodex/Models/Models.swift")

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
        let diagnosticLog = try SourceHarness.text("Nodex/Services/SSH/Client/SSHDiagnosticLog.swift")
        let diagnostic = try SourceHarness.text("Nodex/Services/SSH/Client/SSHDiagnostic.swift")

        #expect(diagnosticLog.contains("redactedSSHLogMessage("))
        #expect(diagnostic.contains("redactedSSHLogMessage("))
        // The report and the system log both get the connect line: no login name in it, and nothing about a
        // server in the system log as public text.
        let connect = try ConnectionLifecycleRuntimeTests.declaration(
            "func performConnect(", in: "Nodex/Services/SSH/Client/RealSSHExecutor.swift")
        let logged = connect.components(separatedBy: .newlines).filter { $0.contains("diagnostics.log(") }
        #expect(!logged.isEmpty)
        for line in logged { #expect(!line.contains("username"), "\(line)") }
        #expect(!diagnosticLog.contains("privacy: .public"))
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
        let prompt = try SourceHarness.text("Nodex/UI/Screens/Settings/HostKeyTrustPromptView.swift")
        let settingsTools = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        let onboarding = try SourceHarness.text("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        let hostKeyPresentation = try SourceHarness.text("Nodex/UI/Navigation/HostKeyPromptPresentation.swift")
        let diagnostics = try SourceHarness.text("Nodex/Services/SSH/Client/SSHDiagnostic.swift")

        // Host key wording is shared by onboarding and reconnect (#53) and lives in NodexCore.
        let confirmation = try SourceHarness.text("Packages/NodexCore/Sources/NodexCore/OnboardingStatusPolicy.swift")
        #expect(prompt.contains("HostKeyConfirmationText.newIdentityTitle"))
        #expect(prompt.contains("HostKeyConfirmationText.verification"))
        #expect(confirmation.contains("before trusting it."))
        // The row, its screen and the prompt's hint use one constant for the place (its text is tested in NodexCore).
        #expect(settingsTools.contains("title: SettingsPlace.knownHostsTitle"))
        #expect(prompt.contains("SettingsPlace.knownHosts"))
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
        let executor = try SourceHarness.text("Nodex/Services/SSH/Client/RealSSHExecutor.swift")
        let auth = try SourceHarness.text("Nodex/Services/SSH/Client/SSHAuthenticationCoordinator.swift")
        let hostKey = try SourceHarness.text("Nodex/Services/SSH/Client/HostKeyVerifier.swift")
        let commandRunner = try SourceHarness.text("Nodex/Services/SSH/Client/SSHDirectCommandRunner.swift")

        #expect(executor.split(separator: "\n").count < 650)
        #expect(executor.contains("SSHAuthenticationCoordinator.loadOffers"))
        #expect(executor.contains("HostKeyVerifier(server:"))
        #expect(auth.contains("final class AuthAttemptTracker"))
        #expect(hostKey.contains("final class HostKeyVerifier"))
        #expect(commandRunner.contains("func runDirectCommand"))
    }

    @Test
    func rootNavigationShellHasDedicatedComponents() throws {
        let root = try SourceHarness.text("Nodex/UI/Navigation/RootTabView.swift")
        let shell = try SourceHarness.text("Nodex/UI/Navigation/RootTabShell.swift")
        let overlay = try SourceHarness.text("Nodex/UI/Navigation/InitialSyncOverlay.swift")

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
        let persistentModels = try SourceHarness.text("Nodex/Models/Data/PersistentModels.swift")
        let dataContainer = try SourceHarness.text("Nodex/Models/Data/DataContainer.swift")
        let trustStore = try SourceHarness.text("Nodex/Models/Stores/HostKeyTrustStore.swift")

        #expect(persistentModels.contains("KnownHostTrustEventRecord"))
        #expect(dataContainer.contains("KnownHostTrustEventRecord.self"))
        #expect(trustStore.contains("FetchDescriptor<KnownHostTrustEventRecord>"))
        #expect(trustStore.contains("recentAuditEvents("))
        #expect(trustStore.contains("context.insert(record)"))
    }

}
