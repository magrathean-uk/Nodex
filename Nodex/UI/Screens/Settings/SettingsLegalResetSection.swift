import Darwin
import Foundation
import NodexCore
import SwiftUI
import UIKit

extension SettingsView {
    var aboutSection: some View {
        Card(title: "About") {
            LabeledContent("Version", value: AppBuild.versionLabel)
                .textSelection(.enabled)
            Link(destination: Self.privacyURL) {
                Label("Privacy Policy", systemImage: "hand.raised.fill")
            }
            Link(destination: Self.termsURL) {
                Label("Terms of Service", systemImage: "doc.text.fill")
            }
            ContactSupportLink()
        }
    }

    private static let privacyURL = URL(string: "https://magrathean.uk/solutions/nodex/privacy/")!
    private static let termsURL = URL(string: "https://magrathean.uk/solutions/nodex/terms/")!

    var resetSection: some View {
        Card {
            CardRow(
                title: "Reset App",
                leadingIcon: "trash.fill",
                leadingIconColor: DS.destructive,
                role: .destructive,
                action: { showResetConfirmation = true }
            )
        }
    }
}

/// The build and the device, as support asks for them.
enum AppBuild {
    static var versionLabel: String {
        SupportContactPolicy.versionLabel(
            version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
    }

    /// For example "iPhone17,1, iOS 26.1".
    @MainActor static var device: String {
        "\(hardwareModel), \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
    }

    private static var hardwareModel: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }
}

/// An email to support that names the version. The address is on screen too, for a device without a mail account.
struct ContactSupportLink: View {
    private static let plainURL = URL(string: "mailto:\(SupportContactPolicy.address)")!

    var body: some View {
        Link(destination: SupportContactPolicy.mailURL(versionLabel: AppBuild.versionLabel) ?? Self.plainURL) {
            Label {
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    Text("Contact Support")
                    Text(verbatim: SupportContactPolicy.address)
                        .font(DS.rowSubtitleFont)
                        .foregroundStyle(DS.textSecondary)
                }
            } icon: {
                Image(systemName: "envelope.fill")
            }
        }
    }
}
