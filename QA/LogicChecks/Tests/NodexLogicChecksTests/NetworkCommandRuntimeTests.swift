import Foundation
import Testing
@testable import NodexLogicChecks

/// The network commands of SSHCommands.swift, run by a real shell against stand-ins for the tools of small
/// and older systems.
struct NetworkCommandRuntimeTests {
    static let script: Result<String, any Error> = Result {
        let remoteChannel = try ConnectionLifecycleRuntimeTests.declaration(
            "extension RemoteCommandChannel {", in: "Nodex/Services/SSH/Client/SSHAbstractions.swift")
        return try SourceHarness.run(
            sourceFiles: ["Nodex/Services/SSH/Parsers/SSHCommands.swift"],
            program: """
                import NodexCore
                actor SSHClient {
                    enum CommandChannel { case fast, ops, logs }
                }
                \(remoteChannel)
                print(SSHCommand.slowPoll.raw)
                """,
            linkNodexCore: true)
    }

    private func lookUpPublicIP(wget stub: String) throws -> String {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-public-ip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // PATH holds the stand-in and three text tools only, so neither curl nor dig can answer instead.
        for tool in ["tr", "head", "grep"] {
            let path = try #require(["/usr/bin", "/bin"].map { "\($0)/\(tool)" }.first {
                FileManager.default.isExecutableFile(atPath: $0)
            })
            try FileManager.default.createSymbolicLink(
                atPath: dir.appendingPathComponent(tool).path, withDestinationPath: path)
        }
        let wget = dir.appendingPathComponent("wget")
        try "#!/bin/sh\n\(stub)\n".write(to: wget, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wget.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", try Self.script.get()]
        process.environment = ["PATH": dir.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The wget of BusyBox stops with its usage text at `-4` and at every long option it does not know.
    @Test func publicAddressLookupWorksWithTheWgetOfBusyBox() throws {
        let answer = try lookUpPublicIP(
            wget: "case \" $* \" in *' -4 '*|*' --'*) echo 'BusyBox usage' >&2; exit 1 ;; esac; echo 203.0.113.9")
        #expect(answer == "[PUBLIC_IP]\n203.0.113.9")
    }

    /// GNU wget is still asked for an IPv4 connection.
    @Test func publicAddressLookupAsksGNUWgetForIPv4() throws {
        let answer = try lookUpPublicIP(
            wget: "case \" $* \" in *--version*) echo 'GNU Wget' ;; *' -4 '*) echo 203.0.113.9 ;; *) echo 2001:db8::1 ;; esac")
        #expect(answer == "[PUBLIC_IP]\n203.0.113.9")
    }

    /// BusyBox and older iproute2 versions stop at `-color=never`. Without a terminal `ip` prints no colours.
    @Test func addressReadsPassNoOptionThatOlderToolsRefuse() throws {
        for path in ["Nodex/Services/SSH/Parsers/SSHCommands.swift", "Nodex/Models/Stores/Stores.swift"] {
            let source = try SourceHarness.text(path)
            #expect(!source.contains("-color"))
            let reads = source.components(separatedBy: .newlines).filter {
                $0.contains("ip -o addr show") || $0.contains("ip route show default")
            }
            #expect(!reads.isEmpty)
            for line in reads { #expect(line.contains("| cat;"), "\(line)") }
        }
    }

    /// Settings names every service that the lookup can reach, and a new server does not use it.
    @Test func settingsNameEveryLookupService() throws {
        let script = try Self.script.get()
        let hosts = ["api.ipify.org", "ipv4.icanhazip.com", "ifconfig.me", "checkip.amazonaws.com", "resolver1.opendns.com"]
        for host in hosts {
            #expect(script.contains(host) && PublicIPPolicy.lookupExplanation.contains(host), "\(host)")
        }
        #expect(script.components(separatedBy: "https://").count - 1 == hosts.count - 1)
        let settings = try SourceHarness.text("Nodex/UI/Screens/Settings/SettingsMonitoringSection.swift")
        #expect(settings.contains("PublicIPPolicy.lookupExplanation"))
        let models = try SourceHarness.text("Nodex/Models/Models.swift")
        #expect(models.contains("publicIPEnabled: Bool = false,"))
    }
}
