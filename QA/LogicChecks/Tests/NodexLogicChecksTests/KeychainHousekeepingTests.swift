import Foundation
import Testing

/// Launch work on saved secrets. Items of the first App Store versions stay readable on a locked phone until
/// they are moved, and items without an owner go only when every list that could name them was read.
struct KeychainHousekeepingTests {
    /// The app's own once-per-install rule, with a stand-in for the Keychain's answer.
    @Test
    func storedItemsAreTightenedOnceAndRetriedUntilTheKeychainAnswers() throws {
        let rule = try ConnectionLifecycleRuntimeTests.declaration(
            "static func tightenStoredItemsOnce(", in: "Nodex/Models/Models.swift")
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: """
            import Foundation
            import Security

            enum KeychainHelper {
                static let accessClassKey = "tightened"
                static func tightenStoredItems() -> OSStatus { errSecSuccess }
                \(rule)
            }

            func calls(_ answers: [OSStatus]) -> Int {
                let suite = "nodex-keychain-\\(UUID().uuidString)"
                let defaults = UserDefaults(suiteName: suite)!
                defer { defaults.removePersistentDomain(forName: suite) }
                var calls = 0
                for answer in answers {
                    KeychainHelper.tightenStoredItemsOnce(defaults: defaults, update: { calls += 1; return answer })
                }
                return calls
            }
            print(calls([errSecSuccess, errSecSuccess]))
            print(calls([errSecItemNotFound, errSecSuccess]))
            print(calls([errSecInteractionNotAllowed, errSecInteractionNotAllowed, errSecSuccess, errSecSuccess]))
            """
        )
        #expect(output.split(separator: "\n").map(String.init) == ["1", "1", "3"])
    }

    @Test
    func orphansAreDeletedOnlyAfterEveryListWasRead() throws {
        let source = try SourceHarness.text("Nodex/Models/Stores/KeychainHousekeeping.swift")
        let guards = try #require(source.range(of: "guard !serversLoadFailed, !keyStore.loadFailed, DataMigration.isComplete,"))
        let aside = try #require(source.range(of: "!DataContainer.hasStoreSetAside("))
        let listed = try #require(source.range(of: "let stored = KeychainHelper.storedIDs()"))
        let delete = try #require(source.range(of: "KeychainHelper.delete("))
        #expect(guards.lowerBound < aside.lowerBound && aside.lowerBound < listed.lowerBound)
        #expect(listed.lowerBound < delete.lowerBound)

        let app = try SourceHarness.text("Nodex/App/NodexApp.swift")
        let keysLoaded = try #require(app.range(of: "SSHKeyStore.shared.configure("))
        let run = try #require(app.range(of: "KeychainHousekeeping.run("))
        #expect(keysLoaded.lowerBound < run.lowerBound)
    }
}
