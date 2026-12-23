import Foundation
import LocalAuthentication
import NodexCore
import SwiftUI

struct AppLockSettingsToolView: View {
    @AppStorage("com.nodex.appLock.enabled") private var enabled = false
    @State private var isAuthenticating = false
    @State private var turnOnError: String?

    var body: some View {
        ScreenScaffold(
            title: "App Lock",
            subtitle: AppLockCopy.subtitle
        ) {
            Card {
                CardRow(
                    title: AppLockCopy.toggleTitle,
                    subtitle: AppLockCopy.detail(),
                    leadingIcon: "lock.shield",
                    leadingIconColor: enabled ? DS.success : DS.textSecondary,
                    accessory: {
                        Toggle("", isOn: Binding(get: { enabled }, set: { setAppLock($0) }))
                            .labelsHidden()
                            .accessibilityLabel(AppLockCopy.toggleTitle)
                            .disabled(isAuthenticating)
                    }
                )
                if let turnOnError {
                    Text(turnOnError)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.destructive)
                }
            }
        }
    }

    /// Stores true only after the device authenticated the user once. Without that, App Lock could cover the
    /// app, and this switch with it, on a device that cannot authenticate at all.
    private func setAppLock(_ newValue: Bool) {
        turnOnError = nil
        guard newValue else {
            enabled = false
            return
        }
        guard !isAuthenticating else { return }
        isAuthenticating = true
        // In a task, so a refusal is a later update that moves the switch back to off.
        Task {
            let context = LAContext()
            var error: NSError?
            guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
                isAuthenticating = false
                turnOnError = AppLockFailure.isPasscodeMissing(error)
                    ? "App Lock stays off because this device has no passcode. Set a passcode in the Settings app, then turn App Lock on."
                    : "App Lock stays off. \(error?.localizedDescription ?? "Device authentication unavailable.")"
                return
            }
            context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: "Turn on App Lock"
            ) { success, authError in
                Task { @MainActor in
                    isAuthenticating = false
                    if success {
                        enabled = true
                    } else {
                        turnOnError = "App Lock stays off. \(authError?.localizedDescription ?? "Authentication failed.")"
                    }
                }
            }
        }
    }
}
