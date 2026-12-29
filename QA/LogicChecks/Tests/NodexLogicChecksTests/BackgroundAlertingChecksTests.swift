import Foundation
import Testing

@testable import NodexLogicChecks

/// Source-level guards locking in the background-alerting contract:
///
/// - The BGTask identifier is declared in exactly one place and the Info.plist
///   permitted-identifiers list, the scheduling code, and the SwiftUI
///   `.backgroundTask` registration all agree on it. A drift between any two
///   silently kills background alerting (iOS launches nothing).
/// - The phone-side probe layer (`Nodex/Services/Monitoring/`) stays
///   credential-free and transport-free: no SwiftUI, no NIOSSH, no Keychain.
///   It must keep working on a locked device.
/// - The background cycle never escalates privileges: no sudo paths in
///   `AppViewModel+BackgroundAlerts.swift`, and the one plan it sends asks for the
///   user's own rights. Background checks are read-only user-level probes by design.
/// - The Keychain tier itself is guarded separately (and globally) by
///   `KeychainAccessibilityChecksTests`; background alerting must never need
///   an exception there.
struct BackgroundAlertingChecksTests {
    private static let taskIdentifier = "com.magrathean.nodexApp.healthcheck"

    private func sourceText(_ relativePath: String) throws -> String {
        try SourceHarness.text(relativePath)
    }

    @Test func infoPlistPermitsTheHealthCheckTaskIdentifier() throws {
        let data = try Data(contentsOf: SourceHarness.repoFile("Nodex/App/Info.plist"))
        let plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        let identifiers = try #require(plist["BGTaskSchedulerPermittedIdentifiers"] as? [String])
        #expect(identifiers.contains(Self.taskIdentifier))
        let modes = try #require(plist["UIBackgroundModes"] as? [String])
        #expect(modes.contains("fetch"))
    }

    @Test func schedulerAndSceneRegistrationUseTheSameIdentifier() throws {
        let extensionSource = try SourceScan.stripComments(sourceText("Nodex/App/AppViewModel+BackgroundAlerts.swift"))
        #expect(extensionSource.contains("backgroundHealthCheckTaskID = \"\(Self.taskIdentifier)\""))

        let handler = try declaration(
            ".backgroundTask(.appRefresh(AppViewModel.backgroundHealthCheckTaskID))", in: "Nodex/App/NodexApp.swift")
        #expect(handler.contains("await viewModel.runBackgroundHealthCheck()"), "\(handler)")
    }

    /// Without a server to check the request is withdrawn. Otherwise one for the same identifier is made and submitted.
    @Test func schedulingCancelsAndSubmitsTheHealthCheckRequest() throws {
        let path = "Nodex/App/AppViewModel+BackgroundAlerts.swift"
        let schedule = try declaration("func scheduleBackgroundHealthCheck()", in: path)
        let noServers = try declaration("guard !BackgroundAlertStore.loadConfig().serverIDs.isEmpty else", in: path)
        let start = try #require(schedule.range(of: noServers), "the check for servers is not in the scheduling")
        #expect(noServers.contains(
            "BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundHealthCheckTaskID)"))
        #expect(noServers.contains("return true"))

        let rest = schedule[start.upperBound...]
        let made = try #require(
            rest.range(of: "let request = BGAppRefreshTaskRequest(identifier: Self.backgroundHealthCheckTaskID)"))
        let submitted = try #require(rest.range(of: "try BGTaskScheduler.shared.submit(request)"))
        #expect(made.upperBound < submitted.lowerBound)
        // No second request or cancellation can undo or replace the one above.
        for call in ["BGAppRefreshTaskRequest(", ".submit(", ".cancel("] {
            #expect(schedule.components(separatedBy: call).count == 2, "\(call)")
        }
    }

    /// A declaration or a call with its closure, without comments and string literals.
    private func declaration(_ start: String, in path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try ConnectionLifecycleRuntimeTests.declaration(start, in: path))
    }

    @Test func monitoringProbeLayerStaysCredentialAndTransportFree() throws {
        let monitoringRoot = SourceHarness.repoFile("Nodex/Services/Monitoring/")
        let files = try FileManager.default.contentsOfDirectory(
            at: monitoringRoot, includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "swift" }
        #expect(!files.isEmpty)

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            #expect(!source.contains("import SwiftUI"), "\(file.lastPathComponent) must not import SwiftUI")
            #expect(!source.contains("import NIOSSH"), "\(file.lastPathComponent) must not import NIOSSH")
            // App code reaches the Keychain through these helpers, not only through the raw calls.
            for keychain in ["SecItem", "KeychainHelper", "CredentialStore", "CredentialVault", "import Security"] {
                #expect(!source.contains(keychain), "\(file.lastPathComponent) must not touch the Keychain: \(keychain)")
            }
        }
    }

    @Test func backgroundCycleNeverEscalatesPrivileges() throws {
        let source = try sourceText("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        #expect(!source.lowercased().contains("sudo"))
        #expect(!source.contains("SecItem"))
        // The command comes from the tested plan, in the background and in the foreground check alike.
        // An account that cannot list the containers by itself has no container runtime here.
        let flat = source.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        #expect(flat.contains(
            "BackgroundHostFactsPolicy.plan( for: rules, containerRuntime: host.ownContainerRuntime), plan.privilege == .user"))
        let fetch = try ConnectionLifecycleRuntimeTests.declaration(
            "func fetchBackgroundHostFacts(", in: "Nodex/Models/Stores/Stores.swift")
        #expect(fetch.contains("BackgroundHostFactsPolicy.plan(for: rules, containerRuntime: host.ownContainerRuntime)"))
        #expect(fetch.contains("plan: plan"))
        #expect(!fetch.lowercased().contains("sudo"))
    }

    @Test func backgroundHostFactsCommandIsUserLevelReadOnly() throws {
        // The composite on-host facts command must never embed sudo and must
        // tolerate per-section failure (set +e) so one missing tool cannot
        // poison the whole fact fetch.
        let rules: [HealthRule] = [
            .threshold(id: UUID(), metric: .cpu, warning: 80, critical: 95, enabled: true),
            .threshold(id: UUID(), metric: .memory, warning: 85, critical: 95, enabled: true),
            .threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true),
            .serviceFailed(id: UUID(), serviceName: "nginx.service", severity: .critical, enabled: true),
            .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true),
            .httpCheck(id: UUID(), name: "health", url: "https://127.0.0.1/", severity: .critical, enabled: true),
            .gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true),
            .anyServiceFailed(id: UUID(), excluding: [], severity: .warning, enabled: true),
            .containerDown(id: UUID(), name: "web", severity: .critical, enabled: true),
        ]
        let plan = try #require(try BackgroundHostFactsPolicy.plan(for: rules))
        #expect(plan.privilege == .user)
        #expect(plan.isReadOnly)
        #expect(!plan.rawCommand.contains("sudo"))
        #expect(plan.rawCommand.hasPrefix("set +e"))
    }
}
