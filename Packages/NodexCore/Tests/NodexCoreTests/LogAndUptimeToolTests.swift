import Foundation
import Testing

@testable import NodexCore

/// The Log Explorer, container log search and Uptime Checks commands, run under /bin/sh with stand-in tools.
struct LogAndUptimeToolTests {
    // MARK: - Log search

    @Test func journalSearchReadsTheWholeWindowAndKeepsTheNewestMatches() throws {
        let command = try LogExplorerPolicy.command(
            for: LogExplorerRequest(minutesBack: 720, lines: 2, service: "nginx", search: "error"))
        // The stand-in prints a match, then noise, as a busy server does; with a line limit the match is lost.
        let journalctl = """
        case "$*" in *--lines*) printf 'noise\\n'; exit 0 ;; esac
        printf 'old error 1\\nold error 2\\nnoise\\nerror 3\\nnoise\\n'
        """
        let result = try run(command, stubs: ["journalctl": journalctl])
        #expect(result.output == "old error 2\nerror 3\n")
        #expect(result.status == 0)
        #expect(command.contains("-u 'nginx.service'"))
    }

    @Test func aSearchWithoutMatchesIsNoErrorButAFailedReadIs() throws {
        let command = try LogExplorerPolicy.command(
            for: LogExplorerRequest(minutesBack: 60, lines: 100, search: "error"))
        let none = try run(command, stubs: ["journalctl": "printf 'all quiet\\n'"])
        #expect(none.output.isEmpty)
        #expect(none.status == 0)
        #expect(try run(command, stubs: ["journalctl": "exit 1"]).status != 0)
    }

    @Test func containerSearchShowsWhyTheLogCouldNotBeRead() throws {
        let command = try DockerLogExplorerPolicy.command(
            runtime: .docker, container: "web", lines: 100, sinceMinutes: 60, search: "panic")
        let failed = try run(
            command, stubs: ["docker": "echo 'Error response from daemon: No such container: web' >&2; exit 1"])
        #expect(failed.status != 0)
        #expect(failed.output.contains("No such container: web"))

        let quiet = try run(command, stubs: ["docker": "printf 'started\\n'"])
        #expect(quiet.output.isEmpty)
        #expect(quiet.status == 0)
    }

    /// Docker takes `--tail` lines off the end of the whole log first and applies `--until` to those.
    @Test func anEarlierWindowOfAContainerLogIsNotEmptiedByItsLineLimit() throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000.25)
        func command(_ search: String? = nil) throws -> String {
            try DockerLogExplorerPolicy.command(
                runtime: .docker, container: "web", lines: 2, sinceMinutes: 60, search: search, windowEnd: end,
                readsWholeWindow: true)
        }
        #expect(try command().contains("--since '2023-11-14T21:13:20.250000Z' --until '2023-11-14T22:13:20.250000Z'"))
        let docker = """
        case "$*" in *--tail*) exit 0 ;; esac
        printf '1 old\\n2 old\\n3 old\\n'
        """
        let page = try run(command(), stubs: ["docker": docker])
        #expect(page.output == "2 old\n3 old\n")
        #expect(page.status == 0)
        #expect(try run(command("old"), stubs: ["docker": docker]).output == "2 old\n3 old\n")

        // The end comes from the log, so a device whose clock is behind does not move it.
        let ahead = try DockerLogExplorerPolicy.command(
            runtime: .docker, container: "web", lines: 2, sinceMinutes: 60, windowEnd: .distantFuture, readsWholeWindow: true)
        #expect(ahead.contains("--until '4001-01-01T00:00:00Z'"))

        let failed = try run(command(), stubs: ["docker": "echo 'No such container: web' >&2; exit 1"])
        #expect(failed.status != 0)
        #expect(failed.output == "No such container: web\n")
    }

    @Test func logCommandsAskForPlainTextAndColourCodesAreRemoved() throws {
        let plain = try LogExplorerPolicy.command(for: LogExplorerRequest(minutesBack: 60, lines: 100))
        #expect(plain.hasPrefix("SYSTEMD_COLORS=0 journalctl "))
        #expect(plain.hasSuffix("--lines=100"))
        #expect(LogText.withoutTerminalCodes("a \u{1B}[0;1;31mfailed\u{1B}[0m [b]") == "a failed [b]")
    }

    // MARK: - Saved searches

    @Test func aServiceNameWithoutASuffixCanBeSaved() throws {
        func saved(_ service: String) throws -> String? {
            try SavedLogSearchPolicy.makeJournal(
                name: nil, minutesBack: 60, severity: nil, service: service, search: nil).service
        }
        #expect(try saved("nginx") == "nginx.service")
        #expect(try saved("my.app") == "my.app.service")
        #expect(try saved("backup.timer") == "backup.timer")
        #expect(try saved(" ") == nil)
        #expect(throws: CommandSafetyError.self) { try saved("nginx; reboot") }
    }

    /// systemd tells units apart by case, so a search of one must not take the place of another's (issue #278).
    @Test func unitsThatDifferInCaseKeepTheirOwnSavedSearch() throws {
        func search(_ service: String, name: String? = nil, minutes: Int = 60, for text: String = "error") throws -> SavedLogSearch {
            try SavedLogSearchPolicy.makeJournal(
                name: name, minutesBack: minutes, severity: .critical, service: service, search: text)
        }
        func upsert(_ new: SavedLogSearch, into existing: [SavedLogSearch], maxCount: Int = 12) throws -> [SavedLogSearch] {
            // Saved and loaded again, as the app keeps them.
            let merged = SavedLogSearchPolicy.upsert(new, into: existing, maxCount: maxCount)
            return try JSONDecoder().decode([SavedLogSearch].self, from: JSONEncoder().encode(merged))
        }
        let other = try search("cron")
        let upper = try search("app@Blue.service")
        let lower = try search("app@blue")
        let saved = try upsert(lower, into: upsert(upper, into: [other]))
        #expect(saved.map(\.service) == ["app@blue.service", "app@Blue.service", "cron.service"])
        #expect(saved.map(\.id) == [lower.id, upper.id, other.id])

        // The same unit again, with another window and the text in capitals: one entry, with its ID, comes first.
        let updated = try upsert(search(" app@Blue ", name: "Blue", minutes: 30, for: "ERROR"), into: saved)
        #expect(updated.map(\.id) == [upper.id, lower.id, other.id])
        #expect(updated.first?.name == "Blue")
        #expect(updated.first?.minutesBack == 30)
        #expect(updated[1] == lower)

        #expect(try upsert(search("app@BLUE"), into: updated, maxCount: 3).map(\.service)
            == ["app@BLUE.service", "app@Blue.service", "app@blue.service"])
    }

    // MARK: - Uptime checks

    @Test func uptimeChecksStartWithTheSavedSSHPortAndNoOutsideHost() {
        let checks = UptimeCheckPolicy.defaultChecks(sshPort: 2222)
        #expect(checks.map(\.target) == ["127.0.0.1:2222"])
    }

    @Test(arguments: [
        ("printf 200", "up (200)"),
        ("printf 503", "down (503)"),
        ("printf 000; exit 7", "down (no response)"),
        ("printf 301; exit 60", "certificate not accepted"),
        ("printf 000; exit 77", "not checked (curl has no list of trusted certificates on the server)"),
        ("exit 126", "not checked (curl did not start on the server)"),
    ])
    func webCheckKeepsAnswerCertificateAndMissingAnswerApart(curl: String, outcome: String) throws {
        let check = try UptimeCheckPolicy.makeCheck(kind: .http, target: "https://example.com/", number: "")
        let command = UptimeCheckPolicy.command(for: [check])
        let results = UptimeCheckPolicy.parse(try run(command, stubs: ["curl": curl]).output)
        #expect(results.map(\.line) == ["HTTP https://example.com/: \(outcome)"])
        #expect(!command.contains(" -k"))
    }

    @Test func aMissingToolIsNotReportedAsDown() throws {
        let checks = [
            try UptimeCheckPolicy.makeCheck(kind: .http, target: "example.com", number: ""),
            try UptimeCheckPolicy.makeCheck(kind: .tcp, target: "192.0.2.1", number: "443"),
            try UptimeCheckPolicy.makeCheck(kind: .dns, target: "example.com", number: ""),
            try UptimeCheckPolicy.makeCheck(kind: .ping, target: "192.0.2.1", number: ""),
        ]
        let results = UptimeCheckPolicy.parse(try run(UptimeCheckPolicy.command(for: checks), stubs: [:]).output)
        #expect(results.map(\.state) == [.notChecked, .notChecked, .notChecked, .notChecked])
    }

    @Test(arguments: [
        ("exit 0", UptimeCheckState.up),
        ("exit 1", .down),
        ("echo 'ping: socket: Operation not permitted' >&2; exit 2", .notChecked),
    ])
    func pingWithoutPermissionIsNotDown(ping: String, state: UptimeCheckState) throws {
        let check = try UptimeCheckPolicy.makeCheck(kind: .ping, target: "192.0.2.1", number: "")
        let output = try run(UptimeCheckPolicy.command(for: [check]), stubs: ["ping": ping]).output
        #expect(UptimeCheckPolicy.parse(output).map(\.state) == [state])
    }

    @Test func aCheckWithoutAResultIsListedAsNotChecked() {
        let report = UptimeCheckPolicy.report([], for: UptimeCheckPolicy.defaultChecks(sshPort: 22))
        #expect(report == "TCP SSH (127.0.0.1:22): not checked (the server gave no result)")
    }

    /// A list row holds the name, the target and this summary. Only the summary tells two checks of one address
    /// apart, and the row that is deleted must be the one the user meant.
    @Test func checksOfOneAddressDifferByTheirExpectedStatus() throws {
        let checks = try ["", "204"].map {
            try UptimeCheckPolicy.makeCheck(kind: .http, target: "example.com/health", number: $0)
        }
        #expect(Set(checks.map(\.name)).count == 1)
        #expect(Set(checks.map(\.target)).count == 1)
        #expect(checks.map(\.typeSummary) == ["HTTP, expects 200", "HTTP, expects 204"])
        // Beside the title, like the type alone, and not on a line of its own.
        #expect(checks.allSatisfy { ValueRowPolicy.classify($0.typeSummary) == .text })

        let suite = "nodex-uptime-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = UUID()
        for order in [checks, checks.reversed()] {
            for deleted in order {
                UptimeCheckStore.save(order.filter { $0.id != deleted.id }, for: server, defaults: defaults)
                let kept = UptimeCheckStore.load(for: server, sshPort: 22, defaults: defaults)
                #expect(kept == order.filter { $0 != deleted })
                #expect(kept.count == 1)
            }
        }
    }

    @Test func onlyHTTPChecksNameAnExpectedStatus() throws {
        let checks = try [
            UptimeCheckPolicy.makeCheck(kind: .tcp, target: "example.com", number: "443"),
            UptimeCheckPolicy.makeCheck(kind: .dns, target: "example.com", number: ""),
            UptimeCheckPolicy.makeCheck(kind: .ping, target: "example.com", number: ""),
        ]
        #expect(checks.map(\.typeSummary) == ["TCP", "DNS", "Ping"])
    }

    @Test func uptimeInputIsValidated() throws {
        func input(_ kind: UptimeCheckKind, _ target: String, _ number: String = "") throws -> String {
            try UptimeCheckPolicy.makeCheck(kind: kind, target: target, number: number).target
        }
        #expect(try input(.http, " example.com/health ") == "https://example.com/health")
        #expect(try input(.tcp, "[2001:db8::1]", "443") == "[2001:db8::1]:443")
        #expect(throws: UptimeCheckInputError.url) { try input(.http, "ftp://example.com/") }
        #expect(throws: UptimeCheckInputError.credentialsInURL) { try input(.http, "https://me:secret@example.com/") }
        #expect(throws: UptimeCheckInputError.status) { try input(.http, "example.com", "99") }
        #expect(throws: UptimeCheckInputError.port) { try input(.tcp, "example.com", "70000") }
        for host in ["-f", "a b", "$(id)", "example.com:443", ""] {
            #expect(throws: UptimeCheckInputError.host, "\(host)") { try input(.ping, host) }
        }
    }

    @Test func uptimeChecksAreKeptPerServerAndRemovedWithIt() throws {
        let suite = "nodex-uptime-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let (first, second) = (UUID(), UUID())
        let site = try UptimeCheckPolicy.makeCheck(kind: .http, target: "example.com", number: "")

        UptimeCheckStore.save([site], for: first, defaults: defaults)
        #expect(UptimeCheckStore.load(for: first, sshPort: 22, defaults: defaults) == [site])
        #expect(UptimeCheckStore.load(for: second, sshPort: 2222, defaults: defaults).map(\.target) == ["127.0.0.1:2222"])

        // An emptied list stays empty; only a deleted server starts again.
        UptimeCheckStore.save([], for: first, defaults: defaults)
        #expect(UptimeCheckStore.load(for: first, sshPort: 22, defaults: defaults).isEmpty)
        UptimeCheckStore.remove(first, defaults: defaults)
        #expect(UptimeCheckStore.load(for: first, sshPort: 22, defaults: defaults).count == 1)
    }

    /// Runs a command with only the stand-ins and a few standard tools on PATH.
    private func run(_ command: String, stubs: [String: String]) throws -> (output: String, status: Int32) {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("nodex-logs-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: dir) }
        for (name, body) in stubs {
            let url = dir.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        for tool in ["grep", "tail"] {
            let source = try #require(
                ["/usr/bin/\(tool)", "/bin/\(tool)"].first(where: files.isExecutableFile(atPath:)))
            try files.createSymbolicLink(atPath: dir.appendingPathComponent(tool).path, withDestinationPath: source)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", command]
        process.environment = ["PATH": dir.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (String(decoding: data, as: UTF8.self), process.terminationStatus)
    }
}
