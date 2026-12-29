import Foundation
import Testing

/// The stats package drops a value that is not one short token, and says nothing. This runs the app's own telemetry
/// code against the package's own filter, so that every value Nodex can send is known to arrive.
struct TelemetryValuesRuntimeTests {
    @Test func everyValueThatNodexSendsPassesTheFilter() throws {
        // The names are written where the views appear.
        let calls = try SourceScan.swiftFiles().flatMap { url in
            try SourceScan.stripComments(String(contentsOf: url, encoding: .utf8))
                .matches(of: #/recordMetricView\((?!_)([^)]*)\)/#).map { String($0.output.1) }
        }
        #expect(Set(calls) == ["\"cpu\"", "\"memory\"", "\"disk\"", "\"history\""])

        // Every view appears twice, as when the user returns to a screen, and counts once per launch.
        let output = try run(metricViews: calls + calls)
        let lines = output.split(separator: "\n").map(String.init)
        #expect(lines.filter { $0.hasPrefix("metric_view ") }.sorted() == [
            "metric_view name=cpu", "metric_view name=disk", "metric_view name=history", "metric_view name=memory",
        ])
        // The other calls repeat values on purpose, so only the set of what they send is compared.
        let sent = Set(lines)
        #expect(!output.contains("DROPPED"), "\(output)")
        #expect(sent == [
            "app nodex", "active",
            "servers count=0", "servers auth=password count=1 os=linux", "servers auth=key count=1 os=linux",
            "servers count=1 os=linux", "servers auth=mixed count=2-5 os=linux", "servers auth=mixed count=6-20 os=linux",
            "servers auth=mixed count=21+ os=linux",
            "setting theme=system", "setting theme=light", "setting theme=dark",
            "screen overview", "screen network", "screen services", "screen docker", "screen settings",
            "error connection_failed",
            "metric_view name=cpu", "metric_view name=memory", "metric_view name=disk", "metric_view name=history",
            "service_action kind=start", "service_action kind=stop", "service_action kind=restart",
            "service_action kind=status",
        ])
    }

    /// Only this call counts the app as opened. The tab shell is not on screen during onboarding, and a window that
    /// appears while the app is active gets no change of phase.
    @Test func theAppItselfReportsEachReturnToTheForeground() throws {
        let app = try SourceScan.stripComments(SourceHarness.text("Nodex/App/NodexApp.swift"))
        #expect(app.contains(#/
            \.onChange\(of:\ scenePhase,\ initial:\ true\)\ \{\ _,\ phase\ in\s+
            if\ phase\ ==\ \.active\ \{\ NodexTelemetry\.sceneBecameActive\(\)\ \}
            /#))
    }

    /// `NodexTelemetry.swift` up to its view modifier, with the package's sources in the same module: the filter is
    /// internal there. `Telemetry` stands in for the crash package, which needs the Sentry framework.
    private func run(metricViews: [String]) throws -> String {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-telemetry-values-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let source = try SourceHarness.text("Nodex/App/NodexTelemetry.swift")
        let modifier = try #require(source.range(of: "\n/// Usage events from the tab shell"))
        let counted = source[modifier.lowerBound...].matches(of: #/Telemetry\.(?:count|event|daily|setting)\([^\n]*?\)/#)
            .map { String($0.output) }
        try #require(counted.count == 1)
        let telemetry = folder.appendingPathComponent("NodexTelemetry.swift")
        try source[..<modifier.lowerBound].replacing("import MagratheanTelemetry\n", with: "")
            .write(to: telemetry, atomically: true, encoding: .utf8)

        let models = try SourceHarness.text("Nodex/Models/Models.swift")
        let action = try #require(models.firstMatch(of: #/(?s)enum ServiceAction: String.*?\n}/#)?.output)
        let tabs = try #require(try SourceHarness.text("Nodex/UI/Navigation/RootTab.swift")
            .firstMatch(of: #/(?s)enum RootTab: .*?(?=\n\n)/#)?.output)
        let stats = "Packages/magrathean-stats/Sources/MagratheanStats"
        let package = try FileManager.default.contentsOfDirectory(atPath: SourceHarness.repoFile(stats).path)
            .filter { $0.hasSuffix(".swift") }.sorted().map { "\(stats)/\($0)" }

        return try SourceHarness.run(sourceFiles: package + [telemetry.path], program: """
            import NodexCore
            \(action)
            \(tabs)
            }
            struct HostConfig {
                enum AuthMethod { case password(String), keyFile(String), keyData(String), none }
                var authMethod: AuthMethod
            }

            @MainActor final class Telemetry {
                struct Configuration { var app: String; var crashDSN: String?; var usage: UsageReporter.Configuration? }
                static var shared: Telemetry?
                static func start(_ configuration: Configuration) {
                    shared = Telemetry()
                    print(configuration.app == configuration.usage?.app ? "app \\(configuration.app)" : "DROPPED app")
                }
                func sceneBecameActive() { print("active") }
                static func count(_ kind: UsageReporter.Counted, _ name: String) {
                    print(UsageReporter.isName(name) ? "\\(kind.rawValue) \\(name)" : "DROPPED \\(name)")
                }
                static func setting(_ key: String, _ value: String) {
                    let passes = UsageReporter.isName(key) && UsageReporter.isSettingValue(value)
                    print(passes ? "setting \\(key)=\\(value)" : "DROPPED \\(key)=\\(value)")
                }
                static func daily(_ name: String, _ data: [String: UsageValue]) { event(name, data) }
                static func event(_ name: String, _ data: [String: UsageValue]) {
                    let passes = UsageReporter.isName(name) && UsageReporter.cleaned(data) == data
                    let text = data.map { "\\($0.key)=\\($0.value.json)" }.sorted().joined(separator: " ")
                    print(passes ? "\\(name) \\(text)" : "DROPPED \\(name) \\(text)")
                }
            }

            @MainActor func recordEverything() {
                NodexTelemetry.start()
                NodexTelemetry.sceneBecameActive()
                let password = HostConfig(authMethod: .password("")), file = HostConfig(authMethod: .keyFile(""))
                let key = HostConfig(authMethod: .keyData("")), open = HostConfig(authMethod: .none)
                for servers in [[], [password], [file], [key], [open], [password, key]] {
                    NodexTelemetry.recordSetup(servers: servers, theme: 0)
                }
                for count in [3, 10, 15] {
                    NodexTelemetry.recordSetup(servers: Array(repeating: password, count: count) + Array(repeating: key, count: count), theme: 0)
                }
                for theme in -1...3 { NodexTelemetry.recordSetup(servers: [], theme: theme) }
                for tab in RootTab.allCases { NodexTelemetry.recordScreen(tab) }
                for action in ServiceAction.allCases { NodexTelemetry.recordServiceAction(action) }
                for name in [\(metricViews.joined(separator: ", "))] { NodexTelemetry.recordMetricView(name) }
                \(counted.joined(separator: "\n"))
            }
            MainActor.assumeIsolated { recordEverything() }
            """, linkNodexCore: true)
    }
}
