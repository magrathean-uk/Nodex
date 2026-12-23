import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func importSSHConfigHosts(_ candidates: [SSHConfigHostCandidate]) -> SSHConfigImportSummary {
        let plan = SSHConfigImportPolicy.plan(
            candidates: candidates,
            fallbackUsername: hostConfig.username,
            saved: servers.map { (hostname: $0.hostname, port: $0.port, username: $0.username) },
            isDemoMode: isDemoMode
        )
        for addition in plan.additions {
            let candidate = addition.candidate
            addServer(
                HostConfig(
                    id: UUID(),
                    displayName: candidate.alias,
                    hostname: candidate.hostname,
                    port: candidate.port,
                    username: addition.username,
                    authMethod: candidate.identityFile.map(AuthMethod.keyFile) ?? .none,
                    sudoKeychainID: nil,
                    pollIntervalSeconds: max(2, hostConfig.pollIntervalSeconds),
                    alertLookbackMinutes: hostConfig.alertLookbackMinutes,
                    publicIPEnabled: true,
                    distro: hostConfig.distro
                )
            )
        }
        return plan.summary
    }
}
