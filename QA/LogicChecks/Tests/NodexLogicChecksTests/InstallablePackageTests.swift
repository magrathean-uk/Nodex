import Foundation
import Testing

@testable import NodexLogicChecks

/// Overview asks people to install packages as root, so each one must bring a reading that the app really takes.
struct InstallablePackageTests {
    /// The command that needs each package. A new row needs its command here, not only a check that the tool exists.
    private static let commands = [
        "lm-sensors": "sensors -j",
        "nvme-cli": "nvme smart-log",
        "tmux": "tmux capture-pane",
    ]

    @Test func everySuggestedPackageIsUsedByACommand() throws {
        let guidance = CapabilityGuidancePolicy.guidance(
            facts: CapabilityToolFacts(), isChecking: false, failure: nil,
            privilegedAccessConfigured: true, tmuxEnabled: true)
        #expect(!guidance.missingPackages.isEmpty)
        let sources = try SourceHarness.text("Nodex/Services/SSH/Parsers/SSHCommands.swift")
            + SourceHarness.text("Packages/NodexCore/Sources/NodexCore")
        for package in guidance.missingPackages {
            let command = try #require(Self.commands[package], "no command is known to need \(package)")
            #expect(sources.contains(command), "nothing runs \(command)")
        }
    }
}
