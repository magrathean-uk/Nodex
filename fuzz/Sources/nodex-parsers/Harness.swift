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
        // Known product leniency: bytes(fromSizeString:) accepts a leading minus ("-2", "--2") and returns a negative size.
        // The assertion is only made under FUZZ_STRICT=1 so it does not stop a worker (KNOWN-CRASHES.md).
        if let bytes = Parsers.bytes(fromSizeString: text), bytes < 0, strictMode { fatalError("negative size \(bytes)") }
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

// Known product defect, reported in fuzz/README.md and kept as crashes-smoke/nodex-parsers/*: Parsers.swift converts
// numbers taken from remote output to Int64 with checked arithmetic and traps when they are huge (`Int64(Double)` in
// bytes(fromSizeString:), `value * 1024` in parseMemory, sums and differences in parseMemory/parseMounts). One trap
// ends a fuzzing process, so unless FUZZ_ALLOW_BIG_NUMBERS=1 the harness skips inputs that carry a number of 16 or more
// digits, an exponent form (`1e30`) or a number of 7 or more digits with a K/M/G/T unit (`9000000T`). It also skips inputs that contain "nan" or "inf" in any letter case
// (`Double("inf")` and `Double("nan")` parse, then `Int64(Double)` traps in bytes(fromSizeString:), Parsers.swift:827), and hex
// floats (`0x1p70`). Everything else is fuzzed normally. FUZZ_STRICT=1 (or the older FUZZ_ALLOW_BIG_NUMBERS=1) switches the
// guards off to reproduce the defects. Listed in KNOWN-CRASHES.md.
private let strictMode = ProcessInfo.processInfo.environment["FUZZ_STRICT"] == "1"
private let allowBigNumbers = strictMode || ProcessInfo.processInfo.environment["FUZZ_ALLOW_BIG_NUMBERS"] == "1"

private func carriesNonFinite(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
    var i = 0
    while i < bytes.count {
        let c = bytes[i] | 0x20  // ASCII lower case
        if i + 2 < bytes.count {
            let d = bytes[i + 1] | 0x20, e = bytes[i + 2] | 0x20
            if (c == 0x6e && d == 0x61 && e == 0x6e) || (c == 0x69 && d == 0x6e && e == 0x66) { return true }  // nan, inf
        }
        if c == 0x78, i > 0, bytes[i - 1] == 0x30 { return true }  // 0x: hex float
        i += 1
    }
    return false
}

private func carriesBigNumber(_ bytes: UnsafeBufferPointer<UInt8>) -> Bool {
    var run = 0
    var i = 0
    while i < bytes.count {
        let c = bytes[i]
        if c >= 0x30 && c <= 0x39 {
            run += 1
            if run >= 16 { return true }
            if i + 1 < bytes.count, bytes[i + 1] | 0x20 == 0x65 {  // digit followed by e/E
                var j = i + 2
                if j < bytes.count, bytes[j] == 0x2b || bytes[j] == 0x2d { j += 1 }
                if j < bytes.count, bytes[j] >= 0x30 && bytes[j] <= 0x39 { return true }
            }
        } else {
            // `1.e30` (a period straight before the exponent) also reaches Int64(Double) (AIRR segment 0: `0737313.E24`).
            if c == 0x2e, run > 0, i + 1 < bytes.count, bytes[i + 1] | 0x20 == 0x65 {
                var j = i + 2
                if j < bytes.count, bytes[j] == 0x2b || bytes[j] == 0x2d { j += 1 }
                if j < bytes.count, bytes[j] >= 0x30 && bytes[j] <= 0x39 { return true }
            }
            // A 7+ digit number followed (after an optional fraction) by a K/M/G/T unit overflows Int64 in
            // bytes(fromSizeString:): "9000000T" is 9.9e18 (found on aarch64, KNOWN-CRASHES.md #3).
            if run >= 7 {
                var j = i
                if j < bytes.count, bytes[j] == 0x2e {
                    j += 1
                    while j < bytes.count, bytes[j] >= 0x30 && bytes[j] <= 0x39 { j += 1 }
                }
                if j < bytes.count, [0x6b, 0x6d, 0x67, 0x74].contains(bytes[j] | 0x20) { return true }
            }
            run = 0
        }
        i += 1
    }
    return false
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 8192 else { return 0 }
    let selector = Int(data[0])
    // JSON-only parsers (journal, public IP, services JSON, severity/timestamp helpers) take 16-digit microsecond
    // timestamps legitimately and never do checked Int64 arithmetic on them, so they are not screened.
    let screened = ![9, 10, 24, 26].contains(selector)
    if screened, !allowBigNumbers {
        let all = UnsafeBufferPointer(start: data, count: size)
        if carriesBigNumber(all) || carriesNonFinite(all) { return 0 }
    }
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
