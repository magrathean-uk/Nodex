import Foundation
import Testing

@testable import NodexCore

/// The probe and every later container command must mean the same program (issue #138). The generated commands are
/// read as text and looked up in tables of invented servers; the two scripts with their own lookup also run in sh
/// with stand-ins.
@Suite(.shellRunDiagnostics)
struct ContainerRuntimeLookupTests {
    struct Server: CustomTestStringConvertible, Sendable {
        let testDescription: String
        var loginPath = ["/usr/bin", "/bin"]
        /// The programs of each folder that matters here.
        let programs: [String: Set<String>]
        /// What the probe finds, and what the app makes of it.
        let probed: String?
        var isPodman = false
    }

    static let servers = [
        Server(testDescription: "ordinary PATH", programs: ["/usr/bin": ["docker"]], probed: "/usr/bin/docker"),
        Server(testDescription: "snap only", programs: ["/snap/bin": ["docker"]], probed: "/snap/bin/docker"),
        Server(testDescription: "local only", programs: ["/usr/local/bin": ["docker"]], probed: "/usr/local/bin/docker"),
        Server(
            testDescription: "local on the PATH", loginPath: ["/usr/local/bin", "/usr/bin", "/bin"],
            programs: ["/usr/local/bin": ["docker"], "/usr/bin": ["docker"]], probed: "/usr/local/bin/docker"),
        Server(
            testDescription: "several", programs: ["/usr/local/bin": ["docker"], "/snap/bin": ["docker"], "/usr/bin": ["docker"]],
            probed: "/usr/bin/docker"),
        Server(
            testDescription: "snap and local", programs: ["/usr/local/bin": ["docker"], "/snap/bin": ["docker"]],
            probed: "/snap/bin/docker"),
        Server(
            testDescription: "podman beside a local docker",
            programs: ["/usr/bin": ["podman"], "/usr/local/bin": ["docker"]], probed: "/usr/bin/podman", isPodman: true),
        Server(testDescription: "none", programs: ["/usr/bin": ["sh"]], probed: nil),
    ]

    /// The folders a command adds to the login PATH before it names the runtime.
    private func addedFolders(_ command: String) throws -> [String] {
        let start = try #require(command.range(of: "export PATH=$PATH:"))
        #expect(command.hasPrefix(DockerCommandPolicy.runtimePath + "; "))
        return command[start.upperBound...].prefix { $0 != ";" && $0 != "\n" }.split(separator: ":").map(String.init)
    }

    private func find(_ program: String, in folders: [String], on server: Server) -> String? {
        folders.first { server.programs[$0]?.contains(program) == true }.map { "\($0)/\(program)" }
    }

    /// The probe as the capability command runs it: by name, then the fixed paths in their written order.
    private func probe(_ server: Server) -> (path: String, isPodman: Bool)? {
        let folders = server.loginPath + ["/usr/local/sbin", "/usr/sbin", "/sbin", "/snap/bin", "/usr/bin", "/bin"]
        for name in ["docker", "podman"] {
            if let path = find(name, in: folders, on: server) { return (path, name == "podman") }
        }
        let fixed = DockerCommandPolicy.runtimeProbe.matches(of: #/\[ -x (\S+)/docker \]/#).map { String($0.1) }
        return find("docker", in: fixed, on: server).map { ($0, false) }
    }

    @Test(arguments: servers)
    func everyCommandRunsTheProgramTheProbeFound(server: Server) throws {
        let found = probe(server)
        #expect(found?.path == server.probed)
        #expect(found?.isPodman ?? false == server.isPodman)

        let runtime: ContainerRuntimeBinary = server.isPodman ? .podman : .docker
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let commands = try [
            HardenedCommandBuilder.dockerList(binary: runtime),
            HardenedCommandBuilder.dockerStats(binary: runtime),
            HardenedCommandBuilder.dockerAction(binary: runtime, action: .restart, container: "web"),
            HardenedCommandBuilder.dockerEvents(binary: runtime, container: "web", sinceMinutes: 60, windowEnd: nil),
            HardenedCommandBuilder.dockerEvents(binary: runtime, container: "web", sinceMinutes: 60, windowEnd: end),
            DockerLogExplorerPolicy.command(runtime: runtime, container: "web", lines: 50, sinceMinutes: 60),
            DockerLogExplorerPolicy.command(
                runtime: runtime, container: "web", lines: 50, sinceMinutes: 60, search: "error", windowEnd: end),
        ]
        for command in commands {
            let folders = try server.loginPath + addedFolders(command)
            #expect(find(runtime.shellToken, in: folders, on: server) == server.probed, "\(command)")
        }
    }

    @Test func theActionIsStillSentOnceAndQuoted() throws {
        let command = try HardenedCommandBuilder.dockerAction(binary: .docker, action: .restart, container: "web")
        #expect(command.hasSuffix("; docker restart 'web' 2>&1"))
        #expect(command.components(separatedBy: "restart").count == 2)
    }

    /// The fixed path cannot be faked in a test, so the script runs with a folder of its own in its place.
    @Test(arguments: [(["docker"], false, "docker"), (["podman"], true, "podman"), ([], true, "local"), ([], false, "none")])
    func discoveryAndSupportFindTheSameRuntime(onPath: [String], hasLocal: Bool, expected: String) throws {
        var path = try ShellFixture("lookup-path")
        defer { path.remove() }
        for name in onPath { try path.add(name, "echo ran-\(name)") }

        let local = try ShellFixture("lookup-local", standIns: hasLocal ? ["docker": "echo ran-local"] : [:])
        defer { local.remove() }
        _ = try local.run(":")
        let localDocker = local.programs.appendingPathComponent("docker").path

        // Only the lookup is run: no other program of the machine is asked anything.
        func lookup(_ script: String, from first: String, to last: String, name: String) throws -> String {
            let start = try #require(script.range(of: first)), end = try #require(script.range(of: last))
            let part = script[start.lowerBound..<end.lowerBound]
                .replacingOccurrences(of: "/usr/local/bin/docker", with: localDocker)
            #expect(part.contains(localDocker))
            let result = try path.run("\(part)\nif [ -n \"$\(name)\" ]; then \"$\(name)\"; else echo ran-none; fi")
            #expect(result.status == 0)
            return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let discovery = try lookup(
            AutoDiscoveryPolicy.containersCommand, from: "_nx_st=absent; _nx_rt=", to: "if [ -n \"$_nx_rt\" ]", name: "_nx_rt")
        let support = try lookup(
            SupportBundleCommandBuilder.archiveCommand(includeDocker: true), from: "rt=\n", to: "if [ -n \"$rt\" ]", name: "rt")
        #expect(discovery == "ran-\(expected)")
        #expect(support == "ran-\(expected)")
    }

    @Test func theSupportBundleLooksInTheFoldersOfTheProbe() {
        let command = SupportBundleCommandBuilder.archiveCommand(includeDocker: true)
        #expect(command.contains("export PATH=$PATH:/usr/local/sbin:/usr/sbin:/sbin:/snap/bin:/usr/bin:/bin\n"))
    }

    /// A shell that ends on the change of a readonly PATH must still run a runtime that is on it.
    @Test func aReadonlyPathStopsNeitherACommandNorTheSupportBundle() throws {
        let tar = try #require(MonitorToolsPolicyTests.program("tar"))
        let gzip = try #require(MonitorToolsPolicyTests.program("gzip"))
        let stubs = [
            "docker": "echo \"ran $1\"",
            "systemctl": "exit 0",
            "gzip": "exec '\(gzip)' \"$@\"",
            "tar": """
                [ "$(cat "$4/docker-ps.txt")" = "ran ps" ] || exit 1
                [ "$(cat "$4/docker-stats.txt")" = "ran stats" ] || exit 1
                exec '\(tar)' "$@"
                """,
        ]
        func run(_ command: String) throws -> String {
            try MonitorToolsPolicyTests().run("readonly PATH\n\(command)", stubs: stubs)
        }
        #expect(try run(HardenedCommandBuilder.dockerList(binary: .docker)) == "ran ps\n")
        let log = try DockerLogExplorerPolicy.command(runtime: .docker, container: "web", lines: 5, sinceMinutes: 5)
        #expect(try run(log) == "ran logs\n")
        let search = try DockerLogExplorerPolicy.command(
            runtime: .docker, container: "web", lines: 5, sinceMinutes: 5, search: "ran")
        #expect(try run(search) == "ran logs\n")
        let bundle = try run(SupportBundleCommandBuilder.archiveCommand(includeDocker: true))
        #expect(Data(base64Encoded: bundle, options: .ignoreUnknownCharacters)?.isEmpty == false)
    }
}
