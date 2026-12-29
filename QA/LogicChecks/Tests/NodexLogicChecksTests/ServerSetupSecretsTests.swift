import Foundation
import Testing

@testable import NodexLogicChecks

/// What a server setup leaves in the Keychain when a write, the row save or the app itself fails half way, and
/// what an address typed as "user@host:port" sets. Runs the real ServerSetupCoordinator and ServerPersistenceStore.
struct ServerSetupSecretsTests {
    static let scenarios = ServerDetailPersistenceTests.fileStoreProgram("""
        do {
            UserDefaults.standard.removeObject(forKey: "com.nodex.pendingTestSecretIDs")
            func newKeyServer() -> ServerDraft {
                var d = ServerDraft.prefilled()
                d.host = "a.example"; d.username = "root"
                d.authChoice = .sshKey; d.keyData = Data("ENC:pp".utf8); d.sshKeyPassphrase = "pp"
                d.sudoPassword = "sudo-pw"
                return d
            }
            @MainActor func submit(_ env: Env) -> ServerSetupResult? {
                try? env.coordinator.submit(draft: newKeyServer(), testedCapabilities: nil, testPassed: true)
            }

            // A connection test: the passphrase write fails after the key was written.
            do {
                let container = try open("test-half")
                let env = Env(context: container.mainContext)
                env.secrets.saveBudget = 1
                let refused = (try? env.coordinator.prepareAuthenticationTest(from: newKeyServer())) == nil
                print("setup:testHalf:refused=\\(refused),items=\\(env.secrets.items.count)")
            }

            // A test the app did not survive: the next launch removes the key and the passphrase, once.
            do {
                let container = try open("test-killed")
                let env = Env(context: container.mainContext)
                _ = try env.coordinator.prepareAuthenticationTest(from: newKeyServer())
                let during = env.secrets.items.count
                env.secrets.items["auth-other"] = Data("kept".utf8)
                env.coordinator.removeInterruptedTestCredentials()
                let noted = UserDefaults.standard.stringArray(forKey: "com.nodex.pendingTestSecretIDs") ?? []
                print("setup:testKilled:during=\\(during),after=\\(env.secrets.items.keys.sorted()),noted=\\(noted.count)")
            }

            // The clean-up itself is interrupted: a locked phone does not say whether the items are gone, so the next
            // launch does it again. Another launch after that finds nothing to do and touches no other item.
            do {
                let container = try open("cleanup-twice")
                let env = Env(context: container.mainContext)
                let test = try env.coordinator.prepareAuthenticationTest(from: newKeyServer())!
                let kept = ["auth-other": Data("kept".utf8), "passphrase-auth-other": Data("pp".utf8)]
                env.secrets.items.merge(kept) { _, new in new }
                func launch() -> String {
                    let secrets = env.secrets
                    ServerSetupCoordinator(credentials: env.vault, secretStatus: { secrets.status(id: $0) })
                        .removeInterruptedTestCredentials()
                    let noted = UserDefaults.standard.stringArray(forKey: "com.nodex.pendingTestSecretIDs") ?? []
                    return "\\(noted == [test.temporarySecretID])|\\(noted.count)|\\(env.secrets.items == kept)"
                }
                env.secrets.locked = [test.temporarySecretID]
                let locked = launch()
                env.secrets.locked = []
                print("setup:cleanup:locked=\\(locked),next=\\(launch()),again=\\(launch())")
            }

            // A finished test cleans up after itself.
            do {
                let container = try open("test-done")
                let env = Env(context: container.mainContext)
                let test = try env.coordinator.prepareAuthenticationTest(from: newKeyServer())
                env.coordinator.clearTemporaryCredentials(test)
                let noted = UserDefaults.standard.stringArray(forKey: "com.nodex.pendingTestSecretIDs") ?? []
                print("setup:testDone:items=\\(env.secrets.items.count),noted=\\(noted.count)")
            }

            // Saving: the sudo write fails after the key and its passphrase were written.
            do {
                let container = try open("save-half")
                let env = Env(context: container.mainContext)
                env.secrets.saveBudget = 2
                print("setup:saveHalf:refused=\\(submit(env) == nil),items=\\(env.secrets.items.count)")
            }

            // The row itself is refused: the server is not listed, and its credentials go.
            do {
                let writable = try open("row")
                let readOnly = try open("row", allowsSave: false)
                let env = Env(context: writable.mainContext)
                let seeded = try seed(env, sudo: true)
                env.store.setModelContext(readOnly.mainContext)
                let kept = env.secrets.items
                /// The items a new server must have, each with its exact secret.
                func items(of server: HostConfig) -> [String: Data] {
                    let auth = KeychainID.auth(for: server.id)
                    return [
                        auth: Data("ENC:pp".utf8), KeychainID.passphraseCompanion(for: auth): Data("pp".utf8),
                        KeychainID.sudo(for: server.id): Data("sudo-pw".utf8),
                    ]
                }
                let refused = submit(env)!.server
                let written = env.secrets.items == kept.merging(items(of: refused)) { _, new in new }
                let added = env.store.add(refused)
                env.coordinator.discardCredentials(of: refused)
                let durable = relaunch(writable, env).servers.map(\\.id)
                print("setup:row:added=\\(added),listed=\\(env.store.servers.map(\\.id) == [seeded]),durable=\\(durable == [seeded]),written=\\(written),sameVault=\\(env.secrets.items == kept)")
                env.store.setModelContext(writable.mainContext)
                let server = submit(env)!.server
                let retried = env.store.add(server)
                let ids = Set(relaunch(writable, env).servers.map(\\.id))
                print("setup:rowRetry:added=\\(retried),new=\\(server.id != refused.id),durable=\\(ids == [seeded, server.id]),vault=\\(env.secrets.items == kept.merging(items(of: server)) { _, new in new })")
            }

            // Addresses.
            func typed(_ host: String, port: Int = 22, user: String = "") -> String {
                var d = ServerDraft.prefilled()
                d.host = host; d.port = port; d.username = user
                d.normalizeConnectionFields()
                return "\\(d.username)|\\(d.endpointText)"
            }
            print("setup:typed:" + typed("ssh://admin@example.com:2222"))
            print("setup:typed:" + typed("example.com", port: 2200, user: "root"))
            print("setup:typed:" + typed("root@[2001:db8::1]:2201"))
            print("setup:typed:" + typed("2001:db8::"))

            // The settings screen is left while the host field still holds the whole address.
            do {
                let container = try open("settings")
                let env = Env(context: container.mainContext)
                let id = try seed(env)
                let screen = env.open(id)
                screen.form.workingServer.hostname = "admin@example.com:2222"
                env.leave(screen)
                let saved = env.store.server(for: id)!
                print("setup:settings:\\(saved.username)@\\(saved.hostname):\\(saved.port)")
            }
        }
""")

    static let expected = [
        "setup:testHalf:refused=true,items=0",
        "setup:testKilled:during=2,after=[\"auth-other\"],noted=0",
        "setup:testDone:items=0,noted=0",
        "setup:saveHalf:refused=true,items=0",
        "setup:cleanup:locked=true|1|true,next=false|0|true,again=false|0|true",
        "setup:row:added=false,listed=true,durable=true,written=true,sameVault=true",
        "setup:rowRetry:added=true,new=true,durable=true,vault=true",
        "setup:typed:admin|example.com:2222",
        "setup:typed:root|example.com:2200",
        "setup:typed:root|[2001:db8::1]:2201",
        "setup:typed:|[2001:db8::]:22",
        "setup:settings:admin@example.com:2222",
    ]

    @Test(.timeLimit(.minutes(5)))
    func failedSetupLeavesNoSecretAndTypedAddressesAreKeptWhole() throws {
        let lines = try ServerDetailPersistenceTests.run(scenarios: Self.scenarios)
        for line in Self.expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
