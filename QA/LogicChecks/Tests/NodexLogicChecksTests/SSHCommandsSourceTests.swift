import Foundation
import Testing
@testable import NodexLogicChecks

struct SSHCommandsSourceTests {
    @Test
    func invalidDockerActionDoesNotReachShell() throws {
        let source = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Parsers/SSHCommands.swift"),
            encoding: .utf8
        )

        #expect(DockerCommandPolicy.validatedAction("restart; touch /tmp/pwned") == nil)
        #expect(source.contains("DockerCommandPolicy.validatedAction"))
        #expect(source.contains("Invalid Docker action"))
    }

    @Test
    func invalidDockerContainerReferenceDoesNotReachShell() throws {
        let source = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Parsers/SSHCommands.swift"),
            encoding: .utf8
        )

        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("abc123; touch /tmp/pwned") == nil)
        #expect(source.contains("DockerCommandPolicy.sanitizeContainerIdentifier"))
        #expect(source.contains("Invalid Docker container reference"))
    }

    @Test
    func servicesTextFallbackUsesPlainOutput() throws {
        let source = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Parsers/SSHCommands.swift"),
            encoding: .utf8
        )

        // Without --plain, systemctl prefixes failed units with a bullet glyph and
        // Parsers.parseServiceLines skips them because column 0 is not the unit name.
        let textFallbackLines = source
            .components(separatedBy: .newlines)
            .filter { $0.contains("systemctl") && $0.contains("--no-legend") }
        #expect(textFallbackLines.count >= 2)
        for line in textFallbackLines {
            #expect(line.contains("--plain"), "systemctl text fallback must use --plain: \(line)")
        }
    }
}
