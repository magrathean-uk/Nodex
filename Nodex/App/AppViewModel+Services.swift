//
//  AppViewModel+Services.swift
//  Nodex
//

import Foundation
import NodexCore
import SwiftData
import SwiftUI

extension AppViewModel {
    // MARK: - Feature Polling

    // (Network, Services, Docker, etc.)

    func startServicesPolling() {
        monitorSession.requestFeature(.services)
        let serverID = hostConfig.id
        featurePollCoordinator.start(
            feature: .services,
            configuredPollInterval: { self.configuredPollInterval },
            serverPollInterval: { self.hostConfig.pollIntervalSeconds },
            canContinue: { self.featurePollMayContinue(.services, on: serverID) },
            poll: { await self.refreshServicesForPolling() }
        )
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    /// Whether a feature poll started on `serverID` may fetch again: its screen still asks for it, the
    /// scene is in the foreground and the user has neither disconnected nor switched servers.
    func featurePollMayContinue(_ feature: ServerMonitorFeature, on serverID: UUID) -> Bool {
        monitorSession.requestedFeatures.contains(feature) && !isManuallyDisconnected && isSceneActive
            && selectedServerID == serverID
    }

    func stopServicesPolling() {
        monitorSession.withdrawFeature(.services)
        featurePollCoordinator.stop(feature: .services)
        monitorSession.setActiveFeatures(featurePollCoordinator.activeFeatures)
    }

    /// Screens that hold the services poll. Static because an extension cannot add stored instance state;
    /// the app has one view model.
    private static var servicesPollOwners = PollOwnerSet()

    /// A screen wants live services (the Services list, an open service detail or the full Alerts list).
    /// The poll runs while any owner holds it, so a screen that leaves after the next one appeared cannot
    /// stop it. Starting a poll that already runs changes nothing.
    func requestServicesPolling(owner: String) {
        _ = Self.servicesPollOwners.add(owner)
        startServicesPolling()
    }

    func releaseServicesPolling(owner: String) {
        if Self.servicesPollOwners.remove(owner) {
            stopServicesPolling()
        }
    }

    func fetchServiceLogs(service: String) async -> [LogEvent] {
        if isDemoMode {
            return [
                LogEvent(
                    id: UUID(),
                    timestamp: Date(),
                    category: .system,
                    severity: .info,
                    message: "Started \(service)",
                    sourceService: "system"
                ),
                LogEvent(
                    id: UUID(),
                    timestamp: Date().addingTimeInterval(-60),
                    category: .service,
                    severity: .info,
                    message: "Configuration loaded",
                    sourceService: service
                )
            ]
        }
        guard connectionState == .connected else { return [] }
        do {
            return try await monitoringService.fetchServiceLogs(
                host: hostConfig, service: service, lines: 50, useRoot: journalUseRoot)
        } catch {
            return []
        }
    }

    func fetchServiceDetails(serviceName: String) async throws -> SystemdServiceDetails {
        if isDemoMode {
            // The state follows the simulated row, so the repeated detail reads never contradict it.
            let row = services.first { $0.name == serviceName }
            let isRunning = row?.state != .stopped
            // Newest first, so the first enable or disable is the one in force.
            let lastEnablement = recentActionTranscripts(for: serviceName, serverID: hostConfig.id, limit: 100)
                .first { ["service.enable", "service.disable"].contains($0.feature) }
            return SystemdServiceDetails(
                unit: serviceName,
                description: row?.description ?? "Demo service",
                loadState: "loaded",
                activeState: row?.activeState ?? "active",
                subState: row?.subState ?? "running",
                unitFileState: lastEnablement?.feature == "service.disable" ? "disabled" : "enabled",
                result: "success",
                mainPID: isRunning ? 1234 : nil,
                execMainStatus: isRunning ? nil : 0,
                execMainCode: isRunning ? nil : "exited",
                fragmentPath: "/usr/lib/systemd/system/\(serviceName)",
                user: "root",
                activeEnterTimestamp: "Sat 2026-05-31 12:00:00 UTC",
                execMainStartTimestamp: "Sat 2026-05-31 11:59:59 UTC",
                execMainExitTimestamp: nil
            )
        }
        guard connectionState == .connected else {
            throw NSError(
                domain: "Nodex",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Not connected to the server."]
            )
        }
        return try await monitoringService.fetchServiceDetails(
            host: hostConfig,
            serviceName: serviceName,
            useRoot: journalUseRoot
        )
    }

    /// Reads one frozen interval. A failed or skipped read is `.interrupted`, never an empty period.
    func fetchServiceTimeline(serviceName: String, window: ActivityWindow) async -> ActivityReadOutcome {
        let originServerID = hostConfig.id
        let journalText: String
        if isDemoMode {
            journalText = """
            2026-05-31T12:00:00+0000 systemd[1]: Starting \(serviceName)...
            2026-05-31T12:00:05+0000 systemd[1]: Started \(serviceName).
            """
        } else if connectionState != .connected {
            return .interrupted
        } else {
            do {
                journalText = try await monitoringService.fetchLogExplorer(
                    host: hostConfig,
                    request: LogExplorerRequest(
                        minutesBack: Int((window.end.timeIntervalSince(window.start) / 60).rounded()),
                        lines: 120,
                        severity: nil,
                        service: serviceName,
                        search: nil,
                        windowEnd: window.end
                    ),
                    useRoot: journalUseRoot
                )
            } catch {
                return .interrupted
            }
        }
        // The server may have changed while the read ran; its journal then belongs to the old server.
        guard originServerID == hostConfig.id else { return .interrupted }

        return .loaded(ServiceIncidentTimelinePolicy.merge(
            journalLines: journalText,
            actionTranscripts: recentActionTranscripts(for: serviceName, serverID: originServerID, window: window, limit: 12),
            window: demoAwareWindow(window, isDemo: isDemoMode),
            maxEntries: 24
        ))
    }

    /// Demo journal lines carry fixed 2026 dates, so the demo list is not narrowed by the live interval.
    private func demoAwareWindow(_ window: ActivityWindow, isDemo: Bool) -> ActivityWindow? {
        isDemo ? nil : window
    }

    @discardableResult
    func refreshServices() async -> FeaturePollCoordinator.PollResult {
        if isDemoMode {
            // Demo listings are simulated: the rows count as listed now, once the demo has filled them in.
            guard !services.isEmpty else { return .skipped }
            lastServicesListed = Date()
            lastServicesUpdated = lastServicesListed
            hasServiceListing = true
            return .success()
        }
        if connectionState == .disconnected || connectionState == .connecting {
            servicesError = nil
            return .skipped
        }
        // An earlier error stays until this attempt answers: old rows, or no rows, must not look checked meanwhile.
        let host = hostConfig
        do {
            let fetchedServices = try await monitoringService.fetchServices(host: host)
            guard mayApplyResult(for: host.id) else { return .skipped }
            services = fetchedServices
            hasServiceListing = true
            updateServiceShortcutCatalog(for: host.id, services: services)
            servicesError = nil
            lastServicesUpdated = Date()
            lastServicesListed = lastServicesUpdated
            featurePollCoordinator.recordSuccess(.services, at: lastServicesUpdated ?? .now)
            if case .error = connectionState {
                connectionState = .connected
            }
            return .success(lastServicesUpdated ?? .now)
        } catch {
            guard mayApplyResult(for: host.id) else { return .skipped }
            // This poll also runs while the connection shows an error; a host-key failure stops it
            // with everything else instead of alerting again every interval.
            if stopForHostKeyFailure(error, serverID: host.id) { return .skipped }
            servicesError = error.localizedDescription
            hasServiceListing = false
            lastServicesUpdated = Date()
            featurePollCoordinator.recordError(.services, message: error.localizedDescription, at: lastServicesUpdated ?? .now)
            return .failure(error.localizedDescription, lastServicesUpdated ?? .now)
        }
    }

    func refreshServicesForPolling() async -> FeaturePollCoordinator.PollResult {
        return await refreshServices()
    }
}
