import SwiftData
import SwiftUI

@main
@MainActor
struct NodexApp: App {
    let container = DataContainer.shared
    @State private var viewModel: AppViewModel

    init() {
        let viewModel = AppViewModel()
        _viewModel = State(initialValue: viewModel)

        let context = container.mainContext
        DataMigration.migrateIfNeeded(context: context)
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
}
