import Foundation
import NodexCore
import SwiftUI

/// "Alert me" for one service or container: adds or removes the health rule and turns on the server's background
/// alerts when they are off. It changes only this device, nothing on the server.
struct AlertRuleToggle: View {
    @Environment(AppViewModel.self) private var viewModel
    let subject: HealthRuleSwitch
    let serverID: UUID
    /// A Podman container of root: a background check lists only the sign-in account's own.
    var runsAsRoot = false

    @State private var isOn = false
    @State private var problem: String?
    /// What `isOn` and `problem` belong to.
    @State private var shownKey: Key?
    /// The newest choice made here for each service or container. iOS can answer an older one later.
    @State private var newestChoice: [Key: UUID] = [:]

    private struct Key: Hashable {
        let subject: HealthRuleSwitch
        let serverID: UUID
    }

    private var key: Key { Key(subject: subject, serverID: serverID) }

    var body: some View {
        CardRow(
            title: title,
            subtitle: problem ?? explanation,
            leadingIcon: isOn ? "bell.fill" : "bell",
            leadingIconColor: isOn ? DS.success : DS.textSecondary,
            accessory: {
                Toggle(title, isOn: binding)
                    .labelsHidden()
                    .disabled(!isAvailable)
            }
        )
        .task(id: key) {
            shownKey = key
            problem = nil
            reload()
        }
    }

    private var title: String {
        switch subject {
        case .service: return "Alert Me If This Fails"
        case .container: return "Alert Me If This Stops"
        }
    }

    private var isDemo: Bool { serverID == AppViewModel.demoServerConfig.id }

    /// Background checks never use sudo, so such a server's containers cannot be listed then.
    private var needsSudoForContainers: Bool {
        guard case .container = subject else { return false }
        return runsAsRoot || viewModel.servers.first { $0.id == serverID }?.capabilities?.dockerNeedsSudo == true
    }

    private var isAvailable: Bool { !isDemo && !needsSudoForContainers }

    private var explanation: String {
        if isDemo { return "Background alerts aren't available for the demo server." }
        if needsSudoForContainers {
            return "Not available: this container is only listed with sudo, and background checks never use sudo."
        }
        let what: String
        switch subject {
        case .service: what = "A service that was stopped on purpose raises no alert."
        case .container: what = "Also when it fails its health check or is removed."
        }
        return viewModel.isBackgroundAlertsEnabled(for: serverID)
            ? what : "\(what) This turns on background alerts for the server."
    }

    /// On means that a notification would come: a rule alone does nothing while alerts are off.
    private func reload() {
        isOn = isAvailable && viewModel.isBackgroundAlertsEnabled(for: serverID)
            && subject.isOn(in: HealthRuleStorage.load(for: serverID))
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { isOn },
            set: { newValue in
                isOn = newValue
                problem = nil
                let choice = UUID()
                newestChoice[key] = choice
                Task { await apply(newValue, choice: choice) }
            }
        )
    }

    private func apply(_ on: Bool, choice: UUID) async {
        let result = await viewModel.setAlertRule(subject, on: on, for: serverID)
        // The switch may show another service, container or server by now, or a newer choice.
        guard shownKey == key, newestChoice[key] == choice else { return }
        switch result {
        case .applied, .superseded:
            break
        case .notScheduled:
            problem = "iOS did not schedule a check yet. Nodex asks again each time you leave the app."
        case .authorizationDenied:
            problem = "Notifications are off. Allow them for Nodex in iOS Settings."
        case .unsupportedServer:
            problem = "Background alerts aren't available for the demo server."
        }
        reload()
    }
}
