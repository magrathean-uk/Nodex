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
///   `AppViewModel+BackgroundAlerts.swift`. Background checks are read-only
///   user-level probes by design.
/// - The Keychain tier itself is guarded separately (and globally) by
///   `KeychainAccessibilityChecksTests`; background alerting must never need
///   an exception there.
struct BackgroundAlertingChecksTests {
    private static let taskIdentifier = "com.magrathean.nodexApp.healthcheck"

    private func sourceText(_ relativePath: String) throws -> String {
        try SourceHarness.text(relativePath)
    }

    @Test func infoPlistPermitsTheHealthCheckTaskIdentifier() throws {
        let plist = try sourceText("Nodex/App/Info.plist")
        #expect(plist.contains("BGTaskSchedulerPermittedIdentifiers"))
        #expect(plist.contains("<string>\(Self.taskIdentifier)</string>"))
        #expect(plist.contains("UIBackgroundModes"))
        #expect(plist.contains("<string>fetch</string>"))
    }

    @Test func schedulerAndSceneRegistrationUseTheSameIdentifier() throws {
        let extensionSource = try sourceText("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        #expect(extensionSource.contains("backgroundHealthCheckTaskID = \"\(Self.taskIdentifier)\""))

        let appSource = try sourceText("Nodex/App/NodexApp.swift")
        #expect(appSource.contains(".backgroundTask(.appRefresh(AppViewModel.backgroundHealthCheckTaskID))"))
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
            #expect(!source.contains("SecItem"), "\(file.lastPathComponent) must not touch the Keychain")
        }
    }

    @Test func backgroundCycleNeverEscalatesPrivileges() throws {
        let source = try sourceText("Nodex/App/AppViewModel+BackgroundAlerts.swift")
        #expect(!source.lowercased().contains("sudo"))
        #expect(!source.contains("SecItem"))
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
        let command = try #require(try BackgroundHostFactsPolicy.command(for: rules))
        #expect(!command.contains("sudo"))
        #expect(command.hasPrefix("set +e"))
    }
}
