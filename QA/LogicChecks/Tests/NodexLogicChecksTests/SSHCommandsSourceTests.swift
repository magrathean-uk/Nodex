import Foundation
import Testing
@testable import NodexLogicChecks

struct SSHCommandsSourceTests {
    @Test
    func invalidDockerActionDoesNotReachShell() throws {
        let source = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")

        #expect(DockerCommandPolicy.validatedAction("restart; touch /tmp/pwned") == nil)
        #expect(source.contains("DockerCommandPolicy.validatedAction"))
        #expect(source.contains("Invalid Docker action"))
    }

    @Test
    func invalidDockerContainerReferenceDoesNotReachShell() throws {
        let source = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")

        #expect(DockerCommandPolicy.sanitizeContainerIdentifier("abc123; touch /tmp/pwned") == nil)
        #expect(source.contains("DockerCommandPolicy.sanitizeContainerIdentifier"))
        #expect(source.contains("Invalid Docker container reference"))
    }

    @Test
    func servicesTextFallbackUsesPlainOutput() throws {
        let source = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")

        // Without --plain, systemctl prefixes failed units with a bullet glyph and
        // Parsers.parseServiceLines skips them because column 0 is not the unit name.
        let textFallbackLines = source
            .components(separatedBy: .newlines)
            // list-unit-files prints no bullet, and its lines are not read as unit states.
            .filter { $0.contains("systemctl") && $0.contains("--no-legend") && !$0.contains("list-unit-files") }
        #expect(textFallbackLines.count >= 2)
        for line in textFallbackLines {
            #expect(line.contains("--plain"), "systemctl text fallback must use --plain: \(line)")
        }
    }

    @Test
    func servicesListingsAreNotWrittenToATerminal() throws {
        let source = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")

        // systemd 219 ignores SYSTEMD_COLORS and colours listings on a tty, which hides
        // failed rows from the parser; piping through cat keeps stdout off the PTY.
        let listingLines = source
            .components(separatedBy: .newlines)
            .filter { $0.contains("systemctl") && $0.contains("--no-pager") && !$0.contains(">/dev/null") }
        #expect(listingLines.count == 2)
        for line in listingLines {
            #expect(line.contains("| cat"), "systemctl listing must go through cat: \(line)")
        }
        // The JSON listing is captured, which keeps it off the PTY as well.
        #expect(source.contains(
            "_nodex_units=$(systemctl list-units --type=service --all --output=json --no-pager 2>/dev/null)"))
    }
}
