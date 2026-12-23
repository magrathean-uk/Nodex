import Foundation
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
        DeviceOwnerCheck.request(reason: "Turn on App Lock") { failure in
            isAuthenticating = false
            guard let failure else {
                enabled = true
                return
            }
            turnOnError = failure.isPasscodeMissing
                ? "App Lock stays off because this device has no passcode. Set a passcode in the Settings app, then turn App Lock on."
                : "App Lock stays off. \(failure.message)"
        }
    }
}
