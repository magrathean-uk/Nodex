import NodexCore
//
//  AppViewModel+Demo.swift
//  Nodex
//

import Foundation
import SwiftData
import SwiftUI

extension AppViewModel {

    // MARK: - Demo Mode Implementation

    func enableDemoMode() {
        // Never adopt or change a different server saved under the demo ID (older builds let
        // users edit the demo server into a real one); Exit would then delete it.
        guard serverStore.addFixture(Self.demoServerConfig) else {
            triggerHaptic(.warning)
            return
        }
        isDemoMode = true
        servers = serverStore.servers
        selectServer(Self.demoServerConfig.id)
        seedDemoMetricHistoryIfNeeded()
        Task { await connect(assumeConnected: true) }
    }

    func disableDemoMode(removeDemoServer: Bool = true) {
        guard isDemoMode else { return }
        isDemoMode = false
        let demoID = Self.demoServerConfig.id

        if selectedServerID == demoID {
            disconnect()
            selectedServerID = nil
        }

        if removeDemoServer {
            // Remove through the store: dropping it only from `servers` left it saved,
            // and it came back as a real server on the next add, update or relaunch.
            // Only the untouched fixture goes: a different row under the demo ID is a real
            // server. The store's delete also clears the demo server's metrics and favourite.
            alertHistoryByServerID.removeValue(forKey: demoID)
            serverStore.removeUntouchedFixture(Self.demoServerConfig, metricsStore: metricsStore)
            servers = serverStore.servers
            favoriteServerIDs = serverStore.favoriteServerIDs
        }

        if selectedServerID == nil {
            selectedServerID = servers.first?.id
        }
        saveServers()
    }

    func resetAppData() {
        disconnect()
        cancelAllTasks()
        resetLiveData()
        resetConnectionState()
        connectionState = .disconnected
        isManuallyDisconnected = false
        isReconnecting = false
        reconnectAttempt = 0
        consecutiveFailures = 0
        latencyHistory = []
        lastPollInterval = minimumPollInterval
        lastJournalTimestamp = nil
        journalUseRoot = false
        logEvents = []
        sshLogs = []
        temperatures = SystemTemperatures()
        alertHistoryByServerID.removeAll()
        distroDetectionAttempted = false
        hasConnectedOnce = false
        capabilities = nil
        capabilitiesReady = false
        capabilityDetectionError = nil
        isDemoMode = false
        servers.forEach { releaseHostKeyHolds(ofDeleted: $0) }
        servers.removeAll()
        selectedServerID = nil

        KeychainHelper.deleteAll()
        MetricsStore.shared.resetAll()

        if let context = modelContext {
            let serverDescriptor = FetchDescriptor<ServerConfigRecord>()
            if let records = try? context.fetch(serverDescriptor) {
                for record in records {
                    context.delete(record)
                }
            }

            let hostDescriptor = FetchDescriptor<KnownHostKeyRecord>()
            if let records = try? context.fetch(hostDescriptor) {
                for record in records {
                    context.delete(record)
                }
            }

            let keyDescriptor = FetchDescriptor<SSHKeyRecord>()
            if let records = try? context.fetch(keyDescriptor) {
                for record in records {
                    context.delete(record)
                }
            }

            try? context.save()
        }

        // The widget cache holds a row per server; with the records gone no row may outlive them.
        let widgetResetAt = Date()
        Task { await HealthWidgetCacheWriter.shared.retainOnly(serverIDs: [], at: widgetResetAt) }

        if let bundleID = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleID)
        }
        UserDefaults.standard.removeObject(forKey: userDefaultsServersKey)
        UserDefaults.standard.removeObject(forKey: userDefaultsAutoConnectKey)
        UserDefaults.standard.removeObject(forKey: userDefaultsFavoriteServersKey)
        UserDefaults.standard.removeObject(forKey: userDefaultsSavedLogSearchesKey)
        UserDefaults.standard.removeObject(forKey: "hasCompletedOnboarding")
        UserDefaults.standard.removeObject(forKey: "isDemoMode")
        UserDefaults.standard.synchronize()

        autoConnect = true
        favoriteServerIDs = []
        savedLogSearchesByServerID = [:]
        // Reload, never save: the store still lists the deleted servers, and a save would write them back.
        loadServers()
    }

    func pollDemoOnce() async {
        let serverID = Self.demoServerConfig.id
        guard isDemoMode, selectedServerID == serverID else { return }
        seedDemoMetricHistoryIfNeeded()
        let fastStart = Date()
        
        // Randomize CPU
        let totalUsage = Double.random(in: 15...35)
        var cores: [CPUCoreSample] = []
        for i in 0..<4 {
            let usage = Double.random(in: 10...40)
            cores.append(CPUCoreSample(id: i, user: usage, system: 5, idle: 100 - usage - 5, iowait: 0, totalUsage: usage + 5))
        }
        let cpuSummary = CPUSummary(
            totalUsage: totalUsage,
            perCore: cores,
            load1: Double.random(in: 0.5...1.5),
            load5: Double.random(in: 0.8...1.2),
            load15: Double.random(in: 0.9...1.1),
            uptimeSeconds: 86400 * 3 + 3600 * 5,
            rawTotals: [:]
        )
        
        // Randomize Memory
        let memTotal: Int64 = 8 * 1024 * 1024 * 1024
        let memUsed: Int64 = Int64(Double(memTotal) * Double.random(in: 0.4...0.6))
        let memInfo = MemoryInfo(
            totalBytes: memTotal,
            usedBytes: memUsed,
            freeBytes: memTotal - memUsed,
            availableBytes: memTotal - memUsed,
            cachedBytes: 1024*1024*500,
            buffersBytes: 1024*1024*100,
            swapTotalBytes: 0,
            swapUsedBytes: 0
        )
        
        // Network
        let rx = Double.random(in: 1000...500000)
        let tx = Double.random(in: 1000...200000)
        let net = NetworkInterfaceSample(
            id: "eth0", name: "eth0", ipv4: "192.168.1.50", ipv6: nil,
            rxBytesPerSec: rx, txBytesPerSec: tx,
            rxTotalBytes: 1000000, txTotalBytes: 1000000,
            isUp: true, isDefaultRoute: true, speed: "1000", linkState: .up
        )
        
        // Disks
        let root = DiskMount(
            id: "/", device: "/dev/sda1", mountPoint: "/", fsType: "ext4",
            totalBytes: 256 * 1024 * 1024 * 1024,
            usedBytes: 120 * 1024 * 1024 * 1024
        )
        
        let snapshot = SystemSnapshot(
            cpu: cpuSummary,
            memory: memInfo,
            mounts: [root],
            disks: [],
            interfaces: [net]
        )
        
        await applyFastPollResult(
            for: serverID,
            snapshot: snapshot,
            cpuSummary: cpuSummary,
            tempReading: Double.random(in: 40...55),
            diskstatsRaw: "",
            netDevRaw: "",
            fastStart: fastStart
        )
        guard isDemoMode, selectedServerID == serverID, !Task.isCancelled else { return }
        
        // Demo public IP
        if publicIP == nil {
            recordPublicIPResult("203.0.113.42", at: Date())
        }
        
        // Mock Services if empty
        if services.isEmpty {
            await MainActor.run {
                services = [
                    ServiceInfo(id: "ssh", name: "ssh", description: "OpenBSD Secure Shell server", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "docker", name: "docker", description: "Docker Application Container Engine", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "nginx", name: "nginx", description: "A high performance web server", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "fail2ban", name: "fail2ban", description: "Fail2Ban Service", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "postgresql", name: "postgresql", description: "PostgreSQL RDBMS", loadState: "loaded", activeState: "active", subState: "running", state: .running),
                    ServiceInfo(id: "cron", name: "cron", description: "Regular background program processing daemon", loadState: "loaded", activeState: "active", subState: "running", state: .running)
                ]
                updateServiceShortcutCatalog(for: hostConfig.id, services: services)
            }
        }
        
        // Mock Alerts if empty
        if alerts.isEmpty {
            alerts = [
                AlertItem(
                    id: UUID(),
                    title: "High memory usage",
                    serviceName: nil,
                    severity: .warning,
                    category: .memory,
                    timestamp: Date().addingTimeInterval(-300),
                    message: "Memory usage exceeded 80% threshold",
                    rawLog: "",
                    currentServiceState: .running,
                    firstSeen: Date().addingTimeInterval(-300),
                    lastSeen: Date().addingTimeInterval(-60),
                    occurrenceCount: 3,
                    relatedLogs: []
                ),
                AlertItem(
                    id: UUID(),
                    title: "SSH login attempt blocked",
                    serviceName: "fail2ban",
                    severity: .info,
                    category: .service,
                    timestamp: Date().addingTimeInterval(-1800),
                    message: "Banned IP 192.168.1.100 after 5 failed attempts",
                    rawLog: "",
                    currentServiceState: .running,
                    firstSeen: Date().addingTimeInterval(-1800),
                    lastSeen: Date().addingTimeInterval(-1800),
                    occurrenceCount: 1,
                    relatedLogs: []
                )
            ]
        }
    }

    private func seedDemoMetricHistoryIfNeeded() {
        let serverID = Self.demoServerConfig.id
        guard MetricsStore.shared.records(for: serverID, lastHours: 24).count < 24 else { return }

        MetricsStore.shared.clearRecords(for: serverID)
        let now = Date()
        for index in 0..<72 {
            let progress = Double(index) / 71.0
            let wave = sin(progress * .pi * 4)
            let timestamp = now.addingTimeInterval(Double(index - 71) * 20 * 60)
            let cpu = 24 + wave * 7 + Double(index % 5)
            let memory = 49 + cos(progress * .pi * 3) * 5
            let disk = 46 + progress * 3
            let temperature = 44 + wave * 4
            MetricsStore.shared.addRecord(
                MetricRecord(
                    serverId: serverID,
                    timestamp: timestamp,
                    cpuUsage: cpu,
                    memoryUsage: memory,
                    diskUsage: disk,
                    cpuTemperature: temperature,
                    networkRxBytes: Int64(1_500_000 + index * 48_000),
                    networkTxBytes: Int64(600_000 + index * 27_000)
                )
            )
        }
    }

}
