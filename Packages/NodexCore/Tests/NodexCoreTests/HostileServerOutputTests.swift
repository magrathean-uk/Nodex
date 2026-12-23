import Foundation
import Testing
@testable import NodexCore

@Suite("Hostile or unusual server output")
struct HostileServerOutputTests {
    // MARK: - Numbers

    @Test func arithmeticStopsAtTheLimits() {
        #expect(SaturatingArithmetic.add(.max, 1) == .max)
        #expect(SaturatingArithmetic.add(.min, -1) == .min)
        #expect(SaturatingArithmetic.add(2, -3) == -1)
        #expect(SaturatingArithmetic.multiply(9_007_199_254_740_992, 1024) == .max)
        #expect(SaturatingArithmetic.multiply(-9_007_199_254_740_993, 1024) == .min)
        #expect(SaturatingArithmetic.multiply(3, 1024) == 3072)
        #expect(SaturatingArithmetic.int64(.infinity) == .max)
        #expect(SaturatingArithmetic.int64(-1e30) == .min)
        #expect(SaturatingArithmetic.int64(9_223_372_036_854_775_807) == .max)
        #expect(SaturatingArithmetic.int64(.nan) == 0)
        #expect(SaturatingArithmetic.int64(12.9) == 12)
    }

    @Test func compactPercentSurvivesAbsurdValues() {
        #expect(MetricFormatPolicy.compactPercent(1e30) == "999999%")
        #expect(MetricFormatPolicy.compactPercent(-1e30) == "-999999%")
        #expect(MetricFormatPolicy.compactPercent(.nan) == "–")
        #expect(MetricFormatPolicy.compactPercent(99.6) == "100%")
    }

    @Test func dfRowsWithNegativeSizesAreDropped() {
        #expect(DFLineParser.parse("/dev/sda1 ext4 -1000 400 600 40% /") == nil)
        #expect(DFLineParser.parse("/dev/sda1 ext4 1000 -400 600 40% /") == nil)
        #expect(DFLineParser.parse("/dev/sda1 ext4 1 9223372036854775807 0 100% /")?.usedBytes == Int64.max)
    }

    // MARK: - Container rows

    @Test func containerRowsWithoutAnIDOrWithARepeatedOneAreDropped() {
        let raw = """
            {}
            {}
            {"ID":"abc","Names":"first"}
            {"ID":"","Names":"blank"}
            {"ID":"abc","Names":"second"}
            {"Id":"def","Names":["third"]}
            """
        #expect(DockerOutputParser.containers(raw: raw).map(\.name) == ["first", "third"])
    }

    @Test func containerHealthComesFromTheFieldOrTheStatusText() {
        func health(_ fields: String) -> ContainerHealthCheck? {
            DockerOutputParser.containers(raw: #"{"ID":"a","State":"running",\#(fields)}"#).first?.health
        }
        #expect(health(#""HealthStatus":"unhealthy","Status":"Up 2 hours""#) == .unhealthy)
        #expect(health(#""HealthStatus":"starting","Status":"Up 2 seconds""#) == .starting)
        #expect(health(#""HealthStatus":"none","Status":"Up 2 hours""#) == nil)
        #expect(health(#""Status":"Up 2 hours (unhealthy)""#) == .unhealthy)
        #expect(health(#""Status":"Up 2 hours (healthy)""#) == .healthy)
        #expect(health(#""Status":"Up 2 seconds (health: starting)""#) == .starting)
        #expect(health(#""Status":"Up 2 hours""#) == nil)
        // Podman's JSON has the bare word, or nothing without a health check.
        #expect(health(#""Status":"unhealthy""#) == .unhealthy)
        #expect(health(#""Status":"healthy""#) == .healthy)
        #expect(health(#""Status":"starting""#) == .starting)
        #expect(health(#""Status":"""#) == nil)
    }

    @Test func groupHealthFollowsTheHealthChecks() throws {
        func group(_ checks: [ContainerHealthCheck?], running: Bool = true) throws -> ContainerGroupSummary {
            let members = checks.enumerated().map { index, check in
                ContainerGroupMember(
                    id: "\(index)", name: "c\(index)", image: "img", composeProject: "site",
                    isRunning: running, health: check)
            }
            return try #require(ContainerGroupingPolicy.summarize(members).first)
        }
        let failing = try group([.healthy, .unhealthy])
        #expect(failing.health == .partial)
        #expect(failing.runningCount == 2)
        #expect(failing.attentionCount == 1)
        #expect(try group([.healthy, .healthy]).health == .healthy)
        // Nothing is called healthy before every check has passed, or where there is no check.
        #expect(try group([.healthy, .starting]).health == .running)
        #expect(try group([.healthy, nil]).health == .running)
        #expect(try group([nil]).health == .running)
        #expect(try group([nil]).attentionCount == 0)
        // A stopped container keeps its last check result, which says nothing about now.
        let stopped = try group([.unhealthy], running: false)
        #expect(stopped.health == .stopped)
        #expect(stopped.attentionCount == 0)
    }

    /// The Containers screen passes the rows a search or filter leaves, so the failing container may be hidden.
    @Test func aFailingContainerHiddenByAFilterStillCountsForItsGroup() throws {
        let members = [
            ContainerGroupMember(
                id: "ok", name: "ok", image: "img", composeProject: "site", isRunning: true, health: .healthy),
            ContainerGroupMember(
                id: "failing", name: "failing", image: "img", composeProject: "site", isRunning: true,
                health: .unhealthy),
        ]
        let group = try #require(ContainerGroupingPolicy.summarize(members, visibleIDs: ["ok"]).first)
        #expect(group.visibleMemberIDs == ["ok"])
        #expect(group.health == .partial)
        #expect(group.runningCount == 2)
        #expect(group.attentionCount == 1)
    }

    // MARK: - Sensors

    @Test func longDigitRunsDoNotHoldTheSensorsParser() {
        // The "+" and "." make the parser look for a number in the line.
        let long = "Core 0: + . " + String(repeating: "9", count: 3_000)
        let many = Array(repeating: "Core 0: + . " + String(repeating: "9", count: 480), count: 200)
        let good = "Core 1: +49.0°C  (high = +85.0°C, crit = +100.0°C)"
        let raw = (["coretemp-isa-0000", long] + many + [good]).joined(separator: "\n")
        var readings: [SensorReading] = []
        let elapsed = ContinuousClock().measure { readings = SensorsOutputParser.parse(raw) }
        #expect(elapsed < .seconds(5))
        #expect(readings == [
            SensorReading(
                sensorName: "coretemp-isa-0000", label: "Core 1",
                currentCelsius: 49, highCelsius: 85, criticalCelsius: 100)
        ])
    }

    @Test func theNumberOfSensorReadingsIsLimited() {
        let raw = (0..<3_000).map { "Core \($0): +40.0°C" }.joined(separator: "\n")
        #expect(SensorsOutputParser.parse(raw).count == 1_024)
    }

    @Test func jsonBooleansAreNotTemperaturesButOneDegreeIs() {
        #expect(SensorsOutputParser.parse(#"{"chip":{"x":{"temp1_input":true}}}"#).isEmpty)
        #expect(SensorsOutputParser.parse(#"{"chip":{"x":{"temp1_input":1.0}}}"#).map(\.currentCelsius) == [1])
    }
}
