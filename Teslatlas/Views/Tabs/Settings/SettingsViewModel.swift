import SwiftUI
import SwiftData

@MainActor
@Observable
final class SettingsViewModel {
    enum ExportType {
        case drives, charges
    }

    @ObservationIgnored let appEnvironment: AppEnvironment
    @ObservationIgnored @Bindable var subscriptionManager: SubscriptionManager
    @ObservationIgnored @Bindable var logService: LogService
    @ObservationIgnored @Bindable var unitsPreference: UnitsPreference

    // MARK: - Persisted Preferences
    var cachePolicyRawValue: Int {
        didSet { UserDefaults.standard.set(cachePolicyRawValue, forKey: "cachePolicy") }
    }

    // MARK: - UI State
    var showingClearDataAlert = false
    var showingLogExport = false
    var logExportURL: URL?
    var isTestingConnection = false
    var isSyncing = false
    var refreshProgress: Double = 0.0
    var connectionMessage: String?
    var showConnectionAlert = false
    var showingVehicleConfig = false
    var isExporting = false
    var exportItems: [Any] = []
    var showingExportSheet = false
    var storageUsedBytes: Int64 = 0
    var isCalculatingStorage = false
    var isPruning = false
    var pruningMessage: String?
    var showingResetAppAlert = false
    var syncDiagnostics: SyncDiagnosticsSnapshot = SyncDiagnosticsStore.load()

    init(
        appEnvironment: AppEnvironment,
        subscriptionManager: SubscriptionManager,
        logService: LogService,
        unitsPreference: UnitsPreference
    ) {
        self.appEnvironment = appEnvironment
        self.subscriptionManager = subscriptionManager
        self.logService = logService
        self.unitsPreference = unitsPreference

        self.cachePolicyRawValue = UserDefaults.standard.object(forKey: "cachePolicy") as? Int ?? 1
    }

    convenience init() {
        self.init(
            appEnvironment: .shared,
            subscriptionManager: .shared,
            logService: .shared,
            unitsPreference: .shared
        )
    }

    // MARK: - Lifecycle
    func onAppear() async {
        await refreshStorageUsed()
        await applyCachePolicy(isInitialLoad: true)
        syncDiagnostics = SyncDiagnosticsStore.load()
    }

    // MARK: - Actions
    func testConnection() {
        guard let dbConfig = appEnvironment.dbConfiguration, !isTestingConnection else { return }
        isTestingConnection = true
        connectionMessage = nil

        Task {
            defer { isTestingConnection = false; showConnectionAlert = true }
            do {
                let client = TeslaMateDBClient(configuration: dbConfig, pool: appEnvironment.dbPool)
                let cars = try await client.fetchCars()
                guard !cars.isEmpty else {
                    connectionMessage = String(localized: "No cars found. Check your database.", locale: AppLocalization.locale)
                    return
                }
                connectionMessage = String(
                    format: String(localized: "Connected successfully (%lld car(s)).", locale: AppLocalization.locale),
                    Int64(cars.count)
                )
            } catch {
                connectionMessage = String(
                    format: String(localized: "Failed: %@", locale: AppLocalization.locale),
                    error.localizedDescription
                )
                appEnvironment.setError(error)
            }
        }
    }

    func refreshData() async {
        guard let syncManager = appEnvironment.syncManager else {
            connectionMessage = String(localized: "No sync source configured. Please re-run onboarding.", locale: AppLocalization.locale)
            showConnectionAlert = true
            return
        }
        isSyncing = true
        refreshProgress = 0.0
        defer { isSyncing = false }

        let progressTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let status = await syncManager.status
                if case .syncing(let progress) = status {
                    await MainActor.run {
                        self.refreshProgress = progress
                    }
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        do {
            try await syncManager.syncRecentData()
        } catch {
            appEnvironment.setError(error)
        }
        progressTask.cancel()
        refreshProgress = 0.0
        await refreshStorageUsed()
        syncDiagnostics = SyncDiagnosticsStore.load()
    }

    func rebuildCache() async {
        guard let syncManager = appEnvironment.syncManager else {
            connectionMessage = String(localized: "No sync source configured. Please re-run onboarding.", locale: AppLocalization.locale)
            showConnectionAlert = true
            return
        }
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await appEnvironment.persistence.clearAllData()
            try await syncManager.initialSync()
        } catch {
            appEnvironment.setError(error)
        }
        await refreshStorageUsed()
    }

    func clearLocalData() async {
        await appEnvironment.resetApp()
        await refreshStorageUsed()
    }

    func refreshStorageUsed() async {
        isCalculatingStorage = true
        defer { isCalculatingStorage = false }
        let storeURL = appEnvironment.persistence.container.configurations.first?.url
        let bytes = await Task.detached(priority: .utility) { () -> Int64 in
            guard let storeURL else { return 0 }
            return PersistenceController.computeAllocatedSize(at: storeURL)
        }.value
        storageUsedBytes = bytes
    }

    func applyCachePolicy(isInitialLoad: Bool = false) async {
        guard let policy = PersistenceController.CachePolicy(rawValue: cachePolicyRawValue) else { return }
        if !isInitialLoad {
            isPruning = true
            pruningMessage = String(localized: "Pruning old data", locale: AppLocalization.locale)
        }

        do {
            try await appEnvironment.persistence.pruneOldData(policy: policy)
            await refreshStorageUsed()
            isPruning = false
            pruningMessage = isInitialLoad ? nil : String(localized: "Done", locale: AppLocalization.locale)
        } catch {
            isPruning = false
            pruningMessage = nil
            appEnvironment.setError(error)
        }
    }

    func exportData(type: ExportType) {
        isExporting = true
        Task {
            do {
                let url: URL
                switch type {
                case .drives:
                    url = try await appEnvironment.exportService.exportDrivesCSV()
                case .charges:
                    url = try await appEnvironment.exportService.exportChargesCSV()
                }
                await MainActor.run {
                    exportItems = [url]
                    showingExportSheet = true
                    isExporting = false
                }
            } catch {
                await MainActor.run {
                    appEnvironment.setError(error)
                    isExporting = false
                }
            }
        }
    }

    func exportLogs() {
        if let url = logService.exportLogs() {
            logExportURL = url
            showingLogExport = true
        }
    }

    func resetOnboarding() {
        appEnvironment.resetOnboarding()
    }

    func selectCar(id: Int) {
        UserDefaults.standard.set(id, forKey: "selectedCarId")
        Task {
            await refreshStorageUsed()
            try? await appEnvironment.syncManager?.syncRecentData()
        }
    }

    func resetApp() async {
        await appEnvironment.resetApp()
        cachePolicyRawValue = 1
        await refreshStorageUsed()
    }
}
