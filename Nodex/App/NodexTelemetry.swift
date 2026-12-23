import Foundation
import MagratheanTelemetry
import SwiftUI

/// Nodex's crash reports and usage statistics (magrathean-telemetry). Always on and anonymous; the only gate is
/// Magrathean's remote kill switch (G, 17 December 2026). There is no in-app setting.
enum NodexTelemetry {
    /// GlitchTip project `nodex` on crash.magrathean.uk. A DSN is a public client key: it only lets the app submit.
    static let crashDSN = "https://43c54eaabfb146288691c422a155901a@crash.magrathean.uk/1"

    /// The Umami website for `nodex` on data.magrathean.uk.
    static let websiteID = "01379b8d-c3ed-4cd2-b288-54d9027e7dcb"

    @MainActor
    static func start() {
        removeRetiredCrashStore()
        Telemetry.start(.init(
            app: "nodex", crashDSN: crashDSN,
            usage: .init(app: "nodex", appName: "Nodex", websiteID: websiteID)))
    }

    /// Call when the app comes to the foreground: counts the day's `active` and sends a due batch.
    @MainActor
    static func sceneBecameActive() {
        Telemetry.shared?.sceneBecameActive()
    }

    // MARK: Usage events (catalogue: stats-collector/catalogue.yaml)

    /// The setup once a day: how many servers (bucketed) and the auth mix. Never names, hosts or users.
    @MainActor
    static func recordSetup(servers: [HostConfig], theme: Int) {
        var auth: Set<String> = []
        for server in servers {
            switch server.authMethod {
            case .password: auth.insert("password")
            case .keyFile, .keyData: auth.insert("key")
            case .none: break
            }
        }
        var data: [String: UsageValue] = ["count": .string(UsageReporter.sizeBucket(servers.count))]
        if auth.count == 1, let only = auth.first { data["auth"] = .string(only) } else if auth.count > 1 { data["auth"] = "mixed" }
        // Every distribution Nodex supports is Linux.
        if !servers.isEmpty { data["os"] = "linux" }
        Telemetry.daily("servers", data)
        Telemetry.setting("theme", ["system", "light", "dark"].indices.contains(theme) ? ["system", "light", "dark"][theme] : "system")
    }

    @MainActor
    static func recordScreen(_ tab: RootTab) {
        let name: String = switch tab {
        case .overview: "overview"
        case .network: "network"
        case .services: "services"
        case .docker: "docker"
        case .settings: "settings"
        }
        Telemetry.count(.screen, name)
    }

    /// Metric views opened this run, so each counts at most once per launch.
    @MainActor private static var metricViewsSeen: Set<String> = []

    /// A metric view by name (`cpu`, `memory`, `disk`, `history`), once per launch.
    @MainActor
    static func recordMetricView(_ name: String) {
        guard metricViewsSeen.insert(name).inserted else { return }
        Telemetry.event("metric_view", ["name": .string(name)])
    }

    /// A service action by kind; enable and disable are not in the catalogue.
    @MainActor
    static func recordServiceAction(_ action: ServiceAction) {
        guard ["start", "stop", "restart", "status"].contains(action.rawValue) else { return }
        Telemetry.event("service_action", ["kind": .string(action.rawValue)])
    }

    /// Before the crash backend, development builds kept MetricKit payloads in Application Support. Nothing reads
    /// them any more, so they are deleted once.
    private static func removeRetiredCrashStore() {
        let flag = "magrathean.telemetry.retiredCrashStoreRemoved"
        guard !UserDefaults.standard.bool(forKey: flag) else { return }
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("CrashDiagnostics", isDirectory: true))
        }
    }
}

/// Usage events from the tab shell: the screen shown, connection errors, and on each return to the foreground the
/// day's `active` and the setup.
struct NodexTelemetryModifier: ViewModifier {
    let tab: RootTab
    let viewModel: AppViewModel
    let theme: Int
    @Environment(\.scenePhase) private var scenePhase
    /// A scene that iOS starts in the background shows nobody a screen.
    @State private var hasBeenActive = false

    /// The tab on screen, nil until the tabs are shown for the first time, so the one shown at launch counts too.
    private var shownTab: RootTab? { hasBeenActive && !viewModel.servers.isEmpty ? tab : nil }

    func body(content: Content) -> some View {
        content
            .onChange(of: shownTab) { _, shown in
                if let shown { NodexTelemetry.recordScreen(shown) }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                if phase == .active { hasBeenActive = true }
            }
            .onChange(of: viewModel.connectionState) { _, state in
                if case .error = state, !viewModel.isDemoMode { Telemetry.count(.error, "connection_failed") }
            }
            .onChange(of: scenePhase) { _, phase in
                guard phase == .active else { return }
                NodexTelemetry.sceneBecameActive()
                if !viewModel.isDemoMode { NodexTelemetry.recordSetup(servers: viewModel.servers, theme: theme) }
            }
    }
}
