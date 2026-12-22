// Fuzz target: Nodex Parsers.swift (Nodex/Services/SSH/Parsers), the parsers for what a remote host prints for the
// poll commands: /proc/stat, /proc/meminfo, df, lsblk, /proc/diskstats, /proc/net/dev, ip addr/route, ps, systemctl
// (text and JSON), journalctl JSON lines, thermal zones, hwmon, lm-sensors, docker ps/stats/events, capability probe.
// All of it is attacker-controlled text (a compromised or hostile server).
//
// Input: byte 0 selects the parser; the rest is UTF-8 text (invalid bytes become U+FFFD) split at 0x1E into up to
// four arguments for parsers that take several (CPU: stat, loadavg, uptime, previous-sample text; diskstats: current,
// previous; interfaces: net/dev, ip addr, net speed, previous net/dev). Selector >= 40 runs every single-argument
// parser on the whole text, which gives the corpus a shared starting point. Input cap 8 KiB.
// Oracles beyond crashes: CPU usage figures are finite and within 0...100; byte counts parsed from sizes are not
// negative; calling a parser twice on the same text returns the same value (no hidden state).
import Foundation
import NodexCore
@testable import NodexParsersLib

private func parts(_ text: String) -> [String] {
    var out = text.split(separator: "\u{1E}", omittingEmptySubsequences: false).map(String.init)
    while out.count < 4 { out.append("") }
    return out
}

private func checkCPU(_ summary: CPUSummary) {
    guard summary.totalUsage.isFinite, (0...100).contains(summary.totalUsage) else {
        fatalError("CPU total usage out of range: \(summary.totalUsage)")
    }
    for core in summary.perCore where !(core.totalUsage.isFinite && (0...100).contains(core.totalUsage)) {
        fatalError("CPU core usage out of range: \(core.totalUsage)")
    }
}

private func single(_ index: Int, _ text: String) {
    switch index {
    case 0:
        let a = Parsers.splitSections(raw: text), b = Parsers.splitSections(raw: text)
        if a.sections != b.sections { fatalError("splitSections is not deterministic") }
    case 1: _ = Parsers.parseStaticPollSections(raw: text)
    case 2: _ = Parsers.parseMemory(from: text)
    case 3: _ = Parsers.parseMounts(dfRaw: text)
    case 4: _ = Parsers.parseLsblk(lsblkRaw: text)
    case 5: _ = Parsers.parseNetworkSpeeds(from: text)
    case 6: _ = Parsers.parseDefaultRoute(from: text)
    case 7: _ = Parsers.parseTopProcesses(psRaw: text)
    case 8: _ = Parsers.parseServices(from: text)
    case 9: _ = Parsers.parsePublicIP(text)
    case 10: _ = try? Parsers.parseJournalEvents(from: text)
    case 11: _ = Parsers.parseCapabilities(from: text)
    case 12: _ = Parsers.parseThermalZones(raw: text)
    case 13: _ = Parsers.parseRawThermalTemp(raw: text)
    case 14: _ = Parsers.parseTemperatures(from: text)
    case 15: _ = Parsers.parseHwmonCPUTemperature(raw: text)
    case 16: _ = Parsers.parseDockerContainers(raw: text)
    case 17: _ = Parsers.parseDockerStats(raw: text)
    case 18: _ = Parsers.parseDockerEvents(raw: text)
    case 19:
        if let bytes = Parsers.bytes(fromSizeString: text), bytes < 0 { fatalError("negative size \(bytes)") }
    case 20: _ = Parsers.tokenizeKeyValueLine(text)
    case 21: _ = Parsers.parseNetDevCounters(text)
    case 22: _ = Parsers.parseIpAddrMap(text)
    case 23: _ = Parsers.parseServiceLines(from: text, preferredState: nil)
    case 24: _ = Parsers.parseServicesJSON(text)
    case 25: _ = Parsers.isPseudoFilesystem(text); _ = Parsers.isVirtualDisk(text); _ = Parsers.isCPUSensorName(text)
    case 26: _ = Parsers.severity(from: text); _ = Parsers.category(from: text, source: text); _ = Parsers.timestamp(from: text)
    default: break
    }
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 8192 else { return 0 }
    let selector = Int(data[0])
    let text = String(decoding: UnsafeBufferPointer(start: data + 1, count: size - 1), as: UTF8.self)

    switch selector {
    case 27:
        let p = parts(text)
        let first = Parsers.parseCPU(from: p[0], loadRaw: p[1], uptimeRaw: p[2], previous: nil)
        checkCPU(first)
        let previous = Parsers.parseCPU(from: p[3], loadRaw: "", uptimeRaw: "", previous: nil)
        checkCPU(Parsers.parseCPU(from: p[0], loadRaw: p[1], uptimeRaw: p[2], previous: previous))
        checkCPU(Parsers.parseCPU(from: p[0], loadRaw: p[1], uptimeRaw: p[2], previous: first))
    case 28:
        let p = parts(text)
        _ = Parsers.parseDiskstats(currentRaw: p[0], previousRaw: p[1].isEmpty ? nil : p[1], intervalSeconds: 5)
        _ = Parsers.parseDiskstats(currentRaw: p[0], previousRaw: p[0], intervalSeconds: 1)
    case 29:
        let p = parts(text)
        _ = Parsers.parseInterfaces(
            netDevRaw: p[0], ipAddrRaw: p[1], netSpeedRaw: p[2].isEmpty ? nil : p[2],
            previousNetDevRaw: p[3].isEmpty ? nil : p[3], intervalSeconds: 5, defaultRouteIface: "eth0")
    case 30:
        let p = parts(text)
        _ = Parsers.parseServices(allRaw: p[0], failedRaw: p[1].isEmpty ? nil : p[1])
    case 31:
        let p = parts(text)
        _ = Parsers.serviceState(load: p[0], active: p[1], sub: p[2], result: p[3].isEmpty ? nil : p[3], preferred: nil)
    case 40...:
        for index in 0...26 { single(index, text) }
    default:
        single(selector, text)
    }
    return 0
}
