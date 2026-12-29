import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #179: a real group named like the bucket for servers without a group keeps its own section in Settings
/// and the switcher. The checks call the real ServerPersistenceStore.
struct ServerSwitcherSectionsTests {
    static let program = """
    import NodexCore
    import SwiftData

    final class MemorySecureStore: SecureStoreAdapter, @unchecked Sendable {
        private var items: [String: Data] = [:]
        func save(id: String, data: Data) throws { items[id] = data }
        func read(id: String) -> Data? { items[id] }
        func presence(id: String) -> SecureItemPresence { items[id] == nil ? .absent : .present }
        func delete(id: String) { items.removeValue(forKey: id) }
        func deleteAll() { items.removeAll() }
    }

    Task { @MainActor in
        do {
            let schema = Schema([ServerConfigRecord.self])
            let container = try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
            ])
            @MainActor func makeStore(_ groups: [(name: String, group: String?)]) -> ServerPersistenceStore {
                let store = ServerPersistenceStore(credentialVault: CredentialStore(secureStore: MemorySecureStore()))
                store.setModelContext(container.mainContext)
                for (name, group) in groups {
                    let id = UUID()
                    store.add(HostConfig(
                        id: id, displayName: name, groupName: group, hostname: name + ".example", port: 22,
                        username: "root", authMethod: .password(keychainID: KeychainID.auth(for: id)),
                        pollIntervalSeconds: 5, alertLookbackMinutes: 60
                    ))
                }
                return store
            }
            func show(_ label: String, _ sections: [ServerGroupSection]) {
                let text = sections.map { section in
                    let names = section.servers.map(\\.displayName).joined(separator: ",")
                    return "\\(section.title)[\\(section.id == FleetGroupID.none ? "none" : "named")]=\\(names)"
                }
                print("\\(label):\\(text.joined(separator: ";"))")
            }

            show("onlyMissing", makeStore([("a", nil), ("b", "  ")]).serverSectionsForSwitcher)
            show("onlyUngrouped", makeStore([("a", "Ungrouped")]).serverSectionsForSwitcher)
            show("ungrouped", makeStore([("a", nil), ("b", "Ungrouped")]).serverSectionsForSwitcher)
            show("noGroup", makeStore([("a", nil), ("b", "No group")]).serverSectionsForSwitcher)

            let store = makeStore([
                ("a", nil), ("b", "Ungrouped"), ("c", "No group"), ("d", "Web"), ("e", " "), ("f", "Ungrouped"),
            ])
            let before = store.servers
            let sections = store.serverSectionsForSwitcher
            show("both", sections)
            print("ids:unique=\\(Set(sections.map(\\.id)).count == sections.count),stable=\\(store.serverSectionsForSwitcher == sections)")

            // The switcher lists favourites on their own: a group that is left empty goes, the others keep their ID.
            for server in before where ["a", "d", "f"].contains(server.displayName) { store.toggleFavorite(server.id) }
            show("favourites", store.serverSectionsForSwitcher)
            let rest = store.serverSectionsForSwitcher.compactMap { section in
                section.filtered { !store.isFavorite($0.id) }
            }
            show("switcher", rest)
            print("kept:ids=\\(rest.map(\\.id) == sections.map(\\.id).filter { $0 != .named("Web") }),servers=\\(store.servers == before)")
            exit(0)
        } catch {
            print(error)
            exit(1)
        }
    }
    dispatchMain()
    """

    static let expected = [
        "onlyMissing:No group[none]=a,b",
        "onlyUngrouped:Ungrouped[named]=a",
        "ungrouped:Ungrouped[named]=b;No group[none]=a",
        "noGroup:Group “No group”[named]=b;No group[none]=a",
        "both:Group “No group”[named]=c;Ungrouped[named]=b,f;Web[named]=d;No group[none]=a,e",
        "ids:unique=true,stable=true",
        "favourites:Group “No group”[named]=c;Ungrouped[named]=f,b;Web[named]=d;No group[none]=a,e",
        "switcher:Group “No group”[named]=c;Ungrouped[named]=b;No group[none]=e",
        "kept:ids=true,servers=true",
    ]

    @Test(.timeLimit(.minutes(5)))
    func realGroupsStayApartFromTheMissingOne() throws {
        let output = try SourceHarness.run(
            sourceFiles: ServerPersistenceOrderTests.sourceFiles, program: Self.program, linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        for line in Self.expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
