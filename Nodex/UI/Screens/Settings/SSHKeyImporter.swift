import NodexCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Adds a key to the library: from a file, from the clipboard, or as a new key. The library and its picker
/// share it, so a first key can be added before Settings can be reached.
@MainActor
@Observable
final class SSHKeyImporter {
    var isPickingFile = false
    var isNaming = false
    var name = ""
    var passphrase = ""
    private(set) var isWorking = false
    private(set) var failure: String?
    private(set) var notice: String?
    /// The key whose public half was copied last.
    private(set) var copiedKeyID: UUID?
    private(set) var isCreating = false
    private(set) var needsPassphrase = false
    /// The key file that waits for its name.
    private var pendingData: Data?
    /// The work whose result may still show or be handed over. A newer source, a chosen key and a closed picker
    /// each replace it, so a slow file or check never answers for a later choice.
    private var request = UUID()

    private static let serverStep = "Add it as one line to ~/.ssh/authorized_keys on your server."

    var hasStatus: Bool { isWorking || failure != nil || notice != nil }

    var promptTitle: String { isCreating ? "Create SSH Key" : "Import SSH Key" }

    var promptMessage: String {
        if isCreating {
            return "Creates an Ed25519 key that stays in the Keychain of this device. Give it a name to identify it in the library."
        }
        return needsPassphrase
            ? "This key is encrypted. Give it a name and enter its passphrase to save it securely."
            : "Give this key a name to identify it in the library."
    }

    // MARK: - Sources

    func pickFile() {
        begin()
        isPickingFile = true
    }

    func importFile(_ result: Result<[URL], any Error>) {
        let current = begin()
        switch result {
        case .failure(let error):
            report(error)
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                do {
                    let data = try await SSHKeyFile.read(url)
                    await offer(data, name: url.deletingPathExtension().lastPathComponent, for: current)
                } catch {
                    if current == request { report(error) }
                }
            }
        }
    }

    func paste() {
        let current = begin()
        guard let text = UIPasteboard.general.string, !text.isEmpty else {
            failure = "There is no text to paste."
            return
        }
        Task { await offer(Data(text.utf8), name: "", for: current) }
    }

    func create() {
        begin()
        discardPrompt()
        isCreating = true
        needsPassphrase = false
        isNaming = true
    }

    /// Asks for the name, and for the passphrase only if the key needs one. A file that is no usable key is
    /// refused here, before any question; without a passphrase nothing is derived, so this is quick.
    private func offer(_ data: Data, name suggestedName: String, for current: UUID) async {
        guard current == request else { return }
        let problem = await SSHKeyCheck.run(data, passphrase: nil).problem
        guard current == request else { return }
        if let problem, problem != .encryptedKeyUnsupported {
            report(problem)
            return
        }
        pendingData = data
        name = suggestedName
        passphrase = ""
        isCreating = false
        needsPassphrase = problem != nil
        isNaming = true
    }

    // MARK: - Saving

    /// Returns an imported key. Returns nil after a failure, and for a new key: its public half has to reach
    /// the server before the key is of any use. A picker that has moved on or closed meanwhile gets nothing either;
    /// the named key is in the library all the same.
    func save() async -> SSHKeyRecord? {
        let isNew = isCreating
        let current = request
        guard let data = isNew ? SSHKeyMaterialParser.makeEd25519KeyFile() : pendingData else { return nil }
        let chosenName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenPassphrase = passphrase.isEmpty ? nil : passphrase
        discardPrompt()

        isWorking = true
        defer { isWorking = false }
        let check = await SSHKeyCheck.run(data, passphrase: chosenPassphrase)
        do {
            let record = try SSHKeyStore.shared.importKey(
                name: chosenName.isEmpty ? (isNew ? "Nodex Key" : "Imported Key") : chosenName,
                check: check
            )
            guard current == request else { return nil }
            guard isNew else { return record }
            notice = "Key created. Copy its public key next. \(Self.serverStep)"
        } catch {
            if current == request { report(error, doing: "Failed to save key") }
        }
        return nil
    }

    /// Call when a key was chosen or the picker closes: nothing that still runs may answer after that.
    func retire() {
        request = UUID()
        discardPrompt()
    }

    @discardableResult
    private func begin() -> UUID {
        clearStatus()
        request = UUID()
        return request
    }

    /// Forgets the key and the passphrase that were waiting.
    func discardPrompt() {
        pendingData = nil
        name = ""
        passphrase = ""
    }

    // MARK: - Public key

    func copyPublicKey(of record: SSHKeyRecord) {
        clearStatus()
        let id = record.id
        Task {
            isWorking = true
            defer { isWorking = false }
            do {
                UIPasteboard.general.string = try await SSHKeyStore.shared.publicKeyLine(for: record)
                copiedKeyID = id
                notice = "Public key copied. \(Self.serverStep)"
            } catch {
                report(error)
            }
        }
    }

    // MARK: - Status

    func report(_ error: any Error, doing action: String? = nil) {
        notice = nil
        failure = (action.map { "\($0): " } ?? "") + error.localizedDescription
    }

    private func clearStatus() {
        failure = nil
        notice = nil
        copiedKeyID = nil
    }
}

/// Reads a key file that the user picked.
enum SSHKeyFile {
    static func read(_ url: URL) async throws -> Data {
        try await Task.detached {
            let granted = url.startAccessingSecurityScopedResource()
            defer { if granted { url.stopAccessingSecurityScopedResource() } }
            return try PrivateKeyFileReader.read(from: url)
        }.value
    }
}

// MARK: - Views

extension View {
    /// The file picker and the name prompt of `importer`. Attach it once, to the whole screen.
    func sshKeyImportPrompts(
        _ importer: SSHKeyImporter,
        onImported: @escaping (SSHKeyRecord) -> Void = { _ in }
    ) -> some View {
        modifier(SSHKeyImportPrompts(importer: importer, onImported: onImported))
    }
}

private struct SSHKeyImportPrompts: ViewModifier {
    @Bindable var importer: SSHKeyImporter
    let onImported: (SSHKeyRecord) -> Void

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $importer.isPickingFile,
                allowedContentTypes: [.data, .text, .item],
                allowsMultipleSelection: false
            ) { result in
                importer.importFile(result)
            }
            .alert(importer.promptTitle, isPresented: $importer.isNaming) {
                TextField("e.g. MacBook Ed25519", text: $importer.name)
                if importer.needsPassphrase {
                    SecureField("Passphrase", text: $importer.passphrase)
                }
                Button(importer.isCreating ? "Create" : "Save") { save() }
                Button("Cancel", role: .cancel) { importer.discardPrompt() }
            } message: {
                Text(importer.promptMessage)
            }
    }

    private func save() {
        Task {
            if let record = await importer.save() { onImported(record) }
        }
    }
}

/// The rows that add a key.
struct SSHKeyImportButtons: View {
    let importer: SSHKeyImporter

    var body: some View {
        Group {
            Button {
                importer.pickFile()
            } label: {
                Label("Import Private Key", systemImage: "square.and.arrow.down")
            }
            .accessibilityIdentifier("sshKeys.import")
            Button {
                importer.paste()
            } label: {
                Label("Paste Private Key", systemImage: "doc.on.clipboard")
            }
            .accessibilityIdentifier("sshKeys.paste")
            Button {
                importer.create()
            } label: {
                Label("Create New Key", systemImage: "key.badge.plus")
            }
            .accessibilityIdentifier("sshKeys.create")
        }
        .disabled(importer.isWorking)
    }
}

/// What the last action did. Empty while there is nothing to say.
struct SSHKeyImportStatus: View {
    let importer: SSHKeyImporter

    var body: some View {
        if importer.hasStatus {
            Card {
                if importer.isWorking {
                    Label {
                        Text("Checking key…")
                    } icon: {
                        ProgressView()
                    }
                }
                if let failure = importer.failure {
                    OnboardingInlineNotice(text: failure, kind: .error, isVerbatim: true)
                }
                if let notice = importer.notice {
                    OnboardingInlineNotice(text: notice, kind: .success, isVerbatim: true)
                }
            }
        }
    }
}

struct CopyPublicKeyButton: View {
    let record: SSHKeyRecord
    let importer: SSHKeyImporter

    var body: some View {
        Button {
            importer.copyPublicKey(of: record)
        } label: {
            Image(systemName: importer.copiedKeyID == record.id ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless)
        .disabled(importer.isWorking)
        .accessibilityLabel("Copy public key of \(record.name)")
    }
}
