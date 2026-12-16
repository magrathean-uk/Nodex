import SwiftUI

extension SettingsView {
    var aboutSection: some View {
        Card(title: "About") {
            Link(destination: Self.privacyURL) {
                Label("Privacy Policy", systemImage: "hand.raised.fill")
            }
            Link(destination: Self.termsURL) {
                Label("Terms of Service", systemImage: "doc.text.fill")
            }
            Link(destination: Self.contactURL) {
                Label("Contact", systemImage: "envelope.fill")
            }
        }
    }

    private static let privacyURL = URL(string: "https://magrathean.uk/solutions/nodex/privacy/")!
    private static let termsURL = URL(string: "https://magrathean.uk/solutions/nodex/terms/")!
    private static let contactURL = URL(string: "mailto:contact+nodex@magrathean.uk")!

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
