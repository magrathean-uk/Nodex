import Foundation
import Testing
@testable import NodexCore

struct FeatureExpansionPolicyTests {
    @Test
    func sshConfigImportParsesAliasesIdentityFilesJumpsAndForwards() throws {
        let raw = """
        Host prod-api
          HostName 10.0.10.42
          User deploy
          Port 2222
          IdentityFile ~/.ssh/prod_ed25519
          ProxyJump bastion
          LocalForward 8080 127.0.0.1:80

        Host bastion
          HostName bastion.example.com
          User ops
        """

        let hosts = SSHConfigImportPolicy.parse(raw)

        #expect(hosts.count == 2)
        #expect(hosts[0].alias == "prod-api")
        #expect(hosts[0].hostname == "10.0.10.42")
        #expect(hosts[0].username == "deploy")
        #expect(hosts[0].port == 2222)
        #expect(hosts[0].identityFile == "~/.ssh/prod_ed25519")
        #expect(hosts[0].proxyJump == "bastion")
        #expect(hosts[0].localForwards.first?.bindPort == 8080)
        #expect(hosts[0].localForwards.first?.targetHost == "127.0.0.1")
        #expect(hosts[0].localForwards.first?.targetPort == 80)
    }

    @Test
    func healthRulesRaiseThresholdServicePortHttpAndGPUFindings() {
        let rules: [HealthRule] = [
            .threshold(id: UUID(), metric: .cpu, warning: 75, critical: 90, enabled: true),
            .threshold(id: UUID(), metric: .disk, warning: 80, critical: 95, enabled: true),
            .serviceFailed(id: UUID(), serviceName: "nginx.service", severity: .critical, enabled: true),
            .portClosed(id: UUID(), port: 443, severity: .warning, enabled: true),
            .httpCheck(id: UUID(), name: "frontend", url: "https://example.com/health", severity: .critical, enabled: true),
            .gpuThreshold(id: UUID(), warning: 70, critical: 90, enabled: true)
        ]
        let facts = HealthFacts(
            cpuUsage: 92,
            memoryUsage: 44,
            diskUsage: 96,
            failedServices: ["nginx.service"],
            openPorts: [22],
            httpResults: ["frontend": false],
            gpuUsage: 91
        )

        let findings = HealthRuleEngine.evaluate(rules: rules, facts: facts)

        #expect(findings.count == 6)
        #expect(findings.filter { $0.severity == .critical }.count == 5)
        #expect(findings.contains { $0.title.contains("CPU") && $0.severity == .critical })
        #expect(findings.contains { $0.title.contains("port 443") })
        #expect(findings.contains { $0.title.contains("frontend") })
    }

    @Test
    func supportBundleCommandIsBoundedAndAvoidsEmbeddedSecrets() throws {
        let command = try SupportBundleCommandBuilder.archiveCommand(logLines: 800, includeDocker: true)

        #expect(command.contains("mktemp -d"))
        #expect(command.contains("journalctl"))
        #expect(command.contains("tar -czf"))
        #expect(command.contains("base64"))
        #expect(!command.contains("sudo -S"))
        #expect(!command.localizedCaseInsensitiveContains("password"))
    }

    @Test
    func snippetsNormalizeAndRejectUnsafePayloads() {
        let snippet = QuickCommandSnippet(
            id: UUID(),
            title: " nginx status ",
            command: " systemctl status nginx.service ",
            mode: .insertOnly
        )

        #expect(QuickCommandSnippetPolicy.normalized(snippet).title == "nginx status")
        #expect(QuickCommandSnippetPolicy.normalized(snippet).command == "systemctl status nginx.service")
        #expect(QuickCommandSnippetPolicy.validate(snippet) == nil)
        #expect(QuickCommandSnippetPolicy.validate(.init(id: UUID(), title: "", command: "uptime", mode: .insertOnly)) != nil)
        #expect(QuickCommandSnippetPolicy.validate(.init(id: UUID(), title: "bad", command: "uptime\0", mode: .insertOnly)) != nil)
    }

    @Test
    func networkStreamParserEmitsFramesWithoutUnboundedStringGrowth() {
        var parser = NetworkStreamFrameParser(marker: "__END__", maxBufferedBytes: 24)

        #expect(parser.append("abc".data(using: .utf8)!).isEmpty)
        let frames = parser.append("def__END__xy".data(using: .utf8)!)
        #expect(frames == ["abcdef"])

        _ = parser.append(String(repeating: "z", count: 100).data(using: .utf8)!)
        #expect(parser.bufferedByteCount <= 24)
        #expect(parser.wasTrimmed)
    }

    @Test
    func commandMetricsRecorderKeepsBoundedRecentHistory() {
        var recorder = CommandMetricsRecorder(maxEntries: 2)
        recorder.record(.init(label: "fast", duration: 0.2, outputBytes: 100, timedOut: false, fallbackUsed: false, timestamp: .now))
        recorder.record(.init(label: "logs", duration: 1.4, outputBytes: 5_000, timedOut: false, fallbackUsed: false, timestamp: .now))
        recorder.record(.init(label: "docker", duration: 0.9, outputBytes: 800, timedOut: false, fallbackUsed: true, timestamp: .now))

        #expect(recorder.recent.count == 2)
        #expect(recorder.recent.first?.label == "logs")
        #expect(recorder.summary.totalCommands == 2)
        #expect(recorder.summary.fallbackCount == 1)
    }

    @Test
    func appLockPolicyLocksAfterBackgroundGrace() {
        let now = Date(timeIntervalSince1970: 2_000)
        #expect(!AppLockPolicy.shouldLock(enabled: false, backgroundedAt: now.addingTimeInterval(-600), now: now))
        #expect(!AppLockPolicy.shouldLock(enabled: true, backgroundedAt: now.addingTimeInterval(-5), now: now, graceSeconds: 30))
        #expect(AppLockPolicy.shouldLock(enabled: true, backgroundedAt: now.addingTimeInterval(-60), now: now, graceSeconds: 30))
    }

    @Test
    func logExplorerBuildsBoundedSearchAndTailCommands() throws {
        let request = LogExplorerRequest(
            minutesBack: 90,
            lines: 900,
            severity: .warning,
            service: "nginx.service",
            search: "timeout"
        )

        let command = try LogExplorerPolicy.command(for: request)

        #expect(command.contains("journalctl"))
        #expect(command.contains("--since='-90 minutes'"))
        #expect(command.contains("--lines=900"))
        #expect(command.contains("-u 'nginx.service'"))
        #expect(command.contains("grep -i -- 'timeout'"))
        #expect(!command.contains(";rm"))
    }

    @Test
    func processInspectorBuildsSafeListAndActionCommands() throws {
        let list = ProcessInspectorPolicy.listCommand(sort: .memory, limit: 30)
        let renice = try ProcessInspectorPolicy.reniceCommand(pid: 4242, priority: 5)
        let files = try ProcessInspectorPolicy.openFilesCommand(pid: 4242, limit: 40)
        let sockets = try ProcessInspectorPolicy.socketsCommand(pid: 4242)

        #expect(list.contains("ps -eo pid,ppid,user,%cpu,%mem,stat,etime,comm,args"))
        #expect(list.contains("--sort=-%mem"))
        #expect(renice == "renice -n 5 -p 4242")
        #expect(files.contains("lsof -p 4242"))
        #expect(files.contains("head -n 40"))
        #expect(sockets.contains("ss -tpn"))
        #expect(throws: ProcessInspectorPolicyError.self) {
            _ = try ProcessInspectorPolicy.reniceCommand(pid: -1, priority: 0)
        }
    }

    @Test
    func storageHealthFlagsSmartRaidInodesAndMountPressure() {
        let raw = """
        [DF]
        Filesystem     Type 1B-blocks Used Available Use% Mounted on
        /dev/nvme0n1p2 ext4 1000 940 60 94% /
        [INODES]
        Filesystem Inodes IUsed IFree IUse% Mounted on
        /dev/nvme0n1p2 1000 910 90 91% /
        [SMART]
        /dev/nvme0n1: PASSED
        /dev/sda: FAILED!
        [RAID]
        md0 : active raid1 sda1[0] sdb1[1]
              [U_]
        """

        let report = StorageHealthPolicy.parse(raw)

        #expect(report.findings.count == 4)
        #expect(report.findings.contains { $0.title.contains("space") && $0.severity == .warning })
        #expect(report.findings.contains { $0.title.contains("inode") })
        #expect(report.findings.contains { $0.title.contains("SMART") && $0.severity == .critical })
        #expect(report.findings.contains { $0.title.contains("RAID") })
    }

    @Test
    func securityUpdateReportParsesPackagesOpenPortsAndFailedLogins() {
        let raw = """
        [UPDATES]
        openssl/stable 3.0.13 amd64 [upgradable from: 3.0.12]
        linux-image/stable 6.1 amd64 [upgradable from: 6.0]
        [PORTS]
        LISTEN 0 128 0.0.0.0:22
        LISTEN 0 128 0.0.0.0:5432
        [SSH_FAILURES]
        Failed password for root from 203.0.113.10 port 441 ssh2
        Invalid user admin from 198.51.100.2 port 512 ssh2
        [REBOOT]
        required
        """

        let report = SecurityUpdatePolicy.parse(raw)

        #expect(report.pendingUpdates == 2)
        #expect(report.rebootRequired)
        #expect(report.openPorts == [22, 5432])
        #expect(report.failedLoginCount == 2)
        #expect(report.findings.contains { $0.title.contains("updates") })
        #expect(report.findings.contains { $0.title.contains("SSH") })
    }

    @Test
    func autoDiscoveryGroupsCommonLinuxWorkloads() {
        let raw = """
        [SERVICES]
        nginx.service loaded active running nginx
        postgresql.service loaded active running postgres
        [CONTAINERS]
        {"Names":"web","Image":"nginx:latest","Labels":"com.docker.compose.project=site,com.docker.compose.service=web"}
        [PORTS]
        0.0.0.0:80
        0.0.0.0:5432
        [PROCESSES]
        981 redis-server
        """

        let discovered = AutoDiscoveryPolicy.discover(from: raw)

        #expect(discovered.contains { $0.kind == .web && $0.name == "nginx" })
        #expect(discovered.contains { $0.kind == .database && $0.name == "postgresql" })
        #expect(discovered.contains { $0.kind == .container && $0.name == "site/web" })
        #expect(discovered.contains { $0.kind == .cache && $0.name == "redis" })
    }

    @Test
    func anomalyBaselineFlagsOutliersOnlyAfterEnoughSamples() {
        let samples = [10.0, 11, 9, 10.5, 9.5, 10.2, 11.1, 9.8, 10.4, 10.1]
        let normal = AnomalyBaselinePolicy.evaluate(metric: "cpu", samples: samples, current: 12)
        let spike = AnomalyBaselinePolicy.evaluate(metric: "cpu", samples: samples, current: 35)

        #expect(normal == nil)
        #expect(spike?.severity == .critical)
        #expect(spike?.title == "CPU anomaly")
    }

    @Test
    func uptimeChecksCoverHttpTcpDnsAndPing() {
        let checks: [UptimeCheck] = [
            .http(id: UUID(), name: "web", url: "https://example.com", expectedStatus: 200, enabled: true),
            .tcp(id: UUID(), name: "ssh", host: "127.0.0.1", port: 22, enabled: true),
            .dns(id: UUID(), name: "dns", host: "example.com", resolver: "1.1.1.1", enabled: true),
            .ping(id: UUID(), name: "edge", host: "198.51.100.10", enabled: true)
        ]

        let command = UptimeCheckPolicy.command(for: checks)

        #expect(command.contains("[HTTP]"))
        #expect(command.contains("[TCP]"))
        #expect(command.contains("[DNS]"))
        #expect(command.contains("[PING]"))

        let results = UptimeCheckPolicy.parse("""
        [HTTP]
        web\t200\tok
        [TCP]
        ssh\tfail
        [DNS]
        dns\tok
        [PING]
        edge\tfail
        """)

        #expect(results.count == 4)
        #expect(results.first(where: { $0.name == "ssh" })?.isUp == false)
        #expect(results.first(where: { $0.name == "web" })?.detail == "200")
    }

    @Test
    func prometheusAndGlancesImportsNormalizeKeyMetrics() {
        let prometheus = PrometheusTextParser.parse("""
        node_load1 0.42
        node_memory_MemAvailable_bytes 1024
        node_filesystem_avail_bytes{mountpoint="/"} 2048
        """)
        let glances = GlancesJSONParser.parse("""
        {"cpu":{"total":12.5},"mem":{"percent":44.0},"load":{"min1":0.7}}
        """)

        #expect(prometheus["node_load1"] == 0.42)
        #expect(prometheus["node_memory_MemAvailable_bytes"] == 1024)
        #expect(glances["cpu.total"] == 12.5)
        #expect(glances["mem.percent"] == 44.0)
        #expect(glances["load.min1"] == 0.7)
    }

    @Test
    func dockerLogRequestClampsAndBuildsSearchableTail() throws {
        let command = try DockerLogExplorerPolicy.command(
            runtime: .docker,
            container: "web_1",
            lines: 5_000,
            sinceMinutes: 180,
            search: "error"
        )

        #expect(command.contains("docker logs"))
        #expect(command.contains("--tail 2000"))
        #expect(command.contains("--since 180m"))
        #expect(command.contains("grep -i -- 'error'"))
    }

    @Test
    func widgetSnapshotAndShortcutCatalogStayLocal() {
        let snapshot = WidgetSnapshotPolicy.snapshot(
            serverName: "prod",
            cpu: 12.4,
            memory: 55.6,
            disk: 70.1,
            alerts: 2,
            updatedAt: Date(timeIntervalSince1970: 2_000)
        )
        let shortcuts = ShortcutCatalogPolicy.defaultActions()

        #expect(snapshot["serverName"] as? String == "prod")
        #expect(snapshot["alerts"] as? Int == 2)
        #expect(shortcuts.contains { $0.identifier == "nodex.refresh" })
        #expect(shortcuts.contains { $0.identifier == "nodex.runHealthChecks" })
    }
}
