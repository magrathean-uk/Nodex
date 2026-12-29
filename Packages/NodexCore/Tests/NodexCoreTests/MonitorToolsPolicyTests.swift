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
        #expect(Set(first).count == 4)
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

    /// One disk with room, for `df` and `df -i` alike.
    private static let healthyDisk = """
    echo 'Filesystem Type 1B-blocks Used Available Use% Mounted on'
    echo '/dev/sda2 ext4 50000 9000 41000 18% /'
    """

    @Test
    func kernelLogFallsBackToTheJournalAndSaysWhenNeitherIsReadable() throws {
        let journal = "printf 'host kernel: I/O error, dev sda, sector 1\\n'"
        let read = StorageHealthPolicy.parse(
            try run(
                StorageHealthPolicy.command,
                stubs: ["df": Self.healthyDisk, "dmesg": "exit 1", "journalctl": journal]))
        #expect(read.findings.map(\.title) == ["SMART not checked", "Filesystem errors"])

        let refused = StorageHealthPolicy.parse(
            try run(
                StorageHealthPolicy.command,
                stubs: ["df": Self.healthyDisk, "dmesg": "exit 1", "journalctl": "exit 0"]))
        #expect(refused.findings.map(\.title) == ["SMART not checked", "Kernel log not checked"])
    }

    @Test
    func storageProbeReadsTheFilesAndSystemDirectoriesOfTheServer() throws {
        let stubs = ["df": Self.healthyDisk, "dmesg": "exit 0"]
        let files = [
            "/proc/mdstat": "md0 : active raid1 sdb1[1]\n      1000 blocks [2/1] [_U]\n",
            "/proc/filesystems": "nodev\tzfs\n",
            "/proc/mounts": "/dev/sdd1 /data btrfs rw 0 0\n"
        ]
        let withoutTools = StorageHealthPolicy.parse(try run(StorageHealthPolicy.command, stubs: stubs, files: files))
        #expect(withoutTools.findings.map(\.title) == [
            "SMART not checked", "RAID degraded", "ZFS pools not checked", "Btrfs devices not checked"
        ])

        // A login often has no system directory on its PATH; the command adds them.
        let tools = [
            "/dev/sda": "",
            "/usr/local/sbin/smartctl":
                "#!/bin/sh\necho 'SMART overall-health self-assessment test result: FAILED!'\n",
            "/usr/sbin/zpool": "#!/bin/sh\nprintf '  pool: tank\\n state: DEGRADED\\n'\n",
            "/sbin/btrfs": "#!/bin/sh\necho '[/dev/sdd1].corruption_errs  3'\n"
        ]
        let withTools = StorageHealthPolicy.parse(
            try run(StorageHealthPolicy.command, stubs: stubs, files: files.merging(tools) { $1 }))
        #expect(withTools.findings.map(\.title) == [
            "SMART failure", "RAID degraded", "ZFS pool needs attention", "Btrfs device errors"
        ])
    }

    /// The commands that add system directories to PATH must not reach those of the machine that runs the tests.
    @Test(arguments: [
        StorageHealthPolicy.command, SecurityUpdatePolicy.command,
        AutoDiscoveryPolicy.hostCommand, AutoDiscoveryPolicy.containersCommand
    ])
    func probesSearchOnlyTheSyntheticServer(command: String) throws {
        #expect(command.contains("export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin"))
        let output = try run(command + "\nprintf '\\n%s\\n' \"$PATH\"", stubs: [:])
        let path = try #require(output.split(separator: "\n").last)
        #expect(path.split(separator: ":").count >= 4, "\(path)")
        #expect(path.split(separator: ":").allSatisfy { $0.contains("/nodex-tools-") }, "\(path)")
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
        ("printf ';; connection timed out; no servers could be reached\\n'; exit 9", .down, "down"),
        ("printf ';; communications error to 192.0.2.53#53: timed out\\n'; exit 0", .down, "down"),
        ("exit 0", .down, "down"),
        ("printf '192.0.2.10\\n'", .up, "up"),
        (nil, .notChecked, "not checked (neither dig nor getent is installed on the server)")
    ] as [(String?, UptimeCheckState, String)])
    func dnsCheckNeedsARealAnswerFromDig(dig: String?, state: UptimeCheckState, outcome: String) throws {
        let checks: [UptimeCheck] = [
            .dns(id: UUID(), name: "Site", host: "example.com", resolver: "192.0.2.53", enabled: true)
        ]
        let stubs = dig.map { ["dig": $0, "getent": "exit 1"] } ?? [:]
        let results = UptimeCheckPolicy.parse(try run(UptimeCheckPolicy.command(for: checks), stubs: stubs))
        #expect(results.map(\.state) == [state])
        #expect(UptimeCheckPolicy.report(results, for: checks) == "DNS Site (example.com): \(outcome)")
    }

    @Test
    func logSearchTakesBracketsLiterally() throws {
        let journal = try LogExplorerPolicy.command(
            for: LogExplorerRequest(minutesBack: 60, lines: 100, severity: nil, service: nil, search: "sshd[1234]"))
        let output = try run(
            journal, stubs: ["journalctl": "printf 'host sshd[1234]: session opened\\nhost sshd1: other\\n'"])
        #expect(output == "host sshd[1234]: session opened\n")
    }

    /// GNU tar starts the gzip program for `-z`.
    @Test(.enabled(if: ArchiveTool.gnu.path != nil, "GNU tar is not installed"))
    func supportBundleIsCompleteWithGNUTarAndGzip() throws {
        let gzip = try #require(Self.program("gzip"))
        let bundle = try bundleRun(["tar": ArchiveTool.gnu.stub, "gzip": "exec '\(gzip)' \"$@\""])
        #expect(bundle.status == "0")
        try expectEveryFact(in: bundle.archive)

        let withoutGzip = try bundleRun(["tar": ArchiveTool.gnu.stub])
        #expect(withoutGzip.status != "0")
        #expect(withoutGzip.archive.isEmpty)
    }

    /// The tar of macOS and FreeBSD compresses by itself, so it needs no gzip.
    @Test(.enabled(if: ArchiveTool.bsd.path != nil, "BSD tar is not installed"))
    func supportBundleIsCompleteWithBSDTarAlone() throws {
        let bundle = try bundleRun(["tar": ArchiveTool.bsd.stub])
        #expect(bundle.status == "0")
        try expectEveryFact(in: bundle.archive)
    }

    @Test(arguments: ["mktemp", "mkdir", "tar", "base64"])
    func aFailedSupportBundleSaysSoAndLeavesTheShellUsable(tool: String) throws {
        // Writes the file that it is asked for: "-czf <archive> ...".
        let tar = ["tar": ": > \"$2\""]
        let bundle = try bundleRun(tar.merging([tool: "exit 3"]) { $1 })
        #expect(bundle.status == "3")
        #expect(bundle.archive.isEmpty)
    }

    private static let bundleFiles = [
        "/proc/uptime": "100.00 50.00\n", "/proc/meminfo": "MemTotal: 1000 kB\n", "/etc/os-release": "ID=synthetic\n"
    ]

    /// Runs the archive command and then, in the same shell, a command that fails: the shell must go on after both.
    private func bundleRun(_ stubs: [String: String]) throws -> (archive: Data, status: String) {
        let facts = [
            "df": Self.healthyDisk, "uname": "echo 'Linux synthetic'", "systemctl": "echo 'broken.service failed'"
        ]
        let output = try run(
            SupportBundleCommandBuilder.archiveCommand(includeDocker: false)
                + "\nprintf '\\nstatus=%s\\n' \"$?\"\nfalse\nprintf 'still here\\n'",
            stubs: facts.merging(stubs) { $1 }, files: Self.bundleFiles)
        let parts = output.components(separatedBy: "\nstatus=")
        try #require(parts.count == 2, "\(output)")
        let after = parts[1].split(separator: "\n").map(String.init)
        try #require(after.count == 2, "\(output)")
        #expect(after[1] == "still here")
        return (try #require(Data(base64Encoded: parts[0], options: .ignoreUnknownCharacters)), after[0])
    }

    private func expectEveryFact(in archive: Data) throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("nodex-unpacked-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        tar.arguments = ["tar", "-xzf", "-", "-C", dir.path]
        let input = Pipe()
        tar.standardInput = input
        try tar.run()
        input.fileHandleForWriting.write(archive)
        try input.fileHandleForWriting.close()
        tar.waitUntilExit()
        try #require(tar.terminationStatus == 0)

        let names = try files.contentsOfDirectory(atPath: dir.path)
        #expect(names.sorted() == ["df.txt", "manifest.txt", "meminfo.txt", "os-release.txt", "systemd-failed.txt"])
        func text(_ name: String) throws -> String {
            try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
        }
        #expect(try text("manifest.txt").contains("\nkernel=Linux synthetic\nuptime=100.00 50.00\n"))
        #expect(try text("meminfo.txt") == "MemTotal: 1000 kB\n")
        #expect(try text("os-release.txt") == "ID=synthetic\n")
        #expect(try text("df.txt").contains("/dev/sda2 ext4"))
        #expect(try text("systemd-failed.txt") == "broken.service failed\n")
    }

    private enum ArchiveTool: String {
        case gnu = "GNU tar"
        case bsd = "bsdtar"

        /// The first tar of this machine that names itself so.
        var path: String? {
            ["tar", "gtar", "bsdtar"].compactMap(MonitorToolsPolicyTests.program).first { path in
                let process = Process()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = ["--version"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return false }
                let version = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                return version.contains(rawValue)
            }
        }

        var stub: String { "exec '\(path ?? "/nonexistent/tar")' \"$@\"" }
    }

    private static func program(_ name: String) -> String? {
        ["/usr/bin/", "/bin/", "/opt/homebrew/bin/", "/usr/local/bin/"]
            .map { $0 + name }.first(where: FileManager.default.isExecutableFile(atPath:))
    }

    /// Runs a generated command under /bin/sh. PATH holds the stubs and the few standard tools the commands
    /// use, and system paths lead to `files` (see SyntheticServer), so the tools, files and readings of the test
    /// machine stay out of the result.
    func run(_ command: String, stubs: [String: String], files serverFiles: [String: String] = [:]) throws -> String {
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
        // A command that reads the machine itself, such as df or uname, must be a stub.
        let tools = ["awk", "base64", "cat", "date", "grep", "ls", "mkdir", "mktemp", "rm", "sed", "sort", "tail"]
        for tool in tools where scripts[tool] == nil {
            guard let source = ["/usr/bin/\(tool)", "/bin/\(tool)"].first(where: files.isExecutableFile(atPath:)) else { continue }
            try files.createSymbolicLink(atPath: dir.appendingPathComponent(tool).path, withDestinationPath: source)
        }
        let root = dir.appendingPathComponent("server", isDirectory: true)
        try SyntheticServer.create(serverFiles, root: root)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", SyntheticServer.command(command, root: root)]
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
