//
//  NotificationManager.swift
//  Nodex
//

import Foundation
import Combine
import UserNotifications
import SwiftUI

// MARK: - Notification Manager

@MainActor
class NotificationManager: ObservableObject {
    static let shared = NotificationManager()
    
    @Published var isAuthorized = false
    @Published var pendingNotifications: Int = 0
    @AppStorage("notifications.enabled") var notificationsEnabled = false
    @AppStorage("notifications.criticalOnly") var criticalOnly = false
    @AppStorage("notifications.cpuThreshold") var cpuThreshold = 90.0
    @AppStorage("notifications.memoryThreshold") var memoryThreshold = 90.0
    @AppStorage("notifications.diskThreshold") var diskThreshold = 95.0
    
    private var notifiedAlerts: Set<String> = []
    private let notificationCenter = UNUserNotificationCenter.current()
    
    private init() {
        Task {
            await checkAuthorizationStatus()
        }
    }
    
    // MARK: - Authorization
    
    func requestAuthorization() async -> Bool {
        do {
            let granted = try await notificationCenter.requestAuthorization(options: [.alert, .sound, .badge])
            await MainActor.run {
                isAuthorized = granted
                if granted {
                    notificationsEnabled = true
                }
            }
            return granted
        } catch {
            debugPrint("Notification authorization failed: \(error.localizedDescription)")
            return false
        }
    }
    
    func checkAuthorizationStatus() async {
        let settings = await notificationCenter.notificationSettings()
        await MainActor.run {
            isAuthorized = settings.authorizationStatus == .authorized
        }
    }
    
    // MARK: - Alert Notifications
    
    func processAlerts(_ alerts: [AlertItem], serverName: String) {
        guard notificationsEnabled && isAuthorized else { return }
        
        for alert in alerts {
            // Skip if already notified
            let alertKey = "\(alert.id)-\(alert.firstSeen.timeIntervalSince1970)"
            guard !notifiedAlerts.contains(alertKey) else { continue }
            
            // Check if we should notify based on severity
            if criticalOnly && alert.severity != .critical {
                continue
            }
            
            // Skip resolved alerts
            if alert.isResolved {
                continue
            }
            
            sendNotification(for: alert, serverName: serverName)
            notifiedAlerts.insert(alertKey)
            
            // Limit stored keys to prevent memory bloat
            if notifiedAlerts.count > 500 {
                notifiedAlerts = Set(notifiedAlerts.suffix(250))
            }
        }
    }
    
    func processMetrics(cpu: Double, memory: Double, disk: Double, serverName: String) {
        guard notificationsEnabled && isAuthorized else { return }
        
        if cpu >= cpuThreshold {
            sendMetricAlert(
                title: "High CPU Usage",
                body: "\(serverName): CPU at \(Int(cpu))%",
                category: .cpu
            )
        }
        
        if memory >= memoryThreshold {
            sendMetricAlert(
                title: "High Memory Usage",
                body: "\(serverName): Memory at \(Int(memory))%",
                category: .memory
            )
        }
        
        if disk >= diskThreshold {
            sendMetricAlert(
                title: "Disk Space Low",
                body: "\(serverName): Disk at \(Int(disk))%",
                category: .disk
            )
        }
    }
    
    // MARK: - Send Notifications
    
    private func sendNotification(for alert: AlertItem, serverName: String) {
        let content = UNMutableNotificationContent()
        content.title = "\(serverName): \(alert.title)"
        content.body = alert.message
        content.sound = alert.severity == .critical ? .defaultCritical : .default
        content.badge = NSNumber(value: 1)
        
        // Category for actions
        content.categoryIdentifier = "ALERT"
        content.userInfo = [
            "alertId": alert.id.uuidString,
            "severity": alert.severity.rawValue,
            "category": alert.category.rawValue
        ]
        
        // Use alert ID to prevent duplicates
        let request = UNNotificationRequest(
            identifier: alert.id.uuidString,
            content: content,
            trigger: nil // Deliver immediately
        )
        
        Task {
            try? await notificationCenter.add(request)
        }
    }
    
    private func sendMetricAlert(title: String, body: String, category: AlertCategory) {
        // Rate limit: don't send the same metric alert more than once per 5 minutes
        let alertKey = "metric-\(category.rawValue)-\(title)"
        guard !notifiedAlerts.contains(alertKey) else { return }
        
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.categoryIdentifier = "METRIC_ALERT"
        
        let request = UNNotificationRequest(
            identifier: alertKey,
            content: content,
            trigger: nil
        )
        
        Task {
            try? await notificationCenter.add(request)
        }
        
        notifiedAlerts.insert(alertKey)
        
        // Remove metric alert key after 5 minutes
        Task {
            try? await Task.sleep(nanoseconds: 5 * 60 * 1_000_000_000)
            let _ = await MainActor.run {
                notifiedAlerts.remove(alertKey)
            }
        }
    }
    
    // MARK: - Badge Management
    
    func clearBadge() {
        notificationCenter.setBadgeCount(0) { _ in }
    }
    
    func updatePendingCount() async {
        let pending = await notificationCenter.pendingNotificationRequests()
        await MainActor.run {
            pendingNotifications = pending.count
        }
    }
    
    // MARK: - Notification Categories
    
    func setupNotificationCategories() {
        // Alert actions
        let viewAction = UNNotificationAction(
            identifier: "VIEW",
            title: "View",
            options: .foreground
        )
        
        let dismissAction = UNNotificationAction(
            identifier: "DISMISS",
            title: "Dismiss",
            options: .destructive
        )
        
        let alertCategory = UNNotificationCategory(
            identifier: "ALERT",
            actions: [viewAction, dismissAction],
            intentIdentifiers: [],
            options: []
        )
        
        let metricCategory = UNNotificationCategory(
            identifier: "METRIC_ALERT",
            actions: [viewAction, dismissAction],
            intentIdentifiers: [],
            options: []
        )
        
        notificationCenter.setNotificationCategories([alertCategory, metricCategory])
    }
}

// MARK: - Notification Settings View

struct NotificationSettingsView: View {
    @StateObject private var notificationManager = NotificationManager.shared
    @State private var showingAuthRequest = false
    
    var body: some View {
        Form {
            Section {
                Toggle("Enable Notifications", isOn: $notificationManager.notificationsEnabled)
                    .font(AppTypography.body)
                    .onChange(of: notificationManager.notificationsEnabled) { _, enabled in
                        if enabled && !notificationManager.isAuthorized {
                            Task {
                                _ = await notificationManager.requestAuthorization()
                            }
                        }
                    }
                
                if notificationManager.notificationsEnabled {
                    Toggle("Critical Alerts Only", isOn: $notificationManager.criticalOnly)
                        .font(AppTypography.body)
                }
            } header: {
                Text("Notifications")
            } footer: {
                if !notificationManager.isAuthorized && notificationManager.notificationsEnabled {
                    Text("Please enable notifications in iOS Settings to receive alerts.")
                        .font(AppTypography.caption)
                        .foregroundStyle(Color.semanticYellow)
                }
            }
            
            if notificationManager.notificationsEnabled {
                Section("Threshold Alerts") {
                    ThresholdSlider(
                        label: "CPU Usage",
                        value: $notificationManager.cpuThreshold,
                        unit: "%",
                        range: 50...100
                    )
                    
                    ThresholdSlider(
                        label: "Memory Usage",
                        value: $notificationManager.memoryThreshold,
                        unit: "%",
                        range: 50...100
                    )
                    
                    ThresholdSlider(
                        label: "Disk Usage",
                        value: $notificationManager.diskThreshold,
                        unit: "%",
                        range: 70...100
                    )
                }
            }
            
            Section {
                Button("Test Notification") {
                    sendTestNotification()
                }
                .font(AppTypography.body.weight(.medium))
                .disabled(!notificationManager.isAuthorized)
            }
        }
        .navigationTitle("Notifications")
        .onAppear {
            Task {
                await notificationManager.checkAuthorizationStatus()
                notificationManager.setupNotificationCategories()
            }
        }
    }
    
    private func sendTestNotification() {
        let content = UNMutableNotificationContent()
        content.title = "Test Notification"
        content.body = "Notifications are working correctly!"
        content.sound = .default
        
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil
        )
        
        UNUserNotificationCenter.current().add(request)
        HapticManager.success()
    }
}

// MARK: - Threshold Slider

private struct ThresholdSlider: View {
    let label: String
    @Binding var value: Double
    let unit: String
    let range: ClosedRange<Double>
    
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(label)
                    .font(AppTypography.body)
                Spacer()
                Text("\(Int(value))\(unit)")
                    .font(AppTypography.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            
            Slider(value: $value, in: range, step: 5)
                .tint(tintColor)
        }
        .padding(.vertical, 4)
    }
    
    private var tintColor: Color {
        switch value {
        case ..<75: return .semanticGreen
        case ..<90: return .semanticYellow
        default: return .semanticRed
        }
    }
}
