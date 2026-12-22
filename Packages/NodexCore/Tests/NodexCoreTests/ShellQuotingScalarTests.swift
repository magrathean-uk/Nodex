import Foundation
import Testing

import NodexCore

struct ShellQuotingScalarTests {
    /// Compared as bytes: String equality would treat canonically equivalent texts as equal.
    private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

    @Test(arguments: ["\u{301}", "\u{200D}", "\u{FE0F}"])
    func aQuoteJoinedToTheNextScalarIsStillEscaped(_ joiner: String) throws {
        let raw = "a'" + joiner + "b"
        let expected = bytes("'a'\"'\"'" + joiner + "b'")
        #expect(bytes(try ShellArgument.quote(raw)) == expected)
        #expect(bytes(TmuxWorkspacePolicyLogic.shellQuoted(raw)) == expected)
        #expect(bytes(SSHRuntimePolicyLogic.sudoWrapped(raw)) == bytes("sudo -n sh -c ") + expected)
    }

    @Test func unitAndContainerNamesAreASCII() {
        #expect(throws: CommandSafetyError.self) { try SystemdUnitName("\u{301}web.service") }
        #expect(throws: CommandSafetyError.self) { try DockerObjectReference("\u{301}web") }
    }

    @Test(arguments: [false, true])
    func journalCommandsTurnColoursOffOnTheCommandItself(_ useRoot: Bool) throws {
        let end = Date(timeIntervalSince1970: 1_700_000_000)
        let commands = [
            try HardenedCommandBuilder.recentJournal(minutesBack: 60, lines: 50, useRoot: useRoot),
            try HardenedCommandBuilder.recentJournalWindow(minutesBack: 60, lines: 50, useRoot: useRoot, windowEnd: nil),
            try HardenedCommandBuilder.recentJournalWindow(minutesBack: 60, lines: 50, useRoot: useRoot, windowEnd: end),
            try HardenedCommandBuilder.serviceJournal(unit: "web.service", lines: 50, useRoot: useRoot),
            try HardenedCommandBuilder.serviceJournalWindow(
                unit: "web.service", minutesBack: 60, lines: 50, useRoot: useRoot, windowEnd: nil),
            try HardenedCommandBuilder.serviceJournalWindow(
                unit: "web.service", minutesBack: 60, lines: 50, useRoot: useRoot, windowEnd: end),
        ]
        // Under sudo the setting must be inside the quoted text, because sudo resets the environment.
        let prefix = (useRoot ? "sudo -n sh -c '" : "") + "SYSTEMD_COLORS=0 journalctl "
        for command in commands {
            #expect(command.hasPrefix(prefix), "\(command)")
        }
    }
}
