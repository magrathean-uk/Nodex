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
}
