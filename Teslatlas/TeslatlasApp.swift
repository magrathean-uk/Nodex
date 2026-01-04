//
//  TeslatlasApp.swift
//  Teslatlas
//

import SwiftUI
import SwiftData
import BackgroundTasks

@main
struct TeslatlasApp: App {
    @State private var appEnvironment = AppEnvironment.shared
    @State private var subscriptionManager = SubscriptionManager.shared
    @State private var logService = LogService.shared

    init() {
        // Register background tasks for cache refresh
        let appEnv = AppEnvironment.shared
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: "com.teslatlas.cache.refresh",
            using: nil
        ) { task in
            handleBackgroundCacheRefresh(task: task as! BGProcessingTask, appEnvironment: appEnv)
        }
    }

    var body: some Scene {
        WindowGroup {
            RootSwitchView()
                .environment(appEnvironment)
                .environment(subscriptionManager)
                .environment(logService)
                .modelContainer(appEnvironment.persistence.container)
        }
    }

}



private func handleBackgroundCacheRefresh(task: BGProcessingTask, appEnvironment: AppEnvironment) {
    // Schedule next refresh (daily at 2 AM)
    scheduleBackgroundCacheRefresh()

    let workTask = Task {
        // Only run if device is charging
        guard UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full else {
            task.setTaskCompleted(success: false)
            return
        }

        // Perform background cache warmup
        await appEnvironment.syncManager?.performBackgroundCacheWarmup()
        task.setTaskCompleted(success: true)
    }

    task.expirationHandler = {
        workTask.cancel()
    }
}

private func scheduleBackgroundCacheRefresh() {
    let request = BGProcessingTaskRequest(identifier: "com.teslatlas.cache.refresh")
    request.requiresNetworkConnectivity = false
    request.requiresExternalPower = true  // Only when charging

    // Schedule for 2 AM tomorrow
    let calendar = Calendar.current
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: Date()),
       let scheduledTime = calendar.date(bySettingHour: 2, minute: 0, second: 0, of: tomorrow) {
        request.earliestBeginDate = scheduledTime
    }

    try? BGTaskScheduler.shared.submit(request)
}

private struct RootSwitchView: View {
    @Environment(AppEnvironment.self) private var appEnvironment
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var appEnvironment = appEnvironment
        @Bindable var unitsPreference = appEnvironment.unitsPreference
        let selectedLocale = AppLocalization.locale

        Group {
            if appEnvironment.hasCompletedOnboarding {
                RootTabView()
            } else {
                OnboardingFlow()
            }
        }
        .environment(\.locale, selectedLocale)
        .environment(\.layoutDirection, AppLocalization.layoutDirection)
        .preferredColorScheme(unitsPreference.appTheme.colorScheme)
        .onChange(of: scenePhase) { _, newPhase in
            switch newPhase {
            case .active:
                appEnvironment.setAppActive(true)
                appEnvironment.scheduleMapWarmupIfNeeded()
                appEnvironment.startForegroundWarmupIfNeeded()
            default:
                appEnvironment.setAppActive(false)
                appEnvironment.cancelMapWarmup()
                appEnvironment.cancelForegroundWarmup()
            }
        }
    }

}
