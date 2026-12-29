import Foundation
import Testing

/// Issue #177: iOS can answer the notification permission after the user chose something else. The app's own store,
/// rule storage, alert functions of `AppViewModel` and the actions of the two switches run here, cut from their
/// source by name. The permission answer, the scheduler, the widget writer and SwiftUI's `State` are stand-ins.
struct LateAlertChoiceRuntimeTests {
    private static let alerts = "Nodex/App/AppViewModel+BackgroundAlerts.swift"
    private static let serverSwitch = "Nodex/UI/Common/BackgroundAlertsToggle.swift"
    private static let ruleSwitch = "Nodex/UI/Common/AlertRuleToggle.swift"

    private static func cut(_ starts: [String], from path: String) throws -> String {
        try starts.map { try ConnectionLifecycleRuntimeTests.declaration($0, in: path) }.joined(separator: "\n\n")
    }

    private func run(_ scenario: String) throws -> String {
        let model = try Self.cut(
            [
                "enum BackgroundAlertsToggleResult", "func isBackgroundAlertsEnabled(", "func setBackgroundAlerts(",
                "func setAlertRule(", "func forgetBackgroundAlerts(", "func syncWidgetExpectedCount(",
                "func scheduleBackgroundHealthCheck(",
            ], from: Self.alerts)
        let server = try Self.cut(
            ["private enum Note", "private func reload()", "private var binding"], from: Self.serverSwitch)
        let rule = try Self.cut(
            [
                "private struct Key", "private var key", "private func reload()", "private var binding",
                "private func apply(",
            ], from: Self.ruleSwitch)
        let program = #"""
            import NodexCore

            let suiteName = "nodex.harness.\#(UUID().uuidString)"
            BackgroundAlertStore.defaults = UserDefaults(suiteName: suiteName)!
            defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

            /// Hides the one of NodexCore, which writes to the settings that all harness programs share.
            enum HealthRuleStore {
                nonisolated(unsafe) static var saved: [UUID: [HealthRule]] = [:]
                nonisolated(unsafe) static var writes = 0
                static func load(for id: UUID) -> [HealthRule] { saved[id] ?? [] }
                static func save(_ rules: [HealthRule], for ids: [UUID]) {
                    writes += 1
                    ids.forEach { saved[$0] = rules }
                }
            }
            @MainActor final class NotificationService {
                static let shared = NotificationService()
                private(set) var questions: [CheckedContinuation<Bool, Never>?] = []
                func requestAuthorization() async -> Bool {
                    await withCheckedContinuation { questions.append($0) }
                }
                func answer(_ index: Int, _ allowed: Bool) {
                    questions[index]?.resume(returning: allowed)
                    questions[index] = nil
                }
                func clearDelivered(serverID: UUID, findingIDs: [String]) {}
            }
            actor HealthWidgetCacheWriter {
                static let shared = HealthWidgetCacheWriter()
                private(set) var expected: Int?
                func removeRows(serverIDs: Set<UUID>, at date: Date) {}
                func setExpectedServerCount(_ count: Int) { expected = count }
                func markPartial(checkedBy times: [UUID: Date]) {}
            }
            final class BGAppRefreshTaskRequest {
                var earliestBeginDate: Date?
                init(identifier: String) {}
            }
            @MainActor final class BGTaskScheduler {
                static let shared = BGTaskScheduler()
                private(set) var submitted = 0
                private(set) var cancelled = 0
                func submit(_ request: BGAppRefreshTaskRequest) throws { submitted += 1 }
                func cancel(taskRequestWithIdentifier id: String) { cancelled += 1 }
            }
            struct Log { func info(_ text: String) {} }
            let logger = Log()
            struct FleetCheck { mutating func forget(_ id: UUID) {} }
            struct Server { let id: UUID }

            @MainActor final class AppViewModel {
                nonisolated static let demoServerConfig = Server(id: UUID())
                nonisolated static let backgroundHealthCheckTaskID = "check"
                static let backgroundRefreshProblem: String? = nil
                static func backgroundNotificationProblem() async -> String? { nil }
                var servers: [Server] = []
                var isDemoMode = false
                var serversLoadFailed = false
                var fleetCheck = FleetCheck()

            \#(model)
            }

            @propertyWrapper struct State<Value> {
                private final class Box { var value: Value; init(_ value: Value) { self.value = value } }
                private let box: Box
                init(wrappedValue: Value) { box = Box(wrappedValue) }
                var wrappedValue: Value {
                    get { box.value }
                    nonmutating set { box.value = newValue }
                }
            }
            struct Binding<Value> {
                let get: @MainActor () -> Value
                let set: @MainActor (Value) -> Void
            }

            @MainActor struct ServerSwitch {
                let viewModel: AppViewModel
                var serverID: UUID?
                var onChange: @MainActor (Bool) -> Void = { _ in }
                @State private var isEnabled = false
                @State private var shownServerID: UUID?
                @State private var note: Note = .none
                @State private var newestChoice: [UUID?: UUID] = [:]
                @State private var refreshProblem: String?
                @State private var notificationProblem: String?

                init(_ viewModel: AppViewModel, _ serverID: UUID) {
                    self.viewModel = viewModel
                    self.serverID = serverID
                    reload()
                }
                func tap(_ on: Bool) { binding.set(on) }
                mutating func show(_ id: UUID) { serverID = id; reload() }
                var state: String { "\(isEnabled) \(note)" }

            \#(server)
            }

            @MainActor struct RuleSwitch {
                let viewModel: AppViewModel
                var subject: HealthRuleSwitch
                let serverID: UUID
                let isAvailable = true
                @State private var isOn = false
                @State private var problem: String?
                @State private var shownKey: Key?
                @State private var newestChoice: [Key: UUID] = [:]

                init(_ viewModel: AppViewModel, _ subject: HealthRuleSwitch, _ serverID: UUID) {
                    self.viewModel = viewModel
                    self.subject = subject
                    self.serverID = serverID
                    show(subject)
                }
                func tap(_ on: Bool) { binding.set(on) }
                /// What the view's task does when its key changes.
                mutating func show(_ other: HealthRuleSwitch) {
                    subject = other
                    shownKey = key
                    problem = nil
                    reload()
                }
                var state: String { "\(isOn) \(problem ?? "none")" }

            \#(rule)
            }
            \#(SourceHarness.waitUntil)
            @MainActor func asked(_ count: Int) async {
                await waitUntil("\(count) questions") { NotificationService.shared.questions.count == count }
            }
            /// For an answer that must change nothing, so that there is nothing to wait for.
            @MainActor func settle() async { try? await Task.sleep(nanoseconds: 100_000_000) }
            @MainActor func answer(_ index: Int, _ allowed: Bool) { NotificationService.shared.answer(index, allowed) }
            @MainActor func isOn(_ id: UUID) -> Bool { BackgroundAlertStore.isEnabled(serverID: id) }
            @MainActor func ruleSubjects(_ id: UUID) -> [String] { HealthRuleStorage.load(for: id).map(\.subject).sorted() }

            let a = UUID(), b = UUID()
            let model = AppViewModel()
            model.servers = [Server(id: a), Server(id: b)]
            let ssh = HealthRuleSwitch.service("ssh.service"), web = HealthRuleSwitch.container("web")
            \#(scenario)
            """#
        return try SourceHarness.run(
            sourceFiles: [
                "Nodex/App/BackgroundAlertStore.swift", "Nodex/App/NodexSystemSurfaceStore.swift",
                "Nodex/Models/Stores/HealthRuleStorage.swift",
            ], program: program, linkNodexCore: true)
    }

    @Test func aLateGrantDoesNotUndoALaterOffOrADeletion() throws {
        let output = try run("""
            async let first = model.setBackgroundAlerts(enabled: true, for: a)
            await asked(1)
            print("off", await model.setBackgroundAlerts(enabled: false, for: a))
            answer(0, true)
            print("late", await first, isOn(a), BGTaskScheduler.shared.submitted)
            print("count", await HealthWidgetCacheWriter.shared.expected ?? -1)

            async let refused = model.setBackgroundAlerts(enabled: true, for: a)
            await asked(2)
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            answer(1, false)
            print("late refusal", await refused, isOn(a))

            async let gone = model.setBackgroundAlerts(enabled: true, for: a)
            async let goneRule = model.setAlertRule(ssh, on: true, for: a)
            await asked(4)
            model.servers.removeAll { $0.id == a }
            model.forgetBackgroundAlerts(for: a)
            answer(2, true)
            answer(3, true)
            print("deleted", await gone, await goneRule, isOn(a), ruleSubjects(a))

            async let reset = model.setBackgroundAlerts(enabled: true, for: b)
            await asked(5)
            BackgroundAlertStore.withdrawAllChoices()
            answer(4, true)
            print("reset", await reset, isOn(b), BGTaskScheduler.shared.submitted)
            """)
        #expect(output.contains("off applied"), "\(output)")
        #expect(output.contains("late superseded false 0"), "\(output)")
        #expect(output.contains("count 0"), "\(output)")
        #expect(output.contains("late refusal superseded false"), "\(output)")
        #expect(output.contains("deleted superseded superseded false []"), "\(output)")
        #expect(output.contains("reset superseded false 0"), "\(output)")
    }

    @Test func requestsThatStandAreSaved() throws {
        let output = try run("""
            async let denied = model.setBackgroundAlerts(enabled: true, for: a)
            await asked(1)
            answer(0, false)
            print("denied", await denied, isOn(a), BGTaskScheduler.shared.submitted)

            // Off, then on.
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            async let on = model.setBackgroundAlerts(enabled: true, for: a)
            await asked(2)
            answer(1, true)
            print("on", await on, isOn(a), BGTaskScheduler.shared.submitted)
            print("one", await HealthWidgetCacheWriter.shared.expected ?? -1)

            // Two windows ask, and the answers come in the other order. A third window turned off before the last one.
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            async let old = model.setBackgroundAlerts(enabled: true, for: a)
            await asked(3)
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            async let left = model.setBackgroundAlerts(enabled: true, for: a)
            await asked(4)
            async let right = model.setBackgroundAlerts(enabled: true, for: a)
            await asked(5)
            answer(4, true)
            answer(3, true)
            answer(2, true)
            print("windows", await old, await left, await right, isOn(a))

            // Turning one server off says nothing about another.
            async let other = model.setBackgroundAlerts(enabled: true, for: b)
            await asked(6)
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            answer(5, true)
            print("servers", await other, isOn(a), isOn(b))
            print("left", await HealthWidgetCacheWriter.shared.expected ?? -1)

            let demo = AppViewModel.demoServerConfig.id
            print("demo", await model.setBackgroundAlerts(enabled: true, for: demo),
                await model.setAlertRule(ssh, on: true, for: demo), isOn(demo), ruleSubjects(demo))
            print("questions", NotificationService.shared.questions.count)
            """)
        #expect(output.contains("denied authorizationDenied false 0"), "\(output)")
        #expect(output.contains("on applied true 1"), "\(output)")
        #expect(output.contains("one 1"), "\(output)")
        #expect(output.contains("windows superseded applied applied true"), "\(output)")
        #expect(output.contains("servers applied false true"), "\(output)")
        #expect(output.contains("left 1"), "\(output)")
        #expect(output.contains("demo unsupportedServer unsupportedServer false []"), "\(output)")
        #expect(output.contains("questions 6"), "\(output)")
    }

    @Test func aLateGrantAddsNoRuleThatWasTurnedOff() throws {
        let output = try run("""
            // Only this rule wanted the server's alerts, so they stay off as well.
            async let first = model.setAlertRule(ssh, on: true, for: a)
            await asked(1)
            _ = await model.setAlertRule(ssh, on: false, for: a)
            answer(0, true)
            print("rule off", await first, isOn(a), ruleSubjects(a), HealthRuleStore.writes)

            // The other rule is a choice of its own, and the server's alerts are on when the late answer comes.
            async let service = model.setAlertRule(ssh, on: true, for: a)
            await asked(2)
            async let container = model.setAlertRule(web, on: true, for: a)
            await asked(3)
            _ = await model.setAlertRule(ssh, on: false, for: a)
            answer(2, true)
            let added = await container
            answer(1, true)
            print("other rule", await service, added, isOn(a), ruleSubjects(a), HealthRuleStore.writes)

            // Off for the server keeps the rules it has and adds none.
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            async let late = model.setAlertRule(ssh, on: true, for: a)
            await asked(4)
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            answer(3, true)
            print("server off", await late, isOn(a), ruleSubjects(a))

            // The rule was deleted on the Health Rules screen meanwhile.
            async let edited = model.setAlertRule(web, on: true, for: a)
            await asked(5)
            HealthRuleStorage.save([], for: a)
            answer(4, true)
            print("deleted rule", await edited, isOn(a), ruleSubjects(a))

            async let denied = model.setAlertRule(ssh, on: true, for: a)
            await asked(6)
            answer(5, false)
            print("denied", await denied, isOn(a), ruleSubjects(a))
            """)
        #expect(output.contains("rule off superseded false [] 0"), "\(output)")
        #expect(output.contains("other rule superseded applied true [\"container|web\"] 1"), "\(output)")
        #expect(output.contains("server off superseded false [\"container|web\"]"), "\(output)")
        #expect(output.contains("deleted rule superseded false []"), "\(output)")
        #expect(output.contains("denied authorizationDenied false []"), "\(output)")
    }

    @Test func theSwitchesShowTheirNewestChoice() throws {
        let output = try run("""
            var view = ServerSwitch(model, a)
            view.tap(true)
            await asked(1)
            view.tap(false)
            view.tap(true)
            await asked(2)
            answer(0, false)
            await settle()
            print("old refusal", view.state)
            answer(1, false)
            await waitUntil("the refusal shows") { view.state != "true none" }
            print("refusal", view.state)

            // Another window turned the alerts off: this one follows without blaming the permission.
            view.tap(true)
            await asked(3)
            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            answer(2, true)
            await waitUntil("the switch goes back") { view.state != "true none" }
            print("other window", view.state)

            // The result of the server shown before belongs to nobody, and is there on return.
            view.tap(true)
            await asked(4)
            view.show(b)
            view.tap(true)
            await asked(5)
            view.show(a)
            answer(3, true)
            await waitUntil("the first server is on") { view.state != "false none" }
            print("back", view.state)
            view.show(b)
            print("other server", view.state)
            answer(4, false)
            await waitUntil("the second server is refused") { view.state != "false none" }
            print("second", view.state)

            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            var rule = RuleSwitch(model, ssh, a)
            rule.tap(true)
            await asked(6)
            rule.show(web)
            answer(5, true)
            await waitUntil("the rule is saved") { !ruleSubjects(a).isEmpty }
            await settle()
            print("changed subject", rule.state, ruleSubjects(a))

            _ = await model.setBackgroundAlerts(enabled: false, for: a)
            rule.tap(true)
            await asked(7)
            rule.tap(false)
            rule.tap(true)
            await asked(8)
            answer(6, false)
            await settle()
            print("old rule refusal", rule.state)
            answer(7, true)
            await waitUntil("the second rule is saved") { ruleSubjects(a).count == 2 }
            await settle()
            print("rule", rule.state)
            """)
        #expect(output.contains("old refusal true none"), "\(output)")
        #expect(output.contains("\nrefusal false authorizationDenied"), "\(output)")
        #expect(output.contains("other window false none"), "\(output)")
        #expect(output.contains("back true none"), "\(output)")
        #expect(output.contains("other server false none"), "\(output)")
        #expect(output.contains("second false authorizationDenied"), "\(output)")
        #expect(output.contains("changed subject false none [\"service|ssh.service\"]"), "\(output)")
        #expect(output.contains("old rule refusal true none"), "\(output)")
        #expect(output.contains("\nrule true none"), "\(output)")
    }
}
