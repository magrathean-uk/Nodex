import Foundation
import Testing

/// Runs the app's own Alerts cards and Overview disclosure on stand-ins for SwiftUI that turn a view into lines of
/// text. The stand-ins evaluate a view once, so the program can count how often one update reads and sorts the lists.
struct AlertListsUpdateRuntimeTests {
    static let output: Result<[String: String], any Error> = Result {
        let view = "Nodex/UI/Common/AlertsView.swift"
        let section = "Nodex/UI/Common/AlertsExpandableSection.swift"
        let models = try [
            "enum AlertSeverity:", "enum AlertCategory:", "struct AlertItem:", "struct AlertLocalState:",
            "enum ServiceState:", "struct ServiceInfo:", "enum ConnectionState:",
        ].map { try ConnectionLifecycleRuntimeTests.declaration($0, in: "Nodex/Models/Models.swift") }
            .joined(separator: "\n\n")
        let clock = "isSnoozed(now: .now)"
        #expect(models.components(separatedBy: clock).count == 2)

        // Everything of the list below its banner, up to the end of the type.
        let text = try SourceHarness.text(view)
        let start = try #require(text.range(of: "    // MARK: - Alerts Section"))
        let end = try #require(text.range(of: "// MARK: - AlertCard", range: start.upperBound..<text.endIndex))
        let program = try [
            "import NodexCore", models.replacingOccurrences(of: clock, with: "isSnoozed(now: Clock.next())"),
            standIns,
            "extension AppViewModel {\n"
                + ConnectionLifecycleRuntimeTests.declaration(
                    "var alertsBySnooze:", in: "Nodex/App/AppViewModel+AlertOverrides.swift") + "\n}",
            ConnectionLifecycleRuntimeTests.declaration("private struct JournalRootPrompt:", in: view),
            ConnectionLifecycleRuntimeTests.declaration("private struct ServerBound<", in: view),
            alertsViewStart + text[start.lowerBound..<end.lowerBound],
            ConnectionLifecycleRuntimeTests.declaration("struct AlertsExpandableSection: View {", in: section),
            ConnectionLifecycleRuntimeTests.declaration("struct AlertsCheckNotices: View {", in: section),
            scenarios,
        ].joined(separator: "\n\n")
        var lines: [String: String] = [:]
        for line in try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
            .split(whereSeparator: \.isNewline) {
            let parts = line.components(separatedBy: " => ")
            lines[parts[0]] = parts.dropFirst().joined(separator: " => ")
        }
        return lines
    }

    static let standIns = #"""
        enum Clock {
            static let start = Date()
            static var reading = 0.0
            static var step = 0.0
            static func next() -> Date {
                defer { reading += step }
                return start.addingTimeInterval(reading)
            }
        }
        enum Count {
            static var alertReads = 0
            static var sorts = 0
        }
        extension Array {
            func sorted(by areInIncreasingOrder: (Element, Element) throws -> Bool) rethrows -> [Element] {
                Count.sorts += 1
                var copy = self
                try copy.sort(by: areInIncreasingOrder)
                return copy
            }
        }

        protocol View {
            associatedtype Body: View
            @ViewBuilder var body: Body { get }
            var lines: [String] { get }
        }
        extension View { var lines: [String] { body.lines } }
        struct Node: View {
            var lines: [String]
            var body: Node { self }
        }
        @resultBuilder enum ViewBuilder {
            static func buildExpression<V: View>(_ view: V) -> Node { Node(lines: view.lines) }
            static func buildBlock(_ parts: Node...) -> Node { Node(lines: parts.flatMap(\.lines)) }
            static func buildOptional(_ part: Node?) -> Node { part ?? Node(lines: []) }
            static func buildEither(first: Node) -> Node { first }
            static func buildEither(second: Node) -> Node { second }
        }
        @propertyWrapper final class State<Value> {
            var wrappedValue: Value
            init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
            var projectedValue: Binding<Value> { Binding(get: { self.wrappedValue }, set: { self.wrappedValue = $0 }) }
        }
        struct Binding<Value> {
            let get: () -> Value
            let set: (Value) -> Void
        }
        @propertyWrapper struct Environment<Value> {
            init(_ type: Value.Type) {}
            var wrappedValue: Value { AppViewModel.current as! Value }
        }
        struct Color { let name: String }
        struct Style {
            static let small = Style(), footnote = Style(), bordered = Style(), enabled = Style()
            static func numericText() -> Style { Style() }
        }
        enum DS {
            static let destructive = Color(name: "red"), warning = Color(name: "orange"), success = Color(name: "green")
            static let textPrimary = Color(name: "primary"), textSecondary = Color(name: "grey")
            static let codeFont = Style(), valueChange = Style()
        }
        enum AppSpacing { static let xxs = 0 }
        enum Alignment { case leading }

        extension View {
            var same: Node { Node(lines: lines) }
            func foregroundStyle(_ color: Color) -> Node { Node(lines: lines.map { "\($0)@\(color.name)" }) }
            func font(_ style: Style) -> Node { same }
            func controlSize(_ style: Style) -> Node { same }
            func buttonStyle(_ style: Style) -> Node { same }
            func textSelection(_ style: Style) -> Node { same }
            func contentTransition(_ style: Style) -> Node { same }
            func animation<V>(_ style: Style, value: V) -> Node { same }
            func monospacedDigit() -> Node { same }
            func lineLimit(_ limit: Int) -> Node { same }
            func disabled(_ isDisabled: Bool) -> Node { same }
            func onChange<V>(of value: V, _ action: @escaping (V, V) -> Void) -> Node { same }
            func onAppear(_ action: @escaping () -> Void) -> Node { same }
            func onDisappear(_ action: @escaping () -> Void) -> Node { same }
        }
        func Text(_ text: String) -> Node { Node(lines: [text]) }
        func Image(systemName: String) -> Node { Node(lines: ["<\(systemName)>"]) }
        func ProgressView() -> Node { Node(lines: ["<progress>"]) }
        func Label(_ text: String, systemImage: String) -> Node { Node(lines: ["<\(systemImage)> \(text)"]) }
        func Label(@ViewBuilder title: () -> Node, @ViewBuilder icon: () -> Node) -> Node {
            Node(lines: icon().lines + title().lines)
        }
        func LabeledContent(@ViewBuilder content: () -> Node, @ViewBuilder label: () -> Node) -> Node {
            Node(lines: label().lines + content().lines)
        }
        func HStack(@ViewBuilder content: () -> Node) -> Node { content() }
        func VStack(alignment: Alignment, spacing: Int, @ViewBuilder content: () -> Node) -> Node { content() }
        func Section(@ViewBuilder content: () -> Node) -> Node { content() }
        /// Open, so that the rows are part of the update.
        func DisclosureGroup(
            isExpanded: Binding<Bool>, @ViewBuilder content: () -> Node, @ViewBuilder label: () -> Node
        ) -> Node { Node(lines: label().lines + content().lines) }
        func NavigationLink<V: View>(destination: () -> V, @ViewBuilder label: () -> Node) -> Node { label() }
        func Button(_ title: String, action: @escaping () -> Void) -> Node { Node(lines: ["[\(title)]"]) }
        func ForEach<Items: Sequence>(_ items: Items, @ViewBuilder content: (Items.Element) -> Node) -> Node {
            Node(lines: items.flatMap { content($0).lines })
        }
        func ForEach<Items: Sequence, ID>(
            _ items: Items, id: KeyPath<Items.Element, ID>, @ViewBuilder content: (Items.Element) -> Node
        ) -> Node { ForEach(items, content: content) }
        func ContentUnavailableView(@ViewBuilder label: () -> Node, @ViewBuilder description: () -> Node) -> Node {
            Node(lines: label().lines + description().lines)
        }
        func Card(title: String, footer: String? = nil, @ViewBuilder content: () -> Node) -> Node {
            Node(lines: ["# \(title)"] + content().lines + (footer.map { ["(\($0))"] } ?? []))
        }
        func CardRow(
            title: String, subtitle: String? = nil, leadingIcon: String, leadingIconColor: Color = DS.textSecondary,
            action: (() -> Void)? = nil, @ViewBuilder accessory: () -> Node = { Node(lines: []) }
        ) -> Node { Node(lines: [title]) }
        func EmptyStateCard(icon: String, title: String, subtitle: String) -> Node {
            Node(lines: ["<\(icon)> \(title): \(subtitle)"])
        }
        func AlertCard(alert: AlertItem, onSelect: @escaping () -> Void) -> Node { Node(lines: ["- \(alert.title)"]) }
        func ServiceJournalRow(service: ServiceInfo, onSelect: @escaping () -> Void) -> Node {
            Node(lines: ["- \(service.name)"])
        }
        func BackgroundAlertsToggle(serverID: UUID?) -> Node { Node(lines: []) }
        func BackgroundChecksView() -> Node { Node(lines: []) }

        struct HostConfig {
            let id = UUID()
            let username = "example"
            let displayName = "Example"
        }
        final class AppViewModel {
            static var current = AppViewModel()
            var hostConfig = HostConfig()
            var selectedServerID: UUID? { hostConfig.id }
            var isDemoMode = true
            var connectionState = ConnectionState.connected
            var alertsCheck = AlertsCheckStatus(lastSuccess: Clock.start, windowMinutes: 60)
            var stored: [AlertItem] = []
            /// Counted, whichever property of the app looks at them.
            var alerts: [AlertItem] {
                get { Count.alertReads += 1; return stored }
                set { stored = newValue }
            }
            var services: [ServiceInfo] = []
            var servicesError: String?
            var hasServiceListing = true
            var journalUseRoot = false
            func requestAlertsPolling(owner: String) {}
            func releaseAlertsPolling(owner: String) {}
            func refreshAlertsIfDue() async {}
            func refreshAlertsNow() async {}
            func disableJournalRoot() {}
            func getSudoPassword() async -> String? { nil }
            func enableJournalRoot(password: String, passwordIsTyped: Bool, expectedServerID: UUID) async -> Bool { false }
        }
        """#

    /// The state of the list, and a body with the parts that show one of the lists.
    static let alertsViewStart = #"""
        struct AlertsView: View {
            @Environment(AppViewModel.self) private var viewModel
            @State private var selectedAlert: ServerBound<AlertItem>? = nil
            @State private var selectedService: ServerBound<ServiceInfo>? = nil
            @State var searchText = ""
            @State var alertFilter: AlertsFilter = .all
            @State private var rootPrompt: JournalRootPrompt? = nil
            @State private var isEnablingRoot = false
            var body: some View {
                alertSections
                serviceJournalSection
            }

        """#

    static let scenarios = #"""
        func alert(
            _ title: String, _ severity: AlertSeverity = .warning, _ state: ServiceState = .failed, age: TimeInterval = 9_000,
            snoozedFor: TimeInterval? = nil
        ) -> AlertItem {
            let seen = Clock.start.addingTimeInterval(-age)
            return AlertItem(
                id: UUID(), title: title, serviceName: nil, severity: severity, category: .service, timestamp: seen,
                message: "text of \(title)", rawLog: "", currentServiceState: state, firstSeen: seen, lastSeen: seen,
                occurrenceCount: 1, relatedLogs: [],
                localState: snoozedFor.map { AlertLocalState(snoozedUntil: Clock.start.addingTimeInterval($0)) })
        }
        func service(_ name: String, _ description: String = "") -> ServiceInfo {
            ServiceInfo(
                id: UUID().uuidString, name: name, description: description, loadState: "loaded", activeState: "active",
                subState: "running", state: .running)
        }
        /// One update of each view, with what it cost.
        func show(
            _ label: String, filter: AlertsFilter = .all, search: String = "", step: TimeInterval = 0,
            _ prepare: (AppViewModel) -> Void
        ) {
            let model = AppViewModel()
            prepare(model)
            AppViewModel.current = model
            Clock.step = step
            func update(_ view: String, _ lines: () -> [String]) {
                (Clock.reading, Count.alertReads, Count.sorts) = (0, 0, 0)
                let text = lines().joined(separator: " | ")
                print("\(view) \(label) => \(text)")
                print("\(view) \(label) cost => reads=\(Count.alertReads) sorts=\(Count.sorts)")
            }
            let list = AlertsView()
            (list.alertFilter, list.searchText) = (filter, search)
            update("list") { list.lines }
            update("overview") { AlertsExpandableSection().lines }
        }
        let mixed = [
            alert("first tie"), alert("newest", .critical, age: 7_300), alert("second tie"),
            alert("recovered", .critical, .running, age: 7_200), alert("asleep", .critical, snoozedFor: 600),
        ]
        let units = [service("web", "Front page"), service("db", "Rows"), service("mail"), service("cache", "Pages")]

        show("empty") { _ in }
        show("unchecked") { $0.alertsCheck = AlertsCheckStatus() }
        show("loading") {
            $0.alertsCheck = AlertsCheckStatus(isChecking: true)
            $0.hasServiceListing = false
        }
        show("partial") { $0.alertsCheck.gaps.unreadableEntries = 2 }
        show("mixed") { $0.alerts = mixed; $0.services = units }
        show("critical", filter: .critical) { $0.alerts = mixed; $0.services = units }
        show("resolved", filter: .resolved) { $0.alerts = mixed }
        show("failed with rows") {
            $0.alerts = mixed
            $0.services = units
            $0.alertsCheck.failure = "timed out"
            $0.servicesError = "timed out"
        }
        show("retry with rows") {
            $0.alerts = mixed
            $0.alertsCheck.failure = "timed out"
            $0.alertsCheck.isChecking = true
        }
        show("failed without rows") {
            $0.alertsCheck = AlertsCheckStatus(failure: "timed out")
            $0.servicesError = "timed out"
        }
        show("search", search: "page") { $0.services = units }
        show("search without a match", search: "nothing") { $0.services = units }
        show("search without a match, failed", search: "nothing") { $0.services = units; $0.servicesError = "timed out" }
        show("disconnected") { $0.services = units; $0.connectionState = .disconnected }
        show("connecting") { $0.services = units; $0.connectionState = .connecting }
        show("all resolved") { $0.alerts = [alert("recovered", .critical, .running)] }
        show("only snoozed") { $0.alerts = [alert("asleep", .critical, snoozedFor: 600)] }
        show("long") { $0.alerts = (1...25).map { alert("alert \($0)", age: 7_200 + Double($0)) } }
        // The clock moves with each look at the alert, so the snooze ends within the update.
        for looks in 1...4 {
            show("snooze ends after \(looks)", step: 1) {
                $0.alerts = [alert("asleep", .critical, snoozedFor: Double(looks) - 0.5)]
            }
        }
        """#

    private func shown(_ view: String) throws -> String {
        try #require(try Self.output.get()[view], "no output for \(view)")
    }

    /// The fault: each look at a filtered list sorted it again, and each count of the disclosure read the alerts again.
    @Test func oneUpdateReadsTheAlertsOnceAndSortsEachListOnce() throws {
        for state in ["mixed", "critical", "failed with rows", "search", "search without a match", "long"] {
            #expect(try shown("list \(state) cost") == "reads=1 sorts=2", "\(state)")
        }
        for state in ["empty", "unchecked", "loading", "mixed", "failed with rows", "retry with rows", "long"] {
            #expect(try shown("overview \(state) cost") == "reads=1 sorts=0", "\(state)")
        }
        // The alerts alone: no service listing is shown.
        for state in ["disconnected", "connecting", "loading"] {
            #expect(try shown("list \(state) cost") == "reads=1 sorts=1", "\(state)")
        }
    }

    @Test func aSnoozeThatEndsWithinAnUpdateNeverLooksLikeAllClear() throws {
        for looks in 1...4 {
            let overview = try shown("overview snooze ends after \(looks)")
            #expect(overview.contains("1 snoozed@grey | 0 active, 0 resolved, 1 snoozed@grey"), "\(overview)")
            #expect(!overview.contains("text of asleep"), "\(overview)")
            let list = try shown("list snooze ends after \(looks)")
            #expect(list.contains("No Other Active Alerts | 1 alert is snoozed."), "\(list)")
            #expect(list.contains("(0 active, 0 resolved, 1 snoozed."), "\(list)")
            #expect(list.contains("# Snoozed | - asleep | "), "\(list)")
        }
    }

    @Test func theAlertsCardKeepsItsOrderFilterAndTexts() throws {
        let mixed = try shown("list mixed")
        #expect(mixed.hasPrefix("# Alerts | - recovered | - newest | - first tie | - second tie | (3 active, 1 resolved, 1 snoozed."), "\(mixed)")
        #expect(mixed.contains("# Snoozed | - asleep | "), "\(mixed)")
        #expect(try shown("list critical").hasPrefix("# Alerts | - newest | (3 active"))
        #expect(try shown("list resolved").hasPrefix("# Alerts | - recovered | (3 active"))
        #expect(try shown("list empty").contains("<checkmark.shield.fill>@green | No Active Alerts"))
        #expect(try shown("list partial").contains("<questionmark.circle>@grey | No Alerts Found"))
        #expect(try shown("list loading").contains("<questionmark.circle>@grey | Checking…"))
        #expect(try shown("list failed without rows").contains("<questionmark.circle>@grey | Not Checked"))
        for state in ["failed with rows", "retry with rows"] {
            let list = try shown("list \(state)")
            #expect(list.contains("Could not check alerts: timed out@orange") && list.contains("- newest"), "\(list)")
        }
    }

    @Test func theServiceJournalsKeepTheirOrderSearchAndStates() throws {
        for (state, expected) in [
            "mixed": "- cache | - db | - mail | - web",
            "failed with rows": "- cache | - db | - mail | - web",
            "search": "- cache | - web",
            "empty": "<tray> No services found: No systemd services detected.",
            "search without a match": "<tray> No services found: Try a different search.",
            "search without a match, failed": "<exclamationmark.triangle.fill> Services unavailable: timed out",
            "failed without rows": "<exclamationmark.triangle.fill> Services unavailable: timed out",
            "loading": "<bolt.horizontal> Loading services…: Waiting for the first listing",
            "disconnected": "<wifi.slash> Not connected: Connect to view systemd services.",
            "connecting": "<bolt.horizontal> Connecting…: Hang tight while we connect",
        ] {
            let list = try shown("list \(state)")
            #expect(list.hasSuffix("# Service Journals | " + expected), "\(state): \(list)")
        }
    }

    @Test func theOverviewLabelKeepsItsCountColourAndLimit() throws {
        for (state, expected) in [
            "empty": "<bell>@grey | Alerts | None@grey | ",
            "unchecked": "<bell>@grey | Alerts | Not checked@grey | ",
            "loading": "<bell>@grey | Alerts | Checking…@grey | ",
            "partial": "<bell>@grey | Alerts | Partly checked@grey | ",
            "mixed": "<bell.badge.fill>@red | Alerts | 3@red | 3 active, 1 resolved, 1 snoozed@grey | ",
            "long": "<bell.badge.fill>@orange | Alerts | 25@orange | ",
            "all resolved": "<bell>@grey | Alerts | None@grey | 0 active, 1 resolved@grey | ",
            "only snoozed": "<bell>@grey | Alerts | 1 snoozed@grey | ",
            "failed with rows": "<bell.badge.fill>@orange | Alerts | Out of date@orange | ",
            "failed without rows": "<bell>@orange | Alerts | Failed@orange | ",
        ] {
            let overview = try shown("overview \(state)")
            #expect(overview.hasPrefix(expected), "\(state): \(overview)")
        }
        let long = try shown("overview long")
        #expect(long.contains("text of alert 20@") && !long.contains("text of alert 21@"), "\(long)")
        #expect(long.contains("See all 25 alerts"), "\(long)")
    }
}
