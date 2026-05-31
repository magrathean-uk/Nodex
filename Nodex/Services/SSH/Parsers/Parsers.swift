import Foundation
import NodexCore
import os

struct SectionedSSHOutput: Sendable {
    let sections: [String: String]

    subscript(_ key: String) -> String? {
        sections[key]
    }
}

// MARK: - Static poll pre-parsed result (Sendable — safe to return from detached Task)

struct StaticPollResult: Sendable {
    let mounts: [DiskMount]
    let addrMap: [String: (String?, String?)]
    let speedMap: [String: String]
    let defaultRouteIface: String?
    let thermalTemp: Double?
}

internal enum Parsers {
    // MARK: - Section splitting
    static func splitSections(raw: String) -> SectionedSSHOutput {
        var map: [String: String] = [:]
        var currentKey: String?
        var buffer: [String] = []

        func flush() {
            guard let key = currentKey else { return }
            map[key] = buffer.joined(separator: "\n")
        }

        for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("[") && line.hasSuffix("]") {
                flush()
                currentKey = String(line.dropFirst().dropLast())
                buffer = []
            } else {
                buffer.append(String(line))
            }
        }
        flush()
        return SectionedSSHOutput(sections: map)
    }

    /// Parse the static-poll SSH output into typed values off the main thread.
    /// The returned `StaticPollResult` is `Sendable` and safe to pass back to `@MainActor`.
    static func parseStaticPollSections(raw: String) -> StaticPollResult {
        let sections = splitSections(raw: raw)
        return StaticPollResult(
            mounts: parseMounts(dfRaw: sections["DF"] ?? ""),
            addrMap: parseIpAddrMap(sections["IP_ADDR"] ?? ""),
            speedMap: (sections["NET_SPEED"]).map { parseNetworkSpeeds(from: $0) } ?? [:],
            defaultRouteIface: parseDefaultRoute(from: sections["IP_ROUTE"] ?? ""),
            thermalTemp: parseRawThermalTemp(raw: sections["THERMAL"] ?? "")
        )
    }

    // MARK: - CPU
    static func parseCPU(
        from cpuStatRaw: String, loadRaw: String, uptimeRaw: String, previous: CPUSummary?
    ) -> CPUSummary {
        let loadParts = loadRaw.split(whereSeparator: { $0.isWhitespace })
        let load1 = Double(loadParts[safe: 0] ?? "") ?? 0
        let load5 = Double(loadParts[safe: 1] ?? "") ?? 0
        let load15 = Double(loadParts[safe: 2] ?? "") ?? 0

        let uptimeSeconds =
            Double(uptimeRaw.split(whereSeparator: { $0.isWhitespace }).first ?? "") ?? 0
        let previousTotals = previous?.rawTotals ?? [:]

        let rows = cpuStatRaw.split(separator: "\n")
        var coreSamples: [CPUCoreSample] = []
        var newTotals: [String: CPUTickSnapshot] = [:]
        var totalUsage: Double = 0

        for line in rows {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard !parts.isEmpty, parts[0].hasPrefix("cpu") else { continue }
            guard parts.count >= 8 else { continue }
            let label = String(parts[0])
            let snapshot = CPUTickSnapshot(
                user: Double(parts[safe: 1] ?? "") ?? 0,
                nice: Double(parts[safe: 2] ?? "") ?? 0,
                system: Double(parts[safe: 3] ?? "") ?? 0,
                idle: Double(parts[safe: 4] ?? "") ?? 0,
                iowait: Double(parts[safe: 5] ?? "") ?? 0,
                irq: Double(parts[safe: 6] ?? "") ?? 0,
                softirq: Double(parts[safe: 7] ?? "") ?? 0,
                steal: Double(parts[safe: 8] ?? "") ?? 0
            )
            newTotals[label] = snapshot
            let usage: Double
            if let previousSnapshot = previousTotals[label] {
                let deltaTotal = snapshot.total - previousSnapshot.total
                let deltaIdle = snapshot.idleTotal - previousSnapshot.idleTotal
                if deltaTotal > 0 {
                    usage = max(0, min(100, ((deltaTotal - deltaIdle) / deltaTotal) * 100))
                } else {
                    usage = 0
                }
            } else {
                // First sample: approximate usage from absolute counters
                let total = snapshot.total
                let idle = snapshot.idleTotal
                usage = total > 0 ? max(0, min(100, ((total - idle) / total) * 100)) : 0
            }

            if label == "cpu" {
                totalUsage = usage
            } else if let id = Int(label.dropFirst(3)) {
                let userShare: Double
                let systemShare: Double
                let idleShare: Double
                let iowaitShare: Double
                if let previousSnapshot = previousTotals[label] {
                    let deltaTotal = max(1, snapshot.total - previousSnapshot.total)
                    userShare = max(0, (snapshot.user - previousSnapshot.user) / deltaTotal * 100)
                    systemShare = max(
                        0, (snapshot.system - previousSnapshot.system) / deltaTotal * 100)
                    idleShare = max(0, (snapshot.idle - previousSnapshot.idle) / deltaTotal * 100)
                    iowaitShare = max(
                        0, (snapshot.iowait - previousSnapshot.iowait) / deltaTotal * 100)
                } else {
                    let total = max(1, snapshot.total)
                    userShare = snapshot.user / total * 100
                    systemShare = snapshot.system / total * 100
                    idleShare = snapshot.idle / total * 100
                    iowaitShare = snapshot.iowait / total * 100
                }
                coreSamples.append(
                    CPUCoreSample(
                        id: id,
                        user: userShare,
                        system: systemShare,
                        idle: idleShare,
                        iowait: iowaitShare,
                        totalUsage: usage
                    )
                )
            }
        }

        coreSamples.sort { $0.id < $1.id }

        return CPUSummary(
            totalUsage: totalUsage,
            perCore: coreSamples,
            load1: load1,
            load5: load5,
            load15: load15,
            uptimeSeconds: uptimeSeconds,
            rawTotals: newTotals
        )
    }

    // MARK: - Memory
    static func parseMemory(from meminfoRaw: String) -> MemoryInfo {
        var map: [String: Int64] = [:]
        for line in meminfoRaw.split(separator: "\n") {
            let parts = line.split(separator: ":")
            guard parts.count >= 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            let valueString = parts[1].split(whereSeparator: { $0.isWhitespace }).first ?? "0"
            let value = Int64(valueString) ?? 0
            map[key] = value * 1024
        }

        let total = map["MemTotal"] ?? 0
        let free = map["MemFree"] ?? 0
        let buffers = map["Buffers"] ?? 0
        let cached = (map["Cached"] ?? 0) + (map["SReclaimable"] ?? 0)
        let available = map["MemAvailable"] ?? (free + buffers + cached)
        let used = max(0, total - available)
        let swapTotal = map["SwapTotal"] ?? 0
        let swapFree = map["SwapFree"] ?? 0
        let swapUsed = max(0, swapTotal - swapFree)

        return MemoryInfo(
            totalBytes: total,
            usedBytes: used,
            freeBytes: free,
            availableBytes: available,
            cachedBytes: cached,
            buffersBytes: buffers,
            swapTotalBytes: swapTotal,
            swapUsedBytes: swapUsed
        )
    }

    // MARK: - Mounts / disks
    static func parseMounts(dfRaw: String) -> [DiskMount] {
        var mounts: [DiskMount] = []
        let lines = dfRaw.split(separator: "\n")
        guard lines.count > 1 else { return [] }
        for line in lines.dropFirst() {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 7 else { continue }
            let device = String(parts[0])
            let fsType = String(parts[1])
            let total = Int64(parts[2]) ?? 0
            let used = Int64(parts[3]) ?? 0
            let mountPoint = String(parts[6])
            guard !isPseudoFilesystem(fsType) else { continue }
            mounts.append(
                DiskMount(
                    id: "\(device)-\(mountPoint)",
                    device: device,
                    mountPoint: mountPoint,
                    fsType: fsType,
                    totalBytes: total,
                    usedBytes: used
                ))
        }
        return mounts
    }

    static func parseLsblk(lsblkRaw: String) -> [String: (
        mountPoint: String?, fsType: String?, sizeBytes: Int64?
    )] {
        var result: [String: (mountPoint: String?, fsType: String?, sizeBytes: Int64?)] = [:]
        for line in lsblkRaw.split(separator: "\n") {
            var name: String?
            var mount: String?
            var fstype: String?
            var sizeBytes: Int64?
            for token in tokenizeKeyValueLine(String(line)) {
                switch token.key {
                case "NAME": name = token.value
                case "MOUNTPOINT": mount = token.value?.isEmpty == true ? nil : token.value
                case "FSTYPE": fstype = token.value
                case "SIZE": sizeBytes = bytes(fromSizeString: token.value ?? "")
                default: break
                }
            }
            if let name {
                result[name] = (mountPoint: mount, fsType: fstype, sizeBytes: sizeBytes)
            }
        }
        return result
    }

    static func parseDiskstats(
        currentRaw: String, previousRaw: String?, intervalSeconds: TimeInterval
    ) -> [DiskDeviceStats] {
        guard intervalSeconds > 0 else { return [] }
        let current = diskstatsMap(from: currentRaw)
        let previous = diskstatsMap(from: previousRaw ?? "")
        var results: [DiskDeviceStats] = []

        for (name, snap) in current {
            guard !isVirtualDisk(name) else { continue }
            guard let prev = previous[name] else { continue }
            let deltaReads = Double(snap.reads - prev.reads)
            let deltaWrites = Double(snap.writes - prev.writes)
            let deltaSectorsRead = Double(snap.sectorsRead - prev.sectorsRead)
            let deltaSectorsWritten = Double(snap.sectorsWritten - prev.sectorsWritten)
            let deltaIoMs = Double(snap.ioMs - prev.ioMs)

            let readIOPS = max(0, deltaReads / intervalSeconds)
            let writeIOPS = max(0, deltaWrites / intervalSeconds)
            let readBps = max(0, deltaSectorsRead * 512 / intervalSeconds)
            let writeBps = max(0, deltaSectorsWritten * 512 / intervalSeconds)
            let util = max(0, min(100, deltaIoMs / (intervalSeconds * 10)))

            results.append(
                DiskDeviceStats(
                    id: name,
                    name: name,
                    readBytesPerSec: readBps,
                    writeBytesPerSec: writeBps,
                    readIOPS: readIOPS,
                    writeIOPS: writeIOPS,
                    utilPercent: util
                ))
        }
        return results.sorted { $0.name < $1.name }
    }

    // MARK: - Network
    static func parseNetworkSpeeds(from raw: String) -> [String: String] {
        var map: [String: String] = [:]
        for line in raw.split(separator: "\n") {
            // Expected: /sys/class/net/<iface>/speed:<value>
            let parts = line.split(separator: ":")
            guard parts.count >= 2 else { continue }
            let pathParts = parts[0].split(separator: "/")
            guard let ifaceIndex = pathParts.lastIndex(where: { $0 == "net" }),
                ifaceIndex + 1 < pathParts.count
            else { continue }
            let iface = String(pathParts[ifaceIndex + 1])
            let speed = String(parts[1]).trimmingCharacters(in: .whitespaces)
            map[iface] = speed
        }
        return map
    }

    static func parseInterfaces(
        netDevRaw: String,
        ipAddrRaw: String,
        netSpeedRaw: String? = nil,
        previousNetDevRaw: String?,
        intervalSeconds: TimeInterval,
        defaultRouteIface: String?
    ) -> [NetworkInterfaceSample] {
        let addrMap = parseIpAddrMap(ipAddrRaw)
        let speedMap = netSpeedRaw.map { parseNetworkSpeeds(from: $0) } ?? [:]
        let current = parseNetDevCounters(netDevRaw)
        let previous = parseNetDevCounters(previousNetDevRaw ?? "")
        var interfaces: [NetworkInterfaceSample] = []

        for (name, counters) in current {
            let prevCounters = previous[name]
            let rxDelta = max(0, counters.rxBytes - (prevCounters?.rxBytes ?? counters.rxBytes))
            let txDelta = max(0, counters.txBytes - (prevCounters?.txBytes ?? counters.txBytes))
            let rxRate = intervalSeconds > 0 ? Double(rxDelta) / intervalSeconds : 0
            let txRate = intervalSeconds > 0 ? Double(txDelta) / intervalSeconds : 0
            let addrs = addrMap[name] ?? (nil, nil)
            let iface = NetworkInterfaceSample(
                id: name,
                name: name,
                ipv4: addrs.0,
                ipv6: addrs.1,
                rxBytesPerSec: rxRate,
                txBytesPerSec: txRate,
                rxTotalBytes: counters.rxBytes,
                txTotalBytes: counters.txBytes,
                isUp: true,
                isDefaultRoute: defaultRouteIface == name,
                speed: speedMap[name]
            )
            interfaces.append(iface)
        }

        return interfaces.sorted { $0.name < $1.name }
    }

    static func parseDefaultRoute(from raw: String) -> String? {
        for line in raw.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard let devIndex = parts.firstIndex(where: { $0 == "dev" }),
                devIndex + 1 < parts.count
            else { continue }
            return String(parts[devIndex + 1])
        }
        return nil
    }

    // MARK: - Processes / services / public IP
    static func parseTopProcesses(psRaw: String) -> [ProcessInfo] {
        var processes: [ProcessInfo] = []
        for line in psRaw.split(separator: "\n").dropFirst() {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 6 else { continue }
            let pid = Int(parts[0]) ?? 0
            let ppid = Int(parts[1]) ?? 0
            let user = String(parts[2])
            let cpu = Double(parts[3]) ?? 0
            let mem = Double(parts[4]) ?? 0
            let command = String(parts[5])
            processes.append(
                ProcessInfo(
                    id: pid,
                    pid: pid,
                    ppid: ppid,
                    user: user,
                    cpuPercent: cpu,
                    memPercent: mem,
                    command: command
                ))
        }
        return processes
    }

    static func parseServices(allRaw: String, failedRaw: String? = nil) -> [ServiceInfo] {
        if let jsonServices = parseServicesJSON(allRaw) {
            return jsonServices
        }

        var map: [String: ServiceInfo] = [:]
        parseServiceLines(from: allRaw, preferredState: nil).forEach { map[$0.name] = $0 }
        if let failedRaw {
            parseServiceLines(from: failedRaw, preferredState: .failed).forEach {
                map[$0.name] = $0
            }
        }

        if map.isEmpty, let fallback = parseServicesJSON(allRaw) {
            return fallback
        }

        return map.values.sorted { $0.name < $1.name }
    }

    static func parseServices(from raw: String) -> [ServiceInfo] {
        parseServices(allRaw: raw, failedRaw: nil)
    }

    static func parsePublicIP(_ raw: String) -> PublicIPInfo {
        let ipv4Pattern =
            #"(25[0-5]|2[0-4]\d|[01]?\d\d?)\.(25[0-5]|2[0-4]\d|[01]?\d\d?)\.(25[0-5]|2[0-4]\d|[01]?\d\d?)\.(25[0-5]|2[0-4]\d|[01]?\d\d?)"#
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ip = trimmed.range(of: ipv4Pattern, options: .regularExpression).map {
            String(trimmed[$0])
        }
        return PublicIPInfo(ipv4: ip)
    }

    // MARK: - Journal / Alerts (existing functionality)
    static func parseJournalEvents(from raw: String) throws -> [LogEvent] {
        struct JournalEntryJSON: Codable {
            let MESSAGE: String?
            let PRIORITY: String?
            let _SYSTEMD_UNIT: String?
            let SYSLOG_IDENTIFIER: String?
            let __REALTIME_TIMESTAMP: String?
        }

        let decoder = JSONDecoder()
        var events: [LogEvent] = []
        let lines = raw.split(separator: "\n")
        for line in lines {
            guard let data = line.data(using: .utf8),
                let entry = try? decoder.decode(JournalEntryJSON.self, from: data)
            else { continue }
            let message = entry.MESSAGE ?? "(no message)"
            let source = entry._SYSTEMD_UNIT ?? entry.SYSLOG_IDENTIFIER
            let severity = severity(from: entry.PRIORITY)
            let category = category(from: message, source: source)
            let timestamp = timestamp(from: entry.__REALTIME_TIMESTAMP)
            events.append(
                LogEvent(
                    id: UUID(),
                    timestamp: timestamp,
                    category: category,
                    severity: severity,
                    message: message,
                    sourceService: source
                ))
        }
        return events
    }

    private static func diskstatsMap(from raw: String) -> [String: DiskstatSnapshot] {
        var result: [String: DiskstatSnapshot] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 14 else { continue }
            let name = String(parts[2])
            let reads = Int64(parts[3]) ?? 0
            let sectorsRead = Int64(parts[5]) ?? 0
            let readTime = Int64(parts[6]) ?? 0
            let writes = Int64(parts[7]) ?? 0
            let sectorsWritten = Int64(parts[9]) ?? 0
            let writeTime = Int64(parts[10]) ?? 0
            let ioMs = Int64(parts[12]) ?? 0
            result[name] = DiskstatSnapshot(
                reads: reads,
                writes: writes,
                sectorsRead: sectorsRead,
                sectorsWritten: sectorsWritten,
                readTime: readTime,
                writeTime: writeTime,
                ioMs: ioMs
            )
        }
        return result
    }

    static func isVirtualDisk(_ name: String) -> Bool {
        name.hasPrefix("loop") || name.hasPrefix("ram") || name.hasPrefix("fd")
    }

    static func isPseudoFilesystem(_ type: String) -> Bool {
        let blacklist: Set<String> = [
            "tmpfs", "devtmpfs", "overlay", "squashfs", "proc", "sysfs",
            "cgroup", "cgroup2", "pstore", "debugfs", "tracefs", "securityfs",
            "configfs", "ramfs", "hugetlbfs", "autofs", "binfmt_misc", "mqueue",
            "devpts", "fusectl",
        ]
        return blacklist.contains(type.lowercased())
    }

    static func parseNetDevCounters(_ raw: String) -> [String: (rxBytes: Int64, txBytes: Int64)] {
        var result: [String: (rxBytes: Int64, txBytes: Int64)] = [:]
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.hasPrefix("Inter") && !trimmed.hasPrefix("face") else { continue }
            guard let colonIndex = trimmed.firstIndex(of: ":") else { continue }

            let name = trimmed[..<colonIndex].trimmingCharacters(in: .whitespaces)
            // Extract the part after the colon and trim leading whitespace explicitly
            let statsPart = trimmed[trimmed.index(after: colonIndex)...].trimmingCharacters(
                in: .whitespaces)
            let numbers = statsPart.split(whereSeparator: { $0.isWhitespace }).compactMap {
                Int64($0)
            }

            guard numbers.count >= 9 else { continue }
            result[String(name)] = (rxBytes: numbers[0], txBytes: numbers[8])
        }
        return result
    }

    static func parseIpAddrMap(_ raw: String) -> [String: (String?, String?)] {
        var result: [String: (String?, String?)] = [:]
        for line in raw.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 4 else { continue }
            let indexPart = parts[0]
            guard indexPart.hasSuffix(":"), indexPart.dropLast().allSatisfy({ $0.isNumber }) else {
                continue
            }
            let name = String(parts[1])
            let family = String(parts[2])
            let addr = String(parts[3].split(separator: "/").first ?? "")
            var entry = result[name] ?? (nil, nil)
            if family == "inet" {
                entry.0 = addr
            } else if family == "inet6" {
                entry.1 = addr
            }
            result[name] = entry
        }
        return result
    }

    static func parseServiceLines(from raw: String, preferredState: ServiceState?) -> [ServiceInfo]
    {
        var results: [ServiceInfo] = []
        for line in raw.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard parts.count >= 4 else { continue }
            let name = String(parts[0])
            guard name.hasSuffix(".service") else { continue }
            let load = String(parts[1])
            let active = String(parts[2])
            let sub = String(parts[3])
            let desc = parts.count > 4 ? parts[4...].joined(separator: " ") : ""
            results.append(
                ServiceInfo(
                    id: name,
                    name: name,
                    description: desc,
                    loadState: load,
                    activeState: active,
                    subState: sub,
                    state: serviceState(
                        load: load,
                        active: active,
                        sub: sub,
                        result: nil,
                        preferred: preferredState
                    )
                ))
        }
        return results
    }

    static func parseServicesJSON(_ raw: String) -> [ServiceInfo]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("[") || trimmed.hasPrefix("{"),
            let data = trimmed.data(using: .utf8)
        else { return nil }
        guard let decoded = try? JSONDecoder().decode([SystemdUnit].self, from: data) else {
            return nil
        }
        return decoded.compactMap { unit in
            let name = unit.name ?? unit.unit ?? ""
            guard !name.isEmpty else { return nil }
            let load = unit.load_state ?? unit.load ?? ""
            let active = unit.active_state ?? unit.active ?? ""
            let sub = unit.sub_state ?? unit.sub ?? unit.state ?? ""
            return ServiceInfo(
                id: name,
                name: name,
                description: unit.description ?? "",
                loadState: load,
                activeState: active,
                subState: sub,
                state: serviceState(
                    load: load,
                    active: active,
                    sub: sub,
                    result: unit.result,
                    preferred: nil
                )
            )
        }
    }

    static func serviceState(
        load: String,
        active: String,
        sub: String,
        result: String?,
        preferred: ServiceState?
    ) -> ServiceState
    {
        switch SystemdServiceStatePolicy.classify(
            load: load,
            active: active,
            sub: sub,
            result: result,
            preferredFailed: preferred == .failed
        ) {
        case .running:
            return .running
        case .failed:
            return .failed
        case .stopped:
            return .stopped
        case .other(let label):
            return .other(label)
        }
    }

    // MARK: - Capabilities

    static func parseCapabilities(from raw: String) -> ServerCapabilities {
        var caps = ServerCapabilities()
        raw.split(separator: "\n").forEach { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            switch trimmed {
            case _ where trimmed.hasPrefix("HAS_LSBLK"):
                caps.hasLsblk = true
            case _ where trimmed.hasPrefix("HAS_LSBLK_JSON"):
                caps.hasLsblkJSON = true
            case _ where trimmed.hasPrefix("HAS_IP_JSON"):
                caps.hasIPJSON = true
            case _ where trimmed.hasPrefix("HAS_SYSTEMCTL"):
                caps.hasSystemctl = true
            case _ where trimmed.hasPrefix("HAS_JOURNALCTL"):
                caps.hasJournalctl = true
            case _ where trimmed.hasPrefix("HAS_SUDO"):
                caps.hasSudo = true
            case _ where trimmed.hasPrefix("PASSWORDLESS_SUDO"):
                caps.hasSudo = true
                caps.passwordlessSudo = true
            case _ where trimmed.hasPrefix("PACKAGE_MANAGER="):
                caps.packageManager = PackageManager(rawValue: String(trimmed.dropFirst("PACKAGE_MANAGER=".count)))
            case _ where trimmed.hasPrefix("HAS_SYSSTAT"):
                caps.hasSysstat = true
            case _ where trimmed.hasPrefix("HAS_SENSORS"):
                caps.hasSensors = true

            case _ where trimmed.hasPrefix("HAS_NVME"):
                caps.hasNvme = true
            case _ where trimmed.hasPrefix("HAS_ETHTOOL"):
                caps.hasEthtool = true
            case _ where trimmed.hasPrefix("HAS_TMUX"):
                caps.hasTmux = true
            case _ where trimmed.hasPrefix("TMUX_WORKS"):
                caps.hasTmux = true
                caps.tmuxWorks = true
            case _ where trimmed.hasPrefix("HAS_DOCKER"):
                caps.hasDocker = true
            case _ where trimmed.hasPrefix("DOCKER_NEEDS_SUDO"):
                caps.dockerNeedsSudo = true
            case _ where trimmed.hasPrefix("IS_PODMAN"):
                caps.isPodman = true
            default:
                if caps.kernel == nil
                    && !trimmed.isEmpty
                    && !trimmed.hasPrefix("HAS_")
                    && !trimmed.hasPrefix("PACKAGE_MANAGER=")
                    && trimmed != "PASSWORDLESS_SUDO"
                    && trimmed != "DOCKER_NEEDS_SUDO"
                    && trimmed != "IS_PODMAN"
                    && trimmed != "TMUX_WORKS"
                {
                    caps.kernel = trimmed
                }
            }
        }
        #if DEBUG
            Logger.ssh.debug("Parsed capabilities: \(String(describing: caps))")
        #endif
        return caps
    }

    // MARK: - Temperature Parsing

    /// Parse temperatures from thermal zones (e.g., /sys/class/thermal)
    static func parseThermalZones(raw: String) -> [TemperatureReading] {
        var readings: [TemperatureReading] = []
        let lines = raw.split(separator: "\n")

        for line in lines {
            let parts = line.split(separator: ":")
            guard parts.count >= 2 else { continue }

            let name = String(parts[0]).trimmingCharacters(in: .whitespaces)
            guard let milliCelsius = Int(parts[1].trimmingCharacters(in: .whitespaces)) else {
                continue
            }
            let celsius = Double(milliCelsius) / 1000.0

            let reading = TemperatureReading(
                id: name,
                sensorName: name,
                label: name.replacingOccurrences(of: "_", with: " ").capitalized,
                currentCelsius: celsius,
                highCelsius: 85.0,  // Default warning threshold
                criticalCelsius: 100.0  // Default critical threshold
            )
            readings.append(reading)
        }

        return readings
    }

    /// Parse raw thermal zone temperatures (just numeric values from /sys/class/thermal/thermal_zone*/temp)
    internal static func parseRawThermalTemp(raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.split(separator: "\n")

        // Get the first valid temperature reading
        for line in lines {
            if let milliCelsius = Int(line.trimmingCharacters(in: .whitespaces)) {
                return Double(milliCelsius) / 1000.0
            }
        }
        return nil
    }

    /// Parse lm-sensors output (JSON format preferred)
    internal static func parseTemperatures(from raw: String) -> SystemTemperatures {
        var temps = SystemTemperatures()

        // First try to find CPU temperature from any source
        let sections = splitSections(raw: raw)

        // Try thermal zones first
        if let thermalRaw = sections["THERMAL_ZONES"] {
            let readings = parseThermalZones(raw: thermalRaw)
            temps.all.append(contentsOf: readings)

            // Find CPU temperature
            if let cpuReading = readings.first(where: {
                $0.sensorName.lowercased().contains("cpu")
                    || $0.sensorName.lowercased().contains("core")
                    || $0.sensorName.lowercased().contains("package")
            }) {
                temps.cpu = cpuReading
            } else if let firstReading = readings.first {
                // Use first available reading as CPU temp if no specific CPU sensor found
                temps.cpu = firstReading
            }
        }

        // Try raw CPU temp
        if temps.cpu == nil, let cpuTempRaw = sections["CPU_TEMP"] {
            if let celsius = parseRawThermalTemp(raw: cpuTempRaw) {
                temps.cpu = TemperatureReading(
                    id: "cpu",
                    sensorName: "CPU",
                    label: "CPU",
                    currentCelsius: celsius,
                    highCelsius: 85.0,
                    criticalCelsius: 100.0
                )
            }
        }

        // Try sensors command output
        if let sensorsRaw = sections["SENSORS"], !sensorsRaw.contains("NO_SENSORS") {
            let sensorsReadings = parseSensorsOutput(raw: sensorsRaw)

            // Merge sensors readings, avoiding duplicates
            for reading in sensorsReadings {
                if !temps.all.contains(where: { $0.id == reading.id }) {
                    temps.all.append(reading)
                }
            }

            // Update CPU temp if we found a better reading
            if temps.cpu == nil {
                temps.cpu = sensorsReadings.first(where: {
                    $0.label.lowercased().contains("core") || $0.label.lowercased().contains("cpu")
                        || $0.label.lowercased().contains("package")
                })
            }

            // Find GPU temp
            temps.gpu = sensorsReadings.first(where: {
                $0.sensorName.lowercased().contains("gpu")
                    || $0.sensorName.lowercased().contains("nvidia")
                    || $0.sensorName.lowercased().contains("amdgpu")
                    || $0.sensorName.lowercased().contains("radeon")
            })
        }

        return temps
    }

    /// Parse lm-sensors plain text output
    private static func parseSensorsOutput(raw: String) -> [TemperatureReading] {
        var readings: [TemperatureReading] = []
        var currentSensor = ""

        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false)

        for line in lines {
            let lineStr = String(line)

            // New sensor block (line without leading whitespace that's not empty)
            if !lineStr.isEmpty && !lineStr.hasPrefix(" ") && !lineStr.hasPrefix("\t")
                && !lineStr.contains(":")
            {
                currentSensor = lineStr.trimmingCharacters(in: .whitespaces)
                continue
            }

            // Temperature reading line (contains °C or +XX.X)
            guard lineStr.contains("°C") || lineStr.contains("+") && lineStr.contains(".") else {
                continue
            }

            let parts = lineStr.split(separator: ":")
            guard parts.count >= 2 else { continue }

            let label = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let valuePart = String(parts[1])

            // Extract temperature value
            var current: Double?
            var high: Double?
            var critical: Double?

            // Parse patterns like "+45.0°C" or "45.0°C" or "(high = +85.0°C, crit = +100.0°C)"
            let tempPattern = #"([+-]?\d+\.?\d*)\s*°?C"#
            if let regex = try? NSRegularExpression(pattern: tempPattern) {
                let nsRange = NSRange(valuePart.startIndex..., in: valuePart)
                let matches = regex.matches(in: valuePart, range: nsRange)

                for (index, match) in matches.enumerated() {
                    if let range = Range(match.range(at: 1), in: valuePart) {
                        let tempValue = Double(valuePart[range])
                        if index == 0 {
                            current = tempValue
                        } else if valuePart.lowercased().contains("high") && index == 1 {
                            high = tempValue
                        } else if valuePart.lowercased().contains("crit") {
                            critical = tempValue
                        }
                    }
                }
            }

            guard let currentTemp = current else { continue }

            let reading = TemperatureReading(
                id: "\(currentSensor)-\(label)",
                sensorName: currentSensor,
                label: label,
                currentCelsius: currentTemp,
                highCelsius: high,
                criticalCelsius: critical
            )
            readings.append(reading)
        }

        return readings
    }

    static func severity(from priority: String?) -> AlertSeverity {
        guard let p = priority else { return .info }
        switch p {
        case "0", "1", "2": return .critical
        case "3", "4": return .warning
        default: return .info
        }
    }

    static func category(from message: String, source: String?) -> AlertCategory {
        let lowerMsg = message.lowercased()
        let lowerSource = source?.lowercased() ?? ""
        if lowerSource.contains("cpu") { return .cpu }
        if lowerMsg.contains("memory") || lowerMsg.contains("oom") { return .memory }
        if lowerMsg.contains("disk") || lowerMsg.contains("ext4") || lowerMsg.contains("btrfs") {
            return .disk
        }
        if lowerSource.contains("network") || lowerSource.contains("systemd-networkd") {
            return .network
        }
        if !lowerSource.isEmpty { return .service }
        return .other
    }

    static func timestamp(from raw: String?) -> Date {
        guard let raw, let micros = Double(raw) else { return Date() }
        return Date(timeIntervalSince1970: micros / 1_000_000.0)
    }

    // MARK: - Helpers
    static func tokenizeKeyValueLine(_ line: String) -> [(key: String, value: String?)] {
        var tokens: [(String, String?)] = []
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        for part in parts {
            let keyValue = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard keyValue.count == 2 else { continue }
            let key = keyValue[0]
            let value = keyValue[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            tokens.append((key, value))
        }
        return tokens
    }

    static func bytes(fromSizeString value: String) -> Int64? {
        guard !value.isEmpty else { return nil }
        if let numeric = Double(value) {
            return Int64(numeric)
        }
        let suffix = value.last
        let numberString = value.dropLast()
        guard let number = Double(numberString) else { return nil }
        switch suffix?.uppercased() {
        case "K": return Int64(number * 1024)
        case "M": return Int64(number * 1024 * 1024)
        case "G": return Int64(number * 1024 * 1024 * 1024)
        case "T": return Int64(number * 1024 * 1024 * 1024 * 1024)
        default: return Int64(number)
        }
    }

    // MARK: - Docker Parsing

    static func parseDockerContainers(raw: String) -> [DockerContainer] {
        raw.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line -> DockerContainer? in
                let trimmed = String(line).trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, trimmed.hasPrefix("{") else { return nil }
                guard let data = trimmed.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return nil }

                let idRaw = json["ID"] as? String ?? ""
                let name = (json["Names"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let image = json["Image"] as? String ?? ""
                let imageID = json["ImageID"] as? String ?? ""
                let statusStr = json["Status"] as? String ?? ""
                let stateStr = (json["State"] as? String ?? "").lowercased()
                let portsRaw = json["Ports"] as? String ?? ""
                let command = json["Command"] as? String ?? ""
                let created = json["CreatedAt"] as? String ?? ""
                let labels = json["Labels"] as? String ?? ""

                let status: DockerContainerStatus
                switch stateStr {
                case "running": status = .running
                case "exited": status = .exited
                case "paused": status = .paused
                case "restarting": status = .restarting
                case "created": status = .created
                case "dead": status = .dead
                case "removing": status = .removing
                default: status = .unknown
                }

                // Parse ports: "0.0.0.0:80->80/tcp, :::80->80/tcp" → ["80->80/tcp"]
                let ports = portsRaw.isEmpty ? [] : portsRaw
                    .components(separatedBy: ", ")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }

                // Parse compose and pod labels from "key=value,key=value" format
                var composeProject: String?
                var composeService: String?
                var podName = (json["PodName"] as? String ?? json["Pod"] as? String)?
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                for pair in labels.components(separatedBy: ",") {
                    let kv = pair.components(separatedBy: "=")
                    guard kv.count >= 2 else { continue }
                    let k = kv[0].trimmingCharacters(in: .whitespaces)
                    let v = kv[1...].joined(separator: "=").trimmingCharacters(in: .whitespaces)
                    if [
                        "com.docker.compose.project",
                        "io.podman.compose.project"
                    ].contains(k) { composeProject = v }
                    if [
                        "com.docker.compose.service",
                        "io.podman.compose.service"
                    ].contains(k) { composeService = v }
                    if [
                        "io.podman.pod.name",
                        "podman.pod.name"
                    ].contains(k), !v.isEmpty { podName = v }
                }

                return DockerContainer(
                    id: idRaw,
                    shortID: String(idRaw.prefix(12)),
                    name: name,
                    image: image,
                    imageID: imageID,
                    status: status,
                    statusString: statusStr,
                    ports: ports,
                    composeProject: composeProject,
                    composeService: composeService,
                    podName: podName,
                    createdAt: created,
                    command: command
                )
            }
    }

    static func parseDockerStats(raw: String) -> [DockerContainerStats] {
        raw.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line -> DockerContainerStats? in
                let trimmed = String(line).trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty, trimmed.hasPrefix("{") else { return nil }
                guard let data = trimmed.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return nil }

                let id = json["ID"] as? String ?? json["Container"] as? String ?? ""
                let name = (json["Name"] as? String ?? json["Container"] as? String ?? "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

                func parsePercent(_ s: String) -> Double {
                    Double(s.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)) ?? 0
                }

                func parseBytes(_ s: String) -> Int64 {
                    let parts = s.trimmingCharacters(in: .whitespaces).components(separatedBy: " ")
                    guard let num = Double(parts.first ?? "") else { return 0 }
                    let unit = parts.last?.lowercased() ?? ""
                    switch unit {
                    case "b": return Int64(num)
                    case "kb", "kib": return Int64(num * 1024)
                    case "mb", "mib": return Int64(num * 1024 * 1024)
                    case "gb", "gib": return Int64(num * 1024 * 1024 * 1024)
                    case "tb", "tib": return Int64(num * 1024 * 1024 * 1024 * 1024)
                    default: return Int64(num)
                    }
                }

                let cpuStr = json["CPUPerc"] as? String ?? "0%"
                let memStr = json["MemUsage"] as? String ?? "0B / 0B"
                let memPercStr = json["MemPerc"] as? String ?? "0%"
                let netStr = json["NetIO"] as? String ?? "0B / 0B"
                let blockStr = json["BlockIO"] as? String ?? "0B / 0B"
                let pidsStr = json["PIDs"] as? String ?? "0"

                func splitIO(_ s: String) -> (Int64, Int64) {
                    let parts = s.components(separatedBy: " / ")
                    return (parseBytes(parts.first ?? ""), parseBytes(parts.last ?? ""))
                }

                let (memUsed, memLimit) = splitIO(memStr)
                let (netRx, netTx) = splitIO(netStr)
                let (blockR, blockW) = splitIO(blockStr)

                return DockerContainerStats(
                    id: id,
                    name: name,
                    cpuPercent: parsePercent(cpuStr),
                    memUsageBytes: memUsed,
                    memLimitBytes: memLimit,
                    memPercent: parsePercent(memPercStr),
                    netRxBytes: netRx,
                    netTxBytes: netTx,
                    blockReadBytes: blockR,
                    blockWriteBytes: blockW,
                    pids: Int(pidsStr) ?? 0
                )
            }
    }

    static func parseDockerEvents(raw: String) -> [DockerContainerEvent] {
        raw.split(separator: "\n", omittingEmptySubsequences: true)
            .compactMap { line -> DockerContainerEvent? in
                let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed.hasPrefix("{") else { return nil }
                guard let data = trimmed.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                else { return nil }

                let timeNumber = json["timeNano"] as? Double
                    ?? json["time"] as? Double
                    ?? json["TimeNano"] as? Double
                    ?? json["Time"] as? Double
                let timestamp = timeNumber.map {
                    $0 > 9_999_999_999 ? Date(timeIntervalSince1970: $0 / 1_000_000_000) : Date(timeIntervalSince1970: $0)
                } ?? Date()

                let action = (json["Action"] as? String ?? json["status"] as? String ?? "event")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let actor = json["Actor"] as? [String: Any]
                let attributes = actor?["Attributes"] as? [String: Any]
                let actorName = (attributes?["name"] as? String ?? json["id"] as? String ?? "container")
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))

                var detailParts: [String] = []
                for key in ["exitCode", "signal", "health_status", "image"] {
                    if let value = attributes?[key] as? String, !value.isEmpty {
                        detailParts.append("\(key)=\(value)")
                    }
                }
                if let from = json["from"] as? String, !from.isEmpty, !detailParts.contains(where: { $0.contains("image=") }) {
                    detailParts.append("image=\(from)")
                }

                let eventID = (json["id"] as? String ?? actor?["ID"] as? String ?? actorName) + "|\(action)|\(timestamp.timeIntervalSince1970)"
                return DockerContainerEvent(
                    id: eventID,
                    timestamp: timestamp,
                    action: action,
                    actorName: actorName,
                    detail: detailParts.joined(separator: " • ")
                )
            }
            .sorted { $0.timestamp > $1.timestamp }
    }

}

// MARK: - Helper structs

private struct DiskstatSnapshot {
    let reads: Int64
    let writes: Int64
    let sectorsRead: Int64
    let sectorsWritten: Int64
    let readTime: Int64
    let writeTime: Int64
    let ioMs: Int64
}

private struct SystemdUnit: Codable {
    let name: String?
    let unit: String?
    let description: String?
    let load_state: String?
    let load: String?
    let active_state: String?
    let active: String?
    let sub_state: String?
    let sub: String?
    let state: String?
    let result: String?
}

extension Collection {
    fileprivate subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
