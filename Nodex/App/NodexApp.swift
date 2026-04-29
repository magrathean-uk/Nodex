import SwiftData
import SwiftUI
#if canImport(Sentry)
import Sentry
#endif

@main
@MainActor
struct NodexApp: App {
    let container = DataContainer.shared
    @State private var viewModel: AppViewModel

    init() {
        UITestBootstrap.prepareProcess()
        Self.startSentryIfConfigured()

        let context = container.mainContext
        DataMigration.migrateIfNeeded(context: context)
        UITestBootstrap.resetPersistentStateIfNeeded(using: container)

        let viewModel = AppViewModel()
        _viewModel = State(initialValue: viewModel)

        viewModel.setModelContext(context)
        MetricsStore.shared.setModelContext(context)
        KnownHostsStore.shared.configure(context: context)
        SSHKeyStore.shared.configure(context: context)
    }

    var body: some Scene {
        WindowGroup {
            ContentGate()
                .environment(viewModel)
                .environmentObject(SubscriptionManager.shared)
                .environment(HostKeyPromptCenter.shared)
                .modelContainer(container)
        }
    }

    private static func startSentryIfConfigured() {
        #if canImport(Sentry)
        guard Foundation.ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else {
            return
        }

        let rawDSN = (Bundle.main.object(forInfoDictionaryKey: "SENTRY_DSN") as? String)
            ?? Foundation.ProcessInfo.processInfo.environment["SENTRY_DSN"]
            ?? ""
        let dsn = rawDSN.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines)
        guard dsn.isEmpty == false else {
            return
        }

        SentrySDK.start { options in
            options.dsn = dsn
            options.debug = false
            options.enableSwizzling = false
            options.sendDefaultPii = false
            options.tracesSampleRate = 0.1
            options.profilesSampleRate = 0.01
        }
        #endif
    }
}
