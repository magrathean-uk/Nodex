//
//  NotificationService.swift
//  Nodex
//
//  Local-notification surface for background health alerts. Local only — no
//  remote push, no push tokens, consistent with the agentless/no-backend
//  policy. Snooze and acknowledge ship as notification actions so alerts can
//  be managed without opening the app.
//

import Foundation
import NodexCore
import UserNotifications

@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationService()

    nonisolated static let alertCategoryID = "NODEX_BACKGROUND_ALERT"
    nonisolated static let snoozeActionID = "NODEX_ALERT_SNOOZE_1H"
    nonisolated static let acknowledgeActionID = "NODEX_ALERT_ACKNOWLEDGE"

    private nonisolated static let serverIDKey = "nodexServerID"
    private nonisolated static let ruleIDKey = "nodexRuleID"
    private nonisolated static let findingIDKey = "nodexFindingID"
    private nonisolated static let snoozeDuration: TimeInterval = 3600

    /// Must run before the app finishes launching so action taps that
    /// cold-start the process are delivered.
    func activate() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        // .authenticationRequired: suppressing an alert (snooze/acknowledge) must
        // need an unlocked device, so a bystander can't silence a monitored
        // server's alerts from the lock screen — consistent with App Lock.
        let snooze = UNNotificationAction(
            identifier: Self.snoozeActionID,
            title: "Snooze 1 Hour",
            options: [.authenticationRequired]
        )
        let acknowledge = UNNotificationAction(
            identifier: Self.acknowledgeActionID,
            title: "Acknowledge",
            options: [.authenticationRequired]
        )
        let category = UNNotificationCategory(
            identifier: Self.alertCategoryID,
            actions: [snooze, acknowledge],
            intentIdentifiers: []
        )
        center.setNotificationCategories([category])
    }

    func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }

    /// Whether iOS shows what the app posts. Permission can be withdrawn in iOS Settings at any time.
    func mayPost() async -> Bool {
        switch await authorizationStatus() {
        case .authorized, .provisional, .ephemeral: return true
        case .denied, .notDetermined: return false
        @unknown default: return true
        }
    }

    // MARK: - Posting

    nonisolated static func notificationIdentifier(serverID: UUID, findingID: String) -> String {
        "nodex-bg|\(serverID.uuidString)|\(findingID)"
    }

    /// False when the alert will not be shown, so that the caller does not count it as delivered.
    func postAlert(serverID: UUID, serverName: String, finding: HealthFinding) async -> Bool {
        guard await mayPost() else { return false }
        let content = UNMutableNotificationContent()
        content.title = serverName
        content.subtitle = finding.title
        content.body = finding.message
        content.sound = .default
        content.threadIdentifier = serverID.uuidString
        content.categoryIdentifier = Self.alertCategoryID
        content.interruptionLevel = Self.interruptionLevel(for: finding.severity)
        content.userInfo = [
            Self.serverIDKey: serverID.uuidString,
            Self.ruleIDKey: finding.ruleID.uuidString,
            Self.findingIDKey: finding.id,
        ]

        let request = UNNotificationRequest(
            identifier: Self.notificationIdentifier(serverID: serverID, findingID: finding.id),
            content: content,
            trigger: nil
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    func postRecovery(serverID: UUID, serverName: String, alert: FiringAlert) async {
        let content = UNMutableNotificationContent()
        content.title = serverName
        content.subtitle = "Recovered"
        // Neutral phrasing: alert.title is a finding name ("Expected port 443
        // is closed"), not a sentence subject, so don't append "is back…".
        content.body = "Resolved: \(alert.title)"
        content.threadIdentifier = serverID.uuidString
        content.interruptionLevel = .passive

        let request = UNNotificationRequest(
            // With the title: the rule for any failed service can recover for several services at once.
            identifier: "nodex-bg-recovered|\(serverID.uuidString)|\(alert.ruleID.uuidString)|\(alert.title)",
            content: content,
            trigger: nil
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    func clearDelivered(serverID: UUID, findingIDs: [String]) {
        guard !findingIDs.isEmpty else { return }
        let identifiers = findingIDs.map {
            Self.notificationIdentifier(serverID: serverID, findingID: $0)
        }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private static func interruptionLevel(for severity: HealthRuleSeverity) -> UNNotificationInterruptionLevel {
        switch BackgroundAlertSeverityMapping.interruption(for: severity) {
        case .passive: return .passive
        case .active: return .active
        case .timeSensitive: return .active
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        guard
            let serverIDString = userInfo[Self.serverIDKey] as? String,
            let serverID = UUID(uuidString: serverIDString),
            let ruleIDString = userInfo[Self.ruleIDKey] as? String,
            let ruleID = UUID(uuidString: ruleIDString)
        else { return }

        switch response.actionIdentifier {
        case Self.snoozeActionID:
            await BackgroundAlertStore.snoozeRule(serverID: serverID, ruleID: ruleID, duration: Self.snoozeDuration)
        case Self.acknowledgeActionID:
            await BackgroundAlertStore.acknowledgeRule(serverID: serverID, ruleID: ruleID)
        default:
            // A default tap opens the notification's server and names the finding, or explains it is gone (issue #35).
            guard let findingID = userInfo[Self.findingIDKey] as? String else { break }
            await NodexIntentRouteStore.queue(
                NodexIntentRoute(
                    tabIdentifier: "overview",
                    serverID: serverID,
                    serviceID: nil,
                    containerID: nil,
                    serviceActionIdentifier: nil,
                    containerActionIdentifier: nil,
                    shouldConnect: false,
                    shouldRefresh: false,
                    settingsToolIdentifier: nil,
                    settingsToolAutoRun: false,
                    includeDockerInSupportBundle: true,
                    alertFindingID: findingID
                )
            )
        }
    }
}
