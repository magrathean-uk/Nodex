import NodexCore
import SwiftUI

// MARK: - SSH Key Library View

struct SSHKeyLibraryView: View {
    @State private var keyStore = SSHKeyStore.shared
    @State private var importer = SSHKeyImporter()
    @State private var deleteConfirmID: UUID?

    var body: some View {
        ScreenScaffold(
            title: "SSH Key Library",
            subtitle: "Private keys saved securely for reuse across servers."
        ) {
            SSHKeyImportStatus(importer: importer)
            if keyStore.keys.isEmpty {
                SSHKeyLibraryEmptyState(loadFailed: keyStore.loadFailed)
            } else {
                keyListSection
            }
            Card(footer: "A new key stays on this device. Copy its public key to every server that it should open.") {
                SSHKeyImportButtons(importer: importer)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    importer.pickFile()
                } label: {
                    Label("Import Private Key", systemImage: "plus")
                }
                .disabled(importer.isWorking)
            }
        }
        .sshKeyImportPrompts(importer)
    }

    // MARK: - Key List

    private var keyListSection: some View {
        Card(title: "Saved Keys", footer: "Swipe left on a key to remove it from the secure store.") {
            ForEach(keyStore.keys) { record in
                keyRow(record)
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            deleteConfirmID = record.id
                        }
                    }
                    .contextMenu {
                        Button("Copy Public Key", systemImage: "doc.on.doc") {
                            importer.copyPublicKey(of: record)
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            deleteConfirmID = record.id
                        }
                    }
                    .confirmationDialog(
                        "Delete \"\(record.name)\"?",
                        isPresented: Binding(
                            get: { deleteConfirmID == record.id },
                            set: { if !$0 { deleteConfirmID = nil } }
                        ),
                        titleVisibility: .visible
                    ) {
                        Button("Delete Key", role: .destructive) {
                            do {
                                try keyStore.delete(record)
                            } catch {
                                importer.report(error, doing: "Failed to delete key")
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes the key from the library and cannot be undone. Servers that already use it keep their own copy.")
                    }
            }
        }
    }

    private func keyRow(_ record: SSHKeyRecord) -> some View {
        HStack(alignment: .top) {
            Label {
                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                    Text(record.name)
                        .foregroundStyle(DS.textPrimary)
                    ExpandableValueText(value: record.fingerprint, font: .caption.monospaced(), collapsedLines: 1)
                }
            } icon: {
                Image(systemName: keyTypeIcon(record.keyType))
                    .foregroundStyle(DS.accentPrimary)
            }
            Spacer(minLength: AppSpacing.s)
            CopyPublicKeyButton(record: record, importer: importer)
        }
    }

    private func keyTypeIcon(_ type: String) -> String {
        switch type {
        case "ed25519": return "key.radiowaves.forward"
        case "ecdsa":   return "key.horizontal"
        default:        return "key.fill"
        }
    }
}

private struct SSHKeyLibraryEmptyState: View {
    let loadFailed: Bool

    var body: some View {
        EmptyStateCard(
            icon: loadFailed ? "exclamationmark.triangle" : "key.slash",
            title: loadFailed ? "Keys could not be read" : "No keys saved",
            subtitle: loadFailed
                ? "The key library did not open. Your keys are not deleted. Close Nodex and open it again."
                : "Add a private key here and reuse it across multiple servers."
        )
    }
}

// MARK: - Key Library Picker Sheet

struct KeyLibraryPickerSheet: View {
    /// Gets the private key file and its passphrase, "" when it has none.
    let onSelect: (Data, String) -> Void
    @State private var keyStore = SSHKeyStore.shared
    @State private var importer = SSHKeyImporter()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                SSHKeyImportStatus(importer: importer)
                if keyStore.keys.isEmpty {
                    SSHKeyLibraryEmptyState(loadFailed: keyStore.loadFailed)
                } else {
                    Section {
                        ForEach(keyStore.keys) { record in
                            keyRow(record)
                        }
                    }
                }
                Section {
                    SSHKeyImportButtons(importer: importer)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Choose a Key")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        importer.retire()
                        dismiss()
                    }
                }
            }
            .sshKeyImportPrompts(importer) { choose($0) }
        }
        // The sheet can also be swiped away.
        .onDisappear { importer.retire() }
        .presentationDetents([.medium, .large])
    }

    private func keyRow(_ record: SSHKeyRecord) -> some View {
        HStack {
            Button {
                choose(record)
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                        Text(record.name)
                            .foregroundStyle(DS.textPrimary)
                        Text(record.fingerprint)
                            .font(.caption.monospaced())
                            .foregroundStyle(DS.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } icon: {
                    Image(systemName: "key.fill")
                        .foregroundStyle(DS.accentPrimary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            CopyPublicKeyButton(record: record, importer: importer)
        }
    }

    /// A key whose data does not come back stays unchosen, and the sheet says so.
    private func choose(_ record: SSHKeyRecord) {
        guard let data = keyStore.keyData(for: record) else {
            importer.report(SSHKeyStoreError.unreadable)
            return
        }
        importer.retire()
        onSelect(data, keyStore.passphrase(for: record) ?? "")
    }
}
