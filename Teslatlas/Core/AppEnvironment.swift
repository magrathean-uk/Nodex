//
//  AppEnvironment.swift
//  Teslatlas
//
//  Central app environment with all services

import Foundation
import SwiftUI
import MapKit

/// Lightweight wrapper to surface errors in SwiftUI alerts without forcing existential `LocalizedError`.
struct AppAlertError: LocalizedError, Identifiable, Equatable {
    let id = UUID()
    let message: String
    let recoverySuggestionText: String?
    
    var errorDescription: String? { message }
    var recoverySuggestion: String? { recoverySuggestionText }
}

@MainActor
@Observable
final class AppEnvironment {
    static let shared = AppEnvironment()
    
    let persistence: PersistenceController
    let subscriptionManager: SubscriptionManager
    let logService: LogService
    let unitsPreference: UnitsPreference
    let exportService: DataExportService
    
    var syncManager: SyncManager?
    var hasCompletedOnboarding: Bool
    var dbConfiguration: TeslaMateDBClient.DBConfiguration?
    var dbPool: TeslaMatePostgresPool?
    var isMapVisible: Bool = false
    var isAppActive: Bool = true

    // Global Error State
    var activeError: AppAlertError?
    var showError: Bool = false

    private var mapWarmupTask: Task<Void, Never>?
    private var foregroundWarmupTask: Task<Void, Never>?
    private var postMapWarmupTask: Task<Void, Never>?
    private let mapWarmupCooldown: TimeInterval = 6 * 60 * 60
    private let foregroundWarmupCooldown: TimeInterval = 12 * 60 * 60
    private let mapWarmupKey = "mapWarmup.lastRun"
    private let foregroundWarmupKey = "mapWarmup.foreground.lastRun"
    
    private init() {
        self.persistence = PersistenceController.shared
        self.subscriptionManager = SubscriptionManager.shared
        self.logService = LogService.shared
        self.unitsPreference = UnitsPreference.shared
        self.unitsPreference.applyRegionDefaultsIfNeeded()
        if let cachedSettings = GlobalSettingsStore.load() {
            self.unitsPreference.apply(globalSettings: cachedSettings)
        }
        self.exportService = DataExportService(persistence: persistence)
        
        // Load onboarding status
        self.hasCompletedOnboarding = UserDefaults.standard.bool(forKey: "hasCompletedOnboarding")
        loadConfigurations()
    }
    
    private func loadConfigurations() {
        let keychain = KeychainManager.shared
        let service = "com.teslatlas.config"
        
        // Try load DB Config from Keychain
        if let config = try? keychain.load(service: service, account: "dbConfig", type: TeslaMateDBClient.DBConfiguration.self) {
            self.dbConfiguration = config
            self.initializeSyncManager(with: config)
        }
        // Legacy: Load from UserDefaults and migrate
        else {
            if let configData = UserDefaults.standard.data(forKey: "dbConfiguration"),
               let config = try? JSONDecoder().decode(TeslaMateDBClient.DBConfiguration.self, from: configData) {
                self.dbConfiguration = config
                self.initializeSyncManager(with: config)
                try? keychain.save(config, service: service, account: "dbConfig")
                UserDefaults.standard.removeObject(forKey: "dbConfiguration")
            }
        }
    }
    
    func initializeSyncManager(with config: TeslaMateDBClient.DBConfiguration) {
        let pool = TeslaMatePostgresPool(configuration: config)
        self.dbPool = pool
        let dbClient = TeslaMateDBClient(configuration: config, pool: pool)
        let syncManager = SyncManager(dataSource: dbClient, persistence: persistence)
        self.syncManager = syncManager
        self.dbConfiguration = config
        
        // Persist config to Keychain
        try? KeychainManager.shared.save(config, service: "com.teslatlas.config", account: "dbConfig")
    }
    
    func completeOnboarding() {
        hasCompletedOnboarding = true
        UserDefaults.standard.set(true, forKey: "hasCompletedOnboarding")
    }
    
    func resetOnboarding() {
        hasCompletedOnboarding = false
        dbConfiguration = nil
        dbPool = nil
        syncManager = nil
        UserDefaults.standard.set(false, forKey: "hasCompletedOnboarding")
        
        let keychain = KeychainManager.shared
        let service = "com.teslatlas.config"
        try? keychain.delete(service: service, account: "dbConfig")
        
        // Also clean legacy
        UserDefaults.standard.removeObject(forKey: "dbConfiguration")
    }

    func resetApp() async {
        try? await persistence.clearAllData()
        clearLocalCaches()
        logService.clearLogs()
        logService.isEnabled = false

        if let bundleIdentifier = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleIdentifier)
            UserDefaults.standard.synchronize()
        }

        resetOnboarding()
        unitsPreference.resetToDefaults()
        UserDefaults.standard.removeObject(forKey: "vehicleConfiguration")
    }

    func setMapVisible(_ visible: Bool) {
        guard isMapVisible != visible else { return }
        isMapVisible = visible
        if visible {
            mapWarmupTask?.cancel()
            postMapWarmupTask?.cancel()
        } else {
            if !startPostMapWarmup() {
                scheduleMapWarmupIfNeeded()
            }
        }
    }

    func setAppActive(_ active: Bool) {
        isAppActive = active
        if !active {
            postMapWarmupTask?.cancel()
            postMapWarmupTask = nil
        }
    }

    func cancelMapWarmup() {
        mapWarmupTask?.cancel()
    }

    func cancelForegroundWarmup() {
        foregroundWarmupTask?.cancel()
    }

    @discardableResult
    func startPostMapWarmup(forceWhenMapVisible: Bool = false) -> Bool {
        guard hasCompletedOnboarding else { return false }
        guard isAppActive else { return false }
        guard postMapWarmupTask == nil || postMapWarmupTask?.isCancelled == true else { return false }
        guard canRunAggressiveWarmup() else { return false }
        if !forceWhenMapVisible, isMapVisible { return false }
        mapWarmupTask?.cancel()
        foregroundWarmupTask?.cancel()
        let profile = warmupProfile()
        postMapWarmupTask = Task.detached(priority: profile.taskPriority) { [weak self] in
            guard let self else { return }
            await self.runPostMapWarmup(allowWhileMapVisible: forceWhenMapVisible, profile: profile)
            await MainActor.run {
                self.postMapWarmupTask = nil
            }
        }
        return true
    }

    func startConnectionWarmup() {
        guard mapWarmupTask == nil || mapWarmupTask?.isCancelled == true else { return }
        guard canRunWarmup() else { return }
        mapWarmupTask = Task.detached(priority: .background) { [weak self] in
            guard let self else { return }
            await self.runConnectionWarmup()
            await MainActor.run {
                self.mapWarmupTask = nil
            }
        }
    }

    func startForegroundWarmupIfNeeded() {
        guard hasCompletedOnboarding else { return }
        guard foregroundWarmupTask == nil || foregroundWarmupTask?.isCancelled == true else { return }
        let lastRun = UserDefaults.standard.object(forKey: foregroundWarmupKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(lastRun) > foregroundWarmupCooldown else { return }
        if ProcessInfo.processInfo.thermalState == .critical {
            return
        }
        foregroundWarmupTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await self.runForegroundWarmup()
            await MainActor.run {
                self.foregroundWarmupTask = nil
            }
        }
    }

    func scheduleMapWarmupIfNeeded() {
        guard hasCompletedOnboarding else { return }
        guard mapWarmupTask == nil || mapWarmupTask?.isCancelled == true else { return }
        guard canRunWarmup() else { return }
        let lastRun = UserDefaults.standard.object(forKey: mapWarmupKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(lastRun) > mapWarmupCooldown else { return }
        mapWarmupTask = Task.detached(priority: .background) { [weak self] in
            guard let self else { return }
            await self.runMapWarmup()
            await MainActor.run {
                self.mapWarmupTask = nil
            }
        }
    }

    private func runConnectionWarmup() async {
        guard let syncManager else { return }
        guard !isMapVisible else { return }
        await syncManager.prefetchTraceMapsLongRanges()
        if Task.isCancelled { return }
    }

    private func runForegroundWarmup() async {
        guard let syncManager else { return }
        let profile = warmupProfile()

        // PHASE 4: Time-based smart prefetch runs first for likely destinations
        await syncManager.performSmartTimePrefetch()
        if Task.isCancelled { return }

        await syncManager.prefetchTraceMapsLongRanges(yieldDelayNanoseconds: profile.traceDelay)
        if Task.isCancelled { return }
        if profile.enableLocalRoutes {
            await syncManager.prefetchLocalRouteTilesLongRanges(yieldDelayNanoseconds: profile.localDelay)
            await prefetchSavedTripsRegions()
        }
        if Task.isCancelled { return }
        if profile.enableHotspots {
            let now = Date()
            if let start = Calendar.current.date(byAdding: .year, value: -1, to: now) {
                await syncManager.prefetchHotspotTilesFromCache(
                    from: start,
                    to: now,
                    yieldDelayNanoseconds: profile.localDelay
                )
            }
        }
        if Task.isCancelled { return }
        UserDefaults.standard.set(Date(), forKey: foregroundWarmupKey)
    }

    private func runMapWarmup() async {
        guard let syncManager else { return }
        guard !isMapVisible else { return }

        let profile = warmupProfile()
        await syncManager.prefetchTraceMapsLongRanges(yieldDelayNanoseconds: profile.traceDelay)
        if Task.isCancelled { return }
        guard !isMapVisible else { return }

        if profile.enableLocalRoutes {
            await syncManager.prefetchLocalRouteTilesLongRanges(yieldDelayNanoseconds: profile.localDelay)
            await prefetchSavedTripsRegions()
        }
        if Task.isCancelled { return }
        UserDefaults.standard.set(Date(), forKey: mapWarmupKey)
    }

    private func runPostMapWarmup(allowWhileMapVisible: Bool, profile: WarmupProfile) async {
        guard let syncManager else { return }
        if !allowWhileMapVisible, isMapVisible { return }

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await syncManager.prefetchTraceMapsLongRanges(yieldDelayNanoseconds: profile.traceDelay)
            }
            if profile.enableHotspots {
                group.addTask {
                    let now = Date()
                    if let start = Calendar.current.date(byAdding: .year, value: -1, to: now) {
                        await syncManager.prefetchHotspotTilesFromCache(
                            from: start,
                            to: now,
                            yieldDelayNanoseconds: profile.localDelay
                        )
                    }
                }
            }
            await group.waitForAll()
        }

        if Task.isCancelled { return }
        if !allowWhileMapVisible, isMapVisible { return }
        if profile.enableLocalRoutes {
            await syncManager.prefetchLocalRouteTilesLongRanges(yieldDelayNanoseconds: profile.localDelay)
            await prefetchSavedTripsRegions()
        }
    }

    private func canRunWarmup() -> Bool {
        let processInfo = ProcessInfo.processInfo
        if processInfo.isLowPowerModeEnabled {
            return false
        }
        let thermalState = processInfo.thermalState
        return thermalState != .serious && thermalState != .critical
    }

    private func canRunAggressiveWarmup() -> Bool {
        ProcessInfo.processInfo.thermalState != .critical
    }

    private func prefetchSavedTripsRegions() async {
        guard let syncManager else { return }
        await prefetchSavedTripsRegion(spanDays: 180, syncManager: syncManager)
        await prefetchSavedTripsRegion(spanDays: 365, syncManager: syncManager)
    }

    private func prefetchSavedTripsRegion(spanDays: Int, syncManager: SyncManager) async {
        let carId = UserDefaults.standard.integer(forKey: "selectedCarId")
        guard let region = MapRegionStorage.load(
            scope: MapRegionStorage.tripsTraceScope,
            carId: carId,
            spanDays: spanDays
        ) else { return }
        let now = Date()
        guard let start = Calendar.current.date(byAdding: .day, value: -spanDays, to: now) else { return }
        let bounds = LocalRouteConfig.bounds(for: region).clamped()
        let config = LocalRouteConfig.renderConfig(for: region.span, spanDays: spanDays, quality: .full)
        let regionKey = LocalRouteConfig.regionKey(for: region)
        let cacheKey = LocalRouteConfig.cacheKey(for: regionKey)
        _ = try? await syncManager.fetchLocalRouteRender(
            from: start,
            to: now,
            bounds: bounds,
            maxDrives: config.maxDrives,
            maxPoints: config.maxPoints,
            regionKey: cacheKey,
            minDistanceMeters: config.minDistanceMeters
        )
    }

    private struct WarmupProfile {
        let traceDelay: UInt64?
        let localDelay: UInt64?
        let enableHotspots: Bool
        let enableLocalRoutes: Bool
        let taskPriority: TaskPriority
    }

    private func warmupProfile() -> WarmupProfile {
        let memoryGB = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0
        let cores = ProcessInfo.processInfo.activeProcessorCount

        if memoryGB < 4.5 || cores <= 4 {
            return WarmupProfile(
                traceDelay: 180_000_000,
                localDelay: 220_000_000,
                enableHotspots: false,
                enableLocalRoutes: false,
                taskPriority: .utility
            )
        }

        if memoryGB < 6.5 || cores <= 6 {
            return WarmupProfile(
                traceDelay: 120_000_000,
                localDelay: 160_000_000,
                enableHotspots: true,
                enableLocalRoutes: true,
                taskPriority: .utility
            )
        }

        return WarmupProfile(
            traceDelay: nil,
            localDelay: nil,
            enableHotspots: true,
            enableLocalRoutes: true,
            taskPriority: .userInitiated
        )
    }

    private func clearLocalCaches() {
        let fileManager = FileManager.default
        if let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let names = [
                "teslatlas-trace-cache",
                "teslatlas-local-route-cache",
                "teslatlas-local-route-render-cache"
            ]
            for name in names {
                let url = caches.appendingPathComponent(name)
                try? fileManager.removeItem(at: url)
            }
        }
        let temp = fileManager.temporaryDirectory
        if let contents = try? fileManager.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil) {
            for url in contents where url.lastPathComponent.hasPrefix("teslatlas") {
                try? fileManager.removeItem(at: url)
            }
        }
    }
    
    func setError(_ error: Error) {
        if let localized = error as? LocalizedError {
            activeError = AppAlertError(
                message: localized.errorDescription ?? String(localized: "Something went wrong", locale: AppLocalization.locale),
                recoverySuggestionText: localized.recoverySuggestion
            )
        } else {
            activeError = AppAlertError(
                message: error.localizedDescription,
                recoverySuggestionText: nil
            )
        }
        showError = true
    }
}

struct AppEnvironmentKey: EnvironmentKey {
    static let defaultValue = AppEnvironment.shared
}

extension EnvironmentValues {
    var appEnvironment: AppEnvironment {
        get { self[AppEnvironmentKey.self] }
        set { self[AppEnvironmentKey.self] = newValue }
    }
}
