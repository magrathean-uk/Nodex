import SwiftUI
import SwiftData

@main
struct NodexApp: App {
    let container = DataContainer.shared
    @State private var viewModel = AppViewModel()
    
    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(viewModel)
                .modelContainer(container)
                .onAppear {
                    setupSwiftData()
                }
        }
    }
    
    private func setupSwiftData() {
        let context = container.mainContext
        
        // Run one-time migration from UserDefaults
        DataMigration.migrateIfNeeded(context: context)
        
        // Inject context into ViewModel and MetricsStore
        viewModel.setModelContext(context)
        MetricsStore.shared.setModelContext(context)
    }
}
