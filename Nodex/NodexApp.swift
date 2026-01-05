import SwiftUI
import SwiftData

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
    }
    
    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(viewModel)
                .environment(HostKeyPromptCenter.shared)
                .modelContainer(container)
        }
    }
}
