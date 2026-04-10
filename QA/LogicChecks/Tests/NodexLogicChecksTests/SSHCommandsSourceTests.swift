import Foundation
import Testing

struct SSHCommandsSourceTests {
    @Test
    func invalidDockerActionDoesNotReachShell() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Services/SSH/Parsers/SSHCommands.swift"
            ],
            program: """
            import Foundation

            print(
                SSHCommand.dockerAction(
                    binary: "docker",
                    action: "restart; touch /tmp/pwned",
                    containerID: "abc123"
                ).raw
            )
            """
        )

        #expect(output.contains("Invalid Docker action"))
        #expect(!output.contains("touch /tmp/pwned"))
    }

    @Test
    func invalidDockerContainerReferenceDoesNotReachShell() throws {
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/Services/SSH/Parsers/SSHCommands.swift"
            ],
            program: """
            import Foundation

            print(
                SSHCommand.dockerLogs(
                    binary: "docker",
                    containerID: "abc123; touch /tmp/pwned",
                    lines: -50
                ).raw
            )
            """
        )

        #expect(output.contains("Invalid Docker container reference"))
        #expect(!output.contains("touch /tmp/pwned"))
    }
}
