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

        try #require(hosts.count == 2)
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
    func healthRulePacksSuggestByMetadataAndMergeWithoutDuplicates() {
        let suggested = HealthRulePackPolicy.suggestedPacks(
            groupName: "prod-web",
            tags: ["docker", "gpu"],
            hasDockerRuntime: true
        )

        #expect(suggested.contains(.baseline))
        #expect(suggested.contains(.webStack))
        #expect(suggested.contains(.dockerHost))
        #expect(suggested.contains(.gpuWorker))

        let merged = HealthRulePackPolicy.mergedRules(for: suggested)
        let port443Rules = merged.filter {
            if case .portClosed(_, let port, _, _) = $0 { return port == 443 }
            return false
        }
        #expect(port443Rules.count == 1)
        #expect(merged.contains {
            if case .gpuThreshold = $0 { return true }
            return false
        })
    }

    @Test
    func healthRuleBulkTargetsAndRuleSetFollowSelectedServerMetadata() {
        let selectedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()
        let groupSiblingID = UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()
        let otherID = UUID(uuidString: "00000000-0000-0000-0000-000000000003") ?? UUID()
        let tagSiblingID = UUID(uuidString: "00000000-0000-0000-0000-000000000004") ?? UUID()

        let targets = HealthRuleBulkApplyPolicy.availableTargets(
            selectedServerID: selectedID,
            servers: [
                HealthRuleTargetServer(
                    id: selectedID,
                    displayName: "web-a",
                    groupName: "prod",
                    tags: ["docker", "edge"]
                ),
                HealthRuleTargetServer(
                    id: groupSiblingID,
                    displayName: "web-b",
                    groupName: "prod",
                    tags: ["web"]
                ),
                HealthRuleTargetServer(
                    id: otherID,
                    displayName: "gpu-a",
                    groupName: "gpu",
                    tags: ["llm"]
                ),
                HealthRuleTargetServer(
                    id: tagSiblingID,
                    displayName: "build-a",
                    groupName: "staging",
                    tags: ["docker"]
                )
            ]
        )

        // A pack goes to these IDs, so a title over the wrong servers changes the rules of another server.
        #expect(targets == [
            HealthRuleBulkTarget(
                kind: .currentServer, title: "This Server", subtitle: "web-a", serverIDs: [selectedID]),
            HealthRuleBulkTarget(
                kind: .group("prod"), title: "Group: prod", subtitle: "2 servers",
                serverIDs: [selectedID, groupSiblingID]),
            HealthRuleBulkTarget(
                kind: .tag("docker"), title: "Tag: docker", subtitle: "2 servers",
                serverIDs: [selectedID, tagSiblingID])
        ])

        let dockerHostRules = HealthRuleBulkApplyPolicy.ruleSet(for: .dockerHost)
        #expect(dockerHostRules.contains {
            if case .threshold(_, let metric, _, _, _) = $0 { return metric == .cpu }
            return false
        })
        #expect(dockerHostRules.contains {
            if case .portClosed(_, let port, _, _) = $0 { return port == 443 }
            return false
        })

        let edited = HealthRule.threshold(id: UUID(), metric: .cpu, warning: 40, critical: 60, enabled: true)
        let disabled = HealthRule.portClosed(id: UUID(), port: 443, severity: .critical, enabled: false)
        let applied = HealthRulePackPolicy.adding(dockerHostRules, to: [edited, disabled])
        #expect(Array(applied.prefix(2)) == [edited, disabled])
        #expect(applied.count == dockerHostRules.count)
        #expect(Set(applied.map(\.subject)) == Set(dockerHostRules.map(\.subject)))
    }

    @Test
    func containerGroupingSummarizesComposePodsAndStandalone() throws {
        let groups = ContainerGroupingPolicy.summarize([
            ContainerGroupMember(
                id: "web",
                name: "web",
                image: "nginx:latest",
                composeProject: "site",
                composeService: "web",
                isRunning: true
            ),
            ContainerGroupMember(
                id: "worker",
                name: "worker",
                image: "app:latest",
                composeProject: "site",
                composeService: "worker",
                isRunning: false
            ),
            ContainerGroupMember(
                id: "api",
                name: "api",
                image: "ghcr.io/app/api:1",
                podName: "edge",
                isRunning: true
            ),
            ContainerGroupMember(
                id: "metrics",
                name: "metrics",
                image: "ghcr.io/app/metrics:1",
                podName: "edge",
                isRunning: true
            ),
            ContainerGroupMember(
                id: "redis",
                name: "redis",
                image: "redis:7",
                isRunning: false
            )
        ])

        try #require(groups.map(\.kind) == [.compose, .pod, .standalone])
        #expect(groups[0].title == "site")
        #expect(groups[0].health == .partial)
        #expect(groups[0].runningCount == 1)
        #expect(groups[0].attentionCount == 0)
        #expect(groups[0].totalCount == 2)
        #expect(groups[0].subtitle.contains("Compose stack"))
        #expect(groups[1].title == "edge")
        #expect(groups[1].health == .running)
        #expect(groups[1].distinctImages == 2)
        #expect(groups[1].subtitle.contains("Pod"))
        #expect(groups[2].title == "Standalone")
        #expect(groups[2].health == .stopped)
        #expect(groups[2].memberIDs == ["redis"])
    }

    @Test
    func supportBundleCommandIsBoundedAndAvoidsEmbeddedSecrets() throws {
        let command = SupportBundleCommandBuilder.archiveCommand(includeDocker: true)

        #expect(command.contains("mktemp -d"))
        #expect(try SupportBundleCommandBuilder.journalCommand(logLines: 800).contains("journalctl --no-pager --lines=800 "))
        #expect(throws: (any Error).self) { try SupportBundleCommandBuilder.journalCommand(logLines: 0) }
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

    /// "Defaults" once replaced the whole list and lost every saved snippet.
    @Test
    func missingDefaultSnippetsAreAddedAndSavedOnesStay() {
        let own = QuickCommandSnippet(title: "Mine", command: "ls", mode: .sendWithConfirmation)
        let disk = QuickCommandSnippet(title: "My disk", command: "df -hPT", mode: .insertOnly)
        let all = QuickCommandSnippetPolicy.addingMissingDefaults(to: [own, disk])
        #expect(Array(all.prefix(2)) == [own, disk])
        #expect(all.dropFirst(2).map(\.title) == ["Uptime", "Failed services"])
        #expect(QuickCommandSnippetPolicy.addingMissingDefaults(to: all) == all)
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
        #expect(recorder.recent.last?.label == "docker")
    }

    @Test
    func actionTranscriptTextRedactsSecretsAndNamesThePrivilege() {
        let entry = ActionTranscriptEntry(
            feature: "server.reboot", target: "prod", command: "reboot", privilege: "sudo", summary: "Queued",
            evidence: "ok", outcome: .success, timestamp: Date(timeIntervalSince1970: 2_000), duration: 0.2)
        let sanitized = ActionTranscriptFormatter.sanitize("password=hunter2\n" + String(repeating: "x", count: 1_500))
        #expect(sanitized.contains("password=[REDACTED]"))
        #expect(sanitized.hasSuffix("..."))
        #expect(ActionTranscriptFormatter.renderLine(entry).contains("privilege=sudo"))
    }

    @Test
    func supportBundleAttachmentsCarryDiagnosticsAndEvidenceFiles() {
        let entries = [
            ActionTranscriptEntry(
                feature: "service.restart",
                target: "nginx.service",
                command: "systemctl restart nginx.service",
                privilege: "sudo",
                summary: "Done",
                evidence: "ok",
                outcome: .success,
                timestamp: Date(timeIntervalSince1970: 2_000),
                duration: 0.4
            )
        ]

        let attachments = SupportBundleAttachmentPolicy.attachments(
            diagnosticsReport: "Nodex Diagnostics\nRecent action transcripts:\nservice.restart",
            actionTranscripts: entries
        )

        #expect(attachments.count == 2)
        #expect(attachments.contains { $0.relativePath == "nodex-local-diagnostics.txt" && $0.contents.contains("Nodex Diagnostics") })
        #expect(attachments.contains { $0.relativePath == "nodex-action-transcripts.txt" && $0.contents.contains("service.restart nginx.service success") })
    }

    @Test
    func alertLocalOverridePolicyAcknowledgesAndSnoozes() {
        let now = Date(timeIntervalSince1970: 2_000)
        let acked = AlertLocalOverridePolicy.acknowledge(current: nil, now: now)
        let snoozed = AlertLocalOverridePolicy.snooze(current: acked, duration: 3_600, now: now)

        #expect(AlertLocalOverridePolicy.isAcknowledged(acked))
        #expect(AlertLocalOverridePolicy.isSnoozed(snoozed, now: now.addingTimeInterval(60)))
        #expect(!AlertLocalOverridePolicy.isSnoozed(snoozed, now: now.addingTimeInterval(4_000)))
    }

    @Test
    func unreachableCheckDoesNotDateAWidgetFaultItCouldNotMeasure() {
        let start = Date(timeIntervalSince1970: 2_000)
        let serverID = UUID()
        let ruleID = UUID()
        func blindRow(minutes: Double, reachable: Bool, firing severity: HealthRuleSeverity) -> HealthWidgetRow {
            HealthWidgetRow.make(
                serverID: serverID,
                checkedAt: start.addingTimeInterval(minutes * 60),
                outcome: BackgroundProbeOutcome(sshReachable: reachable),
                findings: [],
                skippedRuleIDs: [ruleID],
                firing: ["disk": FiringAlert(ruleID: ruleID, title: "Disk", severity: severity)]
            )
        }

        let measured = HealthWidgetRow(serverID: serverID, checkedAt: start, status: .warning, partial: false)
        let unreachable = blindRow(minutes: 20, reachable: false, firing: .warning).keepingMeasuredTime(from: measured)
        #expect(unreachable.status == .unreachable)
        #expect(unreachable.notRechecked == .warning)
        #expect(unreachable.notRecheckedSince == start)

        // The same fault keeps its own time across the unreachable check.
        let unchanged = blindRow(minutes: 40, reachable: true, firing: .warning).keepingMeasuredTime(from: unreachable)
        #expect(unchanged.notRecheckedSince == start)

        // An acknowledged fault raised in the foreground since was not measured by the unreachable check.
        let raised = blindRow(minutes: 40, reachable: true, firing: .critical).keepingMeasuredTime(from: unreachable)
        #expect(raised.notRechecked == .critical)
        #expect(raised.notRecheckedSince == nil)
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
        // The limit counts matches: a line limit on journalctl would hide the older part of the window.
        #expect(command.contains("tail -n 900"))
        #expect(!command.contains("--lines"))
        #expect(command.contains("-u 'nginx.service'"))
        #expect(command.contains("grep -iF -- 'timeout'"))
        #expect(!command.contains(";rm"))
    }

    @Test
    func logExplorerBuildsBoundedWindowWhenPageAnchorProvided() throws {
        let anchor = Date(timeIntervalSince1970: 1_700_000_000)
        let request = LogExplorerRequest(
            minutesBack: 60,
            lines: 500,
            severity: .info,
            service: "nginx.service",
            search: nil,
            windowEnd: anchor
        )

        let command = try LogExplorerPolicy.command(for: request, now: anchor.addingTimeInterval(600))

        #expect(command.contains("--since='2023-11-14 21:13:20 UTC'"))
        #expect(command.contains("--until='2023-11-14 22:13:20 UTC'"))
        #expect(command.contains("--lines=500"))
        #expect(command.contains("-u 'nginx.service'"))
    }

    @Test
    func dockerLogExplorerBuildsBoundedWindowWhenPageAnchorProvided() throws {
        let anchor = Date(timeIntervalSince1970: 1_700_000_000)
        let command = try DockerLogExplorerPolicy.command(
            runtime: .docker,
            container: "api",
            lines: 300,
            sinceMinutes: 90,
            search: "error",
            windowEnd: anchor
        )

        #expect(command.contains("docker logs"))
        #expect(command.contains("tail -n 300"))
        #expect(command.contains("--since '2023-11-14T20:43:20Z'"))
        #expect(command.contains("--until '2023-11-14T22:13:20Z'"))
        #expect(command.contains("'api'"))
        #expect(command.contains("grep -iF -- 'error'"))
    }

    @Test
    func processInspectorBuildsABoundedSortedList() {
        let list = ProcessInspectorPolicy.listCommand(sort: .memory, limit: 30)

        #expect(list.contains("ps -eo pid,ppid,user,%cpu,%mem,stat,etime,comm,args"))
        #expect(list.contains("--sort=-%mem"))
        #expect(list.hasSuffix("| head -n 31"))
        #expect(ProcessInspectorPolicy.listCommand(sort: .cpu, limit: 100_000).hasSuffix("| head -n 201"))
    }

    @Test
    func storageHealthFlagsSmartRaidInodesAndMountPressure() {
        let raw = """
        [DF]
        Filesystem     Type 1B-blocks Used Available Use% Mounted on
        /dev/nvme0n1p2 ext4 1000 940 60 94% /
        [INODES]
        Filesystem Type Inodes IUsed IFree IUse% Mounted on
        /dev/nvme0n1p2 ext4 1000 910 90 91% /
        [SMART]
        /dev/nvme0n1: SMART overall-health self-assessment test result: PASSED
        /dev/sda: SMART overall-health self-assessment test result: FAILED!
        [RAID]
        md0 : active raid1 sda1[0] sdb1[1]
              [U_]
        """

        let report = StorageHealthPolicy.parse(raw)

        #expect(report.findings.filter { $0.severity != .info }.count == 4)
        #expect(report.findings.contains { $0.title.contains("space") && $0.severity == .warning })
        #expect(report.findings.contains { $0.title.contains("inode") })
        #expect(report.findings.contains { $0.title.contains("SMART") && $0.severity == .critical })
        #expect(report.findings.contains { $0.title.contains("RAID") })
    }

    @Test
    func storageHealthKeepsJSONLikeSmartPayloadInSection() {
        let raw = """
        [SMART]
        [{"device":"/dev/nvme0n1","status":"failed"}]
        /dev/nvme0n1: SMART overall-health self-assessment test result: FAILED!
        """

        let report = StorageHealthPolicy.parse(raw)

        #expect(report.findings.contains { $0.title.contains("SMART") && $0.severity == .critical })
    }

    @Test
    func securityUpdateReportParsesPackagesOpenPortsAndFailedLogins() {
        let raw = """
        [UPDATES]
        openssl/stable 3.0.13 amd64 [upgradable from: 3.0.12]
        linux-image/stable 6.1 amd64 [upgradable from: 6.0]
        NODEX:ok
        [PORTS]
        LISTEN 0 128 0.0.0.0:22 0.0.0.0:*
        LISTEN 0 128 0.0.0.0:5432 0.0.0.0:*
        NODEX:ok
        [SSH_FAILURES]
        2
        NODEX:ok
        [REBOOT]
        required
        NODEX:ok
        """

        let report = SecurityUpdatePolicy.parse(raw)

        #expect(report.pendingUpdates == 2)
        #expect(report.rebootRequired)
        #expect(report.openPorts == [22, 5432])
        #expect(report.failedLoginCount == 2)
        #expect(report.findings.contains { $0.title.contains("updates") })
        #expect(report.findings.contains { $0.title.contains("SSH") })
    }

    /// A section without its last line was cut short. Its rows still count, and it is named as not checked.
    @Test(arguments: [
        (nil, []),
        ("SERVICES", ["Services not checked"]),
        ("PROCESSES", ["Processes not checked"]),
        ("CONTAINERS", ["Containers not checked"])
    ] as [(String?, [String])])
    func autoDiscoveryGroupsCommonLinuxWorkloads(cutSection: String?, notChecked: [String]) {
        let sections = [
            ("SERVICES", """
            nginx.service loaded active running nginx
            postgresql.service loaded active running postgres
            """),
            ("PROCESSES", "redis-server"),
            ("CONTAINERS", """
            {"ID":"0123456789ab","Names":"web","Image":"nginx:latest","Labels":"com.docker.compose.project=site,com.docker.compose.service=web"}
            """)
        ]
        let raw = sections
            .map { "[\($0)]\n\($1)\n" + ($0 == cutSection ? "" : "NODEX:ok\n") }
            .joined(separator: "\n")

        let report = AutoDiscoveryPolicy.discover(from: raw)

        #expect(Set(report.workloads.map(\.id)) == ["web|nginx", "database|postgresql", "container|site/web", "cache|redis"])
        #expect(report.notChecked.map(\.title) == notChecked)
    }

    @Test
    func anomalyBaselineFlagsOutliersOnlyAfterEnoughSamples() {
        let samples = [10.0, 11, 9, 10.5, 9.5, 10.2, 11.1, 9.8, 10.4, 10.1]
        let normal = AnomalyBaselinePolicy.evaluate(metric: "cpu", samples: samples, current: 12)
        let spike = AnomalyBaselinePolicy.evaluate(metric: "cpu", samples: samples, current: 35)

        #expect(normal == .normal)
        guard case .anomaly(let finding) = spike else {
            Issue.record("a jump from 10 to 35 is an anomaly, not \(spike)")
            return
        }
        #expect(finding.severity == .critical)
        #expect(finding.title == "CPU anomaly")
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
        for label in [
            "web (https://example.com)", "ssh (127.0.0.1:22)", "dns (example.com)", "edge (198.51.100.10)"
        ] {
            #expect(command.contains(" '\(label)' "), "\(label)")
        }

        let results = UptimeCheckPolicy.parse("""
        [HTTP]
        web (https://example.com)\t200\tok
        [TCP]
        ssh (127.0.0.1:22)\tfail
        [DNS]
        dns (example.com)\tok
        [PING]
        edge (198.51.100.10)\tdenied
        """)

        #expect(results.map(\.state) == [.up, .down, .up, .notChecked])
        // Four answers for four checks: a name that matches no check would add a line for the missing answer.
        #expect(UptimeCheckPolicy.report(results, for: checks) == """
        HTTP web (https://example.com): up (200)
        TCP ssh (127.0.0.1:22): down
        DNS dns (example.com): up
        Ping edge (198.51.100.10): not checked (this account may not send a ping)
        """)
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
        #expect(command.contains("tail -n 2000"))
        #expect(command.contains("--since 180m"))
        #expect(command.contains("grep -iF -- 'error'"))
    }

    @Test
    func savedJournalSearchNormalizesFieldsAndDefaultName() throws {
        let saved = try SavedLogSearchPolicy.makeJournal(
            name: "  ",
            minutesBack: 5_000,
            severity: .critical,
            service: " nginx.service ",
            search: " error "
        )

        #expect(saved.kind == .journal)
        #expect(saved.minutesBack == 1_440)
        #expect(saved.service == "nginx.service")
        #expect(saved.search == "error")
        #expect(saved.severity == .critical)
        #expect(saved.name == "nginx error")
    }

    @Test
    func savedDockerSearchRequiresContainerAndUpsertsByFingerprint() throws {
        #expect(throws: SavedLogSearchPolicyError.self) {
            try SavedLogSearchPolicy.makeDocker(
                name: nil,
                minutesBack: 180,
                containerID: "   ",
                search: "panic"
            )
        }

        let first = try SavedLogSearchPolicy.makeDocker(
            name: nil,
            minutesBack: 180,
            containerID: "web_1",
            search: "panic"
        )
        let updated = try SavedLogSearchPolicy.makeDocker(
            name: "Hot errors",
            minutesBack: 240,
            containerID: "web_1",
            search: "panic"
        )

        let merged = SavedLogSearchPolicy.upsert(updated, into: [first], maxCount: 8)
        try #require(merged.count == 1)
        #expect(merged[0].id == first.id)
        #expect(merged[0].name == "Hot errors")
        #expect(merged[0].minutesBack == 240)
    }

    /// The limit counts what is left after trimming, so spaces around a search never refuse it.
    @Test
    func savedDockerSearchAllowsOneHundredAndTwentyCharactersWithoutTheSpacesAround() throws {
        func saved(_ search: String) throws -> SavedLogSearch {
            try SavedLogSearchPolicy.makeDocker(
                name: nil, minutesBack: 180, containerID: "123456789abc", search: search)
        }
        let longest = String(repeating: "x", count: 120)

        for search in [longest, "  \(longest)\n"] {
            #expect(try saved(search).search == longest)
            #expect(try saved(search).containerID == "123456789abc")
        }
        for search in [longest + "x", "  \(longest)x\n"] {
            #expect(throws: CommandSafetyError.tooLong("Docker log search", max: 120)) { try saved(search) }
        }
    }

    @Test
    func containerIncidentTimelineMergesEventsLogsAndActionsNewestFirst() throws {
        let now = Date(timeIntervalSince1970: 1_720_000_000)
        let entries = ContainerIncidentTimelinePolicy.merge(
            events: [
                ContainerIncidentEvent(
                    timestamp: now.addingTimeInterval(-120),
                    action: "die",
                    actorName: "web_1",
                    detail: "exitCode=137"
                )
            ],
            logText: """
            2024-07-03T09:45:00Z worker booted
            2024-07-03T09:44:00Z database slow
            """,
            actionTranscripts: [
                ActionTranscriptEntry(
                    feature: "docker.restart",
                    target: "web_1",
                    command: "docker restart web_1",
                    privilege: "sudo",
                    summary: "Restarted cleanly",
                    evidence: "container accepted restart",
                    outcome: .success,
                    timestamp: now,
                    duration: 1.2
                )
            ],
            maxEntries: 4
        ).entries

        try #require(entries.count == 4)
        #expect(entries[0].kind == .action)
        #expect(entries[0].title == "docker restart")
        #expect(entries.contains { $0.kind == .event && $0.title == "Die" })
        #expect(entries.contains { $0.kind == .log && $0.detail.contains("worker booted") })
    }

    @Test
    func serviceIncidentTimelineMergesJournalAndActionsNewestFirst() throws {
        let now = Date(timeIntervalSince1970: 1_720_000_000)
        let entries = ServiceIncidentTimelinePolicy.merge(
            journalLines: """
            2024-07-03T09:45:00+0000 nginx[123]: worker booted
            2024-07-03T09:44:00+0000 systemd[1]: Stopped nginx.service.
            """,
            actionTranscripts: [
                ActionTranscriptEntry(
                    feature: "service.restart",
                    target: "nginx.service",
                    command: "systemctl restart nginx.service",
                    privilege: "sudo",
                    summary: "Restarted cleanly",
                    evidence: "job completed",
                    outcome: .success,
                    timestamp: now,
                    duration: 1.0
                )
            ],
            maxEntries: 3
        ).entries

        try #require(entries.count == 3)
        #expect(entries[0].kind == .action)
        #expect(entries.contains { $0.kind == .log && $0.detail.contains("worker booted") })
        #expect(entries.contains { $0.title == "service restart" })
    }

    @Test
    func shortcutCatalogStaysLocal() {
        let shortcuts = ShortcutCatalogPolicy.defaultActions()

        #expect(shortcuts.contains { $0.identifier == "nodex.refresh" })
        #expect(shortcuts.contains { $0.identifier == "nodex.runHealthChecks" })
    }
}
