import Foundation

struct SectionedSSHOutput {
    let sections: [String: String]
    
    subscript(_ key: String) -> String? {
        sections[key]
    }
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
    
    // MARK: - CPU
    static func parseCPU(from cpuStatRaw: String, loadRaw: String, uptimeRaw: String, previous: CPUSummary?) -> CPUSummary {
        let loadParts = loadRaw.split(whereSeparator: { $0.isWhitespace })
        let load1 = Double(loadParts[safe: 0] ?? "") ?? 0
        let load5 = Double(loadParts[safe: 1] ?? "") ?? 0
        let load15 = Double(loadParts[safe: 2] ?? "") ?? 0
        
        let uptimeSeconds = Double(uptimeRaw.split(whereSeparator: { $0.isWhitespace }).first ?? "") ?? 0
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
                    systemShare = max(0, (snapshot.system - previousSnapshot.system) / deltaTotal * 100)
                    idleShare = max(0, (snapshot.idle - previousSnapshot.idle) / deltaTotal * 100)
                    iowaitShare = max(0, (snapshot.iowait - previousSnapshot.iowait) / deltaTotal * 100)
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
            mounts.append(DiskMount(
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
    
    static func parseLsblk(lsblkRaw: String) -> [String: (mountPoint: String?, fsType: String?, sizeBytes: Int64?)] {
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
    
    static func parseDiskstats(currentRaw: String, previousRaw: String?, intervalSeconds: TimeInterval) -> [DiskDeviceStats] {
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
            
            results.append(DiskDeviceStats(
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
                  ifaceIndex + 1 < pathParts.count else { continue }
            let iface = String(pathParts[ifaceIndex + 1])
            let speed = String(parts[1]).trimmingCharacters(in: .whitespaces)
            map[iface] = speed
        }
        return map
    }

    static func parseInterfaces(netDevRaw: String,
                                ipAddrRaw: String,
                                netSpeedRaw: String? = nil,
                                previousNetDevRaw: String?,
                                intervalSeconds: TimeInterval,
                                defaultRouteIface: String?) -> [NetworkInterfaceSample] {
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
                  devIndex + 1 < parts.count else { continue }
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
            processes.append(ProcessInfo(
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
            parseServiceLines(from: failedRaw, preferredState: .failed).forEach { map[$0.name] = $0 }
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
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let ipv4Pattern = #"^(25[0-5]|2[0-4]\d|[01]?\d\d?)\.(25[0-5]|2[0-4]\d|[01]?\d\d?)\.(25[0-5]|2[0-4]\d|[01]?\d\d?)\.(25[0-5]|2[0-4]\d|[01]?\d\d?)$"#
        let ip = trimmed.range(of: ipv4Pattern, options: .regularExpression) != nil ? trimmed : nil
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
                  let entry = try? decoder.decode(JournalEntryJSON.self, from: data) else { continue }
            let message = entry.MESSAGE ?? "(no message)"
            let source = entry._SYSTEMD_UNIT ?? entry.SYSLOG_IDENTIFIER
            let severity = severity(from: entry.PRIORITY)
            let category = category(from: message, source: source)
            let timestamp = timestamp(from: entry.__REALTIME_TIMESTAMP)
            events.append(LogEvent(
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
            "devpts", "fusectl"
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
            let statsPart = trimmed[trimmed.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)
            let numbers = statsPart.split(whereSeparator: { $0.isWhitespace }).compactMap { Int64($0) }
            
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
            guard indexPart.hasSuffix(":"), indexPart.dropLast().allSatisfy({ $0.isNumber }) else { continue }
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
    
    static func parseServiceLines(from raw: String, preferredState: ServiceState?) -> [ServiceInfo] {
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
            results.append(ServiceInfo(
                id: name,
                name: name,
                description: desc,
                loadState: load,
                activeState: active,
                subState: sub,
                state: serviceState(active: active, sub: sub, preferred: preferredState)
            ))
        }
        return results
    }
    
    static func parseServicesJSON(_ raw: String) -> [ServiceInfo]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("[") || trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8) else { return nil }
        guard let decoded = try? JSONDecoder().decode([SystemdUnit].self, from: data) else { return nil }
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
                state: serviceState(active: active, sub: sub, preferred: nil)
            )
        }
    }
    
    static func serviceState(active: String, sub: String, preferred: ServiceState?) -> ServiceState {
        if let preferred { return preferred }
        let activeLower = active.lowercased()
        let subLower = sub.lowercased()
        
        // Authoritative running states
        if activeLower == "active" && (subLower == "running" || subLower == "listening") { return .running }
        
        // Authoritative failed states
        if activeLower == "failed" || subLower == "failed" { return .failed }
        
        // Inactive/Stopped states
        if subLower == "dead" || activeLower == "inactive" { return .stopped }
        
        // active (exited) or other transitional states
        return .other(sub.isEmpty ? active : sub)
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
            case _ where trimmed.hasPrefix("HAS_SYSSTAT"):
                caps.hasSysstat = true
            case _ where trimmed.hasPrefix("HAS_SENSORS"):
                caps.hasSensors = true
            case _ where trimmed.hasPrefix("HAS_SMART"):
                caps.hasSmart = true
            case _ where trimmed.hasPrefix("HAS_NVME"):
                caps.hasNvme = true
            case _ where trimmed.hasPrefix("HAS_ETHTOOL"):
                caps.hasEthtool = true
            case _ where trimmed.hasPrefix("HAS_DOCKER"):
                caps.hasDocker = true
            default:
                if caps.kernel == nil && !trimmed.isEmpty && !trimmed.hasPrefix("HAS_") {
                    caps.kernel = trimmed
                }
            }
        }
        #if DEBUG
        debugPrint("Parsed capabilities: \(caps)")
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
            guard let milliCelsius = Int(parts[1].trimmingCharacters(in: .whitespaces)) else { continue }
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
                $0.sensorName.lowercased().contains("cpu") || 
                $0.sensorName.lowercased().contains("core") ||
                $0.sensorName.lowercased().contains("package")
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
                    $0.label.lowercased().contains("core") ||
                    $0.label.lowercased().contains("cpu") ||
                    $0.label.lowercased().contains("package")
                })
            }
            
            // Find GPU temp
            temps.gpu = sensorsReadings.first(where: {
                $0.sensorName.lowercased().contains("gpu") ||
                $0.sensorName.lowercased().contains("nvidia") ||
                $0.sensorName.lowercased().contains("amdgpu") ||
                $0.sensorName.lowercased().contains("radeon")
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
            if !lineStr.isEmpty && !lineStr.hasPrefix(" ") && !lineStr.hasPrefix("\t") && !lineStr.contains(":") {
                currentSensor = lineStr.trimmingCharacters(in: .whitespaces)
                continue
            }
            
            // Temperature reading line (contains °C or +XX.X)
            guard lineStr.contains("°C") || lineStr.contains("+") && lineStr.contains(".") else { continue }
            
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
        if lowerMsg.contains("disk") || lowerMsg.contains("ext4") || lowerMsg.contains("btrfs") { return .disk }
        if lowerSource.contains("network") || lowerSource.contains("systemd-networkd") { return .network }
        if !lowerSource.isEmpty { return .service }
        return .other
    }

    static func timestamp(from raw: String?) -> Date {
        guard let raw, let micros = Double(raw) else { return Date() }
        return Date(timeIntervalSince1970: micros / 1_000_000.0)
    }
    
    // MARK: - SMART Health Parsing
    
    internal static func parseSmartHealth(from raw: String) -> [SmartDeviceHealth] {
        var devices: [SmartDeviceHealth] = []
        let sections = splitSections(raw: raw)
        
        // Look for SMART_xxx sections
        for (key, value) in sections.sections {
            guard key.hasPrefix("SMART_") else { continue }
            let deviceName = String(key.dropFirst(6)) // Remove "SMART_"
            
            if value.contains("ACCESS_DENIED") || value.contains("NO_SMARTCTL") {
                continue
            }
            
            if let device = parseSmartDevice(raw: value, deviceName: deviceName) {
                devices.append(device)
            }
        }
        
        return devices
    }
    
    private static func parseSmartDevice(raw: String, deviceName: String) -> SmartDeviceHealth? {
        var model: String?
        var serial: String?
        var health = SmartHealthStatus.unknown
        var temperature: Double?
        var powerOnHours: Int?
        var reallocatedSectors: Int?
        var attributes: [SmartAttribute] = []
        
        let lines = raw.split(separator: "\n")
        
        for line in lines {
            let lineStr = String(line).trimmingCharacters(in: .whitespaces)
            
            // Model
            if lineStr.hasPrefix("Device Model:") || lineStr.hasPrefix("Model Number:") {
                model = lineStr.components(separatedBy: ":").dropFirst().joined(separator: ":").trimmingCharacters(in: .whitespaces)
            }
            
            // Serial
            if lineStr.hasPrefix("Serial Number:") {
                serial = lineStr.components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces)
            }
            
            // Health status
            if lineStr.contains("SMART overall-health self-assessment test result:") ||
               lineStr.contains("SMART Health Status:") {
                let parts = lineStr.components(separatedBy: ":")
                if let statusPart = parts.last?.trimmingCharacters(in: .whitespaces).uppercased() {
                    if statusPart.contains("PASSED") || statusPart.contains("OK") {
                        health = .passed
                    } else if statusPart.contains("FAILED") {
                        health = .failed
                    }
                }
            }
            
            // Temperature (multiple formats)
            if lineStr.contains("Temperature_Celsius") || lineStr.contains("Airflow_Temperature") ||
               lineStr.contains("Temperature:") {
                if let temp = extractTemperature(from: lineStr) {
                    temperature = temp
                }
            }
            
            // Power on hours
            if lineStr.contains("Power_On_Hours") || lineStr.contains("Power On Hours:") {
                if let hours = extractNumericValue(from: lineStr) {
                    powerOnHours = Int(hours)
                }
            }
            
            // Reallocated sectors
            if lineStr.contains("Reallocated_Sector") || lineStr.contains("Reallocated Sector Count") {
                if let sectors = extractNumericValue(from: lineStr) {
                    reallocatedSectors = Int(sectors)
                }
            }
            
            // Parse SMART attributes table row
            if let attr = parseSmartAttributeLine(lineStr) {
                attributes.append(attr)
            }
        }
        
        return SmartDeviceHealth(
            id: deviceName,
            devicePath: "/dev/\(deviceName)",
            model: model,
            serial: serial,
            health: health,
            temperature: temperature,
            powerOnHours: powerOnHours,
            reallocatedSectors: reallocatedSectors,
            attributes: attributes
        )
    }
    
    private static func extractTemperature(from line: String) -> Double? {
        // Pattern: look for numbers followed by "C" or in last column
        let pattern = #"(\d+)\s*(?:°?C|Celsius)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) {
            let range = NSRange(line.startIndex..., in: line)
            if let match = regex.firstMatch(in: line, range: range),
               let tempRange = Range(match.range(at: 1), in: line) {
                return Double(line[tempRange])
            }
        }
        
        // Fallback: try to get the last numeric value
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        for part in parts.reversed() {
            if let value = Double(part), value > 0 && value < 150 {
                return value
            }
        }
        return nil
    }
    
    private static func extractNumericValue(from line: String) -> Double? {
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        for part in parts.reversed() {
            let cleaned = part.filter { $0.isNumber }
            if let value = Double(cleaned), value > 0 {
                return value
            }
        }
        return nil
    }
    
    private static func parseSmartAttributeLine(_ line: String) -> SmartAttribute? {
        // SMART attributes table format:
        // ID# ATTRIBUTE_NAME          FLAG     VALUE WORST THRESH TYPE      UPDATED  WHEN_FAILED RAW_VALUE
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        guard parts.count >= 10 else { return nil }
        guard let id = Int(parts[0]) else { return nil }
        
        let name = String(parts[1])
        guard let value = Int(parts[3]) else { return nil }
        guard let worst = Int(parts[4]) else { return nil }
        guard let threshold = Int(parts[5]) else { return nil }
        let rawValue = String(parts.last ?? "")
        
        return SmartAttribute(
            id: id,
            name: name.replacingOccurrences(of: "_", with: " "),
            value: value,
            worst: worst,
            threshold: threshold,
            rawValue: rawValue
        )
    }
    
    // MARK: - Docker Parsing
    
    internal static func parseDockerContainers(from raw: String) -> [DockerContainer] {
        var containers: [DockerContainer] = []
        let sections = splitSections(raw: raw)
        
        guard let psRaw = sections["DOCKER_PS"], !psRaw.contains("NO_DOCKER") else {
            return []
        }
        if psRaw.contains("DOCKER_PERMISSION_DENIED") {
            return []
        }
        
        // Parse docker ps output (JSON format)
        let lines = psRaw.split(separator: "\n")
        for line in lines {
            let lineStr = String(line).trimmingCharacters(in: .whitespaces)
            guard !lineStr.isEmpty else { continue }
            guard lineStr.hasPrefix("{") else { continue }
            
            if let container = parseDockerContainerJSON(lineStr) {
                containers.append(container)
            }
        }
        
        // Merge with stats if available
        if let statsRaw = sections["DOCKER_STATS"] {
            if statsRaw.contains("DOCKER_PERMISSION_DENIED") {
                return containers
            }
            let stats = parseDockerStats(from: statsRaw)
            for i in containers.indices {
                containers[i].stats = stats[containers[i].id] ?? stats[containers[i].name]
            }
        }
        
        return containers
    }
    
    private static func parseDockerContainerJSON(_ json: String) -> DockerContainer? {
        guard let data = json.data(using: .utf8) else { return nil }
        
        do {
            if let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let id = dict["ID"] as? String ?? dict["id"] as? String ?? ""
                let names = dict["Names"] as? String ?? dict["name"] as? String ?? ""
                let image = dict["Image"] as? String ?? dict["image"] as? String ?? ""
                let stateStr = dict["State"] as? String ?? dict["state"] as? String ?? "unknown"
                let statusStr = dict["Status"] as? String ?? ""
                
                let status = ContainerStatus(rawValue: stateStr.lowercased()) ?? .unknown
                
                // Parse ports
                var ports: [PortMapping] = []
                if let portsStr = dict["Ports"] as? String {
                    ports = parsePortMappings(from: portsStr)
                }
                
                return DockerContainer(
                    id: id,
                    name: names.trimmingCharacters(in: CharacterSet(charactersIn: "/")),
                    image: image,
                    status: status,
                    state: statusStr,
                    createdAt: nil,
                    stats: nil,
                    ports: ports
                )
            }
        } catch {
            debugPrint("Failed to parse Docker container JSON: \(error)")
        }
        
        return nil
    }
    
    private static func parsePortMappings(from str: String) -> [PortMapping] {
        var ports: [PortMapping] = []
        
        // Format: "0.0.0.0:8080->80/tcp, 0.0.0.0:443->443/tcp"
        let mappings = str.split(separator: ",")
        for mapping in mappings {
            let trimmed = mapping.trimmingCharacters(in: .whitespaces)
            
            // Pattern: host:port->container/protocol
            let pattern = #"(?:[\d\.]+:)?(\d+)->(\d+)/(\w+)"#
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) {
                
                if let hostRange = Range(match.range(at: 1), in: trimmed),
                   let containerRange = Range(match.range(at: 2), in: trimmed),
                   let protoRange = Range(match.range(at: 3), in: trimmed) {
                    ports.append(PortMapping(
                        hostPort: String(trimmed[hostRange]),
                        containerPort: String(trimmed[containerRange]),
                        protocol_: String(trimmed[protoRange])
                    ))
                }
            }
        }
        
        return ports
    }
    
    private static func parseDockerStats(from raw: String) -> [String: ContainerStats] {
        var stats: [String: ContainerStats] = [:]
        
        let lines = raw.split(separator: "\n")
        for line in lines {
            let lineStr = String(line).trimmingCharacters(in: .whitespaces)
            guard !lineStr.isEmpty, lineStr.hasPrefix("{") else { continue }
            
            if let (key, stat) = parseDockerStatsJSON(lineStr) {
                stats[key] = stat
            }
        }
        
        return stats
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
    
    private static func parseDockerStatsJSON(_ json: String) -> (String, ContainerStats)? {
        guard let data = json.data(using: .utf8) else { return nil }
        
        do {
            if let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let id = dict["ID"] as? String ?? dict["Container"] as? String ?? ""
                let name = dict["Name"] as? String ?? ""
                
                // Parse CPU percentage
                let cpuStr = dict["CPUPerc"] as? String ?? "0%"
                let cpu = Double(cpuStr.replacingOccurrences(of: "%", with: "")) ?? 0
                
                // Parse memory
                let memStr = dict["MemUsage"] as? String ?? "0B / 0B"
                let (memUsed, memLimit) = parseMemoryUsage(memStr)
                
                // Parse network
                let netStr = dict["NetIO"] as? String ?? "0B / 0B"
                let (netRx, netTx) = parseIOStats(netStr)
                
                // Parse block IO
                let blockStr = dict["BlockIO"] as? String ?? "0B / 0B"
                let (blockRead, blockWrite) = parseIOStats(blockStr)
                
                let stat = ContainerStats(
                    cpuPercent: cpu,
                    memoryUsed: memUsed,
                    memoryLimit: memLimit,
                    networkRx: netRx,
                    networkTx: netTx,
                    blockRead: blockRead,
                    blockWrite: blockWrite
                )
                
                return (name.isEmpty ? id : name, stat)
            }
        } catch {
            debugPrint("Failed to parse Docker stats JSON: \(error)")
        }
        
        return nil
    }
    
    private static func parseMemoryUsage(_ str: String) -> (Int64, Int64) {
        let parts = str.split(separator: "/")
        guard parts.count == 2 else { return (0, 0) }
        
        let used = parseSizeString(String(parts[0]))
        let limit = parseSizeString(String(parts[1]))
        
        return (used, limit)
    }
    
    private static func parseIOStats(_ str: String) -> (Int64, Int64) {
        let parts = str.split(separator: "/")
        guard parts.count == 2 else { return (0, 0) }
        
        let first = parseSizeString(String(parts[0]))
        let second = parseSizeString(String(parts[1]))
        
        return (first, second)
    }
    
    private static func parseSizeString(_ str: String) -> Int64 {
        let trimmed = str.trimmingCharacters(in: .whitespaces).uppercased()
        
        let pattern = #"([\d.]+)\s*([KMGTP]?I?B)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)) else {
            return 0
        }
        
        guard let valueRange = Range(match.range(at: 1), in: trimmed),
              let unitRange = Range(match.range(at: 2), in: trimmed),
              let value = Double(trimmed[valueRange]) else {
            return 0
        }
        
        let unit = String(trimmed[unitRange])
        let multiplier: Int64 = switch unit {
        case "B": 1
        case "KB", "KIB": 1024
        case "MB", "MIB": 1024 * 1024
        case "GB", "GIB": 1024 * 1024 * 1024
        case "TB", "TIB": 1024 * 1024 * 1024 * 1024
        default: 1
        }
        
        return Int64(value * Double(multiplier))
    }
    
    internal static func parseDockerImages(from raw: String) -> [DockerImage] {
        var images: [DockerImage] = []
        let sections = splitSections(raw: raw)
        
        guard let imagesRaw = sections["DOCKER_IMAGES"], !imagesRaw.contains("NO_DOCKER") else {
            return []
        }
        
        let lines = imagesRaw.split(separator: "\n")
        for line in lines {
            let lineStr = String(line).trimmingCharacters(in: .whitespaces)
            guard !lineStr.isEmpty, lineStr.hasPrefix("{") else { continue }
            
            if let image = parseDockerImageJSON(lineStr) {
                images.append(image)
            }
        }
        
        return images
    }
    
    private static func parseDockerImageJSON(_ json: String) -> DockerImage? {
        guard let data = json.data(using: .utf8) else { return nil }
        
        do {
            if let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let id = dict["ID"] as? String ?? ""
                let repo = dict["Repository"] as? String ?? "<none>"
                let tag = dict["Tag"] as? String ?? "latest"
                let sizeStr = dict["Size"] as? String ?? "0B"
                
                return DockerImage(
                    id: id,
                    repository: repo,
                    tag: tag,
                    size: parseSizeString(sizeStr),
                    createdAt: nil
                )
            }
        } catch {
            debugPrint("Failed to parse Docker image JSON: \(error)")
        }
        
        return nil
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
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

