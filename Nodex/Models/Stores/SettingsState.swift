import Foundation

/// SettingsState provides a simplified interface to AppViewModel for settings-related views.
/// It acts as a thin wrapper that delegates all operations to the main AppViewModel.
@Observable @MainActor
final class SettingsState {
    private let viewModel: AppViewModel
    
    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }
    
    // MARK: - Computed Properties (observe changes from ViewModel)
    
    var servers: [HostConfig] {
        viewModel.servers
    }
    
    var selectedServerID: UUID? {
        get { viewModel.selectedServerID }
        set { viewModel.selectedServerID = newValue }
    }
    
    var connectionState: ConnectionState {
        viewModel.connectionState
    }
    
    var autoConnect: Bool {
        get { viewModel.autoConnect }
        set { viewModel.autoConnect = newValue }
    }

    var isDemoMode: Bool {
        viewModel.isDemoMode
    }

    var favoriteServerIDs: Set<UUID> {
        viewModel.favoriteServerIDs
    }

    var serversSortedForSwitcher: [HostConfig] {
        viewModel.serversSortedForSwitcher
    }

    var demoServerID: UUID {
        AppViewModel.demoServerConfig.id
    }
    
    // MARK: - Actions
    
    func setAutoConnect(_ value: Bool) {
        viewModel.autoConnect = value
    }

    func addServer(_ server: HostConfig) {
        viewModel.addServer(server)
    }

    func updateServer(_ server: HostConfig) {
        viewModel.updateServer(server)
    }

    func deleteServer(_ id: UUID) {
        viewModel.deleteServer(id)
    }

    func selectServer(_ id: UUID) {
        viewModel.selectServer(id)
    }

    func isFavoriteServer(_ id: UUID) -> Bool {
        viewModel.isFavoriteServer(id)
    }

    func toggleFavoriteServer(_ id: UUID) {
        viewModel.toggleFavoriteServer(id)
    }

    func connect(assumeConnected: Bool = false, preservePrefetch: Bool = false) async {
        await viewModel.connect(assumeConnected: assumeConnected, preservePrefetch: preservePrefetch)
    }

    func disconnect() {
        viewModel.disconnect()
    }

    func serverPowerAction(_ action: ServerPowerAction, sudoPassword: String) async -> QuickActionResult {
        await viewModel.serverPowerAction(action, sudoPassword: sudoPassword)
    }

    func getSudoPassword() async -> String? {
        await viewModel.getSudoPassword()
    }

    func resetAppData() {
        viewModel.resetAppData()
    }

    func disableDemoMode() {
        viewModel.disableDemoMode(removeDemoServer: true)
    }
}
