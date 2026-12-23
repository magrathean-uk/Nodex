import Foundation

// MARK: - On-host facts gathering

/// Builds and parses the single composite command a background cycle runs on
/// the host (over the existing SSH transport) to gather exactly the facts the
/// enabled on-host rules need. One atomic command means facts are either all
/// gathered or all absent — `BackgroundCheckEvaluator` skips on-host rules
/// entirely when facts are absent, so a partial fetch can never produce false
/// "closed port" or "failed service" findings.
public enum BackgroundHostFactsPolicy {
    /// Returns nil when no enabled rule needs on-host facts. `containerRuntime` is nil when the containers can
    /// only be listed with sudo, which a check never uses: container rules are then not read at all, because an
    /// unprivileged list can succeed and still leave them out.
    public static func command(
        for rules: [HealthRule], containerRuntime: ContainerRuntimeBinary? = .docker
    ) throws -> String? {
        var needsCPU = false
        var needsMemory = false
        var needsDisk = false
        var needsFailedServices = false
        var needsGPU = false
        var needsContainers = false
        var ports: Set<Int> = []
        var httpChecks: [(name: String, url: String)] = []

        for rule in rules where rule.enabled {
            switch rule {
            case .threshold(_, let metric, _, _, _):
                switch metric {
                case .cpu: needsCPU = true
                case .memory: needsMemory = true
                case .disk: needsDisk = true
                }
            case .serviceFailed, .anyServiceFailed:
                needsFailedServices = true
            case .containerDown:
                needsContainers = containerRuntime != nil
            case .portClosed(_, let port, _, _):
                ports.insert(port)
            case .httpCheck(_, let name, let url, _, _):
                httpChecks.append((name, url))
            case .gpuThreshold:
                needsGPU = true
            }
        }

        guard needsCPU || needsMemory || needsDisk || needsFailedServices
            || needsGPU || needsContainers || !ports.isEmpty || !httpChecks.isEmpty
        else {
            return nil
        }

        var command = "set +e\n"

        if needsCPU {
            command += """
            printf '[CPU1]\\n'; cat /proc/stat 2>/dev/null | head -n 1
            sleep 1
            printf '[CPU2]\\n'; cat /proc/stat 2>/dev/null | head -n 1
            """
            command += "\n"
        }
        if needsMemory {
            command += "printf '[MEM]\\n'; cat /proc/meminfo 2>/dev/null\n"
        }
        if needsDisk {
            command += "printf '[DISK]\\n'; df -B1 -P / 2>/dev/null\n"
        }
        if needsFailedServices {
            // [FAILED_END] is printed only when systemctl exits 0, so an empty
            // listing from a failed or missing systemctl is never read as
            // "no failed services". --full stops systemd ellipsizing a long unit
            // name to the 80-column PTY (the exact rule name would then never
            // match); --no-pager keeps it from waiting on a terminal pager.
            command += """
            printf '[FAILED]\\n'
            if systemctl --failed --full --no-pager --plain --no-legend --type=service 2>/dev/null; then
              printf '[FAILED_END]\\n'
            fi
            """
            command += "\n"
        }
        if !ports.isEmpty {
            // PORTS_UNAVAILABLE distinguishes "no listener-enumeration tool" from
            // "tool ran, found these ports" so portClosed never false-fires on a
            // host without ss/netstat.
            command += """
            printf '[PORTS]\\n'
            if command -v ss >/dev/null 2>&1; then
              ss -H -ltn 2>/dev/null | awk '{print $4}' | awk -F: '{print $NF}' | sort -nu
            elif command -v netstat >/dev/null 2>&1; then
              netstat -ltn 2>/dev/null | awk 'NR>2 {print $4}' | awk -F: '{print $NF}' | sort -nu
            else
              printf 'PORTS_UNAVAILABLE\\n'
            fi
            """
            command += "\n"
        }
        if !httpChecks.isEmpty {
            command += "printf '[HTTP]\\n'\n"
            for check in httpChecks {
                // 'unavailable' (no HTTP client) is parsed as "unknown", not a
                // failure, so httpCheck never false-fires on a host without
                // curl/wget. curl's error text is dropped: in the PTY it would land
                // between the name and the word 'fail', and the line would not parse.
                // No certificate can be valid for a loopback address, so certificate
                // checks are off there only (the traffic never leaves the host).
                let isLoopback = isLoopbackHTTPS(check.url)
                let curlFlags = isLoopback ? "-kfsS" : "-fsS"
                let wgetFlags = "-q --timeout=5 --spider" + (isLoopback ? " --no-check-certificate" : "")
                command += """
                printf '%s\\t' \(try ShellArgument.quote(check.name))
                if command -v curl >/dev/null 2>&1; then
                  curl \(curlFlags) --connect-timeout 3 --max-time 5 \(try ShellArgument.quote(check.url)) >/dev/null 2>&1 && printf 'ok\\n' || printf 'fail\\n'
                elif command -v wget >/dev/null 2>&1; then
                  wget \(wgetFlags) \(try ShellArgument.quote(check.url)) >/dev/null 2>&1 && printf 'ok\\n' || printf 'fail\\n'
                else
                  printf 'unavailable\\n'
                fi
                """
                command += "\n"
            }
        }
        if needsGPU {
            command += """
            printf '[GPU]\\n'
            if command -v nvidia-smi >/dev/null 2>&1; then
              nvidia-smi --query-gpu=utilization.gpu --format=csv,noheader,nounits 2>/dev/null | head -n 1
            fi
            """
            command += "\n"
        }
        if needsContainers, let containerRuntime {
            // As for services: only a list that was read to its end can say that a container is missing.
            command += """
            printf '[CONTAINERS]\\n'
            if (\(HardenedCommandBuilder.dockerList(binary: containerRuntime))); then
              printf '[CONTAINERS_END]\\n'
            fi
            """
            command += "\n"
        }

        return command
    }

    private static func isLoopbackHTTPS(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString.trimmingCharacters(in: .whitespacesAndNewlines)),
            url.scheme?.lowercased() == "https", let host = url.host?.lowercased()
        else { return false }
        return ["127.0.0.1", "localhost", "::1", "[::1]"].contains(host)
    }

    public static func parse(_ raw: String) -> (facts: HealthFacts, coverage: BackgroundFactCoverage) {
        var section = ""
        var cpu1: [Double] = []
        var cpu2: [Double] = []
        var memTotal: Double?
        var memAvailable: Double?
        var diskUsage: Double?
        var failedServices: Set<String> = []
        var failedServicesEnumerated = false
        var ports: Set<Int> = []
        var portsRequested = false
        var portsUnavailable = false
        var httpResults: [String: Bool] = [:]
        var gpuUsage: Double?
        var containerLines: [String] = []
        var containersEnumerated = false

        let markers: Set<String> = [
            "[CPU1]", "[CPU2]", "[MEM]", "[DISK]", "[FAILED]", "[FAILED_END]", "[PORTS]", "[HTTP]", "[GPU]",
            "[CONTAINERS]", "[CONTAINERS_END]",
        ]

        for line in raw.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if markers.contains(trimmed) {
                section = trimmed
                if trimmed == "[PORTS]" { portsRequested = true }
                if trimmed == "[FAILED_END]" { failedServicesEnumerated = true }
                if trimmed == "[CONTAINERS_END]" { containersEnumerated = true }
                continue
            }

            switch section {
            case "[CPU1]":
                if cpu1.isEmpty, let values = cpuStatValues(trimmed) { cpu1 = values }
            case "[CPU2]":
                if cpu2.isEmpty, let values = cpuStatValues(trimmed) { cpu2 = values }
            case "[MEM]":
                let parts = trimmed.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let value = Double(
                    parts[1].trimmingCharacters(in: .whitespaces)
                        .split(separator: " ").first.map(String.init) ?? ""
                )
                if parts[0] == "MemTotal" { memTotal = value }
                if parts[0] == "MemAvailable" { memAvailable = value }
            case "[DISK]":
                // df -P: Filesystem 1-blocks Used Available Capacity Mounted-on
                let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                guard parts.count >= 6, parts[4].hasSuffix("%"),
                      let percent = Double(parts[4].dropLast())
                else { continue }
                if diskUsage == nil { diskUsage = percent }
            case "[FAILED]":
                let parts = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
                // Some systemd versions prefix a bullet even with --plain.
                let unit = parts.first(where: { $0.hasSuffix(".service") })
                    ?? parts.first(where: { $0 != "●" && $0 != "*" })
                if let unit { failedServices.insert(unit) }
            case "[PORTS]":
                if trimmed == "PORTS_UNAVAILABLE" {
                    portsUnavailable = true
                } else if let port = Int(trimmed) {
                    ports.insert(port)
                }
            case "[HTTP]":
                let parts = trimmed.split(separator: "\t", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                // 'unavailable' → unknown: leave the key absent so the engine,
                // which only fires on an explicit `false`, stays silent.
                switch parts[1] {
                case "ok": httpResults[parts[0]] = true
                case "fail": httpResults[parts[0]] = false
                default: break
                }
            case "[GPU]":
                if gpuUsage == nil, let value = Double(trimmed) { gpuUsage = value }
            case "[CONTAINERS]":
                containerLines.append(trimmed)
            default:
                continue
            }
        }
        var containers: [String: HealthContainerState] = [:]
        for container in DockerOutputParser.containers(raw: containerLines.joined(separator: "\n"))
        where !container.name.isEmpty {
            containers[container.name] = HealthContainerState(container)
        }

        var cpuUsage: Double?
        if cpu1.count >= 5, cpu2.count >= 5 {
            let total1 = cpu1.reduce(0, +)
            let total2 = cpu2.reduce(0, +)
            // idle (index 3) + iowait (index 4) count as not-busy.
            let idle1 = cpu1[3] + cpu1[4]
            let idle2 = cpu2[3] + cpu2[4]
            let totalDelta = total2 - total1
            if totalDelta > 0 {
                let busyDelta = totalDelta - (idle2 - idle1)
                cpuUsage = min(max((busyDelta / totalDelta) * 100, 0), 100)
            }
        }

        var memoryUsage: Double?
        if let memTotal, let memAvailable, memTotal > 0 {
            memoryUsage = min(max((1 - memAvailable / memTotal) * 100, 0), 100)
        }

        let facts = HealthFacts(
            cpuUsage: cpuUsage,
            memoryUsage: memoryUsage,
            diskUsage: diskUsage,
            failedServices: failedServices,
            openPorts: ports,
            httpResults: httpResults,
            gpuUsage: gpuUsage,
            containers: containers
        )
        let coverage = BackgroundFactCoverage(
            // A host running SSH always has a listener, so an empty list means the probe failed.
            portsEnumerated: portsRequested && !portsUnavailable && !ports.isEmpty,
            failedServicesEnumerated: failedServicesEnumerated,
            containersEnumerated: containersEnumerated
        )
        return (facts, coverage)
    }

    private static func cpuStatValues(_ line: String) -> [Double]? {
        let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = parts.first, first == "cpu" else { return nil }
        let values = parts.dropFirst().compactMap(Double.init)
        guard values.count >= 5 else { return nil }
        return Array(values)
    }
}
