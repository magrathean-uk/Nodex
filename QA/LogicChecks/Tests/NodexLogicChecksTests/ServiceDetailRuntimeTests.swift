import Foundation
import Testing

/// The service detail from the app's own declarations: what one pass shows of the list, and which reads follow an
/// action while the page is open and after it was closed. The view model behind it is a stand-in that writes down
/// every call; no server is contacted.
struct ServiceDetailRuntimeTests {
    private static let detail = "Nodex/UI/Screens/Services/ServiceDetailView.swift"
    private static let models = "Nodex/Models/Models.swift"

    private static func run(_ parts: [(String, String)], _ rest: String) throws -> [String] {
        let types = try parts.map { try ConnectionLifecycleRuntimeTests.declaration($0.0, in: $0.1) }
        return try SourceHarness.run(
            sourceFiles: [], program: "import NodexCore\n" + types.joined(separator: "\n\n") + "\n" + rest,
            linkNodexCore: true
        )
        .split(whereSeparator: \.isNewline).map(String.init)
    }

    private static let rows: [(String, String)] = [
        ("enum ServiceState: ", models), ("struct ServiceInfo: ", models), ("struct ServiceDetailPresentation {", detail),
    ]

    /// Missing, current, older and switched-server states, each from one walk through the list.
    @Test(.timeLimit(.minutes(5)))
    func onePassLooksThroughTheListOnce() throws {
        let lines = try Self.run(Self.rows, #"""
            func row(_ number: Int, _ state: String = "active", _ sub: String = "running") -> ServiceInfo {
                ServiceInfo(
                    id: "s\(number)", name: "s\(number)", description: "", loadState: "loaded", activeState: state,
                    subState: sub, state: .running)
            }
            final class Count { var passes = 0, rows = 0 }
            struct List: Sequence {
                let rows: [ServiceInfo]
                let count: Count
                func makeIterator() -> AnyIterator<ServiceInfo> {
                    count.passes += 1
                    var inner = rows.makeIterator()
                    return AnyIterator {
                        let next = inner.next()
                        if next != nil { count.rows += 1 }
                        return next
                    }
                }
            }
            func at(_ seconds: Double?) -> Date? { seconds.map { Date(timeIntervalSince1970: $0) } }
            func show(
                _ label: String, _ number: Int, last: ServiceInfo? = nil, isSelected: Bool = true, hasListing: Bool = true,
                details: String? = nil, readAt: Double? = nil
            ) {
                let count = Count()
                let list = List(rows: (0..<50).map { row($0) }, count: count)
                let shown = ServiceDetailPresentation(
                    opened: row(number, "opened"), lastListed: last, lastListedAt: at(5), listed: isSelected ? list : nil,
                    listedAt: at(10), hasListing: hasListing,
                    details: details.map {
                        SystemdServiceDetails(unit: "", description: "", loadState: "loaded", activeState: $0, subState: "dead")
                    },
                    detailsReadAt: at(readAt))
                print(label, count.passes, count.rows, shown.service.activeState, shown.isListed, "left=\(shown.hasLeftTheList)",
                    "detail=\(shown.effectiveDetails?.activeState ?? "none")",
                    "read=\(shown.stateReadAt.map { "\(Int($0.timeIntervalSince1970))" } ?? "never")",
                    "pending=\(shown.detailIsPendingVerification)")
            }
            show("first", 0)
            show("last", 49)
            show("newer-detail", 3, details: "inactive", readAt: 11)
            show("older-detail", 3, details: "inactive", readAt: 9)
            show("missing", 60, last: row(60, "failed"))
            show("no-listing", 60, hasListing: false)
            show("switched", 3, last: row(3, "failed"), isSelected: false)
            """#)
        for line in [
            "first 1 1 active true left=false detail=none read=10 pending=false",
            "last 1 50 active true left=false detail=none read=10 pending=false",
            "newer-detail 1 4 active true left=false detail=inactive read=11 pending=false",
            "older-detail 1 4 active true left=false detail=none read=10 pending=true",
            "missing 1 50 failed false left=true detail=none read=5 pending=false",
            "no-listing 1 50 opened false left=false detail=none read=5 pending=false",
            "switched 0 0 failed false left=false detail=none read=5 pending=false",
        ] { #expect(lines.contains(line), "missing \(line) in \(lines)") }
    }

    /// One action is sent and one listing follows, however the action ended. The page reads its own facts and
    /// timeline only while it is open.
    @Test(.timeLimit(.minutes(5)))
    func anActionIsFollowedByOneListingAndByNoReadForAClosedPage() throws {
        let page = try [
            "private func performAction(", "private func loadDetails() async {", "private func loadTimeline() async {",
        ].map {
            try ConnectionLifecycleRuntimeTests.declaration($0, in: Self.detail)
                .replacingOccurrences(of: "private func", with: "func")
        }.joined(separator: "\n\n")
        let lines = try Self.run(
            [("enum ServiceState: ", Self.models), ("struct ServiceInfo: ", Self.models),
             ("enum QuickActionResult: ", Self.models), ("enum ServiceAction: ", Self.models)],
            Self.standIns + "\nextension Page {\n" + page + "\n}\n" + SourceHarness.waitUntil + #"""

            @MainActor func scenario(
                _ label: String, _ result: QuickActionResult, action: ServiceAction = .restart, close: Closing = .never
            ) async {
                let page = Page()
                page.viewModel.result = result
                page.viewModel.holds = close == .never ? [] : [close.rawValue]
                page.performAction(action, expectedServerID: page.serverID, sudoPassword: "pw", passwordIsTyped: true)
                if close != .never {
                    await waitUntil("\(close.rawValue) is under way") { page.viewModel.calls.last == close.rawValue }
                    page.hasLeftScreen = true
                    page.viewModel.holds = []
                }
                await waitUntil("the action has ended") { !page.isPerformingAction }
                try? await Task.sleep(nanoseconds: 200_000_000)
                print(label, page.viewModel.calls.joined(separator: ","), "facts=\(page.details != nil)")
            }
            enum Closing: String { case never, action, listing, details }
            await scenario("success", .success("Done"))
            await scenario("unknown", .unknown("lost"))
            await scenario("failure", .failure("no"))
            await scenario("status", .success("active"), action: .status)
            await scenario("closed-during-action", .success("Done"), close: .action)
            await scenario("closed-during-listing", .success("Done"), close: .listing)
            await scenario("closed-during-details", .unknown("lost"), close: .details)
            """#)
        for line in [
            "success action,listing,details,timeline facts=true",
            "unknown action,listing,details,timeline facts=true",
            "failure action,listing,details,timeline facts=true",
            "status action,timeline facts=false",
            "closed-during-action action,listing facts=false",
            "closed-during-listing action,listing facts=false",
            "closed-during-details action,listing,details facts=false",
        ] { #expect(lines.contains(line), "missing \(line) in \(lines)") }
        let manage = try ConnectionLifecycleRuntimeTests.declaration(
            "func manageService(", in: "Nodex/App/AppViewModel+ServiceActions.swift")
        #expect(!manage.contains("refreshServices()"), "the page lists the services; two owners list them twice")
    }

    /// The members of the page that these three functions use.
    private static let standIns = #"""
        enum NodexTelemetry { static func recordServiceAction(_ action: ServiceAction) {} }
        enum ConnectionState { case connected }
        @MainActor final class ViewModel {
            var calls: [String] = []
            var result = QuickActionResult.success("")
            /// Calls that do not return while their name is in here.
            var holds: Set<String> = []
            let isDemoMode = false
            let connectionState = ConnectionState.connected
            private func call(_ name: String) async {
                calls.append(name)
                while holds.contains(name) { try? await Task.sleep(nanoseconds: 5_000_000) }
            }
            func manageService(
                _ name: String, action: ServiceAction, expectedServerID: UUID, sudoPassword: String?, passwordIsTyped: Bool
            ) async -> QuickActionResult {
                await call("action")
                return result
            }
            func sudoPromptNotice(afterRejection: Bool) async -> String? { nil }
            func refreshServices() async { await call("listing") }
            func fetchServiceDetails(serviceName: String) async throws -> SystemdServiceDetails {
                await call("details")
                return SystemdServiceDetails(unit: "", description: "", loadState: "", activeState: "", subState: "")
            }
            func fetchServiceTimeline(serviceName: String, window: ActivityWindow) async -> ActivityReadOutcome {
                await call("timeline")
                return .interrupted
            }
        }
        @MainActor final class Page {
            let viewModel = ViewModel()
            let serverID = UUID()
            let service = ServiceInfo(
                id: "web", name: "web", description: "", loadState: "", activeState: "", subState: "", state: .running)
            let isOnSelectedServer = true
            var hasLeftScreen = false
            var isPerformingAction = false
            var selectedAction: ServiceAction?
            var passwordPromptNotice: String?
            var showPasswordPrompt = false
            var details: SystemdServiceDetails?
            var detailsReadAt: Date?
            var detailsError: String?
            var isLoadingDetails = false
            var detailsRequest = 0
            var timelineSelection = ActivitySelection()
            var timelineModel = ActivityTimelineModel()
            func appendActionHistory(for action: ServiceAction, sudoPassword: String?) -> UUID { UUID() }
            func finalizeActionHistory(_ id: UUID, result: QuickActionResult) {}
        }
        """#

    /// The screen takes one presentation per pass, and Command Output only the actions on services.
    @Test func theScreenUsesOnePresentationAndTheServiceActionsOnly() throws {
        let raw = try SourceHarness.text(Self.detail)
        let code = SourceScan.stripCommentsAndStrings(raw)
        #expect(code.components(separatedBy: "viewModel.services\n").count == 1)
        #expect(code.components(separatedBy: "viewModel.services ").count == 2, "read in one place")
        // The body, the note of a new listing, and the row that an action or a read asks for when it begins.
        #expect(code.components(separatedBy: "= current\n").count == 3)
        #expect(code.components(separatedBy: "{ current.service }").count == 2)
        let evidence = try ConnectionLifecycleRuntimeTests.declaration("private func recordedEvidence(of", in: Self.detail)
        #expect(evidence.contains(#"featurePrefix: "service.")"#))
    }
}
