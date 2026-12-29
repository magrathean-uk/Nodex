import Foundation
import Testing

@testable import NodexCore

/// The CPU, memory and disk formulas that Overview, History and the health rules share.
struct HostReadingsTests {
    private func ticks(_ line: String) throws -> CPUTicks {
        try #require(CPUTicks.parse(Substring(line))).ticks
    }

    @Test func guestTimeIsNotCountedTwice() throws {
        let before = try ticks("cpu 100 0 0 900 0 0 0 0 100 0")
        let after = try ticks("cpu 170 0 0 930 0 0 0 0 170 0")
        let usage = try #require(after.usagePercent(since: before))
        #expect(abs(usage - 70) < 0.001)
    }

    @Test func countersThatDidNotAdvanceAreNoReading() throws {
        let before = try ticks("cpu 100 0 100 800 0 0 0 0 0 0")
        #expect(before.usagePercent(since: before) == nil)
        #expect(try ticks("cpu 1 0 1 8 0 0 0 0 0 0").usagePercent(since: before) == nil)
    }

    @Test func onlyReadableCounterLinesCount() throws {
        #expect(try #require(CPUTicks.parse("cpu3 1 2 3 4 5 6 7 8 9 10")).label == "cpu3")
        for line in ["intr 1 2 3 4 5 6", "cpu", "cpu 1 2 3 4", "cpu nan 1 1 1 1", "cpu -1 1 1 1 1", "cpu 1e30 1 1 1 1"] {
            #expect(CPUTicks.parse(Substring(line)) == nil, "\(line)")
        }
    }

    @Test func memoryIsEstimatedWithoutMemAvailableAndUnknownWithoutEither() throws {
        let estimated = try #require(MemInfo.parse("MemTotal: 1000 kB\nMemFree: 100 kB\nBuffers: 100 kB\nCached: 200 kB\n"))
        #expect(estimated.usedPercent == 60)
        #expect(MemInfo.parse("MemTotal: 1000 kB\nSwapTotal: 10 kB\n") == nil)
        #expect(MemInfo.parse("MemAvailable: 1000 kB\n") == nil)
    }

    @Test func dfCapacityIsReadWithAndWithoutTheTypeColumn() {
        let typed = DFLineParser.parse("/dev/sda1 ext4 1000 780 170 83% /")
        let plain = DFLineParser.parse("/dev/sda1 1000 780 170 83% /", hasType: false)
        #expect(typed?.usedPercent == 83 && plain?.usedPercent == 83)
        #expect(plain?.mountPoint == "/" && plain?.usedBytes == 780 && plain?.fsType == "")
        #expect(DFLineParser.parse("none ext4 0 0 0 - /x")?.usedPercent == nil)
        #expect(DFLineParser.parse("none ext4 1 1 1 999999% /x")?.usedPercent == 100)
    }

    /// A container and a system with a writable layer over a read-only root have an overlay as their root.
    @Test func storageHealthReportsAFullOverlayRootButNoContainerLayer() {
        let report = StorageHealthPolicy.parse("""
            [DF]
            Filesystem Type 1B-blocks Used Available Use% Mounted on
            overlay overlay 1000 950 50 95% /
            overlay overlay 1000 950 50 95% /var/lib/docker/overlay2/a/merged
            /dev/sdb1 ext4 1000 950 50 95% /mnt/My Backup
            [INODES]
            Filesystem Type Inodes IUsed IFree IUse% Mounted on
            overlay overlay 1000 10 990 1% /
            """)
        #expect(report.findings.filter { $0.title == "Low disk space" }.map(\.message)
            == ["/ is 95% full.", "/mnt/My Backup is 95% full."])
    }

    // MARK: Volumes without a percentage (issue #277)

    private func storage(_ volumes: [String], inodes: [String] = ["/dev/sda1 ext4 1000 10 990 1% /"]) -> [LinuxMonitorFinding] {
        let raw = (["[DF]", "Filesystem Type 1B-blocks Used Available Use% Mounted on"] + volumes
            + ["[INODES]", "Filesystem Type Inodes IUsed IFree IUse% Mounted on"] + inodes).joined(separator: "\n")
        return StorageHealthPolicy.parse(raw).findings.filter {
            ["Disk space not checked", "Inodes not checked", "Low disk space", "Low inode headroom"].contains($0.title)
        }
    }

    @Test func aVolumeWithoutAPercentageIsReportedAsNotChecked() {
        let root = "/dev/sda1 ext4 1000 180 820 18% /"
        #expect(storage([root]).isEmpty)
        #expect(storage([root, "/dev/sdb1 ext4 1000 0 1000 0% /empty"]).isEmpty, "a measured zero is quiet")

        let one = storage([root, "/dev/sdb1 ext4 - - - - /mnt/My Backup"])
        #expect(one.map(\.title) == ["Disk space not checked"])
        #expect(one.first?.message == "df gave no percentage for /mnt/My Backup.")
        #expect(one.first?.severity == .info)
        #expect(storage(["/dev/sda1 ext4 0 0 0 - /"]).map(\.title) == ["Disk space not checked"])

        let many = storage((1...5).map { "/dev/sd\($0) ext4 - - - - /m\($0)" })
        #expect(many.map(\.message) == ["df gave no percentage for /m1, /m2, /m3 and 2 more."])
    }

    @Test func aFullVolumeStillCountsNextToAnUnreadableOne() {
        let findings = storage(["/dev/sda1 ext4 1000 980 20 98% /", "/dev/sdb1 ext4 - - - - /data"])
        #expect(findings.map(\.title) == ["Low disk space", "Disk space not checked"])
        #expect(findings.first?.severity == .critical)
    }

    @Test func excludedFileSystemsStayExcludedWithoutAPercentage() {
        #expect(storage(["/dev/sda1 ext4 1000 180 820 18% /", "tmpfs tmpfs - - - - /run", "overlay overlay - - - - /var/x"]).isEmpty)
        #expect(storage(["overlay overlay - - - - /"]).map(\.title) == ["Disk space not checked"])
    }

    /// df prints "0 0 0 -" for a file system that makes inodes as it needs them, like the FAT boot volume of most
    /// servers. There is nothing to run out of; only an unknown total is a gap.
    @Test func onlyAnUnknownInodeCountIsAGap() {
        let volumes = ["/dev/sda1 ext4 1000 180 820 18% /"]
        #expect(storage(volumes, inodes: [
            "/dev/sda1 ext4 1000 10 990 1% /", "/dev/sda2 vfat 0 0 0 - /boot/efi", "/dev/sdb btrfs 0 0 0 - /data",
        ]).isEmpty)
        #expect(storage(volumes, inodes: ["/dev/sda1 ext4 - - - - /"]).map(\.message)
            == ["df gave no percentage for /."])
        #expect(storage(volumes, inodes: ["/dev/sda1 ext4 1000 0 1000 0% /"]).isEmpty)
    }
}
