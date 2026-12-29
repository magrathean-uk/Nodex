import Foundation
import Testing

/// #175: an action outlives the page that started it, so the server can be switched before its answer, in a delay or
/// between two of the reads that follow. The program compiles the app's own action handlers, the container activity
/// read and the pages' functions, cut by name, against readers that record which server each read asked.
struct ActionFollowUpRuntimeTests {
    private static let prelude = #"""
        import Foundation
        import NodexCore

        struct HostConfig: Sendable {
            var id = UUID()
            var name = "a"
            var username = "admin"
            var passwordlessSudo = false
        }

        /// Notes each read with its server, then does what the scenario put there: a switch, a poll, a cancellation.
        @MainActor
        final class Recorder {
            private(set) var reads: [String] = []
            var sends = 0
            var during: [String: @MainActor () async -> Void] = [:]
            func read(_ kind: String, on host: HostConfig) async {
                reads.append("\(host.name):\(kind)")
                await during.removeValue(forKey: kind)?()
            }
        }

        /// Answers an action. `during["answer"]` runs while the action still waits for it.
        struct Remote: Sendable {
            let recorder: Recorder
            let outcome: Result<String, Error>
            func answer(on host: HostConfig) async throws -> String {
                await MainActor.run { recorder.sends += 1 }
                await recorder.read("answer", on: host)
                return try outcome.get()
            }
            func isHeld(_ serverID: UUID) -> Bool { false }
            func execute(
                on host: HostConfig, plan: RemoteCommandPlan, sudoPassword: String?, passwordIsTyped: Bool
            ) async throws -> String { try await answer(on: host) }
            func performDockerAction(
                host: HostConfig, action: DockerCommandAction, containerID: String, access: ContainerAccess
            ) async throws -> String { try await answer(on: host) }
            func fetchDockerEvents(
                host: HostConfig, containerID: String, sinceMinutes: Int, windowEnd: Date, access: ContainerAccess
            ) async throws -> [DockerContainerEvent] {
                await recorder.read("events", on: host)
                return []
            }
            func fetchDockerLogExplorer(
                host: HostConfig, containerID: String, lines: Int, sinceMinutes: Int, search: String?, windowEnd: Date,
                access: ContainerAccess
            ) async throws -> String {
                await recorder.read("logs", on: host)
                return ""
            }
        }

        struct DockerContainer { var id = "web1", isRunning = true }
        enum NodexTelemetry { static func recordServiceAction(_ action: ServiceAction) {} }

        @MainActor
        final class AppViewModel {
            enum HapticEvent { case selection, light, medium, heavy, success, warning, error }
            let recorder = Recorder()
            let sshClient: Remote
            let monitoringService: Remote
            var hostConfig = HostConfig()
            var selectedServerID: UUID? { hostConfig.id }
            var connectionState: ConnectionState = .connected
            var isDemoMode = false
            var runningActions = RunningActions()
            var actionTranscripts: [ActionTranscriptEntry] = []
            var container = DockerContainer()
            var dockerListedAt: Date?
            /// The first list that shows the container stopped.
            var listsUntilStopped = 1
            /// Runs right after the outcome is known, before the handler does anything else.
            var onOutcome: (@MainActor () -> Void)?

            init(_ outcome: Result<String, Error>) {
                sshClient = Remote(recorder: recorder, outcome: outcome)
                monitoringService = sshClient
            }
            /// Another server is selected, and it is connected already.
            func switchServer() { hostConfig = HostConfig(name: "b") }
            func triggerHaptic(_ event: HapticEvent) { onOutcome?() }
            func appendActionTranscript(_ entry: ActionTranscriptEntry) { actionTranscripts.append(entry) }
            func containerName(_ containerID: String) -> String { "web" }
            func containerAccess(for containerID: String?, on host: HostConfig) async -> ContainerAccess { .loginUser }
            func applySimulatedContainerAction(_ action: DockerCommandAction, containerID: String) {}
            func applySimulatedServiceState(_ serviceName: String, action: ServiceAction) {}
            func sudoPromptNotice(afterRejection: Bool) async -> String? { nil }

            // Each of these asks the server that is selected when it starts, as the app's own do.
            func refreshDockerNow() async {
                let askedAt = Date()
                await recorder.read("list", on: hostConfig)
                dockerListedAt = askedAt
                listsUntilStopped -= 1
                if listsUntilStopped == 0 { container.isRunning = false }
            }
            func refreshServices() async { await recorder.read("list", on: hostConfig) }
            func fetchServiceDetails(serviceName: String) async throws -> String {
                await recorder.read("detail", on: hostConfig)
                return ""
            }
            func fetchServiceTimeline(serviceName: String, window: ActivityWindow) async -> ActivityReadOutcome {
                await recorder.read("timeline", on: hostConfig)
                return .interrupted
            }
        }

        func text(_ result: QuickActionResult?) -> String {
            switch result {
            case .success: return "success"
            case .failure: return "failure"
            case .unknown: return "unknown"
            case .sudoRefused: return "refused"
            case nil: return "none"
            }
        }

        struct ServerSaid: LocalizedError { var errorDescription: String? { "no such unit" } }
        let failed: Result<String, Error> = .failure(ServerSaid())
        let lost: Result<String, Error> = .failure(
            RemoteCommandOutcomeUnknown(lostBecause: "SSH command timed out", connectionDropped: false))
        let refused: Result<String, Error> = .failure(SudoRefusal(failure: .wrongPassword))

        """#

    private static let servicePage = #"""
        @MainActor
        final class ServicePage {
            struct Service { let name = "nginx.service" }
            let viewModel: AppViewModel
            let serverID: UUID
            let service = Service()
            var details: String?, detailsReadAt: Date?, detailsError: String?
            var isLoadingDetails = false, detailsRequest = 0
            var hasLeftScreen = false
            var isPerformingAction = false, selectedAction: ServiceAction?
            var showPasswordPrompt = false, passwordPromptNotice: String?
            var timelineSelection = ActivitySelection(), timelineModel = ActivityTimelineModel()
            var result: QuickActionResult?
            init(_ viewModel: AppViewModel) {
                self.viewModel = viewModel
                serverID = viewModel.hostConfig.id
            }
            func appendActionHistory(for action: ServiceAction, sudoPassword: String?) -> UUID { UUID() }
            func finalizeActionHistory(_ id: UUID, result: QuickActionResult) { self.result = result }

        """#

    private static let containerPage = #"""
        @MainActor
        final class ContainerPage {
            let viewModel: AppViewModel
            let serverID: UUID
            let initialContainer = DockerContainer()
            struct Presentation { let container: DockerContainer; let binding: ContainerDetailBinding }
            var current: Presentation {
                Presentation(container: viewModel.container, binding: .resolve(
                    boundServerID: serverID, selectedServerID: viewModel.selectedServerID, containerListed: true))
            }
            var detailLifetime: UUID? = UUID()
            var actionFollowUp: Task<Void, Never>?
            var lastSucceededAction: DockerCommandAction?, actionInProgress: DockerCommandAction?
            var actionFailure: ActionFailure?
            var recentEvents: [DockerContainerEvent] = []
            var activitySelection = ActivitySelection(), activityModel = ActivityTimelineModel()
            var isDismissed = false
            init(_ viewModel: AppViewModel) {
                self.viewModel = viewModel
                serverID = viewModel.hostConfig.id
            }
            func dismiss() { isDismissed = true }

        """#

    private static func run(page: String, functions: [String], in view: String, scenarios: String) throws -> [String] {
        func cut(_ starts: [String], _ path: String) throws -> String {
            try starts.map { try ConnectionLifecycleRuntimeTests.declaration($0, in: path) }.joined(separator: "\n\n") + "\n\n"
        }
        let docker = "Nodex/App/AppViewModel+Docker.swift", services = "Nodex/App/AppViewModel+ServiceActions.swift"
        let types =
            try cut(
                ["enum ConnectionState: Equatable, Sendable {", "enum ServiceAction: String", "struct DockerContainerEvent: "],
                "Nodex/Models/Models.swift")
            + cut(["struct RemoteCommandOutcomeUnknown: ", "struct SudoRefusal: "], "Nodex/Services/SSH/Client/SSHRuntimePolicy.swift")
            + cut(["enum SSHError: Error, LocalizedError, Sendable {"], ActionOutcomeRuntimeTests.abstractions)
            + cut(["struct DockerActivityResult: "], docker)
            + cut(["struct ActionFailure {"], "Nodex/UI/Screens/Docker/DockerContainerDetailView.swift")
            + ActionOutcomeRuntimeTests.quickActionResult()
        let handlers =
            try cut(["func performDockerAction(", "func containerActionEnd(", "func fetchDockerTimeline("], docker)
            + cut(["func manageService("], services)
            + cut(["func mayApplyResult("], "Nodex/App/AppViewModel+Connection.swift")
            + cut(["func recentActionTranscripts("], "Nodex/App/AppViewModel+Diagnostics.swift")
        let program =
            try prelude + types + "extension AppViewModel {\n" + handlers + "}\n\n" + page + cut(functions, view) + "}\n\n"
            + scenarios
        return try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    private static let serviceScenarios = #"""
        /// The reads in order, the outcome on the page, and what the transcript of the first server says.
        @MainActor func service(
            _ label: String, _ action: ServiceAction = .restart, _ outcome: Result<String, Error> = .success(""),
            switchDuring: String? = nil, demo: Bool = false, poll: Bool = false, dismissed: Bool = false
        ) async {
            let vm = AppViewModel(outcome)
            let first = vm.hostConfig.id
            vm.isDemoMode = demo
            var page: ServicePage? = ServicePage(vm)
            if let switchDuring { vm.recorder.during[switchDuring] = { vm.switchServer() } }
            if poll { vm.recorder.during["answer"] = { await vm.refreshServices() } }
            page?.performAction(action, expectedServerID: first, sudoPassword: "pw", passwordIsTyped: false)
            if dismissed { page?.hasLeftScreen = true; page = nil }
            await waitUntil("\(label) ended") { !vm.actionTranscripts.isEmpty && page?.isPerformingAction != true }
            // The reads follow at once, and one too many would be among them.
            try? await Task.sleep(for: .milliseconds(200))
            let transcript = vm.recentActionTranscripts(for: "nginx.service", serverID: first).map(\.outcome.rawValue)
            print(
                "\(label) sends=\(vm.recorder.sends) reads=\(vm.recorder.reads.joined(separator: ","))",
                "shown=\(dismissed ? "closed" : text(page?.result)) transcript=\(transcript.joined(separator: ","))",
                "sheet=\(page?.showPasswordPrompt == true)")
        }

        await service("success")
        await service("status", .status, .success("active"))
        await service("failure", .restart, failed)
        await service("unknown", .restart, lost)
        await service("refused", .restart, refused)
        await service("dismissed", dismissed: true)
        await service("demo", demo: true)
        await service("polled", poll: true)
        await service("switched-before-success", switchDuring: "answer")
        await service("switched-before-status", .status, .success("active"), switchDuring: "answer")
        await service("switched-before-failure", .restart, failed, switchDuring: "answer")
        await service("switched-before-unknown", .restart, lost, switchDuring: "answer")
        await service("switched-before-refusal", .restart, refused, switchDuring: "answer")
        await service("switched-in-list", switchDuring: "list")
        await service("switched-in-detail", switchDuring: "detail")
        """#

    /// One list is read after a service action, once its answer is there, and none on another server.
    @Test(.timeLimit(.minutes(5)))
    func serviceReadsStayOnTheServerOfTheAction() throws {
        let lines = try Self.run(
            page: Self.servicePage,
            functions: ["var isOnSelectedServer: Bool {", "func performAction(", "func loadDetails()", "func loadTimeline()"],
            in: "Nodex/UI/Screens/Services/ServiceDetailView.swift", scenarios: SourceHarness.waitUntil + Self.serviceScenarios)
        let whole = "sends=1 reads=a:answer,a:list,a:detail,a:timeline"
        let stopped = "sends=1 reads=a:answer"
        #expect(lines == [
            "success \(whole) shown=success transcript=success sheet=false",
            "status sends=1 reads=a:answer,a:timeline shown=success transcript=success sheet=false",
            "failure \(whole) shown=failure transcript=failure sheet=false",
            "unknown \(whole) shown=unknown transcript=unknown sheet=false",
            "refused \(whole) shown=refused transcript=failure sheet=true",
            "dismissed sends=1 reads=a:answer,a:list shown=closed transcript=success sheet=false",
            "demo sends=0 reads=a:list,a:detail,a:timeline shown=success transcript=success sheet=false",
            // The poll's own list was asked for before the answer, so it does not replace the one after it.
            "polled sends=1 reads=a:answer,a:list,a:list,a:detail,a:timeline shown=success transcript=success sheet=false",
            "switched-before-success \(stopped) shown=success transcript=success sheet=false",
            "switched-before-status \(stopped) shown=success transcript=success sheet=false",
            "switched-before-failure \(stopped) shown=failure transcript=failure sheet=false",
            "switched-before-unknown \(stopped) shown=unknown transcript=unknown sheet=false",
            "switched-before-refusal \(stopped) shown=refused transcript=failure sheet=false",
            "switched-in-list \(stopped),a:list shown=success transcript=success sheet=false",
            "switched-in-detail \(stopped),a:list,a:detail shown=success transcript=success sheet=false",
        ])
    }

    private static let containerScenarios = #"""
        enum End { case none, switched(String), switchedAfterOutcome, cancelled, dismissed(String) }

        /// The reads in order; those after a failure sorted, because its list has a task of its own.
        @MainActor func container(
            _ label: String, _ action: DockerCommandAction = .stop, _ outcome: Result<String, Error> = .success(""),
            _ end: End = .none, listsUntilStopped: Int = 1, demo: Bool = false
        ) async -> String {
            let vm = AppViewModel(outcome)
            let first = vm.hostConfig.id
            vm.isDemoMode = demo
            vm.listsUntilStopped = listsUntilStopped
            let page = ContainerPage(vm)
            let task = Task { await page.runAction(action, serverID: first, containerID: "web1") }
            switch end {
            case .none: break
            case .switched(let read): vm.recorder.during[read] = { vm.switchServer() }
            case .switchedAfterOutcome: vm.onOutcome = { vm.switchServer() }
            case .cancelled: vm.recorder.during["answer"] = { task.cancel() }
            case .dismissed(let read): vm.recorder.during[read] = { page.closeDetail() }
            }
            await task.value
            await page.actionFollowUp?.value
            // The list after a failure is read in a task of its own.
            try? await Task.sleep(for: .milliseconds(200))
            var reads = vm.recorder.reads
            if case .failure = outcome { reads.sort() }
            let shown = page.actionFailure?.title ?? (page.lastSucceededAction == nil ? "none" : "done")
            let transcript = vm.recentActionTranscripts(for: "web1", serverID: first).map(\.outcome.rawValue)
            return "\(label) sends=\(vm.recorder.sends) reads=\(reads.joined(separator: ",")) shown=\(shown)"
                + " transcript=\(transcript.joined(separator: ",")) dismissed=\(page.isDismissed)"
        }

        async let lines = [
            container("success"),
            container("shown-late", listsUntilStopped: 2),
            container("removed", .remove),
            container("failure", .stop, failed),
            container("unknown", .stop, lost),
            container("refused", .stop, refused),
            container("demo", demo: true),
            container("switched-before-success", .stop, .success(""), .switched("answer")),
            container("switched-before-removal", .remove, .success(""), .switched("answer")),
            container("switched-before-failure", .stop, failed, .switched("answer")),
            container("switched-before-unknown", .stop, lost, .switched("answer")),
            container("switched-in-first-delay", .stop, .success(""), .switchedAfterOutcome),
            container("switched-before-task", .stop, lost, .switchedAfterOutcome),
            container("switched-in-second-delay", .stop, .success(""), .switched("list"), listsUntilStopped: 2),
            container("switched-in-events", .stop, .success(""), .switched("events")),
            container("switched-in-demo", .stop, .success(""), .switchedAfterOutcome, demo: true),
            container("cancelled-before-success", .stop, .success(""), .cancelled),
            container("dismissed-before-success", .stop, .success(""), .dismissed("answer")),
            container("dismissed-in-events", .stop, .success(""), .dismissed("events")),
        ]
        for line in await lines { print(line) }
        """#

    /// The list and the activity are read again after a container action, but none of them on another server.
    @Test(.timeLimit(.minutes(5)))
    func containerReadsStayOnTheServerOfTheAction() throws {
        let lines = try Self.run(
            page: Self.containerPage,
            functions: ["func verification(of", "func runAction(", "func loadActivity()", "func closeDetail()", "func endDetailLifetime()"],
            in: "Nodex/UI/Screens/Docker/DockerContainerDetailView.swift", scenarios: Self.containerScenarios)
        let failure = "shown=Container action failed transcript=failure dismissed=false"
        let unknown = "shown=Container action: outcome unknown transcript=unknown dismissed=false"
        let done = "shown=done transcript=success dismissed=false"
        let stale = "shown=none transcript=success dismissed=false"
        let removed = "shown=none transcript=success dismissed=true"
        #expect(lines == [
            "success sends=1 reads=a:answer,a:list,a:events,a:logs \(done)",
            "shown-late sends=1 reads=a:answer,a:list,a:list,a:events,a:logs \(done)",
            "removed sends=1 reads=a:answer,a:list \(removed)",
            "failure sends=1 reads=a:answer,a:events,a:list,a:logs \(failure)",
            "unknown sends=1 reads=a:answer,a:events,a:list,a:logs \(unknown)",
            "refused sends=1 reads=a:answer,a:events,a:logs \(failure)",
            "demo sends=0 reads=a:list \(done)",
            "switched-before-success sends=1 reads=a:answer \(stale)",
            "switched-before-removal sends=1 reads=a:answer \(removed)",
            "switched-before-failure sends=1 reads=a:answer shown=none transcript=failure dismissed=false",
            "switched-before-unknown sends=1 reads=a:answer shown=none transcript=unknown dismissed=false",
            "switched-in-first-delay sends=1 reads=a:answer \(stale)",
            "switched-before-task sends=1 reads=a:answer shown=none transcript=unknown dismissed=false",
            "switched-in-second-delay sends=1 reads=a:answer,a:list \(stale)",
            "switched-in-events sends=1 reads=a:answer,a:list,a:events \(done)",
            "switched-in-demo sends=0 reads= \(stale)",
            "cancelled-before-success sends=1 reads=a:answer \(done)",
            "dismissed-before-success sends=1 reads=a:answer,a:list \(removed)",
            "dismissed-in-events sends=1 reads=a:answer,a:list,a:events shown=done transcript=success dismissed=true",
        ])
    }
}
