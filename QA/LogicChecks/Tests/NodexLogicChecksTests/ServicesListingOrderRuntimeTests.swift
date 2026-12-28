import Foundation
import Testing

/// The start-up listing of the services and an ordinary refresh ask on two channels, so either can answer last.
/// Runs the app's own seedServicesIfNeeded and refreshServices, cut from their files by name, against two readers
/// that wait until the scenario lets them answer.
struct ServicesListingOrderRuntimeTests {
    private static let prelude = #"""
        import NodexCore
        import Observation

        struct HostConfig: Sendable { var id = UUID() }
        struct SSHClient { var held = false; func isHeld(_ serverID: UUID) -> Bool { held } }
        enum ConnectionState { case disconnected, connecting, connected }
        struct ReadFailed: LocalizedError { let errorDescription: String? }

        /// Each read waits in its queue until the scenario answers it.
        @MainActor final class FakeMonitoring {
            typealias Waiting = CheckedContinuation<[String], any Error>
            var seeds: [Waiting] = []
            var refreshes: [Waiting] = []
            func fetchServicesDirect(host: HostConfig) async throws -> [String] {
                try await withCheckedThrowingContinuation { seeds.append($0) }
            }
            func fetchServices(host: HostConfig) async throws -> [String] {
                try await withCheckedThrowingContinuation { refreshes.append($0) }
            }
        }

        @MainActor final class AppViewModel {
            var sshClient = SSHClient()
            let monitoringService = FakeMonitoring()
            let hostConfig = HostConfig()
            var selectedServerID: UUID?
            var connectionState = ConnectionState.connected
            let isDemoMode = false
            var services: [String] = []
            var servicesError: String?
            var hasServiceListing = false
            var lastServicesUpdated: Date?
            var lastServicesListed: Date?
            var servicesSeedTask: Task<Void, Never>?
            var servicesSeedTaskToken = UUID()
            var servicesListingOrder = ListingOrder()
            var catalogue: [String] = []
            func updateServiceShortcutCatalog(for id: UUID, services: [String]) { catalogue = services }
            var recoveries = 0
            func recoverAfterServicesRead() { recoveries += 1 }
            /// As AppViewModel.disconnect does for the services; cancelAllTasks and resetLiveData need the whole app.
            func endConnection() {
                servicesSeedTask?.cancel()
                servicesSeedTask = nil
                services = []
                servicesListingOrder.forgetRequests()
                hasServiceListing = false
                servicesError = nil
                lastServicesListed = nil
                connectionState = .disconnected
            }
            func stopForHostKeyFailure(_ error: any Error, serverID: UUID) -> Bool { false }
            init() { selectedServerID = hostConfig.id }
        }

        """#

    private static let scenarios = #"""

        enum Answer { case rows([String]), failure(String) }
        extension CheckedContinuation where T == [String], E == any Error {
            func answer(_ answer: Answer) {
                switch answer {
                case .rows(let rows): resume(returning: rows)
                case .failure(let text): resume(throwing: ReadFailed(errorDescription: text))
                }
            }
        }

        /// A start-up listing and then a refresh are asked; `seedFirst` says which one answers first.
        @MainActor func race(
            _ label: String, seed: Answer, refresh: Answer, seedFirst: Bool = false,
            between: (AppViewModel) -> Void = { _ in }
        ) async {
            let model = AppViewModel()
            let start = Date()
            model.seedServicesIfNeeded(for: model.hostConfig)
            await waitUntil("the seed asks") { model.monitoringService.seeds.count == 1 }
            let seeding = model.servicesSeedTask
            let refreshing = Task { await model.refreshServices() }
            await waitUntil("the refresh asks") { model.monitoringService.refreshes.count == 1 }
            if seedFirst {
                model.monitoringService.seeds[0].answer(seed)
                await seeding?.value
            }
            model.monitoringService.refreshes[0].answer(refresh)
            let result = await refreshing.value
            between(model)
            let listedAt = model.lastServicesListed
            if !seedFirst {
                model.monitoringService.seeds[0].answer(seed)
                await seeding?.value
            }
            let sync = InitialSyncPolicy.optionalStep(
                succeededAt: model.lastServicesListed, failed: model.servicesError != nil, attemptStart: start)
            show(label, model, result, "time=\(model.lastServicesListed == listedAt ? "kept" : "moved") sync=\(sync)")
        }
        @MainActor func show(
            _ label: String, _ model: AppViewModel, _ result: FeaturePollCoordinator.PollResult, _ more: String
        ) {
            let outcome: String
            switch result {
            case .success: outcome = "success"
            case .failure(let text, _): outcome = "failure(\(text))"
            case .skipped: outcome = "skipped"
            }
            print("\(label) list=\(model.services) catalogue=\(model.catalogue) listed=\(model.hasServiceListing)"
                + " error=\(model.servicesError ?? "none") refresh=\(outcome) \(more)")
        }

        /// Two ordinary refreshes, as a poll and the alerts check make them; the second one answers first.
        @MainActor func twoRefreshes(_ label: String, first: Answer, second: Answer) async {
            let model = AppViewModel()
            let earlier = Task { await model.refreshServices() }
            await waitUntil("the first refresh asks") { model.monitoringService.refreshes.count == 1 }
            let later = Task { await model.refreshServices() }
            await waitUntil("the second refresh asks") { model.monitoringService.refreshes.count == 2 }
            model.monitoringService.refreshes[1].answer(second)
            _ = await later.value
            model.monitoringService.refreshes[0].answer(first)
            show(label, model, await earlier.value, "")
        }

        /// With rows on screen the start-up listing is not asked at all.
        @MainActor func seeded() async {
            let model = AppViewModel()
            model.services = ["seeded"]
            model.seedServicesIfNeeded(for: model.hostConfig)
            let isAsking = model.servicesSeedTask != nil
            try? await Task.sleep(nanoseconds: 50_000_000)
            print("seeded asking=\(isAsking) asked=\(model.monitoringService.seeds.count) list=\(model.services)")
        }

        /// The connection ends while both requests wait. With `returns` the user comes back to the same server first,
        /// and its new start-up listing is still on its way when the old answers arrive.
        @MainActor func teardown(_ label: String, _ answer: Answer, returns: Bool = false) async {
            let model = AppViewModel()
            model.seedServicesIfNeeded(for: model.hostConfig)
            await waitUntil("the seed asks") { model.monitoringService.seeds.count == 1 }
            let seeding = model.servicesSeedTask
            let refreshing = Task { await model.refreshServices() }
            await waitUntil("the refresh asks") { model.monitoringService.refreshes.count == 1 }
            model.endConnection()
            if returns {
                model.connectionState = .connected
                model.seedServicesIfNeeded(for: model.hostConfig)
                await waitUntil("the next seed asks") { model.monitoringService.seeds.count == 2 }
            }
            model.monitoringService.seeds[0].answer(answer)
            await seeding?.value
            model.monitoringService.refreshes[0].answer(answer)
            let recovered = await refreshing.value
            show(label, model, recovered, "recoveries=\(model.recoveries)")
            guard returns else { return }
            let next = model.servicesSeedTask
            model.monitoringService.seeds[1].answer(.rows(["new"]))
            await next?.value
            show("\(label)-answered", model, recovered, "")
        }

        Task { @MainActor in
            await seeded()
            await teardown("ended-rows", .rows(["old"]))
            await teardown("ended-failure", .failure("old"))
            await teardown("returned", .rows(["old"]), returns: true)
            await race("late-rows", seed: .rows(["old"]), refresh: .rows(["new"]))
            await race("late-failure", seed: .failure("seed"), refresh: .rows(["new"]))
            await race("in-order", seed: .rows(["old"]), refresh: .rows(["new"]), seedFirst: true)
            await race("cancelled", seed: .rows(["old"]), refresh: .rows(["new"])) { $0.servicesSeedTask?.cancel() }
            await race("late-after-empty", seed: .rows(["old"]), refresh: .rows([]))
            await race("late-after-failure", seed: .rows(["old"]), refresh: .failure("refresh"))
            await race("both-fail", seed: .failure("seed"), refresh: .failure("refresh"))
            await race("other-server", seed: .rows(["old"]), refresh: .rows(["new"])) { $0.selectedServerID = UUID() }
            await race("held", seed: .failure("seed"), refresh: .rows(["new"])) { $0.sshClient.held = true }
            await twoRefreshes("overtaken-rows", first: .rows(["old"]), second: .rows(["new"]))
            await twoRefreshes("overtaken-failure", first: .failure("first"), second: .rows(["new"]))
            await twoRefreshes("overtaken-by-failure", first: .failure("first"), second: .failure("second"))
            exit(0)
        }
        dispatchMain()
        """#

    /// Whichever answers last, the list, its time, the error, the shortcut catalogue and the first-connection step
    /// follow the request that was made last. A listing still replaces a failure.
    @Test(.timeLimit(.minutes(5)))
    func anEarlierRequestNeverReplacesALaterAnswer() throws {
        let members = try [
            ("func mayApplyResult(", "Nodex/App/AppViewModel+Connection.swift"),
            ("func seedServicesIfNeeded(", "Nodex/App/AppViewModel+Connection.swift"),
            ("func refreshServices()", "Nodex/App/AppViewModel+Services.swift"),
            ("private var newerServicesAnswer:", "Nodex/App/AppViewModel+Services.swift"),
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0.0, in: $0.1) }
        let program = Self.prelude + SourceHarness.waitUntil + "extension AppViewModel {\n"
            + members.joined(separator: "\n\n") + "\n}\n" + Self.scenarios
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/FeaturePollScheduler.swift"],
            program: program, linkNodexCore: true)
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let new = "list=[\"new\"] catalogue=[\"new\"] listed=true error=none refresh=success"
        for line in [
            "late-rows \(new) time=kept sync=done",
            "late-failure \(new) time=kept sync=done",
            "in-order \(new) time=kept sync=done",
            "cancelled \(new) time=kept sync=done",
            "late-after-empty list=[] catalogue=[] listed=true error=none refresh=success time=kept sync=done",
            // Rows are better than none, and the catalogue is written by refreshes only.
            "late-after-failure list=[\"old\"] catalogue=[] listed=true error=none refresh=failure(refresh) time=moved sync=done",
            "both-fail list=[] catalogue=[] listed=false error=refresh refresh=failure(refresh) time=kept sync=failed",
            "other-server \(new) time=kept sync=done",
            "held \(new) time=kept sync=done",
            "overtaken-rows \(new)",
            // The caller, such as the alerts check, goes on with the newer list instead of giving up.
            "overtaken-failure \(new)",
            "seeded asking=false asked=0 list=[\"seeded\"]",
            "ended-rows list=[] catalogue=[] listed=false error=none refresh=skipped recoveries=0",
            "ended-failure list=[] catalogue=[] listed=false error=none refresh=skipped recoveries=0",
            "returned list=[] catalogue=[] listed=false error=none refresh=skipped recoveries=0",
            "returned-answered list=[\"new\"] catalogue=[] listed=true error=none refresh=skipped",
            "overtaken-by-failure list=[] catalogue=[] listed=false error=second refresh=failure(second)",
        ] {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
        // The stand-in for the end of a connection does what the app does.
        let reset = try ConnectionLifecycleRuntimeTests.declaration(
            "func resetLiveData()", in: "Nodex/App/AppViewModel+Helpers.swift")
        #expect(reset.contains("services = []\n        servicesListingOrder.forgetRequests()"))
    }
}
