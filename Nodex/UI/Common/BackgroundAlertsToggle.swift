import Foundation
import NodexCore
import SwiftUI
import UIKit

/// The switch for one server's background alerts, with the state behind it. Used wherever a server is set up or
/// watched, so the wording and the permission handling are the same everywhere.
struct BackgroundAlertsToggle: View {
    @Environment(AppViewModel.self) private var viewModel
    let serverID: UUID?
    var title = "Notify Me About This Server"
    /// Called with the stored state after the user moved the switch.
    var onChange: @MainActor (Bool) -> Void = { _ in }

    @State private var isEnabled = false
    /// The server `isEnabled` and `note` belong to.
    @State private var shownServerID: UUID?
    @State private var note: Note = .none
    /// The newest choice made here for each server. iOS can answer an older one later.
    @State private var newestChoice: [UUID?: UUID] = [:]
    /// Set while iOS allows no background check, whatever the switch says.
    @State private var refreshProblem: String?
    /// Set while iOS shows no notification from Nodex; read again on each return to the app.
    @State private var notificationProblem: String?

    private enum Note: Equatable {
        case none
        case notScheduled
        case authorizationDenied
        case unsupportedServer
    }

    var body: some View {
        CardRow(
            title: title,
            subtitle: subtitle,
            leadingIcon: "bell.badge",
            leadingIconColor: isEnabled ? DS.success : DS.textSecondary,
            accessory: {
                Toggle(title, isOn: binding)
                    .labelsHidden()
            }
        )
        .task(id: serverID) {
            reload()
            notificationProblem = await AppViewModel.backgroundNotificationProblem()
        }
        .onReceive(
            NotificationCenter.default.publisher(for: UIApplication.backgroundRefreshStatusDidChangeNotification)
        ) { _ in
            refreshProblem = AppViewModel.backgroundRefreshProblem
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            Task { notificationProblem = await AppViewModel.backgroundNotificationProblem() }
        }
    }

    private func reload() {
        shownServerID = serverID
        isEnabled = viewModel.isBackgroundAlertsEnabled(for: serverID)
        note = .none
        refreshProblem = AppViewModel.backgroundRefreshProblem
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { isEnabled },
            set: { newValue in
                // Write the intended state synchronously so the switch tracks
                // the gesture immediately, then reconcile from the source of
                // truth after the async attempt. The optimistic write + truth
                // re-read guarantees a value change even on a repeat denial,
                // so the switch never sticks ON for a server that isn't armed.
                isEnabled = newValue
                note = .none
                refreshProblem = AppViewModel.backgroundRefreshProblem
                let changedID = serverID
                let choice = UUID()
                newestChoice[changedID] = choice
                Task {
                    let result = await viewModel.setBackgroundAlerts(enabled: newValue, for: changedID)
                    let stored = viewModel.isBackgroundAlertsEnabled(for: changedID)
                    // After a server switch the switch and note belong to the new server (reload).
                    // After a newer choice made here, only the result of that one is shown.
                    guard shownServerID == changedID, newestChoice[changedID] == choice else { return }
                    isEnabled = stored
                    switch result {
                    case .applied, .superseded: note = .none
                    case .notScheduled: note = .notScheduled
                    case .authorizationDenied: note = .authorizationDenied
                    case .unsupportedServer: note = .unsupportedServer
                    }
                    onChange(stored)
                    notificationProblem = await AppViewModel.backgroundNotificationProblem()
                }
            }
        )
    }

    private var subtitle: String {
        switch note {
        case .authorizationDenied:
            return "Notifications are off. Allow them for Nodex in iOS Settings."
        case .unsupportedServer:
            return "Background alerts aren't available for the demo server."
        case .none, .notScheduled:
            break
        }
        let serverName = viewModel.servers.first { $0.id == serverID }?.displayName ?? "the server"
        guard isEnabled else {
            return "Notify when \(serverName) stops answering or one of its health rules fails, even with Nodex closed."
        }
        if let notificationProblem { return notificationProblem }
        if let refreshProblem { return refreshProblem }
        if note == .notScheduled {
            return "iOS did not schedule a check when alerts were turned on. Nodex asks again each time you leave the app."
        }
        if let checked = viewModel.backgroundCheckNote(for: serverID, rules: HealthRuleStorage.load(for: serverID)) {
            return "For \(serverName). \(checked)"
        }
        return "For \(serverName). Waiting for iOS to grant the first background check."
    }
}
