import Foundation
import Testing

/// The queued route and the order of the Shortcut lists, run from the app's own code.
struct ShortcutRouteRuntimeTests {
    private static let intents = "Nodex/App/NodexAppIntents.swift"

    /// Another thread queues a route just after the first one was read. It must be there afterwards, for the tab
    /// shell and for an App Lock prompt that was cancelled.
    @Test(.timeLimit(.minutes(5)))
    func takingOneRouteNeverRemovesANewerOne() throws {
        let types = try ["struct NodexIntentRoute: Codable, Equatable {", "@MainActor\nenum NodexIntentRouteStore {"]
            .map { try ConnectionLifecycleRuntimeTests.declaration($0, in: Self.intents) }
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: types.joined(separator: "\n\n") + SourceHarness.waitUntil + #"""

                enum AppViewModel { static let userDefaultsIntentRouteKey = "route" }
                /// Calls `onRead` between reading the slot and whatever the reader does next, and `onWrite` before a
                /// write returns, as UserDefaults reports its changes.
                @MainActor final class SlowDefaults {
                    private var slot: Data?
                    var onRead: (() -> Void)?
                    var onWrite: (() -> Void)?
                    func data(forKey key: String) -> Data? {
                        let data = slot
                        let hook = onRead
                        onRead = nil
                        hook?()
                        return data
                    }
                    func set(_ data: Data, forKey key: String) { slot = data; report() }
                    func removeObject(forKey key: String) { slot = nil; report() }
                    private func report() {
                        let hook = onWrite
                        onWrite = nil
                        hook?()
                    }
                }
                @MainActor enum NodexSystemSurfaceStorage { static let defaults = SlowDefaults() }

                func route(_ tab: String, alert: String? = nil) -> NodexIntentRoute {
                    NodexIntentRoute(
                        tabIdentifier: tab, shouldConnect: false, shouldRefresh: false, settingsToolAutoRun: false,
                        includeDockerInSupportBundle: false, alertFindingID: alert)
                }
                var written = 0
                /// Queues `newer` from another thread while the next reader is between reading and removing.
                @MainActor func interrupt(with newer: NodexIntentRoute) {
                    NodexSystemSurfaceStorage.defaults.onRead = {
                        let started = DispatchSemaphore(value: 0)
                        Task.detached {
                            started.signal()
                            await NodexIntentRouteStore.queue(newer)
                            await MainActor.run { written += 1 }
                        }
                        started.wait()
                        // Long enough for a write that nothing holds back.
                        Thread.sleep(forTimeInterval: 0.2)
                    }
                }
                @MainActor func next() -> String { NodexIntentRouteStore.consume()?.tabIdentifier ?? "none" }

                NodexIntentRouteStore.queue(route("shortcut"))
                for writer in ["notification", "widget", "shortcut"] {
                    let before = written
                    interrupt(with: route(writer))
                    let taken = next()
                    await waitUntil("the newer route is queued") { written > before }
                    print("taken=\(taken) then=\(NodexIntentRouteStore.hasPending)")
                }
                print("last=\(next()) empty=\(!NodexIntentRouteStore.hasPending)")

                // A cancelled prompt drops an action, keeps an opened alert and keeps whatever came in meanwhile.
                for (label, queued) in [("action", route("old")), ("alert", route("old", alert: "finding"))] {
                    NodexIntentRouteStore.queue(queued)
                    NodexIntentRouteStore.dropAction()
                    print("drop \(label)=\(next())")
                    NodexIntentRouteStore.queue(queued)
                    let before = written
                    interrupt(with: route("newer"))
                    NodexIntentRouteStore.dropAction()
                    await waitUntil("the newer route is queued") { written > before }
                    print("drop \(label) interrupted=\(next())")
                }

                // The tab shell takes the route from inside the report of the write, on the same thread.
                var inside = "none"
                NodexSystemSurfaceStorage.defaults.onWrite = { inside = next() }
                NodexIntentRouteStore.queue(route("reported"))
                print("inside=\(inside) left=\(next())")
                """#,
            limit: 30)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        #expect(lines == [
            "taken=shortcut then=true", "taken=notification then=true", "taken=widget then=true",
            "last=shortcut empty=true",
            "drop action=none", "drop action interrupted=newer", "drop alert=old", "drop alert interrupted=newer",
            "inside=reported left=none",
        ])
        // Every writer goes through the main actor; a write from elsewhere would announce itself on another thread.
        let intentWrites = SourceScan.stripCommentsAndStrings(try SourceHarness.text(Self.intents))
        #expect(!intentWrites.contains("Lock"))
        #expect(intentWrites.components(separatedBy: "await NodexIntentRouteStore.queue(").count - 1 == 12)
        #expect(try SourceHarness.text("Nodex/App/NotificationService.swift").contains("await NodexIntentRouteStore.queue("))
    }

    /// Whatever order the entries are stored in, the lists come out the same, and an entry keeps its identifier.
    @Test(.timeLimit(.minutes(5)))
    func theListsDoNotDependOnTheStoredOrder() throws {
        func declaration(_ start: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: Self.intents)
        }
        let types = try [
            "struct NodexShortcutServiceCatalogEntry", "struct NodexShortcutContainerCatalogEntry",
            "enum NodexShortcutCatalogOrder {",
        ].map(declaration)
        let sorts = try ["func serviceCatalogSort(", "func containerCatalogSort("].map(declaration)
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: (types + sorts).joined(separator: "\n\n") + #"""

                func permutations<T>(_ items: [T]) -> [[T]] {
                    guard items.count > 1 else { return [items] }
                    return items.indices.flatMap { index -> [[T]] in
                        var rest = items
                        let item = rest.remove(at: index)
                        return permutations(rest).map { [item] + $0 }
                    }
                }
                // Two spellings of one name, a third server, an accent, and one unit twice.
                let names: [(server: String, unit: String)] = [
                    ("web", "nginx"), ("Web", "cron"), ("web", "Cron"), ("WEB", "nginx"), ("wéb", "atd"), ("Alpha", "ssh"),
                ]
                let ids = names.indices.map { UUID(uuidString: "00000000-0000-0000-0000-00000000000\($0)")! }
                let services = zip(names, ids).map { name, id in
                    NodexShortcutServiceCatalogEntry(
                        id: NodexShortcutServiceCatalogEntry.makeID(serverID: id, unitName: name.unit), serverID: id,
                        serverDisplayName: name.server, unitName: name.unit, unitDescription: "")
                }
                let containers = zip(names, ids).map { name, id in
                    NodexShortcutContainerCatalogEntry(
                        id: NodexShortcutContainerCatalogEntry.makeID(serverID: id, containerID: "c1"), serverID: id,
                        serverDisplayName: name.server, containerID: "c1", containerName: name.unit, image: "")
                }
                let serviceLists = Set(permutations(services).map { $0.sorted(by: serviceCatalogSort).map(\.id) })
                let containerLists = Set(permutations(containers).map { $0.sorted(by: containerCatalogSort).map(\.savedIdentifier) })
                print("services=\(serviceLists.count) containers=\(containerLists.count)")
                print(services.sorted(by: serviceCatalogSort).map { "\($0.serverDisplayName)/\($0.unitName)" }.joined(separator: " "))
                print(serviceLists.first == services.sorted(by: serviceCatalogSort).map { "\($0.serverID.uuidString)::\($0.unitName)" })
                print(containerLists.first == containers.sorted(by: containerCatalogSort).map { "\($0.serverID.uuidString)::name::\($0.containerName)" })
                """#)
        #expect(output.split(whereSeparator: \.isNewline).map(String.init) == [
            "services=1 containers=1",
            "Alpha/ssh Web/cron web/Cron web/nginx WEB/nginx wéb/atd",
            "true", "true",
        ])
    }
}
