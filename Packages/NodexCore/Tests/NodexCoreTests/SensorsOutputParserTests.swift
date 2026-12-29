import Testing
@testable import NodexCore

@Suite("SensorsOutputParser")
struct SensorsOutputParserTests {
    /// `sensors -j` on a host with Intel coretemp, an NVMe drive, an AMD GPU and fan/voltage features.
    private static let json = """
        {
           "coretemp-isa-0000":{
              "Adapter": "ISA adapter",
              "Package id 0":{
                 "temp1_input": 52.000,
                 "temp1_max": 100.000,
                 "temp1_crit": 100.000,
                 "temp1_crit_alarm": 0.000
              },
              "Core 0":{
                 "temp2_input": 49.000,
                 "temp2_max": 100.000,
                 "temp2_crit": 100.000,
                 "temp2_crit_alarm": 0.000
              },
              "Core 1":{
                 "temp3_input": 51.000,
                 "temp3_max": 100.000,
                 "temp3_crit": 100.000,
                 "temp3_crit_alarm": 0.000
              }
           },
           "nvme-pci-0100":{
              "Adapter": "PCI adapter",
              "Composite":{
                 "temp1_input": 38.850,
                 "temp1_max": 84.850,
                 "temp1_min": -273.150,
                 "temp1_crit": 85.850,
                 "temp1_alarm": 0.000
              }
           },
           "amdgpu-pci-0300":{
              "Adapter": "PCI adapter",
              "vddgfx":{
                 "in0_input": 0.893
              },
              "fan1":{
                 "fan1_input": 1200.000,
                 "fan1_max": 3200.000
              },
              "edge":{
                 "temp1_input": 44.000,
                 "temp1_crit": 100.000
              }
           }
        }
        """

    private static let text = """
        coretemp-isa-0000
        Adapter: ISA adapter
        Package id 0:  +52.0°C  (high = +100.0°C, crit = +100.0°C)
        Core 0:        +49.0°C  (high = +100.0°C, crit = +100.0°C)
        fan1:          1200 RPM

        """

    @Test
    func jsonYieldsTemperaturesOnly() throws {
        let readings = SensorsOutputParser.parse(Self.json)
        try #require(readings.map { "\($0.sensorName)/\($0.label)" } == [
            "amdgpu-pci-0300/edge",
            "coretemp-isa-0000/Package id 0",
            "coretemp-isa-0000/Core 0",
            "coretemp-isa-0000/Core 1",
            "nvme-pci-0100/Composite",
        ])
        let package = readings[1]
        #expect(package.currentCelsius == 52.0)
        #expect(package.highCelsius == 100.0)
        #expect(package.criticalCelsius == 100.0)
        #expect(readings[0].highCelsius == nil)
        #expect(readings[0].criticalCelsius == 100.0)
        #expect(readings[4].currentCelsius == 38.85)
    }

    @Test
    func jsonSkipsNonFiniteAndMalformed() {
        #expect(SensorsOutputParser.parse("{\"chip\":{\"x\":{\"temp1_input\": \"hot\"}}}").isEmpty)
        #expect(SensorsOutputParser.parse("{\"chip\":{\"x\":{\"temp1_input\": 1e999}}}").isEmpty)
        #expect(SensorsOutputParser.parse("{ not json").isEmpty)
        #expect(SensorsOutputParser.parse("{}").isEmpty)
    }

    /// Sorting the names of a host that sends thousands of chips would hold up every poll.
    @Test
    func oversizedJSONIsNotRead() {
        let chips = (0..<8_000).map { #""chip-\#($0)":{"x":{"temp1_input":40}}"# }.joined(separator: ",")
        #expect(SensorsOutputParser.parse("{\(chips)}").isEmpty)
    }

    @Test
    func leadingWhitespaceBeforeJSONStillDetected() {
        #expect(SensorsOutputParser.parse("\n  " + Self.json).count == 5)
    }

    @Test
    func plainTextStillParses() throws {
        let readings = SensorsOutputParser.parse(Self.text)
        try #require(readings.count == 2)
        #expect(readings[0] == SensorReading(
            sensorName: "coretemp-isa-0000", label: "Package id 0",
            currentCelsius: 52.0, highCelsius: 100.0, criticalCelsius: 100.0))
        #expect(readings[1].label == "Core 0")
    }

    /// One value line of a chip that hwmon knows as the CPU, in the plain format.
    private static func line(_ value: String) -> [SensorReading] {
        SensorsOutputParser.parse("coretemp-isa-0000\nAdapter: ISA adapter\nPackage id 0:  \(value)\n")
    }

    /// Issue #277: a limit in the place of the reading would show and save 85 degrees that nobody measured.
    @Test(arguments: [
        "N/A  (high = +85.0°C, crit = +100.0°C)", "N/A  (crit = +100.0°C, high = +85.0°C)", "N/A",
        "FAULT  (high = +85.0°C)", "      (high = +85.0°C)", "N/A high = +85.0°C",
    ])
    func aLimitIsNoReading(value: String) {
        #expect(Self.line(value).isEmpty)
    }

    @Test
    func limitsAreReadByTheirNames() throws {
        func limits(_ value: String) throws -> [Double?] {
            let readings = Self.line(value)
            try #require(readings.count == 1)
            return [readings[0].currentCelsius, readings[0].highCelsius, readings[0].criticalCelsius]
        }
        #expect(try limits("+52.0°C  (high = +85.0°C, crit = +100.0°C)") == [52, 85, 100])
        #expect(try limits("+52.0°C  (crit = +100.0°C, high = +85.0°C)") == [52, 85, 100])
        #expect(try limits("+52.0°C  (low = -273.1°C, high = +85.0°C)") == [52, 85, nil])
        #expect(try limits("+52.0°C  (crit = +100.0°C, hyst = +97.0°C)") == [52, nil, 100])
        #expect(try limits("+52.0°C  (crit low = -40.0°C, crit = +100.0°C)") == [52, nil, 100])
        #expect(try limits("+52.0°C") == [52, nil, nil])
        // Zero and frost are readings like any other.
        #expect(try limits("+0.0°C  (high = +85.0°C)") == [0, 85, nil])
        #expect(try limits("-4.5°C  (high = +85.0°C)") == [-4.5, 85, nil])
    }
}
