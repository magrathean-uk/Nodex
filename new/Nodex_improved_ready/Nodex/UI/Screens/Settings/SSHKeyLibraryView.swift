import SwiftUI
import UniformTypeIdentifiers

// MARK: - SSH Key Library View

struct SSHKeyLibraryView: View {
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var keyStore = SSHKeyStore.shared
    @State private var isImporting = false
    @State private var importError: String?
    @State private var showNamePrompt = false
    @State private var pendingKeyData: Data?
    @State private var keyName: String = ""
    @State private var keyPassphrase: String = ""
    @State private var pendingKeyAppearsEncrypted = false
    @State private var deleteConfirmID: UUID?

    var body: some View {
        ZStack {
            AppBackground()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.sectionSpacing) {
                    if keyStore.keys.isEmpty {
                        emptyState
                    } else {
                        keyListSection
                    }
                    importButton
                    if let error = importError {
                        Text(error)
                            .font(DS.rowSubtitleFont)
                            .foregroundStyle(DS.destructive)
                            .padding(.horizontal, DS.screenPadding)
                    }
                }
                .padding(.horizontal, DS.screenPadding)
                .padding(.top, DS.screenPadding)
                .padding(.bottom, DS.bottomContentInset + DS.screenPadding)
                .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
            }
        }
        .navigationTitle("SSH Key Library")
#if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
#endif
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.data, .text, .item],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .alert("Import SSH Key", isPresented: $showNamePrompt) {
            TextField("e.g. MacBook Ed25519", text: $keyName)
            SecureField("Passphrase (if needed)", text: $keyPassphrase)
            Button("Save") { saveImportedKey() }
            Button("Cancel", role: .cancel) {
                pendingKeyData = nil
                keyPassphrase = ""
                pendingKeyAppearsEncrypted = false
            }
        } message: {
            Text(
                pendingKeyAppearsEncrypted
                    ? "This key appears to be encrypted. Give it a name and enter its passphrase to save it securely."
                    : "Give this key a name to identify it in the library. Add a passphrase only if the key is encrypted."
            )
        }
    }

    // MARK: - Key List

    private var keyListSection: some View {
        Card {
            ForEach(Array(keyStore.keys.enumerated()), id: \.element.id) { idx, record in
                if idx > 0 { CardDivider() }
                HStack(spacing: 12) {
                    Image(systemName: keyTypeIcon(record.keyType))
                        .font(.system(size: DS.leadingIconSize, weight: .semibold))
                        .foregroundStyle(DS.accentPrimary)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(record.name)
                            .font(DS.rowTitleFont)
                            .foregroundStyle(DS.textPrimary)
                        Text(record.fingerprint)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(DS.textTertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        deleteConfirmID = record.id
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 14))
                            .foregroundStyle(DS.destructive)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, DS.rowHorizontalPadding)
                .padding(.vertical, 12)
                .confirmationDialog(
                    "Delete \"\(record.name)\"?",
                    isPresented: Binding(
                        get: { deleteConfirmID == record.id },
                        set: { if !$0 { deleteConfirmID = nil } }
                    ),
                    titleVisibility: .visible
                ) {
                    Button("Delete Key", role: .destructive) {
                        keyStore.delete(record)
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This cannot be undone. Servers using this key will lose access.")
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "key.slash")
                .font(.system(size: 40))
                .foregroundStyle(DS.textTertiary)
            Text("No keys saved")
                .font(DS.sectionFont)
                .foregroundStyle(DS.textPrimary)
            Text("Import private keys here and reuse them across multiple servers.")
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var importButton: some View {
        Button {
            importError = nil
            isImporting = true
        } label: {
            Label("Import Private Key", systemImage: "key.badge.plus")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(DSSecondaryButtonStyle())
    }

    private func keyTypeIcon(_ type: String) -> String {
        switch type {
        case "ed25519": return "key.radiowaves.forward"
        case "ecdsa":   return "key.horizontal"
        default:        return "key.fill"
        }
    }

    // MARK: - Import Handling

    private func handleImport(_ result: Result<[URL], Error>) {
        importError = nil
        switch result {
        case .failure(let err):
            importError = err.localizedDescription
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                do {
                    let data = try await Task.detached {
                        let granted = url.startAccessingSecurityScopedResource()
                        defer { if granted { url.stopAccessingSecurityScopedResource() } }
                        return try Data(contentsOf: url)
                    }.value
                    await MainActor.run {
                        pendingKeyData = data
                        keyName = url.deletingPathExtension().lastPathComponent
                        keyPassphrase = ""
                        pendingKeyAppearsEncrypted = (try? OpenSSHPrivateKeyParser.isEncrypted(data)) ?? false
                        showNamePrompt = true
                    }
                } catch {
                    await MainActor.run {
                        importError = "Invalid key: \(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func saveImportedKey() {
        guard let data = pendingKeyData else { return }
        let finalName = keyName.trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty ? "Imported Key" : keyName.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPassphrase = keyPassphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        let passphrase = normalizedPassphrase.isEmpty ? nil : normalizedPassphrase
        do {
            try validatePrivateKeyData(data, passphrase: passphrase)
            try keyStore.importKey(name: finalName, data: data, passphrase: passphrase)
            pendingKeyData = nil
            keyName = ""
            keyPassphrase = ""
            pendingKeyAppearsEncrypted = false
            importError = nil
        } catch {
            importError = "Failed to save key: \(error.localizedDescription)"
        }
    }
}

// MARK: - Key Library Picker Sheet

struct KeyLibraryPickerSheet: View {
    let onSelect: (SSHKeyRecord) -> Void
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var keyStore = SSHKeyStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                AppBackground()
                Group {
                    if keyStore.keys.isEmpty {
                        VStack(spacing: 16) {
                            Image(systemName: "key.slash")
                                .font(.system(size: 40))
                                .foregroundStyle(DS.textTertiary)
                            Text("No saved keys")
                                .font(DS.sectionFont)
                                .foregroundStyle(DS.textPrimary)
                            Text("Go to SSH Key Library in Settings to import keys.")
                                .font(DS.rowSubtitleFont)
                                .foregroundStyle(DS.textSecondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 32)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: DS.sectionSpacing) {
                                Card {
                                    ForEach(Array(keyStore.keys.enumerated()), id: \.element.id) { idx, record in
                                        if idx > 0 { CardDivider() }
                                        Button {
                                            onSelect(record)
                                        } label: {
                                            HStack(spacing: 12) {
                                                Image(systemName: "key.fill")
                                                    .font(.system(size: DS.leadingIconSize, weight: .semibold))
                                                    .foregroundStyle(DS.accentPrimary)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(record.name)
                                                        .font(DS.rowTitleFont)
                                                        .foregroundStyle(DS.textPrimary)
                                                    Text(record.fingerprint)
                                                        .font(.system(size: 11, design: .monospaced))
                                                        .foregroundStyle(DS.textTertiary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                }
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 12, weight: .semibold))
                                                    .foregroundStyle(DS.textTertiary)
                                            }
                                            .padding(.horizontal, DS.rowHorizontalPadding)
                                            .padding(.vertical, 12)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.horizontal, DS.screenPadding)
                            }
                            .padding(.top, DS.screenPadding)
                            .contentColumn(maxWidth: sizeClass == .regular ? DS.contentMaxWidth : .infinity)
                        }
                    }
                }
            }
            .navigationTitle("Choose a Key")
#if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
#endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
