import Foundation
import Testing

@testable import NodexCore

/// Which actions a container offers, what a failure means, and when the capability probe asks for sudo.
struct ContainerRuntimeAccessTests {
    @Test func actionsFollowTheState() {
        #expect(DockerCommandPolicy.actions(forState: "running") == [.stop, .restart])
        #expect(DockerCommandPolicy.actions(forState: "restarting") == [.stop, .restart])
        #expect(DockerCommandPolicy.actions(forState: "paused") == [.unpause, .stop])
        for state in ["exited", "created", "dead"] {
            #expect(DockerCommandPolicy.actions(forState: state) == [.start, .remove])
        }
        #expect(DockerCommandPolicy.actions(forState: "removing").isEmpty)
    }

    @Test func removeIsNeverForced() throws {
        let command = try HardenedCommandBuilder.dockerAction(binary: .docker, action: .remove, container: "web")
        #expect(command.contains("docker rm 'web'"))
        #expect(!command.contains(" -f"))
    }

    @Test func theListKeepsTheErrorText() {
        #expect(!HardenedCommandBuilder.dockerList(binary: .docker).contains("/dev/null"))
        #expect(!HardenedCommandBuilder.dockerStats(binary: .podman).contains("/dev/null"))
    }

    static let failures: [(String, ContainerRuntimeFailure)] = [
        ("Exit 1: sudo: a password is required", .sudoRefused),
        ("SSH command failed: Wrong sudo password.", .sudoRefused),
        ("Exit 127: sh: 1: sudo: not found", .sudoRefused),
        ("permission denied while trying to connect to the docker API at unix:///var/run/docker.sock", .permissionDenied),
        ("Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?", .unreachable),
        ("failed to connect to the docker API at unix:///var/run/docker.sock", .unreachable),
        ("SSH command timed out.", .other),
    ]

    @Test(arguments: ContainerRuntimeAccessTests.failures)
    func failuresAreToldApart(message: String, expected: ContainerRuntimeFailure) {
        #expect(ContainerRuntimeFailure(message: message) == expected)
    }

    @Test func aRefusedSocketNeedsSudo() throws {
        let caps = try probe(
            docker: "[ \"$1\" = info ] && { echo 'permission denied while trying to connect' >&2; exit 1; }; exit 0",
            sudo: "exit 1")
        #expect(caps.hasDocker && caps.dockerNeedsSudo)
    }

    @Test func aStoppedDaemonDoesNotNeedSudo() throws {
        let caps = try probe(
            docker: "[ \"$1\" = info ] && { echo 'Cannot connect to the Docker daemon' >&2; exit 1; }; exit 0",
            sudo: "shift; \"$@\"")
        #expect(caps.hasDocker && !caps.dockerNeedsSudo)
    }

    @Test func aRuntimeThatAnswersOnlyThroughSudoNeedsIt() throws {
        let caps = try probe(
            docker: "[ \"$1\" = info ] && { echo 'no such file or directory' >&2; exit 1; }; exit 0", sudo: "exit 0")
        #expect(caps.dockerNeedsSudo)
    }

    @Test func aRuntimeThatAnswersNeedsNoSudo() throws {
        #expect(try !probe(docker: "exit 0", sudo: "exit 0").dockerNeedsSudo)
    }

    /// Runs the probe in sh with stand-ins for docker and sudo that come first in the search path.
    private func probe(docker: String, sudo: String) throws -> ParsedCapabilities {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-runtime-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, body) in [("docker", docker), ("sudo", sudo)] {
            let file = folder.appendingPathComponent(name)
            try "#!/bin/sh\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", DockerCommandPolicy.runtimeProbe]
        process.environment = ["PATH": "\(folder.path):/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return CapabilityProbeParser.parse(String(decoding: data, as: UTF8.self))
    }
}
