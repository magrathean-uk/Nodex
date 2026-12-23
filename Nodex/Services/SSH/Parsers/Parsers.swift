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
    let linkStateMap: [String: NetworkLinkState]
    let defaultRouteIface: String?
    let thermalTemp: Double?
}

internal enum Parsers {
    // MARK: - Section splitting
    static func splitSections(raw: String) -> SectionedSSHOutput {
        // Section-splitting logic lives in NodexCore (`SectionedOutputParser`)
        // so it is unit-testable without an iOS runtime. The header rule there
        // requires an uppercase token, so single-line JSON arrays like
        // `[{"unit":...}]` from `systemctl --output=json` are NOT mistaken for
        // section headers (which previously emptied the Services list).
        SectionedSSHOutput(sections: SectionedOutputParser.split(raw))
    }

    /// Parse the static-poll SSH output into typed values off the main thread.
    /// The returned `StaticPollResult` is `Sendable` and safe to pass back to `@MainActor`.
    static func parseStaticPollSections(raw: String) -> StaticPollResult {
        let sections = splitSections(raw: raw)
        return StaticPollResult(
            mounts: parseMounts(dfRaw: sections["DF"] ?? ""),
            addrMap: parseIpAddrMap(sections["IP_ADDR"] ?? ""),
            speedMap: (sections["NET_SPEED"]).map { parseNetworkSpeeds(from: $0) } ?? [:],
            linkStateMap: NetworkLinkState.parseOperstates(sections["NET_STATE"] ?? ""),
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

        let reportedUptime =
            Double(uptimeRaw.split(whereSeparator: { $0.isWhitespace }).first ?? "") ?? 0
        // Double() also reads "inf", "nan" and "1e30"; anything beyond a century counts as not reported.
        let uptimeSeconds = (0...3_200_000_000).contains(reportedUptime) ? reportedUptime : 0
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
        let usedKeys: Set<String> = [
            "MemTotal", "MemFree", "MemAvailable", "Buffers", "Cached", "SReclaimable", "SwapTotal", "SwapFree",
        ]
        // A quarter of the range each, so that no sum of these fields can overflow, here or in a view.
        let largest = Int64.max / 4
        var map: [String: Int64] = [:]
        for line in meminfoRaw.split(separator: "\n") {
            let parts = line.split(separator: ":")
            guard parts.count >= 2 else { continue }
            let key = parts[0].trimmingCharacters(in: .whitespaces)
            guard usedKeys.contains(key) else { continue }
            let valueString = parts[1].split(whereSeparator: { $0.isWhitespace }).first ?? "0"
            guard let value = Int64(valueString), value >= 0 else { continue }
            map[key] = min(SaturatingArithmetic.multiply(value, 1024), largest)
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
            guard let fields = DFLineParser.parse(String(line)) else { continue }
            let device = fields.device
            let fsType = fields.fsType
            let total = fields.totalBytes
            let used = fields.usedBytes
            let mountPoint = fields.mountPoint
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
        netStateRaw: String? = nil,
        previousNetDevRaw: String?,
        intervalSeconds: TimeInterval,
        defaultRouteIface: String?
    ) -> [NetworkInterfaceSample] {
        let addrMap = parseIpAddrMap(ipAddrRaw)
        let speedMap = netSpeedRaw.map { parseNetworkSpeeds(from: $0) } ?? [:]
        let stateMap = netStateRaw.map { NetworkLinkState.parseOperstates($0) } ?? [:]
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
                isUp: stateMap[name] == .up,
                isDefaultRoute: defaultRouteIface == name,
                speed: speedMap[name],
                linkState: stateMap[name] ?? .notReported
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

    /// Adds the services that are installed but not in memory, so a stopped service stays in the list and can be
    /// started again.
    static func addingInstalledServices(to loaded: [ServiceInfo], unitFiles: String, links: String) -> [ServiceInfo] {
        let unlisted = InstalledServicesPolicy.unlisted(
            unitFiles: unitFiles, links: links, listed: Set(loaded.map(\.name))
        ).map { unit in
            ServiceInfo(
                id: unit.name,
                name: unit.name,
                description: "Installed, not loaded",
                loadState: unit.isMasked ? "masked" : InstalledServiceUnit.loadState,
                activeState: "inactive",
                subState: "dead",
                state: unit.isMasked ? .other("masked") : .stopped
            )
        }
        return unlisted.isEmpty ? loaded : (loaded + unlisted).sorted { $0.name < $1.name }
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
        /// journalctl prints a field as a string, as an array of byte values when it is not printable UTF-8
        /// (colour codes are enough), as an array of those when the field repeats, or as null when it is too long.
        struct JournalField: Decodable {
            let values: [String]

            init(from decoder: any Decoder) throws {
                let container = try decoder.singleValueContainer()
                if container.decodeNil() {
                    values = []
                } else if let text = try? container.decode(String.self) {
                    values = [Self.plain(text)]
                } else if let bytes = try? container.decode([UInt8].self) {
                    values = [Self.plain(String(decoding: bytes, as: UTF8.self))]
                } else {
                    values = try container.decode([JournalField].self).flatMap(\.values)
                }
            }

            static func plain(_ text: String) -> String {
                guard text.unicodeScalars.contains("\u{1B}") else { return text }
                return text.replacingOccurrences(
                    of: "\u{1B}(\\[[0-?]*[ -/]*[@-~]|[@-Z\\\\-_])", with: "", options: .regularExpression)
            }
        }
        struct JournalEntryJSON: Decodable {
            let MESSAGE: JournalField?
            let PRIORITY: JournalField?
            let _SYSTEMD_UNIT: JournalField?
            let SYSLOG_IDENTIFIER: JournalField?
            let __REALTIME_TIMESTAMP: JournalField?
        }

        let decoder = JSONDecoder()
        var events: [LogEvent] = []
        var unreadableEntries = 0
        var otherLines = 0
        var saysNoEntries = false
        let lines = raw.split(separator: "\n")
        for line in lines {
            guard let data = line.data(using: .utf8),
                let entry = try? decoder.decode(JournalEntryJSON.self, from: data)
            else {
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("{") {
                    unreadableEntries += 1
                } else if text.contains("-- No entries --") {
                    saysNoEntries = true
                } else if !text.isEmpty {
                    otherLines += 1
                }
                continue
            }
            let messageParts = entry.MESSAGE?.values ?? []
            let message = messageParts.isEmpty ? "(no message)" : messageParts.joined(separator: "\n")
            let source = entry._SYSTEMD_UNIT?.values.first ?? entry.SYSLOG_IDENTIFIER?.values.first
            let severity = severity(from: entry.PRIORITY?.values.first)
            let category = category(from: message, source: source)
            let timestamp = timestamp(from: entry.__REALTIME_TIMESTAMP?.values.first)
            events.append(
                LogEvent(
                    id: UUID(),
                    timestamp: timestamp,
                    category: category,
                    severity: severity,
                    message: message,
                    sourceService: source,
                    priority: entry.PRIORITY?.values.first.flatMap { Int($0) },
                    program: entry.SYSLOG_IDENTIFIER?.values.first
                ))
        }
        // An unreadable journal must not pass for an empty one, which journalctl announces in words.
        if events.isEmpty, unreadableEntries > 0 || (otherLines > 0 && !saysNoEntries) {
            throw NSError(
                domain: "Nodex",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "The server's journal could not be read."]
            )
        }
        if unreadableEntries > 0 {
            Logger.ssh.warning("Skipped \(unreadableEntries) unreadable journal entries")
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
            // Counters are never negative; without this the difference of two samples can overflow.
            guard [reads, sectorsRead, readTime, writes, sectorsWritten, writeTime, ioMs].allSatisfy({ $0 >= 0 })
            else { continue }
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

            // Counters are never negative; without this the difference of two samples can overflow.
            guard numbers.count >= 9, numbers[0] >= 0, numbers[8] >= 0 else { continue }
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
            let parts = SystemdUnitMarkers.droppingLeadingMarker(
                trimmed.split(whereSeparator: { $0.isWhitespace }))
            guard parts.count >= 4 else { continue }
            let name = String(parts[0])
            guard name.hasSuffix(".service") else { continue }
            let load = String(parts[1])
            let active = String(parts[2])
            let sub = String(parts[3])
            guard !SystemdServiceStatePolicy.isNotInstalled(load: load, active: active) else { continue }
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
            guard !SystemdServiceStatePolicy.isNotInstalled(load: load, active: active) else { return nil }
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
        let facts = CapabilityProbeParser.parse(raw)
        let caps = ServerCapabilities(
            kernel: facts.kernel,
            hasLsblk: facts.hasLsblk,
            hasLsblkJSON: facts.hasLsblkJSON,
            hasIPJSON: facts.hasIPJSON,
            hasSystemctl: facts.hasSystemctl,
            hasJournalctl: facts.hasJournalctl,
            hasSudo: facts.hasSudo,
            passwordlessSudo: facts.passwordlessSudo,
            packageManager: facts.packageManager.flatMap { PackageManager(rawValue: $0) },
            hasSysstat: facts.hasSysstat,
            hasSensors: facts.hasSensors,
            hasNvme: facts.hasNvme,
            hasEthtool: facts.hasEthtool,
            hasDocker: facts.hasDocker,
            dockerNeedsSudo: facts.dockerNeedsSudo,
            isPodman: facts.isPodman,
            hasTmux: facts.hasTmux,
            tmuxWorks: facts.tmuxWorks
        )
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

    /// The CPU temperature from the poll's `type:millidegrees` lines. Nil when no zone is named like a CPU:
    /// the first zone is often the board sensor, and nil lets the lm-sensors fallback run.
    internal static func parseRawThermalTemp(raw: String) -> Double? {
        cpuZoneReading(in: parseThermalZones(raw: raw))?.currentCelsius
    }

    /// The first zone named like a CPU. Rockchip's `soc-thermal` covers the whole chip, so it counts only when no
    /// zone is named closer (some boards list it before their core zones).
    static func cpuZoneReading(in zones: [TemperatureReading]) -> TemperatureReading? {
        zones.first(where: { isCPUZoneName($0.sensorName) })
            ?? zones.first(where: { $0.sensorName.lowercased() == "soc-thermal" })
    }

    /// Thermal zones carry looser names than hwmon devices (cpu-thermal, cpu0-thermal).
    static func isCPUZoneName(_ name: String) -> Bool {
        ["cpu", "core", "package"].contains(where: name.lowercased().contains) || isCPUSensorName(name)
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
            if let cpuReading = cpuZoneReading(in: readings) {
                temps.cpu = cpuReading
            }
            // No first-reading fallback: an unnamed zone is not known to be the CPU.
        }

        // Try sensors command output
        if let sensorsRaw = sections["SENSORS"], !sensorsRaw.contains("NO_SENSORS") {
            let sensorsReadings = parseSensorsOutput(raw: sensorsRaw)

            // Merge sensors readings, avoiding duplicates
            var knownIDs = Set(temps.all.map(\.id))
            for reading in sensorsReadings where knownIDs.insert(reading.id).inserted {
                temps.all.append(reading)
            }

            // Update CPU temp if we found a better reading
            if temps.cpu == nil {
                temps.cpu = sensorsReadings.first(where: {
                    !isGPUReading($0)
                        && ($0.label.lowercased().contains("core") || $0.label.lowercased().contains("cpu")
                            || $0.label.lowercased().contains("package"))
                })
            }

            // Find GPU temp (below, after the hwmon CPU reading)
            temps.gpu = sensorsReadings.first(where: isGPUReading)
        }

        // The hwmon reading counts only from a device named like a CPU, after CPU-labelled lm-sensors readings.
        if temps.cpu == nil, let hwmonRaw = sections["CPU_TEMP"] {
            temps.cpu = parseHwmonCPUTemperature(raw: hwmonRaw)
        }

        return temps
    }

    /// A GPU chip, or a reading labelled as the GPU's, is never the CPU reading.
    static func isGPUReading(_ reading: TemperatureReading) -> Bool {
        let chip = reading.sensorName.lowercased()
        return ["gpu", "nvidia", "amdgpu", "radeon", "nouveau"].contains(where: chip.contains)
            || reading.label.lowercased().contains("gpu")
    }

    /// hwmon and thermal-zone names that identify a CPU (case-insensitive); anything else is not a CPU reading.
    static func isCPUSensorName(_ name: String) -> Bool {
        ["coretemp", "k10temp", "zenpower", "cpu_thermal", "soc_thermal", "x86_pkg_temp"]
            .contains(name.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// `name:millidegrees` lines from the temperature command; the first CPU-named device with a value.
    static func parseHwmonCPUTemperature(raw: String) -> TemperatureReading? {
        for line in raw.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":"),
                isCPUSensorName(String(line[..<colon])),
                let milli = Int(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            else { continue }
            return TemperatureReading(
                id: "cpu", sensorName: "CPU", label: "CPU",
                currentCelsius: Double(milli) / 1000.0, highCelsius: 85.0, criticalCelsius: 100.0)
        }
        return nil
    }

    /// Parse lm-sensors output (`sensors -j` JSON or plain text); logic lives in NodexCore.
    private static func parseSensorsOutput(raw: String) -> [TemperatureReading] {
        SensorsOutputParser.parse(raw).map { r in
            TemperatureReading(
                id: "\(r.sensorName)-\(r.label)",
                sensorName: r.sensorName,
                label: r.label,
                currentCelsius: r.currentCelsius,
                highCelsius: r.highCelsius,
                criticalCelsius: r.criticalCelsius
            )
        }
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
        // "nan", "inf" and negative numbers parse as Double but are not sizes.
        func size(_ number: Double) -> Int64? {
            number.isFinite && number >= 0 ? SaturatingArithmetic.int64(number) : nil
        }
        guard !value.isEmpty else { return nil }
        if let numeric = Double(value) {
            return size(numeric)
        }
        let suffix = value.last
        let numberString = value.dropLast()
        guard let number = Double(numberString) else { return nil }
        switch suffix?.uppercased() {
        case "K": return size(number * 1024)
        case "M": return size(number * 1024 * 1024)
        case "G": return size(number * 1024 * 1024 * 1024)
        case "T": return size(number * 1024 * 1024 * 1024 * 1024)
        default: return size(number)
        }
    }

    // MARK: - Docker Parsing

    static func parseDockerContainers(raw: String) -> [DockerContainer] {
        DockerOutputParser.containers(raw: raw).map { c in
            let status: DockerContainerStatus
            switch c.state {
            case "running": status = .running
            case "exited": status = .exited
            case "paused": status = .paused
            case "restarting": status = .restarting
            case "created": status = .created
            case "dead": status = .dead
            case "removing": status = .removing
            default: status = .unknown
            }
            return DockerContainer(
                id: c.id,
                shortID: String(c.id.prefix(12)),
                name: c.name,
                image: c.image,
                imageID: c.imageID,
                status: status,
                statusString: c.statusString,
                ports: c.ports,
                composeProject: c.composeProject,
                composeService: c.composeService,
                podName: c.podName,
                createdAt: c.createdAt,
                command: c.command,
                health: c.health
            )
        }
    }

    static func parseDockerStats(raw: String) -> [DockerContainerStats] {
        DockerOutputParser.stats(raw: raw).map { s in
            DockerContainerStats(
                id: s.id,
                name: s.name,
                cpuPercent: s.cpuPercent,
                memUsageBytes: s.memUsageBytes,
                memLimitBytes: s.memLimitBytes,
                memPercent: s.memPercent,
                netRxBytes: s.netRxBytes,
                netTxBytes: s.netTxBytes,
                blockReadBytes: s.blockReadBytes,
                blockWriteBytes: s.blockWriteBytes,
                pids: s.pids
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
