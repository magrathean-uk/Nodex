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
            interval: { PollingCadencePolicy.servicesInterval(self.pollingPolicyInput) },
            canContinue: { self.featurePollMayContinue(.services, on: serverID) },
            poll: { _ = await self.refreshServicesForPolling() }
        )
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
    }

    /// A screen wants live services (the Services list, an open service detail or the full Alerts list).
    /// The poll runs while any owner holds it, so a screen that leaves after the next one appeared cannot
    /// stop it. Starting a poll that already runs changes nothing.
    func requestServicesPolling(owner: String) {
        _ = servicesPollOwners.add(owner)
        startServicesPolling()
    }

    func releaseServicesPolling(owner: String) {
        if servicesPollOwners.remove(owner) {
            stopServicesPolling()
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
        let host = hostConfig
        let useRoot = journalUseRoot
        return try await monitoringService.fetchServiceDetails(
            host: host,
            serviceName: serviceName,
            useRoot: useRoot,
            sudoPassword: await journalSudoPassword(on: host)
        )
    }

    /// Reads one frozen interval. A failed or skipped read is `.interrupted`, never an empty period.
    func fetchServiceTimeline(serviceName: String, window: ActivityWindow) async -> ActivityReadOutcome {
        let host = hostConfig
        let originServerID = host.id
        let useRoot = journalUseRoot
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
                    host: host,
                    request: LogExplorerRequest(
                        minutesBack: Int((window.end.timeIntervalSince(window.start) / 60).rounded()),
                        lines: 120,
                        severity: nil,
                        service: serviceName,
                        search: nil,
                        windowEnd: window.end
                    ),
                    useRoot: useRoot,
                    sudoPassword: await journalSudoPassword(on: host)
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
        let request = servicesListingOrder.begin()
        do {
            let fetchedServices = try await monitoringService.fetchServices(host: host)
            guard mayApplyResult(for: host.id) else { return .skipped }
            guard servicesListingOrder.accepts(request, isListing: true) else { return newerServicesAnswer }
            services = fetchedServices
            hasServiceListing = true
            updateServiceShortcutCatalog(for: host.id, services: services)
            servicesError = nil
            lastServicesUpdated = Date()
            lastServicesListed = lastServicesUpdated
            recoverAfterServicesRead()
            return .success(lastServicesUpdated ?? .now)
        } catch {
            guard mayApplyResult(for: host.id) else { return .skipped }
            // This poll also runs while the connection shows an error; a host-key failure stops it
            // with everything else instead of alerting again every interval.
            if stopForHostKeyFailure(error, serverID: host.id) { return .skipped }
            guard servicesListingOrder.accepts(request, isListing: false) else { return newerServicesAnswer }
            servicesError = error.localizedDescription
            hasServiceListing = false
            lastServicesUpdated = Date()
            return .failure(error.localizedDescription, lastServicesUpdated ?? .now)
        }
    }

    /// What a request asked later has already shown, for the caller of one that it overtook: the list on screen is
    /// then the newer one, or its error. Nothing was shown yet when the request belongs to a connection that ended.
    private var newerServicesAnswer: FeaturePollCoordinator.PollResult {
        if let servicesError { return .failure(servicesError, lastServicesUpdated ?? .now) }
        return lastServicesListed.map { .success($0) } ?? .skipped
    }

    func refreshServicesForPolling() async -> FeaturePollCoordinator.PollResult {
        return await refreshServices()
    }
}
