import Foundation
import NodexCore
import SwiftUI

struct AppLockSettingsToolView: View {
    @AppStorage("com.nodex.appLock.enabled") private var enabled = false
    @State private var isAuthenticating = false
    @State private var changeError: String?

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
                if let changeError {
                    Text(changeError)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.destructive)
                }
            }
        }
    }

    /// Stores the new value only after the device authenticated the user. Turned on without that, App Lock could
    /// cover the app, and this switch with it, on a device that cannot authenticate at all. Turned off without it,
    /// anyone who holds the open app for a moment could remove the lock for good.
    private func setAppLock(_ newValue: Bool) {
        guard !isAuthenticating, newValue != enabled else { return }
        changeError = nil
        isAuthenticating = true
        DeviceOwnerCheck.request(reason: newValue ? "Turn on App Lock" : "Turn off App Lock") { failure in
            isAuthenticating = false
            guard let failure else {
                enabled = newValue
                return
            }
            let state = newValue ? "off" : "on"
            changeError = failure.isPasscodeMissing
                ? "App Lock stays \(state) because this device has no passcode. Set a passcode in the Settings app, then turn App Lock \(newValue ? "on" : "off")."
                : "App Lock stays \(state). \(failure.message)"
        }
    }
}
