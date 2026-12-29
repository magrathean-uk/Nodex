import Foundation
import NodexCore

/// SettingsState provides a simplified interface to AppViewModel for settings-related views.
/// It acts as a thin wrapper that delegates all operations to the main AppViewModel.
@Observable @MainActor
final class SettingsState {
    private let viewModel: AppViewModel

    /// Set when a server screen went away with unsaved changes; Settings shows it until it is dismissed or a
    /// server screen is on show again.
    var serverEditNotice: String?
    
    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }
    
    // MARK: - Computed Properties (observe changes from ViewModel)
    
    var servers: [HostConfig] {
        viewModel.servers
    }
    
    /// The saved profile a power command runs on (the same one `serverPowerAction` uses).
    var powerTargetName: String { viewModel.hostConfig.displayName }

    /// The ID of that same profile; a power confirmation captures it next to the name.
    var powerTargetID: UUID { viewModel.hostConfig.id }

    /// The active profile a snippet is typed on; its confirmation captures both.
    var snippetTargetName: String { viewModel.hostConfig.displayName }
    var snippetTargetID: UUID { viewModel.hostConfig.id }

    var selectedServerID: UUID? {
        get { viewModel.selectedServerID }
        set { viewModel.selectedServerID = newValue }
    }

    var pendingServerDetailID: UUID? {
        get { viewModel.pendingServerDetailID }
        set { viewModel.pendingServerDetailID = newValue }
    }

    var pendingSettingsToolRoute: AppViewModel.SettingsToolRoute? {
        get { viewModel.pendingSettingsToolRoute }
        set { viewModel.pendingSettingsToolRoute = newValue }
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

    var savedLogSearches: [SavedLogSearch] {
        viewModel.savedLogSearches()
    }

    var serversSortedForSwitcher: [HostConfig] {
        viewModel.serversSortedForSwitcher
    }

    var serverSectionsForSwitcher: [ServerGroupSection] {
        viewModel.serverSectionsForSwitcher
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

    /// Nil when the server could not be saved: nothing was added then.
    func addServer(_ result: ServerSetupResult) -> ServerAddFlowDecision? {
        guard viewModel.addServer(result.server) else { return nil }
        let connectionIssue = viewModel.connectionIssue(for: result.server)
        let decision = ServerAddFlowPolicy.decision(
            for: result,
            autoConnect: viewModel.autoConnect,
            connectionIssue: connectionIssue,
            isDemoMode: viewModel.isDemoMode
        )
        if decision.shouldOpenSettings {
            viewModel.shouldNavigateToSettings = true
        }
        return decision
    }

    /// Saves only the named fields of the server, onto its row as saved now. False when the server is
    /// gone or could not be saved.
    @discardableResult
    func updateServerFields(_ id: UUID, _ changes: [ServerFieldChange]) -> Bool {
        viewModel.updateServerFields(id, changes)
    }

    /// The server detail screen's save, the one settings path that may change the server's
    /// credential references. `finish` finalizes the staged credentials on success or discards them on failure.
    func commitServerCredentials(
        _ attempt: ServerSettingsSaveResult, finish: (Bool) -> ServerSettingsSaveResult?
    ) -> ServerSettingsSaveResult? {
        var result: ServerSettingsSaveResult?
        let rowSaved = viewModel.commitServerCredentials(attempt.server) {
            let finished = finish(true)
            result = finished
            return (
                secretChanged: finished?.secretChanged == true,
                sudoChanged: finished?.sudoChanged == true,
                signInIncomplete: finished?.problems.contains(where: \.keepsEarlierSignIn) ?? true
            )
        }
        return rowSaved ? result : finish(false)
    }

    /// False when the server was not deleted; nothing else changed then.
    @discardableResult
    func deleteServer(_ id: UUID) -> Bool {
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

    func savedLogSearches(for kind: SavedLogSearchKind) -> [SavedLogSearch] {
        viewModel.savedLogSearches(kind: kind)
    }

    func saveLogSearch(_ savedSearch: SavedLogSearch) {
        viewModel.saveLogSearch(savedSearch)
    }

    func deleteLogSearch(_ id: UUID) {
        viewModel.deleteLogSearch(id)
    }

    func connect(assumeConnected: Bool = false, preservePrefetch: Bool = false, releasingHoldFor tapped: UUID? = nil) async {
        await viewModel.connect(
            assumeConnected: assumeConnected, preservePrefetch: preservePrefetch, releasingHoldFor: tapped)
    }

    func disconnect() {
        viewModel.disconnect()
    }

    func serverPowerAction(
        _ action: ServerPowerAction, expectedServerID: UUID, sudoPassword: String, passwordIsTyped: Bool
    ) async -> QuickActionResult {
        await viewModel.serverPowerAction(
            action, expectedServerID: expectedServerID, sudoPassword: sudoPassword, passwordIsTyped: passwordIsTyped)
    }

    /// The service, container or power action that waits for its outcome on this server.
    func runningAction(on serverID: UUID) -> RunningAction? {
        viewModel.runningActions.action(on: serverID)
    }

    func tmuxSessionName(for server: HostConfig) -> String {
        viewModel.tmuxSessionName(for: server)
    }

    func setTmuxWorkspaceEnabled(_ enabled: Bool, expectedServerID: UUID) async -> QuickActionResult {
        await viewModel.setTmuxWorkspaceEnabled(enabled, expectedServerID: expectedServerID)
    }

    func captureTmuxWorkspace(lines: Int = 2000) async -> QuickActionResult {
        await viewModel.captureTmuxWorkspace(lines: lines)
    }

    func sendToTmuxWorkspace(_ text: String, expectedServerID: UUID) async -> QuickActionResult {
        await viewModel.sendToTmuxWorkspace(text, expectedServerID: expectedServerID)
    }

    /// Whether a text inserted earlier may still be on the active server's command line.
    var tmuxMayHoldInsertedText: Bool {
        viewModel.tmuxInsertedServerIDs.contains(viewModel.hostConfig.id)
    }

    func pressEnterInTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        await viewModel.pressEnterInTmuxWorkspace(expectedServerID: expectedServerID)
    }

    func interruptTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        await viewModel.interruptTmuxWorkspace(expectedServerID: expectedServerID)
    }

    func killTmuxWorkspace(expectedServerID: UUID) async -> QuickActionResult {
        await viewModel.killTmuxWorkspace(expectedServerID: expectedServerID)
    }

    /// Insert-only snippets are typed without Enter, and only on `tappedOn`, the server that was active at the tap:
    /// this call can start after a switch. A send-with-confirmation snippet is never sent from the tap: it runs only
    /// when `confirmedFor` is the active server's ID, the one its confirmation named.
    func runSnippet(
        _ snippet: QuickCommandSnippet, tappedOn tappedID: UUID? = nil, confirmedFor serverID: UUID? = nil
    ) async -> QuickActionResult {
        switch snippet.mode {
        case .insertOnly:
            // Without a saved server the active one is a placeholder with a new ID at each read.
            guard !viewModel.servers.isEmpty else { return .failure("No server is configured. Nothing was sent.") }
            guard let tappedID, PowerExecutionGuard.allows(expected: tappedID, active: viewModel.hostConfig.id) else {
                return .failure(PowerExecutionGuard.refusal)
            }
            return await viewModel.sendToTmuxWorkspace(snippet.command, submit: false, expectedServerID: tappedID)
        case .sendWithConfirmation:
            guard let serverID, serverID == viewModel.hostConfig.id else {
                return .failure("Not sent: confirm the snippet on the server it names.")
            }
            return await viewModel.sendToTmuxWorkspace(snippet.command, submit: true)
        }
    }

    func importSSHConfigHosts(_ candidates: [SSHConfigHostCandidate]) -> SSHConfigImportSummary {
        viewModel.importSSHConfigHosts(candidates)
    }

    func evaluateHealthRulesOutcome(_ rules: [HealthRule]) async -> ForegroundHealthOutcome? {
        await viewModel.evaluateHealthRulesOutcome(rules)
    }

    func isBackgroundAlertsEnabled(for serverID: UUID?) -> Bool {
        viewModel.isBackgroundAlertsEnabled(for: serverID)
    }

    func backgroundChecksDependOnNetwork(for serverID: UUID?) -> Bool {
        viewModel.backgroundChecksDependOnNetwork(for: serverID)
    }

    func alertsWhenPrivateHostIsSilent(for serverID: UUID?) -> Bool {
        viewModel.alertsWhenPrivateHostIsSilent(for: serverID)
    }

    func setAlertsWhenPrivateHostIsSilent(_ enabled: Bool, for serverID: UUID?) {
        viewModel.setAlertsWhenPrivateHostIsSilent(enabled, for: serverID)
    }

    func createSupportBundle(includeDocker: Bool, includeJournal: Bool) async throws -> URL {
        try await viewModel.createSupportBundle(includeDocker: includeDocker, includeJournal: includeJournal)
    }

    func localDiagnosticsReport() async -> String {
        await viewModel.localDiagnosticsReport()
    }

    func fetchLogExplorer(_ request: LogExplorerRequest) async -> QuickActionResult {
        await viewModel.fetchLogExplorer(request)
    }

    func fetchProcessInspector(sort: NodexCore.ProcessSort, limit: Int) async -> QuickActionResult {
        await viewModel.fetchProcessInspector(sort: sort, limit: limit)
    }

    func fetchStorageHealth() async -> QuickActionResult {
        await viewModel.fetchStorageHealth()
    }

    func fetchSecurityUpdateReport() async -> QuickActionResult {
        await viewModel.fetchSecurityUpdateReport()
    }

    func fetchAutoDiscoveryReport() async -> QuickActionResult {
        await viewModel.fetchAutoDiscoveryReport()
    }

    func runUptimeChecks(_ checks: [UptimeCheck]) async -> QuickActionResult {
        await viewModel.runUptimeChecks(checks)
    }

    func fetchIntegrationMetrics() async -> QuickActionResult {
        await viewModel.fetchIntegrationMetrics()
    }

    func anomalyReport() -> QuickActionResult {
        viewModel.anomalyReport()
    }

    func getSudoPassword() async -> String? {
        await viewModel.getSudoPassword()
    }

    func sudoPromptNotice(afterRejection: Bool = false) async -> String? {
        await viewModel.sudoPromptNotice(afterRejection: afterRejection)
    }

    func resetAppData() {
        viewModel.resetAppData()
    }

    func disableDemoMode() {
        viewModel.disableDemoMode(removeDemoServer: true)
    }
}
