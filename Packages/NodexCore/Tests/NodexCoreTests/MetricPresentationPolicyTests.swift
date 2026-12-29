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

    @Test func transferTotalsUseCapacityUnitsInBothDirections() {
        let kib: Int64 = 1024, mib = kib * 1024, gib = mib * 1024, tib = gib * 1024
        let totals: [(Int64, String)] = [
            (0, "0 B"), (kib - 1, "1023 B"), (kib, "1.0 KiB"), (1536, "1.5 KiB"),
            (mib - 1, "1.0 MiB"), (mib, "1.0 MiB"), (gib - 1, "1.0 GiB"), (gib, "1.0 GiB"),
            (tib - 1, "1.0 TiB"), (tib, "1.0 TiB"),
        ]
        for (bytes, shown) in totals {
            #expect(MetricFormatPolicy.transferTotals(received: bytes, sent: 5) == "\(shown) / 5 B")
            #expect(MetricFormatPolicy.transferTotals(received: 5, sent: bytes) == "5 B / \(shown)")
        }
        // A total is no rate.
        #expect(MetricFormatPolicy.transferTotals(received: 1536, sent: 1536)?.contains("/s") == false)
    }

    @Test func aTransferTotalThatWasNotReadIsNotZero() {
        #expect(MetricFormatPolicy.transferTotals(received: nil, sent: nil) == nil)
        #expect(MetricFormatPolicy.transferTotals(received: nil, sent: 0) == "Unavailable / 0 B")
        #expect(MetricFormatPolicy.transferTotals(received: 1536, sent: nil) == "1.5 KiB / Unavailable")
    }

    @Test func compactPercentIsAWholeNumber() {
        #expect(MetricFormatPolicy.compactPercent(46.9) == "47%")
    }

    @Test func linkSpeedKeepsEveryDigit() {
        let speeds = [
            ("100", "100 Mbps"), ("999", "999 Mbps"), ("1000", "1 Gbps"), ("2500", "2.5 Gbps"), ("5000", "5 Gbps"),
            ("10000", "10 Gbps"), ("12500", "12.5 Gbps"), ("1050", "1.05 Gbps"), ("1001", "1.001 Gbps"),
        ]
        for (reported, shown) in speeds {
            #expect(MetricFormatPolicy.linkSpeed(megabits: reported) == shown)
        }
        #expect(MetricFormatPolicy.linkSpeed(megabits: "\(Int.max)") != nil)
    }

    @Test func linkSpeedWithoutAUsableReadingIsNil() {
        for reported in [nil, "", "0", "-1", "-2500", "fast", "2.5", "2500 Mb/s", "99999999999999999999"] {
            #expect(MetricFormatPolicy.linkSpeed(megabits: reported) == nil)
        }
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
