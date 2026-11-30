import SwiftUI
import UniformTypeIdentifiers

// MARK: - SSH Key Library View

struct SSHKeyLibraryView: View {
    @State private var keyStore = SSHKeyStore.shared
    @State private var isImporting = false
    @State private var importError: String?
    @State private var showNamePrompt = false
    @State private var pendingKeyData: Data?
    @State private var keyName: String = ""
    @State private var keyPassphrase: String = ""
    @State private var pendingKeyAppearsEncrypted = false
    @State private var deleteConfirmID: UUID?

    /// Importer read cap: far above any real private key (an RSA 16384 key is under 13 KB), small enough
    /// that a crafted file cannot exhaust memory (D64).
    nonisolated private static let maxKeyFileBytes = 64 * 1024

    var body: some View {
        ScreenScaffold(
            title: "SSH Key Library",
            subtitle: "Private keys saved securely for reuse across servers.",
            eyebrow: "Security"
        ) {
            if keyStore.keys.isEmpty {
                emptyState
            } else {
                keyListSection
            }
            importButton
            if let error = importError {
                OnboardingInlineNotice(text: error, kind: .error, isVerbatim: true)
            }
        }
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
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            localSectionHeader(title: "Saved Keys", subtitle: "Tap delete to remove a key from the secure store.", icon: "key.horizontal")
            Card {
                ForEach(Array(keyStore.keys.enumerated()), id: \.element.id) { idx, record in
                    if idx > 0 { CardDivider() }
                    HStack(spacing: AppSpacing.m) {
                        Image(systemName: keyTypeIcon(record.keyType))
                            .font(.system(size: DS.leadingIconSize, weight: .semibold))
                            .foregroundStyle(DS.accentPrimary)
                            .frame(width: DS.iconChipSize, height: DS.iconChipSize)
                            .background(DS.accentPrimary.opacity(0.14), in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))
                        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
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
                    .padding(.vertical, AppSpacing.m)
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
                                importError = "Failed to delete key: \(error.localizedDescription)"
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes the key from the library and cannot be undone. Servers that already use it keep their own copy.")
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        EmptyStateCard(
            icon: "key.slash",
            title: "No keys saved",
            subtitle: "Import private keys here and reuse them across multiple servers."
        )
    }

    private var importButton: some View {
        VStack(alignment: .leading, spacing: DS.cardSpacing) {
            localSectionHeader(title: "Import", subtitle: "Load a private key file into the secure key store.", icon: "square.and.arrow.down")
            Button {
                importError = nil
                isImporting = true
            } label: {
                Label("Import Private Key", systemImage: "key.badge.plus")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(DSSecondaryButtonStyle())
        }
    }

    private func localSectionHeader(title: String, subtitle: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs + 2) {
            HStack(spacing: AppSpacing.s) {
                Image(systemName: icon)
                    .font(DS.eyebrowFont)
                    .foregroundStyle(DS.accentPrimary)
                    .frame(width: 18)

                Text(title)
                    .font(DS.eyebrowFont)
                    .tracking(AppTracking.eyebrow)
                    .textCase(.uppercase)
                    .foregroundStyle(DS.textTertiary)
            }

            Text(subtitle)
                .font(DS.rowSubtitleFont)
                .foregroundStyle(DS.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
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
                        // A real private key is a few KB; refuse a huge file before reading it whole (D64).
                        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                        guard size <= Self.maxKeyFileBytes else { throw CocoaError(.fileReadTooLarge) }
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
        let passphrase = keyPassphrase.isEmpty ? nil : keyPassphrase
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
                        VStack(spacing: AppSpacing.l) {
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
                                .padding(.horizontal, AppSpacing.xxxl)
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
                                            HStack(spacing: AppSpacing.m) {
                                                Image(systemName: "key.fill")
                                                    .font(.system(size: DS.leadingIconSize, weight: .semibold))
                                                    .foregroundStyle(DS.accentPrimary)
                                                    .frame(width: DS.iconChipSize, height: DS.iconChipSize)
                                                    .background(DS.accentPrimary.opacity(0.14), in: RoundedRectangle(cornerRadius: AppCornerRadius.compactCard, style: .continuous))
                                                VStack(alignment: .leading, spacing: AppSpacing.xxs) {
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
                                                    .font(.system(size: DS.trailingIconSize, weight: .semibold))
                                                    .foregroundStyle(DS.textTertiary)
                                            }
                                            .padding(.horizontal, DS.rowHorizontalPadding)
                                            .padding(.vertical, AppSpacing.m)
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
