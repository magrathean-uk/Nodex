import Foundation
import Testing

@testable import NodexCore

struct MonitorToolsPolicyTests {
    // MARK: - Default rules

    @Test
    func baselineRulesKeepTheirIdentityBetweenLoads() {
        let first = HealthRulePackPolicy.pack(id: .baseline).rules.map(\.id)
        let second = HealthRulePackPolicy.pack(id: .baseline).rules.map(\.id)

        #expect(first == second)
        #expect(Set(first).count == 3)
        #expect(!first.contains(BackgroundReachabilityRule.ruleID))
    }

    @Test
    func loopbackHTTPSDefaultIsNoLongerAddedAndIsDroppedWhenStored() {
        let web = HealthRulePackPolicy.pack(id: .webStack).rules
        #expect(!web.contains { if case .httpCheck = $0 { true } else { false } })

        let port = HealthRule.portClosed(id: UUID(), port: 443, severity: .warning, enabled: true)
        let own = HealthRule.httpCheck(
            id: UUID(), name: "Site", url: "https://example.com/", severity: .critical, enabled: true)
        let retired = HealthRule.httpCheck(
            id: UUID(), name: "HTTPS health", url: "https://127.0.0.1/", severity: .critical, enabled: true)
        #expect(HealthRulePackPolicy.withoutRetiredDefaults([port, retired, own]) == [port, own])
    }

    // MARK: - Storage Health

    @Test
    func storageHealthListsEverySourceThatWasNotRead() {
        let report = StorageHealthPolicy.parse("""
        [DF]
        [INODES]
        [SMART]
        NODEX:no-tool
        [RAID]
        NODEX:absent
        [ZFS]
        NODEX:no-tool
        [BTRFS]
        FS /data
        ERROR: cannot check /data: Operation not permitted
        [FILESYSTEM]
        NODEX:denied
        """)

        #expect(report.findings.map(\.title) == [
            "Disk space not checked", "Inodes not checked", "SMART not checked",
            "ZFS pools not checked", "Btrfs devices not checked", "Kernel log not checked"
        ])
        #expect(report.findings.allSatisfy { $0.severity == .info })
    }

    @Test
    func storageHealthIsQuietOnAHealthyHostWithSnaps() {
        let report = StorageHealthPolicy.parse("""
        [DF]
        Filesystem     Type     1B-blocks       Used   Available Use% Mounted on
        /dev/sda2      ext4   50000000000 9000000000 41000000000  18% /
        /dev/loop0     squashfs  67108864   67108864           0 100% /snap/core22/1
        [INODES]
        Filesystem     Type      Inodes  IUsed   IFree IUse% Mounted on
        /dev/sda2      ext4     3276800 200000 3076800    7% /
        /dev/loop0     squashfs   12000  12000       0  100% /snap/core22/1
        [SMART]
        DISK /dev/sda
        /dev/sda: SMART overall-health self-assessment test result: PASSED
        DISK /dev/nvme0n1
        /dev/nvme0n1: critical_warning                    : 0
        [RAID]
        md0 : active raid5 sdc1[2] sdb1[1] sda1[0]
              1953260544 blocks super 1.2 level 5, 512k chunk, algorithm 2 [3/3] [UUU]
        [ZFS]
        all pools are healthy
        [BTRFS]
        FS /data
        [/dev/sdd1].write_io_errs    0
        [FILESYSTEM]
        [    2.1] EXT4-fs (sda2): mounted filesystem with ordered data mode. Opts: errors=remount-ro
        NODEX:ok
        """)

        #expect(report.findings.isEmpty, "\(report.findings)")
    }

    @Test(arguments: ["[3/2] [UU_]", "[3/2] [U_U]", "[4/3] [UUU_]", "[2/1] [_U]"])
    func storageHealthFindsADegradedArrayOfAnySize(members: String) {
        let report = StorageHealthPolicy.parse("[RAID]\nmd0 : active raid5 sdb1[1] sda1[0]\n      1953260544 blocks \(members)\n")
        #expect(report.findings.contains { $0.title == "RAID degraded" })
    }

    @Test
    func smartVerdictComesOnlyFromVerdictLines() {
        let report = StorageHealthPolicy.parse("""
        [SMART]
        DISK /dev/sda
        /dev/sda: Smartctl open device: /dev/sda failed: Permission denied
        DISK /dev/sdb
        /dev/sdb: SMART Health Status: FAILURE PREDICTION THRESHOLD EXCEEDED [asc=5d, ascq=10]
        DISK /dev/nvme0n1
        /dev/nvme0n1: critical_warning                    : 0x4
        """)

        let failures = report.findings.filter { $0.title == "SMART failure" }
        #expect(failures.count == 2)
        #expect(!failures.contains { $0.message.contains("/dev/sda") })
        #expect(report.findings.contains {
            $0.title == "SMART not checked" && $0.message == "/dev/sda: this login may not open the disk."
        })
    }

    @Test
    func storageHealthReportsPoolAndDeviceErrors() {
        let report = StorageHealthPolicy.parse("""
        [ZFS]
          pool: tank
         state: DEGRADED
        status: One or more devices could not be used.
        [BTRFS]
        FS /data
        [/dev/sdd1].write_io_errs    0
        [/dev/sdd1].corruption_errs  3
        """)

        #expect(report.findings.contains { $0.message == "tank is DEGRADED." && $0.severity == .critical })
        #expect(report.findings.contains { $0.message == "/data: [/dev/sdd1].corruption_errs is 3." })
    }

    @Test
    func kernelLogFallsBackToTheJournalAndSaysWhenNeitherIsReadable() throws {
        let journal = "printf 'host kernel: I/O error, dev sda, sector 1\\n'"
        let read = StorageHealthPolicy.parse(
            try run(StorageHealthPolicy.command, stubs: ["dmesg": "exit 1", "journalctl": journal]))
        #expect(read.findings.contains { $0.title == "Filesystem errors" })

        let refused = StorageHealthPolicy.parse(
            try run(StorageHealthPolicy.command, stubs: ["dmesg": "exit 1", "journalctl": "exit 0"]))
        #expect(refused.findings.contains { $0.title == "Kernel log not checked" })
    }

    // MARK: - Security & Updates

    @Test
    func securityReportNeverShowsAnUnreadValueAsZero() {
        let report = SecurityUpdatePolicy.parse("""
        [UPDATES]
        NODEX:failed
        [PORTS]
        NODEX:no-tool
        [SSH_FAILURES]
        NODEX:denied
        [REBOOT]
        """)

        #expect(Set(report.notChecked.keys) == Set(SecurityUpdateProbe.allCases))
        #expect(report.summaryLines.count == 4)
        #expect(report.summaryLines.allSatisfy { $0.contains(": not checked (") })
        #expect(report.findings.count == 4)
        #expect(report.findings.allSatisfy { $0.severity == .info })
    }

    @Test
    func openPortsComeFromTheLocalAddress() {
        let report = SecurityUpdatePolicy.parse("""
        [PORTS]
        LISTEN 0      4096   127.0.0.53%lo:53         0.0.0.0:*
        LISTEN 0      128          0.0.0.0:22         0.0.0.0:*
        LISTEN 0      128             [::]:22            [::]:*
        LISTEN 0      511                *:443               *:*
        tcp        0      0 0.0.0.0:5432            0.0.0.0:*               LISTEN
        tcp6       0      0 :::8080                 :::*                    LISTEN
        NODEX:ok
        """)

        #expect(report.openPorts == [22, 53, 443, 5432, 8080])
        #expect(report.summaryLines[1] == "Open ports: 22, 53, 443, 5432, 8080")
    }

    @Test
    func dnfExitStatusSeparatesUpdatesNoUpdatesAndAnError() throws {
        let listing = """
        printf '\\nkernel.x86_64    6.1-2    updates\\nopenssl.x86_64    3.0-2    updates\\n'
        printf 'Obsoleting Packages\\nold.noarch    1-1    updates\\n'
        exit 100
        """
        let found = SecurityUpdatePolicy.parse(try run(SecurityUpdatePolicy.command, stubs: ["dnf": listing]))
        #expect(found.pendingUpdates == 2)
        #expect(found.notChecked[.updates] == nil)

        let none = SecurityUpdatePolicy.parse(try run(SecurityUpdatePolicy.command, stubs: ["dnf": "exit 0"]))
        #expect(none.pendingUpdates == 0)
        #expect(none.notChecked[.updates] == nil)

        let failed = SecurityUpdatePolicy.parse(try run(SecurityUpdatePolicy.command, stubs: ["dnf": "exit 1"]))
        #expect(failed.notChecked[.updates] != nil)
    }

    // MARK: - Uptime, logs and support bundle

    @Test(arguments: [
        ("printf ';; connection timed out; no servers could be reached\\n'; exit 9", false),
        ("printf ';; communications error to 192.0.2.53#53: timed out\\n'; exit 0", false),
        ("exit 0", false),
        ("printf '192.0.2.10\\n'", true)
    ])
    func dnsCheckNeedsARealAnswerFromDig(dig: String, isUp: Bool) throws {
        let command = UptimeCheckPolicy.command(for: [
            .dns(id: UUID(), name: "DNS", host: "example.com", resolver: "192.0.2.53", enabled: true)
        ])
        let results = UptimeCheckPolicy.parse(try run(command, stubs: ["dig": dig, "getent": "exit 1"]))
        #expect(results.map(\.isUp) == [isUp])
    }

    @Test
    func logSearchTakesBracketsLiterally() throws {
        let journal = try LogExplorerPolicy.command(
            for: LogExplorerRequest(minutesBack: 60, lines: 100, severity: nil, service: nil, search: "sshd[1234]"))
        let output = try run(
            journal, stubs: ["journalctl": "printf 'host sshd[1234]: session opened\\nhost sshd1: other\\n'"])
        #expect(output == "host sshd[1234]: session opened\n")
    }

    @Test
    func supportBundleLeavesTheShellUsableForTheNextCommand() throws {
        let bundle = try SupportBundleCommandBuilder.archiveCommand(logLines: 10, includeDocker: false)
        let output = try run(bundle + "\nfalse\nprintf 'still here\\n'", stubs: [:])
        #expect(output.hasSuffix("still here\n"))
    }

    /// Runs a generated command under /bin/sh. PATH holds the stubs and the few standard tools the commands
    /// use, so the package manager and services of the test machine stay out of the result.
    private func run(_ command: String, stubs: [String: String]) throws -> String {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("nodex-tools-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }

        var scripts = ["timeout": "shift\nexec \"$@\""]
        scripts.merge(stubs) { _, stub in stub }
        for (name, body) in scripts {
            let url = dir.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        for tool in ["awk", "base64", "cat", "date", "df", "grep", "ls", "mktemp", "rm", "sed", "tail", "tar", "uname"] {
            guard let source = ["/usr/bin/\(tool)", "/bin/\(tool)"].first(where: files.isExecutableFile(atPath:)) else { continue }
            try files.createSymbolicLink(atPath: dir.appendingPathComponent(tool).path, withDestinationPath: source)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ["PATH": dir.path, "TMPDIR": dir.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
