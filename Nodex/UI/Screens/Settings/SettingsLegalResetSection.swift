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
            NavigationLink {
                ThirdPartyNoticesView()
            } label: {
                Label("Third-Party Notices", systemImage: "doc.on.doc.fill")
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

/// The licences and notices of the third-party code. They are copied into the app, so they open without a network.
struct ThirdPartyNoticesView: View {
    private struct Row: Identifiable {
        let id: Int
        let block: NoticesDocument.Block
    }

    /// The summary, the full inventory with the upstream notices, and the Apache License 2.0.
    private static let files: [(name: String, type: String?)] = [
        ("NOTICE", nil), ("third-party-notices", "md"), ("LICENSE", "txt"),
    ]
    private static let onlineURL =
        URL(string: "https://github.com/magrathean-uk/Nodex/blob/main/docs/legal/third-party-notices.md")!

    @State private var rows: [Row] = []
    @State private var isIncomplete = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: AppSpacing.m) {
                if isIncomplete {
                    incompleteNotice
                }
                ForEach(rows) { row in
                    blockText(row.block)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(AppSpacing.screenPadding)
            .textSelection(.enabled)
        }
        .navigationTitle("Third-Party Notices")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { load() }
    }

    @ViewBuilder
    private func blockText(_ block: NoticesDocument.Block) -> some View {
        switch block {
        case .heading(let text):
            Text(verbatim: text)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
        case .text(let text):
            Text(verbatim: text)
                .font(.footnote)
                .foregroundStyle(DS.textSecondary)
        }
    }

    private var incompleteNotice: some View {
        VStack(alignment: .leading, spacing: AppSpacing.s) {
            Label("Some of the notices could not be opened.", systemImage: "exclamationmark.triangle")
                .foregroundStyle(DS.warning)
            Link("Read them online", destination: Self.onlineURL)
        }
    }

    private func load() {
        guard rows.isEmpty else { return }
        var blocks: [NoticesDocument.Block] = []
        for file in Self.files {
            guard let url = Bundle.main.url(forResource: file.name, withExtension: file.type),
                let text = try? String(contentsOf: url, encoding: .utf8)
            else {
                isIncomplete = true
                continue
            }
            blocks += NoticesDocument.blocks(from: text)
        }
        rows = blocks.enumerated().map { Row(id: $0.offset, block: $0.element) }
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
