import Testing

@testable import NodexCore

struct MetricPresentationPolicyTests {
    @Test func percentBoundariesAreSharedAndInclusive() {
        #expect(MetricSeverityPolicy.percent(79.9) == .normal)
        #expect(MetricSeverityPolicy.percent(80) == .warning)
        #expect(MetricSeverityPolicy.percent(89.9) == .warning)
        #expect(MetricSeverityPolicy.percent(90) == .critical)
        #expect(MetricSeverityPolicy.percent(nil) == .normal)
    }

    @Test func ordinaryTemperaturesAreNotConditions() {
        #expect(MetricSeverityPolicy.temperature(65) == .normal)
        #expect(MetricSeverityPolicy.temperature(70) == .warning)
        #expect(MetricSeverityPolicy.temperature(85) == .critical)
    }

    @Test func enabledRuleSetsTheWarningBoundary() {
        #expect(MetricSeverityPolicy.percent(70, enabledRuleThreshold: 70) == .warning)
        #expect(MetricSeverityPolicy.percent(69, enabledRuleThreshold: 70) == .normal)
        #expect(MetricSeverityPolicy.percent(95, enabledRuleThreshold: 70) == .critical)
        #expect(MetricSeverityPolicy.percent(85, enabledRuleThreshold: nil) == .warning)
    }

    @Test func capacityAndRateUseBinaryUnitsAndKeepSmallFractions() {
        #expect(MetricFormatPolicy.capacity(0) == "0 B")
        #expect(MetricFormatPolicy.capacity(1536) == "1.5 KiB")
        #expect(MetricFormatPolicy.capacity(12 * 1024 * 1024 * 1024) == "12 GiB")
        #expect(MetricFormatPolicy.rate(bytesPerSecond: 0.5) == "0.5 B/s")
        #expect(MetricFormatPolicy.rate(bytesPerSecond: 1536) == "1.5 KiB/s")
        #expect(MetricFormatPolicy.rate(bytesPerSecond: 0) == "0 B/s")
    }

    @Test func percentPrecision() {
        #expect(MetricFormatPolicy.compactPercent(46.9) == "47%")
        #expect(MetricFormatPolicy.detailPercent(46.94) == "46.9%")
    }

    @Test func uptimeNamesItsTwoLargestUnits() {
        #expect(MetricFormatPolicy.uptime(seconds: 0) == nil)
        #expect(MetricFormatPolicy.uptime(seconds: 42) == "Under a minute")
        #expect(MetricFormatPolicy.uptime(seconds: 3_600) == "1 hour")
        #expect(MetricFormatPolicy.uptime(seconds: 3_600 * 2 + 60) == "2 hours, 1 minute")
        #expect(MetricFormatPolicy.uptime(seconds: 86_400 * 3 + 3_600 * 5 + 59) == "3 days, 5 hours")
        #expect(MetricFormatPolicy.uptime(seconds: .max) != nil)
    }

    @Test func dfMountPointKeepsSpaces() {
        let line = "/dev/sdb1 ext4 1000 400 600 40% /mnt/My Backup Disk"
        let fields = DFLineParser.parse(line)
        #expect(fields?.mountPoint == "/mnt/My Backup Disk")
        #expect(fields?.totalBytes == 1000)
        #expect(fields?.usedBytes == 400)
        #expect(fields?.usedPercent == 40)
        #expect(DFLineParser.parse("/dev/sda1 ext4 1 2 3 4%") == nil)
    }
}
