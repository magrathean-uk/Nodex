import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    /// Adds the hosts beside the saved servers. The selected server and its connection stay as they are;
    /// only when no server is selected does the first new one become the selected server.
    func importSSHConfigHosts(_ candidates: [SSHConfigHostCandidate]) -> SSHConfigImportSummary {
        let plan = SSHConfigImportPolicy.plan(
            candidates: candidates,
            saved: servers.map { (hostname: $0.hostname, port: $0.port, username: $0.username) },
            isDemoMode: isDemoMode
        )
        // A key file named in the text is on the computer it came from, so every host starts without
        // credentials. Its distribution is read when it connects first.
        let added = plan.additions.map { addition in
            HostConfig(
                id: UUID(),
                displayName: addition.candidate.alias,
                hostname: addition.candidate.hostname,
                port: addition.candidate.port,
                username: addition.username,
                authMethod: .none,
                pollIntervalSeconds: max(2, hostConfig.pollIntervalSeconds),
                alertLookbackMinutes: hostConfig.alertLookbackMinutes,
                publicIPEnabled: true
            )
        }
        guard let first = added.first else { return plan.summary }
        for server in added {
            serverStore.add(server)
        }
        servers = serverStore.servers
        if selectedServerID == nil {
            selectServer(first.id)
        }
        updateSystemSurfaceCatalog()
        return plan.summary
    }
}
