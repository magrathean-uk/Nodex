import Foundation
import Testing

/// Issue #26 item 7 review fix (D99): the CPU temperature is never an unidentified device's reading. The
/// app's own Parsers.parseTemperatures (with splitSections, parseThermalZones, parseRawThermalTemp and the
/// hwmon helpers) is cut from Parsers.swift by name and run on command output; only the models and the
/// section type are copied in as stand-ins.
struct CPUTemperatureParserTests {
    static let output: Result<[String], any Error> = Result {
        func decl(_ start: String, in path: String) throws -> String {
            try ConnectionLifecycleRuntimeTests.declaration(start, in: path)
        }
        let parsers = "Nodex/Services/SSH/Parsers/Parsers.swift"
        var members = try [
            "static func splitSections(", "static func parseThermalZones(", "static func parseRawThermalTemp(",
            "static func parseSensorsOutput(", "static func parseTemperatures(", "static func isCPUZoneName(",
            "static func cpuZoneReading(",
        ].map { try decl($0, in: parsers) }
        // Helpers that identify a CPU hwmon device; absent before the fix.
        members += ["static func isCPUSensorName(", "static func parseHwmonCPUTemperature(", "static func isGPUReading("].compactMap {
            try? decl($0, in: parsers)
        }
        let models = try [
            "struct TemperatureReading", "struct SystemTemperatures",
        ].map { try decl($0, in: "Nodex/Models/Models.swift") }.joined(separator: "\n\n")
        let program = """
            import Foundation
            import NodexCore
            \(models)
            struct SectionedSSHOutput: Sendable {
                let sections: [String: String]
                subscript(_ key: String) -> String? { sections[key] }
            }
            enum Parsers {
            \(members.joined(separator: "\n\n"))
            }
            \(scenarios)
            """
        let result = try SourceHarness.run(sourceFiles: [], program: program, linkNodexCore: true)
        return result.split(whereSeparator: \.isNewline).map(String.init)
    }

    static let scenarios = #"""
    let coretempJSON = #"{"coretemp-isa-0000":{"Adapter":"ISA adapter","Package id 0":{"temp1_input":61.0,"temp1_max":100.0}},"nvme-pci-0100":{"Adapter":"PCI adapter","Composite":{"temp1_input":38.0}}}"#
    let nvmeOnlyJSON = #"{"nvme-pci-0100":{"Adapter":"PCI adapter","Composite":{"temp1_input":38.0}}}"#
    let gpuCoreJSON = #"{"amdgpu-pci-0300":{"Adapter":"PCI adapter","GPU Core":{"temp1_input":70.0}}}"#
    let gpuLabelJSON = #"{"nct6775-isa-0290":{"Adapter":"ISA adapter","GPU Core":{"temp1_input":71.0}}}"#
    func show(_ name: String, _ raw: String) {
        let cpu = Parsers.parseTemperatures(from: raw).cpu
        print("\(name)=\(cpu.map { String($0.currentCelsius) } ?? "none")")
    }
    // An unidentified value (no device name) is nobody's CPU reading.
    show("unidentified-alone", "[CPU_TEMP]\n38000\n")
    // NVMe first in hwmon order, CPU-labelled lm-sensors reading present: the sensors reading wins.
    show("nvme-first-with-sensors", "[SENSORS]\n\(coretempJSON)\n\n[CPU_TEMP]\n38000\n")
    show("nvme-named-with-sensors", "[SENSORS]\n\(coretempJSON)\n\n[CPU_TEMP]\nnvme:38000\ncoretemp:55000\n")
    // The plain format prints limits also without a reading: the limit is none, and hwmon fills the gap.
    let noReading = "coretemp-isa-0000\nPackage id 0:  N/A  (high = +85.0°C, crit = +100.0°C)\n"
    show("sensors-limits-only", "[SENSORS]\n\(noReading)\n")
    show("sensors-limits-then-hwmon", "[SENSORS]\n\(noReading)\n\n[CPU_TEMP]\ncoretemp:55000\n")
    show("sensors-text-zero", "[SENSORS]\ncoretemp-isa-0000\nPackage id 0:  +0.0°C  (high = +85.0°C)\n")
    // Hwmon names identify the CPU, case-insensitively; a non-CPU device is skipped.
    show("hwmon-nvme-then-coretemp", "[CPU_TEMP]\nnvme:38000\nCoreTemp:61000\n")
    show("hwmon-nvme-alone", "[CPU_TEMP]\nnvme:38000\n")
    show("hwmon-gpu-alone", "[CPU_TEMP]\namdgpu:70000\n")
    show("hwmon-k10temp", "[CPU_TEMP]\nk10temp:45500\n")
    show("sensors-nvme-only", "[SENSORS]\n\(nvmeOnlyJSON)\n\n[CPU_TEMP]\nnvme:38000\n")
    // A GPU reading whose label says "Core" is not the CPU reading (laneI4c2-check high).
    show("sensors-gpu-chip-core", "[SENSORS]\n\(gpuCoreJSON)\n\n[CPU_TEMP]\ncoretemp:55000\n")
    show("sensors-gpu-label-core", "[SENSORS]\n\(gpuLabelJSON)\n\n[CPU_TEMP]\ncoretemp:56000\n")
    // The first thermal zone is not a CPU reading unless it is named like one.
    show("zone-first-unnamed", "[THERMAL_ZONES]\nacpitz:30000\niwlwifi_1:40000\n")
    show("zone-cpu-named", "[THERMAL_ZONES]\niwlwifi_1:40000\nx86_pkg_temp:52000\n")
    // Rockchip's whole-chip zone is the CPU reading only when no zone is named closer.
    show("zone-soc", "[THERMAL_ZONES]\ngpu-thermal:50000\nsoc-thermal:47000\n")
    show("zone-soc-then-core", "[THERMAL_ZONES]\nsoc-thermal:47000\nbigcore0-thermal:53000\n")
    """#

    @Test(.timeLimit(.minutes(5)))
    func cpuTemperatureComesOnlyFromACPUIdentifiedReading() throws {
        let lines = try Self.output.get()
        for expected in [
            "unidentified-alone=none", "nvme-first-with-sensors=61.0", "nvme-named-with-sensors=61.0",
            "hwmon-nvme-then-coretemp=61.0", "hwmon-nvme-alone=none", "hwmon-gpu-alone=none",
            "hwmon-k10temp=45.5", "sensors-nvme-only=none",
            "sensors-limits-only=none", "sensors-limits-then-hwmon=55.0", "sensors-text-zero=0.0",
            "sensors-gpu-chip-core=55.0", "sensors-gpu-label-core=56.0", "zone-first-unnamed=none", "zone-cpu-named=52.0",
            "zone-soc=47.0", "zone-soc-then-core=53.0",
        ] {
            #expect(lines.contains(expected), "missing \(expected) in \(lines)")
        }
    }

    /// The command must name each hwmon device next to its value, or the parser cannot identify a CPU.
    @Test
    func temperatureCommandEmitsTheHwmonDeviceName() throws {
        let source = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")
        let start = try #require(source.range(of: "case .temperature:"))
        let tail = source[start.upperBound...]
        let end = try #require(tail.range(of: "case .dockerList")).lowerBound
        let body = tail[..<end].split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                var s = String(line)
                if let r = s.range(of: " //") { s = String(s[..<r.lowerBound]) }
                return s
            }.joined(separator: "\n")
        #expect(body.contains("[CPU_TEMP]"))
        #expect(body.contains("/name"), "hwmon name must be read")
        #expect(!body.contains("hwmon*/temp*_input"), "the unnamed first-value glob must be gone")
        // A shell glob that matches nothing aborts the command under zsh's NOMATCH: list inputs with find.
        #expect(!body.contains("/temp*_input;"), "per-device temp inputs must not be a shell glob")
    }
}
