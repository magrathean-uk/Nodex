import Foundation
import NodexCore
import SwiftUI

extension AppViewModel {
    func loadSavedLogSearches() {
        guard
            let data = UserDefaults.standard.data(forKey: userDefaultsSavedLogSearchesKey),
            let decoded = try? JSONDecoder().decode([UUID: [SavedLogSearch]].self, from: data)
        else {
            savedLogSearchesByServerID = [:]
            return
        }
        savedLogSearchesByServerID = decoded
    }

    func saveSavedLogSearches() {
        guard let data = try? JSONEncoder().encode(savedLogSearchesByServerID) else { return }
        UserDefaults.standard.set(data, forKey: userDefaultsSavedLogSearchesKey)
    }

    func savedLogSearches(
        serverID: UUID? = nil,
        kind: SavedLogSearchKind? = nil
    ) -> [SavedLogSearch] {
        let effectiveServerID = serverID ?? selectedServerID
        guard let effectiveServerID else { return [] }
        let searches = savedLogSearchesByServerID[effectiveServerID] ?? []
        guard let kind else { return searches }
        return searches.filter { $0.kind == kind }
    }

    func saveLogSearch(_ savedSearch: SavedLogSearch, serverID: UUID? = nil, maxCount: Int = 12) {
        let effectiveServerID = serverID ?? selectedServerID
        guard let effectiveServerID else { return }
        let existing = savedLogSearchesByServerID[effectiveServerID] ?? []
        savedLogSearchesByServerID[effectiveServerID] = SavedLogSearchPolicy.upsert(
            savedSearch,
            into: existing,
            maxCount: maxCount
        )
        saveSavedLogSearches()
    }

    func deleteLogSearch(_ id: UUID, serverID: UUID? = nil) {
        let effectiveServerID = serverID ?? selectedServerID
        guard let effectiveServerID else { return }
        guard var searches = savedLogSearchesByServerID[effectiveServerID] else { return }
        searches.removeAll { $0.id == id }
        if searches.isEmpty {
            savedLogSearchesByServerID[effectiveServerID] = nil
        } else {
            savedLogSearchesByServerID[effectiveServerID] = searches
        }
        saveSavedLogSearches()
    }

    /// A deleted server's searches go with it.
    func removeSavedLogSearches(of serverID: UUID) {
        guard savedLogSearchesByServerID.removeValue(forKey: serverID) != nil else { return }
        saveSavedLogSearches()
    }

    /// Earlier versions left the health rules and log searches of a deleted server behind. They go only when
    /// every place that could still name their server was read.
    func removeSettingsOfMissingServers() {
        guard !serversLoadFailed, DataMigration.isComplete,
            !DataContainer.hasStoreSetAside(beside: DataContainer.defaultStoreURL)
        else { return }
        let serverIDs = Set(servers.map(\.id))
        HealthRuleStore.keepOnly(serverIDs)
        let kept = savedLogSearchesByServerID.filter { serverIDs.contains($0.key) }
        guard kept.count < savedLogSearchesByServerID.count else { return }
        savedLogSearchesByServerID = kept
        saveSavedLogSearches()
    }

    func fetchLogExplorer(_ request: LogExplorerRequest) async -> QuickActionResult {
        if isDemoMode {
            return .success("May 06 19:30:00 demo nginx[42]: upstream timeout\nMay 06 19:31:00 demo systemd[1]: nginx.service healthy")
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        let host = hostConfig
        let useRoot = journalUseRoot
        do {
            return .success(try await monitoringService.fetchLogExplorer(
                host: host,
                request: request,
                useRoot: useRoot,
                sudoPassword: await journalSudoPassword(on: host)
            ))
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    func fetchDockerLogExplorer(
        containerID: String,
        lines: Int,
        sinceMinutes: Int,
        search: String?,
        windowEnd: Date? = nil
    ) async -> QuickActionResult {
        if isDemoMode {
            return .success("2026-05-06T19:30:00Z demo container log line\n2026-05-06T19:31:00Z request ok")
        }
        guard connectionState == .connected else { return Self.toolNeedsConnection }
        let host = hostConfig
        let access = await containerAccess(for: containerID, on: host)
        do {
            return .success(try await monitoringService.fetchDockerLogExplorer(
                host: host,
                containerID: containerID,
                lines: lines,
                sinceMinutes: sinceMinutes,
                search: search,
                windowEnd: windowEnd,
                readsWholeWindow: true,
                access: access
            ))
        } catch {
            return .failure(error.localizedDescription)
        }
    }
}
