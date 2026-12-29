import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func createSupportBundle(includeDocker: Bool, includeJournal: Bool) async throws -> URL {
        let host = hostConfig
        let demo = isDemoMode
        // Numbered at the start, so a bundle that is ready late never replaces a newer one, whichever screen asked.
        supportBundleRequests += 1
        let request = supportBundleRequests
        guard demo || connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Connect before creating a support bundle."]
            )
        }

        let remoteArchiveData: Data?
        var journal: String?
        if demo {
            remoteArchiveData = nil
        } else {
            if includeJournal {
                journal = try await monitoringService.fetchSupportBundleJournal(host: host)
            }
            let base64 = try await monitoringService.fetchSupportBundleBase64(
                host: host,
                includeDocker: includeDocker
            )
            guard let decoded = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
                throw NSError(
                    domain: "Nodex",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Remote bundle output could not be decoded."]
                )
            }
            remoteArchiveData = decoded
        }

        guard let diagnostics = await localDiagnosticsReport(forServer: host.id) else {
            throw NSError(
                domain: "Nodex",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The selected server changed while the bundle was prepared. Create it again."]
            )
        }
        let actions = Array(ActionTranscriptScope.entries(actionTranscripts, serverID: host.id, limit: maxActionTranscriptEntries).reversed())
        // Redacting hundreds of journal lines takes long enough to be felt on the main actor.
        let attachments = await Task.detached(priority: .userInitiated) { [journal] in
            SupportBundleAttachmentPolicy.attachments(
                diagnosticsReport: diagnostics,
                actionTranscripts: actions,
                journal: journal
            )
        }.value
        var files = Dictionary(uniqueKeysWithValues: attachments.map { ($0.relativePath, Data($0.contents.utf8)) })
        if let remoteArchiveData {
            files["remote-support.tgz"] = remoteArchiveData
        } else {
            files["nodex-demo.txt"] = Data("Nodex demo support bundle\n".utf8)
        }
        let fileName = "nodex-support-\(safeFilenameComponent(host.displayName))-\(host.id.uuidString.prefix(8)).nodexbundle"
        return try ExportFolder.temporary.writeFolder(files, named: fileName, serverID: host.id, request: request)
    }

    func localDiagnosticsReport() async -> String {
        await localDiagnosticsReport(forServer: hostConfig.id) ?? ""
    }

    /// Returns `nil` when the selected server is no longer `serverID` once the metrics arrive, so a report can
    /// never mix one server's label with another server's contents.
    func localDiagnosticsReport(forServer serverID: UUID) async -> String? {
        let metrics = CommandMetricScope.samples(await sshClient.commandMetricsSnapshot(), serverID: serverID)
        guard hostConfig.id == serverID else { return nil }
        let sshDiagnostics = SSHDiagnosticLog.shared.dump(for: hostConfig)
        let summary = CommandMetricsSummary(metrics)
        let metricsLine =
            metrics.isEmpty
            ? "none recorded for this server"
            : "count=\(summary.totalCommands) avg=\(String(format: "%.2fs", summary.averageDuration)) fallbacks=\(summary.fallbackCount) timeouts=\(summary.timeoutCount)"
        let recentMetrics = metrics.suffix(20).map {
            "\($0.timestamp.formatted(date: .abbreviated, time: .standard)) \($0.label) \(String(format: "%.2fs", $0.duration)) \($0.outputBytes)b fallback=\($0.fallbackUsed)"
        }.joined(separator: "\n")
        let recentActions = ActionTranscriptScope.entries(actionTranscripts, serverID: serverID, limit: 20).reversed().map(ActionTranscriptFormatter.renderLine).joined(separator: "\n")

        let report = """
        Nodex Diagnostics
        App: Nodex \(AppBuild.versionLabel)
        Device: \(AppBuild.device)
        Generated: \(Date().formatted(date: .abbreviated, time: .standard))
        Server: \(hostConfig.displayName) (\(hostConfig.hostname):\(hostConfig.port))
        Auth: \(hostConfig.authMethod.diagnosticDescription)
        Connection: \(connectionState)
        Last updated: \(lastUpdated?.formatted(date: .abbreviated, time: .standard) ?? "Never")
        Capabilities: \(String(describing: capabilities ?? hostConfig.capabilities))
        Alerts: \(alerts.count)
        Services: \(services.count)
        Docker: containers=\(dockerContainers.count) stats=\(dockerStats.count)
        Command metrics: \(metricsLine)

        Recent command metrics:
        \(recentMetrics.isEmpty ? "None" : recentMetrics)

        Recent action transcripts:
        \(recentActions.isEmpty ? "None" : recentActions)

        SSH diagnostics:
        \(sshDiagnostics.isEmpty ? "None" : sshDiagnostics)
        """
        return RedactionPolicy.redact(report)
    }

    private func safeFilenameComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = value
            .replacingOccurrences(of: " ", with: "-")
            .components(separatedBy: allowed.inverted)
            .joined()
        return cleaned.isEmpty ? "server" : cleaned
    }

    func appendActionTranscript(_ entry: ActionTranscriptEntry) {
        actionTranscripts.append(entry)
        if actionTranscripts.count > maxActionTranscriptEntries {
            actionTranscripts.removeFirst(actionTranscripts.count - maxActionTranscriptEntries)
        }
    }

    /// History for one server only. Entries recorded without a server identity are never returned.
    func recentActionTranscripts(
        for target: String? = nil,
        serverID: UUID,
        featurePrefix: String? = nil,
        window: ActivityWindow? = nil,
        limit: Int = 12
    ) -> [ActionTranscriptEntry] {
        ActionTranscriptScope.entries(
            actionTranscripts, serverID: serverID, target: target, featurePrefix: featurePrefix, window: window, limit: limit)
    }
}
