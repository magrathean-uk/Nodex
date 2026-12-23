import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func createSupportBundle(includeDocker: Bool) async throws -> URL {
        let host = hostConfig
        let demo = isDemoMode
        guard demo || connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Connect before creating a support bundle."]
            )
        }

        let remoteArchiveData: Data?
        if demo {
            remoteArchiveData = nil
        } else {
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
        let attachments = SupportBundleAttachmentPolicy.attachments(
            diagnosticsReport: diagnostics,
            actionTranscripts: Array(ActionTranscriptScope.entries(actionTranscripts, serverID: host.id, limit: maxActionTranscriptEntries).reversed())
        )
        let fileName = "nodex-support-\(safeFilenameComponent(host.displayName))-\(host.id.uuidString.prefix(8)).nodexbundle"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName, isDirectory: true)
        try assembleSupportBundle(
            destinationURL: url,
            remoteArchiveData: remoteArchiveData,
            attachments: attachments
        )
        return url
    }

    func localDiagnosticsReport() async -> String {
        await localDiagnosticsReport(forServer: hostConfig.id) ?? ""
    }

    /// Returns `nil` when the selected server is no longer `serverID` once the metrics arrive, so a report can
    /// never mix one server's label with another server's contents.
    func localDiagnosticsReport(forServer serverID: UUID) async -> String? {
        let metrics = await sshClient.commandMetricsSnapshot()
        guard hostConfig.id == serverID else { return nil }
        let sshDiagnostics = SSHDiagnosticLog.shared.dump(for: hostConfig)
        let averageDuration =
            metrics.isEmpty ? 0 : metrics.map(\.duration).reduce(0, +) / Double(metrics.count)
        let fallbackCount = metrics.filter(\.fallbackUsed).count
        let timeoutCount = metrics.filter(\.timedOut).count
        let recentMetrics = metrics.suffix(20).map {
            "\($0.timestamp.formatted(date: .abbreviated, time: .standard)) \($0.label) \(String(format: "%.2fs", $0.duration)) \($0.outputBytes)b fallback=\($0.fallbackUsed)"
        }.joined(separator: "\n")
        let recentActions = ActionTranscriptScope.entries(actionTranscripts, serverID: serverID, limit: 20).reversed().map(ActionTranscriptFormatter.renderLine).joined(separator: "\n")

        let report = """
        Nodex Diagnostics
        Generated: \(Date().formatted(date: .abbreviated, time: .standard))
        Server: \(hostConfig.displayName) (\(hostConfig.hostname):\(hostConfig.port))
        Auth: \(hostConfig.authMethod.diagnosticDescription)
        Connection: \(connectionState)
        Last updated: \(lastUpdated?.formatted(date: .abbreviated, time: .standard) ?? "Never")
        Capabilities: \(String(describing: capabilities ?? hostConfig.capabilities))
        Alerts: \(alerts.count)
        Services: \(services.count)
        Docker: containers=\(dockerContainers.count) stats=\(dockerStats.count)
        Command metrics: count=\(metrics.count) avg=\(String(format: "%.2fs", averageDuration)) fallbacks=\(fallbackCount) timeouts=\(timeoutCount)

        Recent command metrics:
        \(recentMetrics.isEmpty ? "None" : recentMetrics)

        Recent action transcripts:
        \(recentActions.isEmpty ? "None" : recentActions)

        SSH diagnostics:
        \(sshDiagnostics.isEmpty ? "None" : sshDiagnostics)
        """
        return RedactionPolicy.redact(report)
    }

    func commandMetrics() async -> [CommandMetricSample] {
        await sshClient.commandMetricsSnapshot()
    }

    private func safeFilenameComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let cleaned = value
            .replacingOccurrences(of: " ", with: "-")
            .components(separatedBy: allowed.inverted)
            .joined()
        return cleaned.isEmpty ? "server" : cleaned
    }

    func appendSSHLog(_ entry: SSHLogEntry) {
        sshLogs.append(entry)
        if sshLogs.count > maxSSHLogEntries { sshLogs.removeFirst() }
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
        window: ActivityWindow? = nil,
        limit: Int = 12
    ) -> [ActionTranscriptEntry] {
        ActionTranscriptScope.entries(actionTranscripts, serverID: serverID, target: target, window: window, limit: limit)
    }

    private func assembleSupportBundle(
        destinationURL: URL,
        remoteArchiveData: Data?,
        attachments: [SupportBundleAttachment]
    ) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destinationURL.path) {
            try fileManager.removeItem(at: destinationURL)
        }
        try fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)

        if let remoteArchiveData {
            let remoteURL = destinationURL.appendingPathComponent("remote-support.tgz")
            try remoteArchiveData.write(to: remoteURL, options: .atomic)
        } else {
            let demoURL = destinationURL.appendingPathComponent("nodex-demo.txt")
            try Data("Nodex demo support bundle\n".utf8).write(to: demoURL, options: .atomic)
        }

        for attachment in attachments {
            let url = destinationURL.appendingPathComponent(attachment.relativePath)
            try Data(attachment.contents.utf8).write(to: url, options: .atomic)
        }
    }
}
