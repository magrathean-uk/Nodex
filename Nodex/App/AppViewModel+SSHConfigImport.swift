import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    /// Adds the hosts beside the saved servers. The selected server and its connection stay as they are;
    /// only when no server is selected does the first saved one become the selected server. The summary counts
    /// a host as added only when its row was saved.
    func importSSHConfigHosts(_ candidates: [SSHConfigHostCandidate]) -> SSHConfigImportSummary {
        // Without the saved rows, a host that is already saved would look new.
        if serversLoadFailed && !isDemoMode { retryServerLoad() }
        let plan = SSHConfigImportPolicy.plan(
            candidates: candidates,
            saved: servers.map { (hostname: $0.hostname, port: $0.port, username: $0.username) },
            isDemoMode: isDemoMode
        )
        guard !serversLoadFailed else { return plan.outcome(saved: []) }
        var saved: [(id: UUID, addition: SSHConfigImportPlan.Addition)] = []
        for addition in plan.additions {
            // A key file named in the text is on the computer it came from, so every host starts without
            // credentials. Its distribution is read when it connects first.
            let server = HostConfig(
                id: UUID(),
                displayName: addition.candidate.alias,
                hostname: addition.candidate.hostname,
                port: addition.candidate.port,
                username: addition.username,
                authMethod: .none,
                pollIntervalSeconds: max(2, hostConfig.pollIntervalSeconds),
                alertLookbackMinutes: hostConfig.alertLookbackMinutes
            )
            if serverStore.add(server) { saved.append((server.id, addition)) }
        }
        let outcome = plan.outcome(saved: saved.map(\.addition))
        guard let first = saved.first else { return outcome }
        servers = serverStore.servers
        if selectedServerID == nil {
            selectServer(first.id)
        }
        updateSystemSurfaceCatalog()
        return outcome
    }
}
