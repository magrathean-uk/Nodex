import Foundation
import Testing

/// Only the current choice of a key counts. Runs the app's own SSHKeyImporter, the key import of the setup and the
/// save of the server settings, cut from their files by name. Reads and checks of a key wait until the scenario
/// answers them, in the order it chooses.
struct KeyChoiceRuntimeTests {
    private static let prelude = #"""
        import NodexCore
        import Observation

        enum KeyProblem: String, LocalizedError {
            case encryptedKeyUnsupported, wrongPassphrase, invalidFormat
            var errorDescription: String? { rawValue }
        }
        /// Keys are named by their text: "encrypted" needs a passphrase, "broken" never opens.
        @MainActor enum Gate {
            static var waiting: [String: CheckedContinuation<Void, Never>] = [:]
            static func wait(_ step: String) async { await withCheckedContinuation { waiting[step] = $0 } }
            /// Lets one step go on and waits until what follows from it has run.
            static func open(_ step: String) async {
                await waitUntil("\(step) starts") { waiting[step] != nil }
                waiting.removeValue(forKey: step)!.resume()
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        struct SSHKeyCheck {
            var data = Data()
            var problem: KeyProblem?
            func isFor(_ data: Data, passphrase: String?) -> Bool { false }
            static func run(_ data: Data, passphrase: String?) async -> SSHKeyCheck {
                let key = String(decoding: data, as: UTF8.self)
                await Gate.wait("check \(key)")
                let problem: KeyProblem? = key == "broken" ? .invalidFormat
                    : key == "encrypted" && passphrase == nil ? .encryptedKeyUnsupported : nil
                return SSHKeyCheck(data: data, problem: problem)
            }
        }
        struct SSHKeyFile {
            static func read(_ url: URL) async throws -> Data {
                await Gate.wait("read \(url.lastPathComponent)")
                if url.lastPathComponent == "missing" { throw CocoaError(.fileReadNoSuchFile) }
                return Data(url.lastPathComponent.utf8)
            }
        }
        func file(_ name: String) -> URL { URL(fileURLWithPath: "/keys/\(name)") }
        func text(_ data: Data?) -> String { data.map { String(decoding: $0, as: UTF8.self) } ?? "nil" }

        """#

    private static func run(_ program: String, _ scenarios: String) throws -> [String] {
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: prelude + SourceHarness.waitUntil + program
                + "\nTask { @MainActor in\n" + scenarios + "\nexit(0)\n}\ndispatchMain()\n",
            linkNodexCore: true)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    private static func expect(_ lines: [String], _ expected: [String]) {
        for line in expected { #expect(lines.contains(line), "missing \(line) in \(lines)") }
    }

    /// The importer that the key library and the picker share.
    @Test(.timeLimit(.minutes(5)))
    func onlyTheCurrentPickerHandsOverAKey() throws {
        let importer = try ConnectionLifecycleRuntimeTests.declaration(
            "@MainActor\n@Observable\nfinal class SSHKeyImporter {", in: "Nodex/UI/Screens/Settings/SSHKeyImporter.swift")
        let stubs = #"""
            @MainActor final class UIPasteboard { static let general = UIPasteboard(); var string: String? }
            struct SSHKeyRecord { let id = UUID(); let name: String }
            enum SSHKeyMaterialParser { static func makeEd25519KeyFile() -> Data { Data("new".utf8) } }
            @MainActor final class SSHKeyStore {
                static let shared = SSHKeyStore()
                var saved: [String] = []
                func importKey(name: String, check: SSHKeyCheck) throws -> SSHKeyRecord {
                    if let problem = check.problem { throw problem }
                    saved.append(name)
                    return SSHKeyRecord(name: name)
                }
                func publicKeyLine(for record: SSHKeyRecord) async throws -> String { "" }
            }
            /// What the prompt asks for now, and what the status row says.
            @MainActor func show(_ label: String, _ importer: SSHKeyImporter) {
                print("\(label): prompt=\(importer.isNaming ? importer.name : "none") failure=\(importer.failure ?? "none")")
            }

            """#
        Self.expect(try Self.run(stubs + importer, #"""
            // Two files, and the check of the first one ends last.
            do {
                let importer = SSHKeyImporter()
                importer.importFile(.success([file("first")]))
                await Gate.open("read first")
                importer.importFile(.success([file("second")]))
                await Gate.open("read second")
                await Gate.open("check second")
                show("second", importer)
                await Gate.open("check first")
                show("first-late", importer)
            }
            // A file that cannot be read says so, but not after another choice.
            do {
                let importer = SSHKeyImporter()
                importer.importFile(.success([file("missing")]))
                await Gate.open("read missing")
                print("missing: reported=\(importer.failure != nil)")
                importer.importFile(.success([file("missing")]))
                importer.create()
                await Gate.open("read missing")
                show("missing-late", importer)
                print("missing-late: creating=\(importer.isCreating)")
            }
            // The picker closes while a pasted key is checked.
            do {
                let importer = SSHKeyImporter()
                UIPasteboard.general.string = "pasted"
                importer.paste()
                await waitUntil("the check starts") { Gate.waiting["check pasted"] != nil }
                importer.retire()
                await Gate.open("check pasted")
                show("closed", importer)
            }
            // The named key is saved, and handed over only if nothing else was chosen meanwhile.
            for (label, leaves) in [("save", false), ("save-late", true)] {
                let importer = SSHKeyImporter()
                importer.importFile(.success([file(label)]))
                await Gate.open("read \(label)")
                await Gate.open("check \(label)")
                show(label, importer)
                let save = Task { await importer.save()?.name }
                await waitUntil("saving") { importer.isWorking }
                if leaves { importer.retire() }
                await Gate.open("check \(label)")
                print("\(label): given=\(await save.value ?? "nil") library=\(SSHKeyStore.shared.saved) working=\(importer.isWorking)")
            }
            """#), [
                "second: prompt=second failure=none",
                "first-late: prompt=second failure=none",
                "missing: reported=true",
                "missing-late: prompt= failure=none",
                "missing-late: creating=true",
                "closed: prompt=none failure=none",
                "save: prompt=save failure=none",
                "save: given=save library=[\"save\"] working=false",
                "save-late: given=nil library=[\"save\", \"save-late\"] working=false",
            ])
    }

    /// The setup: a file belongs to the import from the start of its read.
    @Test(.timeLimit(.minutes(5)))
    func aSupersededImportChangesNothingInTheSetup() throws {
        let path = "Nodex/UI/Screens/Onboarding/OnboardingView.swift"
        let members = try [
            "private func normalizedSSHKeyPassphrase()", "private func importKey(from url: URL)",
            "private func startKeyImport(", "private func importKeyData(",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: path) }
        let flow = """
            struct ServerDraft { var keyData: Data?; var sshKeyPassphrase = "" }
            @MainActor final class Flow {
                var draft = ServerDraft()
                var keyImportID: UUID?
                var keyImportError: String?
                var keyNeedsPassphrase = false
                var testsCleared = 0
                func clearTest() { testsCleared += 1 }
                /// What the screen does: remove the key, choose another method or close.
                func leave() { keyImportID = nil }
                /// What the screen does when a key of the library is chosen.
                func choose(_ key: String) { keyImportID = nil; draft.keyData = Data(key.utf8) }
                func pick(_ name: String) { importKey(from: file(name)) }
                func show(_ label: String) {
                    print("\\(label): key=\\(text(draft.keyData)) error=\\(keyImportError ?? "none") asks=\\(keyNeedsPassphrase)"
                        + " cleared=\\(testsCleared) busy=\\(keyImportID != nil)")
                }
            \(members.joined(separator: "\n\n"))
            }

            """
        Self.expect(try Self.run(flow, #"""
            do {
                let flow = Flow()
                flow.pick("encrypted")
                flow.show("reading")
                await Gate.open("read encrypted")
                flow.show("checking")
                await Gate.open("check encrypted")
                flow.show("kept")
                flow.pick("broken")
                await Gate.open("read broken")
                await Gate.open("check broken")
                flow.show("broken")
            }
            // Chosen from the library, or left, while the file is read and while it is checked.
            for name in ["plain", "broken", "missing"] {
                for (step, leaves) in [("read", false), ("check", false), ("read", true), ("check", true)] {
                    if name == "missing", step == "check" { continue }
                    let flow = Flow()
                    flow.pick(name)
                    if step == "check" { await Gate.open("read \(name)") }
                    if leaves { flow.leave() } else { flow.choose("library") }
                    await Gate.open("\(step) \(name)")
                    flow.show("\(name)-\(step)-\(leaves ? "left" : "library")")
                }
            }
            // The first of two files answers last, while the second is still checked.
            do {
                let flow = Flow()
                flow.pick("first")
                flow.pick("second")
                await Gate.open("read second")
                await Gate.open("read first")
                flow.show("two-files")
                await Gate.open("check second")
                flow.show("two-files-done")
            }
            """#), [
                "reading: key=nil error=none asks=false cleared=0 busy=true",
                "checking: key=nil error=none asks=false cleared=0 busy=true",
                "kept: key=encrypted error=none asks=true cleared=1 busy=false",
                "broken: key=encrypted error=Invalid private key: broken: invalidFormat asks=true cleared=1 busy=false",
                "two-files: key=nil error=none asks=false cleared=0 busy=true",
                "two-files-done: key=second error=none asks=false cleared=1 busy=false",
            ] + ["plain-read", "plain-check", "broken-read", "broken-check", "missing-read"].flatMap {
                [
                    "\($0)-library: key=library error=none asks=false cleared=0 busy=false",
                    "\($0)-left: key=nil error=none asks=false cleared=0 busy=false",
                ]
            })

        // Every way out of an import ends it.
        let view = try SourceHarness.text(path)
        #expect(view.contains(".onDisappear {\n                keyImportID = nil"))
        #expect(view.contains("Button(\"Cancel\") {\n                    keyImportID = nil"))
        #expect(view.contains("onKeyChoice: { keyImportID = nil }"))
        let step = try SourceHarness.text("Nodex/UI/Screens/Onboarding/OnboardingConnectionAuthStep.swift")
        for start in [
            ".onChange(of: draft.authChoice) {", "Button(\"Remove\", role: .destructive) {",
            "KeyLibraryPickerSheet { data, passphrase in",
        ] {
            let body = try #require(step.range(of: start), "missing \(start)").upperBound
            #expect(step[body...].drop(while: \.isWhitespace).hasPrefix("onKeyChoice()"), "\(start)")
        }
        let picker = try ConnectionLifecycleRuntimeTests.declaration(
            "struct KeyLibraryPickerSheet: View {", in: "Nodex/UI/Screens/Settings/SSHKeyLibraryView.swift")
        #expect(picker.components(separatedBy: "importer.retire()").count - 1 == 3, "Cancel, a swipe and a choice")
    }

    /// The server settings: a save that failed is offered again, and a replacement key is still being checked.
    @Test(.timeLimit(.minutes(5)))
    func nothingIsSavedWhileAReplacementKeyIsChecked() throws {
        let path = "Nodex/UI/Screens/Settings/ServerDetailView.swift"
        let members = try ["private func save()", "private func persist() -> Bool {", "private func importKey(_ data: Data)"]
            .map { try ConnectionLifecycleRuntimeTests.declaration($0, in: path) }
        let commit = try ConnectionLifecycleRuntimeTests.declaration(
            "func commitServerCredentials(", in: "Nodex/Models/Stores/SettingsState.swift")
        let screen = """
            struct Server { var id = 1; var groupName: String?; var tags: [String] = [] }

            struct ServerDetailStoredAuth { init(server: Server, saved: Int) {}; init() {} }
            struct Attempt {
                var server = Server(); var secretChanged = true, sudoChanged = false, committedAuth = true
                var problems: [ServerCredentialProblem] = []
                var portText = "", hasSavedPassword = false, hasSavedSudoPassword = false, shouldClearSavedSudoPassword = false
            }
            enum ServerDetailLeavePolicy {
                static func settingsEdit(
                    for draft: Data?, savedServers: [Server], isDemoMode: Bool, demoServerID: Int,
                    keyOpens: (Data, String?) -> Bool, readKeyFile: (String) -> Data?
                ) -> Data? { draft }
            }
            func validatePrivateKeyData(_ data: Data, passphrase: String?) throws {}
            typealias ServerSettingsSaveResult = Attempt
            @MainActor final class Model {
                var refuses = true
                var commits = 0
                var outcome: (secretChanged: Bool, sudoChanged: Bool, signInIncomplete: Bool)?
                func commitServerCredentials(
                    _ server: Server, afterSaving: () -> (secretChanged: Bool, sudoChanged: Bool, signInIncomplete: Bool)
                ) -> Bool {
                    commits += 1
                    guard !refuses else { return false }
                    outcome = afterSaving()
                    return true
                }
            }
            @MainActor final class Settings {
                var servers: [Server] = [], isDemoMode = false, demoServerID = 0
                let viewModel = Model()
                \(commit)
            }
            @MainActor final class Setup {
                var saved: [String] = []
                var refusesFinalWrite = false
                func saveSettingsEdit(_ edit: Data) -> Attempt? { saved.append(text(edit)); return Attempt() }
                func finishSettingsSave(_ attempt: Attempt, rowSaved: Bool) -> Attempt? {
                    guard rowSaved else { return nil }
                    guard refusesFinalWrite else { return attempt }
                    var rejected = attempt
                    rejected.secretChanged = false
                    rejected.committedAuth = false
                    rejected.problems.append(.credentialWriteFailed)
                    return rejected
                }
                func savedCredentialState(for server: Server) -> Int { 0 }
            }
            @MainActor final class Screen {
                let settings = Settings(), setup = Setup()
                var draft: Data? { keyData }
                var keyData: Data? = Data("old".utf8), keyCheck: SSHKeyCheck?, isCheckingKey = false, keyPicked = true
                var deletesStoredCredential = false, showCredentialDeletion = false, showSaveProblem = false
                var saveStatus = ServerEditSaveStatus.idle
                var portText = "", groupText = "", tagsText = "", password = "", savedSudoPassword = "", sshKeyPassphrase = ""
                var hasSavedPassword = false, hasSavedSudoPassword = false, shouldClearSavedSudoPassword = false
                var passphraseEdited = false, keyImportError: String?
                var workingServer = Server(), openedServer = Server(), storedAuth = ServerDetailStoredAuth()
                func normalizedSSHKeyPassphrase() -> String? { nil }
                func reportKeyImportFailure(_ error: any Error) {}
                func tapSave() { save() }
                /// The confirmed deletion of a credential saves directly.
                func confirmDeletion() { persist() }
                /// What the file picker does.
                func pick(_ key: String) {
                    isCheckingKey = true
                    Task { defer { isCheckingKey = false }; await importKey(Data(key.utf8)) }
                }
                func show(_ label: String) { print("\\(label): commits=\\(settings.viewModel.commits) saved=\\(setup.saved) retry=\\(saveStatus.showsRetry)") }
            \(members.joined(separator: "\n\n"))
            }

            """
        Self.expect(try Self.run(screen, #"""
            let screen = Screen()
            screen.tapSave()
            screen.show("refused")
            screen.settings.viewModel.refuses = false
            screen.pick("replacement")
            await waitUntil("the check starts") { Gate.waiting["check replacement"] != nil }
            screen.tapSave()
            screen.confirmDeletion()
            screen.show("checking")
            await Gate.open("check replacement")
            screen.show("checked")
            screen.tapSave()
            screen.show("saved")
            screen.setup.refusesFinalWrite = true
            screen.tapSave()
            let final = screen.settings.viewModel.outcome!
            print("final-write: changed=\(final.secretChanged) incomplete=\(final.signInIncomplete) problem=\(screen.saveStatus.isProblem)")
            """#), [
                "refused: commits=1 saved=[\"old\"] retry=true",
                "checking: commits=1 saved=[\"old\"] retry=true",
                "checked: commits=1 saved=[\"old\"] retry=true",
                "saved: commits=2 saved=[\"old\", \"replacement\"] retry=false",
                "final-write: changed=false incomplete=true problem=true",
            ])
        let retry = try ConnectionLifecycleRuntimeTests.declaration("private var saveStatusCard: some View {", in: path)
        #expect(retry.contains(".disabled(isCheckingKey)"))
    }
}
