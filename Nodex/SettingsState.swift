import Combine
import Foundation

@MainActor
final class SettingsState: ObservableObject {
    @Published var servers: [HostConfig] = []
    @Published var selectedServerID: UUID?
    @Published var connectionState: ConnectionState = .disconnected
    @Published var autoConnect: Bool = true

    private let viewModel: AppViewModel
    private var cancellables: Set<AnyCancellable> = []

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        self.servers = viewModel.servers
        self.selectedServerID = viewModel.selectedServerID
        self.connectionState = viewModel.connectionState
        self.autoConnect = viewModel.autoConnect
        bind()
    }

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

    func connect(assumeConnected: Bool = false, preservePrefetch: Bool = false) async {
        await viewModel.connect(assumeConnected: assumeConnected, preservePrefetch: preservePrefetch)
    }

    func disconnect() {
        viewModel.disconnect()
    }

    func serverPowerAction(_ action: ServerPowerAction, sudoPassword: String) async -> QuickActionResult {
        await viewModel.serverPowerAction(action, sudoPassword: sudoPassword)
    }

    private func bind() {
        viewModel.$servers
            .receive(on: RunLoop.main)
            .sink { [weak self] servers in
                self?.servers = servers
            }
            .store(in: &cancellables)

        viewModel.$selectedServerID
            .receive(on: RunLoop.main)
            .sink { [weak self] id in
                self?.selectedServerID = id
            }
            .store(in: &cancellables)

        viewModel.$connectionState
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.connectionState = state
            }
            .store(in: &cancellables)

        viewModel.$autoConnect
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.autoConnect = value
            }
            .store(in: &cancellables)
    }
}
