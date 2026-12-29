import Foundation
import Testing

@testable import NodexCore

/// Security & Updates, Discovery, Integrations and Anomalies: what they count, and that they say what they
/// could not read. The commands run under /bin/sh with stubs (see MonitorToolsPolicyTests.run).
@Suite(.shellRunDiagnostics)
struct InspectionToolsTests {
    private func run(_ command: String, stubs: [String: String], files: [String: String] = [:]) throws -> String {
        try MonitorToolsPolicyTests().run(command, stubs: stubs, files: files)
    }

    // MARK: - Security & Updates

    @Test
    func eachFailedLoginIsCountedOnceAndWithoutALimit() throws {
        // 150 refused passwords for a known user, one attempt with an unknown user that logs two lines, and one
        // unknown user who never got to a password.
        let journal = """
        i=0; while [ $i -lt 150 ]; do echo "Dec 23 10:00:00 web sshd[$((1000 + i))]: Failed password for root from 192.0.2.7 port 4$i ssh2"; i=$((i + 1)); done
        echo 'Dec 23 10:01:00 web sshd[4001]: Invalid user admin from 192.0.2.8 port 512'
        echo 'Dec 23 10:01:01 web sshd[4001]: Failed password for invalid user admin from 192.0.2.8 port 512 ssh2'
        echo 'Dec 23 10:02:00 web sshd-session[4002]: Invalid user test from 192.0.2.9 port 513'
        echo 'Dec 23 10:02:01 web sshd-session[4002]: Connection closed by invalid user test 192.0.2.9 port 513 [preauth]'
        """
        let report = SecurityUpdatePolicy.parse(try run(SecurityUpdatePolicy.command, stubs: ["journalctl": journal]))
        #expect(report.failedLoginCount == 152)
        #expect(report.notChecked[.failedLogins] == nil)
    }

    @Test
    func aQuietJournalIsZeroAndAMissingCountIsNot() throws {
        let quiet = SecurityUpdatePolicy.parse(
            try run(
                SecurityUpdatePolicy.command,
                stubs: ["journalctl": "echo 'Dec 23 10:00:00 web sshd[1]: Server listening on 0.0.0.0 port 22.'"]))
        #expect(quiet.failedLoginCount == 0)
        #expect(quiet.notChecked[.failedLogins] == nil)

        let cut = SecurityUpdatePolicy.parse("[SSH_FAILURES]\nNODEX:ok\n")
        #expect(cut.notChecked[.failedLogins] != nil)
    }

    @Test
    func updateChecksReadStoredListsOnly() throws {
        let dnf = """
        case "$*" in *needs-restarting*) exit 0 ;; "-C "*) ;; *) echo 'downloaded.noarch 1 updates'; exit 100 ;; esac
        echo "Error: Cache-only enabled but no cache for 'updates'" >&2; exit 1
        """
        let noCache = SecurityUpdatePolicy.parse(try run(SecurityUpdatePolicy.command, stubs: ["dnf": dnf]))
        #expect(noCache.notChecked[.updates]?.contains("stored package list") == true)

        let zypper = """
        case "$*" in *needs-rebooting*) exit 0 ;; *--no-refresh*) ;; *) exit 1 ;; esac
        echo 'Loading repository data...'; echo 'Reading installed packages...'
        """
        let table = """
        echo 'S | Repository | Name    | Current Version | Available Version | Arch'
        echo '--+------------+---------+-----------------+-------------------+-------'
        echo 'v | Main       | openssl | 3.0-1           | 3.0-2             | x86_64'
        """
        let none = SecurityUpdatePolicy.parse(
            try run(SecurityUpdatePolicy.command, stubs: ["zypper": zypper + "\necho 'No updates found.'"]))
        #expect(none.pendingUpdates == 0)
        #expect(none.notChecked[.updates] == nil)
        let one = SecurityUpdatePolicy.parse(
            try run(SecurityUpdatePolicy.command, stubs: ["zypper": zypper + "\n" + table]))
        #expect(one.pendingUpdates == 1)
    }

    // MARK: - Discovery

    @Test
    func discoveryReadsPodmanRows() {
        let report = AutoDiscoveryPolicy.discover(from: """
        [CONTAINERS]
        {"Id":"aaaaaaaaaaaa","Names":["cache"],"Image":"docker.io/library/redis:7","Labels":{"team":"web"}}
        {"Id":"bbbbbbbbbbbb","Names":["shop_db_1"],"Image":"registry.example.com:5000/postgres@sha256:00","Labels":{"io.podman.compose.project":"shop","com.docker.compose.service":"db"}}
        NODEX:ok
        """)
        #expect(report.workloads.filter { $0.kind == .container }.map(\.name) == ["cache", "shop/db"])
        #expect(report.workloads.contains { $0.kind == .cache && $0.name == "redis" })
        #expect(report.workloads.contains { $0.kind == .database && $0.name == "postgresql" })
    }

    @Test
    func discoveryMatchesWholeNamesOnly() {
        let report = AutoDiscoveryPolicy.discover(from: """
        [SERVICES]
        postgres_exporter.service loaded active running Exporter for postgres
        tomcat.service loaded active running Apache Tomcat
        NODEX:ok
        [CONTAINERS]
        {"ID":"cccccccccccc","Names":"exporter","Image":"oliver006/redis_exporter:latest","Labels":""}
        NODEX:ok
        [PROCESSES]
        java
        redis_exporter
        NODEX:ok
        """)
        #expect(report.workloads.map(\.name) == ["exporter"])
        #expect(report.notChecked.isEmpty)
    }

    @Test(arguments: ["postgresql.service", "postgresql@16-main.service", "postgresql-16.service"])
    func discoveryKnowsVersionedUnits(unit: String) {
        let report = AutoDiscoveryPolicy.discover(from: "[SERVICES]\n\(unit) loaded active running Database\nNODEX:ok\n")
        #expect(report.workloads.map(\.name) == ["postgresql"])
    }

    @Test
    func discoverySaysWhichSourceItCouldNotRead() throws {
        let host = try run(
            AutoDiscoveryPolicy.hostCommand,
            stubs: ["systemctl": "exit 1", "ps": "echo nginx"])
        let refusal = "echo 'permission denied while trying to connect to the Docker daemon socket' >&2; exit 1"
        let containers = try run(AutoDiscoveryPolicy.containersCommand, stubs: ["docker": refusal])

        let report = AutoDiscoveryPolicy.discover(from: host + "\n" + containers)
        #expect(report.workloads.map(\.name) == ["nginx"])
        #expect(report.notChecked.map(\.title) == ["Services not checked", "Containers not checked"])
        #expect(report.notChecked.last?.message.contains("sudo") == true)

        // The test machine may have a Docker at the fixed path, which no stub can hide.
        let command = AutoDiscoveryPolicy.containersCommand
            .replacingOccurrences(of: "/usr/local/bin/docker", with: "/nonexistent/docker")
        let noRuntime = try run(command, stubs: [:])
        let quiet = AutoDiscoveryPolicy.discover(from: host + "\n" + noRuntime)
        #expect(quiet.notChecked.map(\.title) == ["Services not checked"])

        let refused = AutoDiscoveryPolicy.discover(from: AutoDiscoveryPolicy.containersRefused)
        #expect(refused.notChecked.last == report.notChecked.last)
    }

    /// The runtime is not on the PATH of the login, but in a directory that the command adds.
    @Test
    func discoveryFindsARuntimeInASystemDirectory() throws {
        let docker = """
        #!/bin/sh
        echo '{"ID":"0123456789ab","Names":"web","Image":"nginx:latest","Labels":""}'
        """
        let report = AutoDiscoveryPolicy.discover(
            from: try run(AutoDiscoveryPolicy.containersCommand, stubs: [:], files: ["/snap/bin/docker": docker]))
        #expect(report.workloads.map(\.id).sorted() == ["container|web", "web|nginx"])
        #expect(!report.notChecked.contains { $0.title == "Containers not checked" })
    }

    @Test
    func unrelatedToolsChangeNoFinding() throws {
        let loud = "#!/bin/sh\necho nginx\necho required\n"
        let unrelated = Dictionary(uniqueKeysWithValues: [
            "/usr/local/sbin/helm", "/usr/sbin/nerdctl", "/sbin/lxc", "/snap/bin/kubectl"
        ].map { ($0, loud) })
        for command in [AutoDiscoveryPolicy.hostCommand, AutoDiscoveryPolicy.containersCommand] {
            let without = AutoDiscoveryPolicy.discover(from: try run(command, stubs: ["ps": "echo redis-server"]))
            let with = AutoDiscoveryPolicy.discover(
                from: try run(command, stubs: ["ps": "echo redis-server"], files: unrelated))
            #expect(with == without)
        }
        let without = SecurityUpdatePolicy.parse(try run(SecurityUpdatePolicy.command, stubs: [:]))
        #expect(SecurityUpdatePolicy.parse(try run(SecurityUpdatePolicy.command, stubs: [:], files: unrelated)) == without)
        #expect(Set(without.notChecked.keys) == Set(SecurityUpdateProbe.allCases))

        // A file of the server does count.
        let reboot = SecurityUpdatePolicy.parse(
            try run(SecurityUpdatePolicy.command, stubs: [:], files: ["/run/reboot-needed": ""]))
        #expect(reboot.rebootRequired)
        #expect(reboot.notChecked[.reboot] == nil)
    }

    // MARK: - Integrations

    @Test
    func prometheusKeepsEverySeriesOfAName() {
        let metrics = PrometheusTextParser.parse("""
        # HELP node_cpu_seconds_total Seconds the CPUs spent in each mode.
        node_cpu_seconds_total{cpu="0",mode="idle"} 1000.5
        node_cpu_seconds_total{cpu="0",mode="user"} 20 1700000000000
        node_mount{path="/srv/my } \\"data\\" disk"} 3
        node_broken{path="/srv 4
        node_load1 0.42
        """)
        #expect(metrics == [
            "node_cpu_seconds_total{cpu=\"0\",mode=\"idle\"}": 1000.5,
            "node_cpu_seconds_total{cpu=\"0\",mode=\"user\"}": 20,
            "node_mount{path=\"/srv/my } \\\"data\\\" disk\"}": 3,
            "node_load1": 0.42
        ])
    }

    @Test
    func integrationsReadNetdataAndSeparateAbsentFromFailed() throws {
        let curl = """
        case "$*" in
          *:9100*) exit 7 ;;
          *:61208*) exit 22 ;;
          *) printf '{"labels":["time","user","system","iowait"],"data":[[1700000000,12.5,3,null]]}' ;;
        esac
        """
        let report = IntegrationMetricsPolicy.parse(try run(IntegrationMetricsPolicy.command, stubs: ["curl": curl]))
        #expect(report.sources == [
            .init(name: "Netdata", metrics: ["netdata.system.cpu.user": 12.5, "netdata.system.cpu.system": 3])
        ])
        #expect(report.notChecked.map(\.title) == ["Glances not checked"])

        let noCurl = IntegrationMetricsPolicy.parse(try run(IntegrationMetricsPolicy.command, stubs: [:]))
        #expect(noCurl.sources.isEmpty)
        #expect(noCurl.notChecked.map(\.message) == ["curl is not installed on the server."])
    }

    @Test
    func aShortenedMetricListSaysSo() {
        let report = IntegrationMetricsReport(
            sources: [.init(name: "Glances", metrics: ["a": 1, "b": 2, "c": 3])], notChecked: [])
        #expect(report.metricLines(limit: 2) == ["a = 1.000", "b = 2.000", "... and 1 more from Glances"])
        #expect(report.metricLines(limit: 3).count == 3)
    }

    // MARK: - Anomalies

    @Test
    func anomalyReportNamesWhatItDidNotCompare() {
        let steady = [40.0, 41, 39, 40, 40.5, 39.5, 40, 41, 39]
        let findings = AnomalyBaselinePolicy.findings(for: [
            // No CPU reading yet: 0% would have been a critical anomaly.
            AnomalyMetric(name: "cpu", samples: steady, current: nil),
            AnomalyMetric(name: "memory", samples: [40, 41, 40], current: 40),
            AnomalyMetric(name: "disk", samples: steady, current: 40)
        ])
        #expect(findings.map(\.title) == ["CPU not checked", "Memory not checked"])
        #expect(findings.allSatisfy { $0.severity == .info })
        #expect(findings.last?.message == "not enough history (3 of 8 readings needed).")
    }

    @Test
    func aHighBaselineCanStillRise() {
        let high = [85.0, 85.2, 84.8, 85, 85.1, 84.9, 85, 85.2, 84.8]
        guard case .anomaly = AnomalyBaselinePolicy.evaluate(metric: "disk", samples: high, current: 99) else {
            Issue.record("a disk that sits at 85% and reaches 99% is an anomaly")
            return
        }
        #expect(AnomalyBaselinePolicy.evaluate(metric: "disk", samples: high, current: 88) == .normal)
        #expect(AnomalyBaselinePolicy.evaluate(metric: "disk", samples: high, current: 75) == .normal)
    }
}
