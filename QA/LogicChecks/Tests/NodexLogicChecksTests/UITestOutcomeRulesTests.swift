import Foundation
import Testing

/// The rules by which a UI test accepts what it sees, against screens that must fail. The UI tests themselves need
/// a simulator, and the live ones a server.
struct UITestOutcomeRulesTests {
    private static let ruleFiles = [
        "NodexUITests/LiveSSHTestConfiguration.swift", "NodexUITests/UITestOutcomeRules.swift",
    ]

    /// Every failure carries the same Failed chip, so only the text tells a refused password from the others.
    @Test
    func onlyARefusedPasswordOnTheRestartRowCounts() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.ruleFiles,
            program: """
            import NodexCore

            func show(_ label: String, _ rows: [[String]]) {
                print("\\(label): \\(UITestOutcomeRules.showsWrongPassword(forAction: "Restart", rows: rows))")
            }
            func row(_ action: String, _ chip: String, _ text: String) -> [String] {
                [action, "10:42", chip, "systemctl restart 'demo.service'", text]
            }
            let refused = SSHRuntimePolicyLogic.sudoWrongPasswordMessage
            show("refused password", [row("Start", "Success", "Done"), row("Restart", "Failed", refused)])
            show("not in sudoers", [row("Restart", "Failed", SSHRuntimePolicyLogic.sudoNotInSudoersMessage)])
            show("no sudo", [row("Restart", "Failed", SSHRuntimePolicyLogic.sudoUnavailableMessage)])
            show("timeout", [row("Restart", "Failed", "SSH command timed out.")])
            show("success", [row("Restart", "Success", "Done")])
            show("unknown outcome", [row("Restart", "Outcome unknown", refused)])
            show("other action", [row("Stop", "Failed", refused), row("Restart", "Failed", "SSH command timed out.")])
            show("no row", [])
            """,
            linkNodexCore: true
        )
        #expect(output.split(separator: "\n").map(String.init) == [
            "refused password: true",
            "not in sudoers: false",
            "no sudo: false",
            "timeout: false",
            "success: false",
            "unknown outcome: false",
            "other action: false",
            "no row: false",
        ])
    }

    /// Overview keeps an old percentage on screen with its age, also while other readings are live.
    @Test
    func onlyACurrentPercentageCounts() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.ruleFiles,
            program: """
            for texts in [
                ["Disk, 0%"], ["Disk", "42%"],
                ["Disk, 42%, Measured 5 minutes ago"], ["42%", "Disk", "Measured yesterday"],
                ["Disk, Unavailable"], ["Disk, Waiting"], [],
            ] {
                print(UITestOutcomeRules.isCurrentPercentage(texts))
            }
            """
        )
        #expect(output.split(separator: "\n").map(String.init) == [
            "true", "true", "false", "false", "false", "false", "false",
        ])
        // The rule knows an old reading by the words that the app puts before its age.
        let overview = try SourceHarness.text("Nodex/UI/Screens/Dashboard/OverviewDetails.swift")
        #expect(overview.contains(#""Measured \(date.formatted("#))
        let rules = try SourceHarness.text("NodexUITests/UITestOutcomeRules.swift")
        #expect(rules.contains(#"readingAgePrefix = "Measured ""#))
    }

    /// A launch that wiped the known hosts and connected without a question has lost the host key check.
    @Test
    func aResetNeedsTheHostKeyQuestion() throws {
        let output = try SourceHarness.run(
            sourceFiles: Self.ruleFiles,
            program: """
            for resetsState in [true, false] {
                let arguments = UITestLaunchConfiguration(directKeyImport: true, resetsState: resetsState).arguments
                for answered in [true, false] {
                    let problem = UITestOutcomeRules.hostTrustProblem(
                        launchArguments: arguments, promptWasAnswered: answered)
                    print("reset \\(resetsState), asked \\(answered): \\(problem == nil ? "passes" : "fails")")
                }
            }
            """
        )
        #expect(output.split(separator: "\n").map(String.init) == [
            "reset true, asked true: passes",
            "reset true, asked false: fails",
            "reset false, asked true: passes",
            "reset false, asked false: passes",
        ])
    }

    /// The rules prove nothing unless the UI tests ask them, and exact texts must stay in the tests that need them.
    @Test
    func uiTestsAskTheRules() throws {
        let tests = try SourceScan.stripComments(SourceHarness.text("NodexUITests/NodexUITests.swift"))
        for (function, needles) in [
            ("testLiveSudoRejectsWrongPassword", ["UITestOutcomeRules.showsWrongPassword(forAction: \"Restart\""]),
            ("waitForPercentage", ["UITestOutcomeRules.isCurrentPercentage(texts)"]),
            ("waitForConnectedPrimaryButton", ["UITestOutcomeRules.hostTrustProblem("]),
            ("testPollIntervalControlsAnnounceAndChangeValue", ["\"settings.pollInterval\")", "\"3 seconds\""]),
        ] {
            let start = try #require(tests.range(of: "func \(function)("), "\(function) is gone")
            let rest = tests[start.upperBound...]
            let body = rest[..<(rest.range(of: "\n    }\n")?.lowerBound ?? rest.endIndex)]
            for needle in needles { #expect(body.contains(needle), "\(function) no longer checks \(needle)") }
        }
    }
}
