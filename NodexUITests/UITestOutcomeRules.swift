import Foundation

/// What a UI test accepts as proof, apart from XCTest, so that LogicChecks can run these rules without a simulator.
enum UITestOutcomeRules {
    /// The text that sudo's refusal of a password has in the app (`SSHRuntimePolicyLogic.sudoWrongPasswordMessage`).
    static let wrongSudoPassword = "Wrong sudo password."
    /// How the app starts the age of a reading that is no longer current (`ReadingAge.measured`).
    static let readingAgePrefix = "Measured "

    /// Whether one of the Command Output rows, each given as its texts, says that sudo refused the password for
    /// `action`. A failure for another reason carries the same Failed chip and another text.
    static func showsWrongPassword(forAction action: String, rows: [[String]]) -> Bool {
        rows.contains { $0.contains(action) && $0.contains("Failed") && $0.contains(wrongSudoPassword) }
    }

    /// Whether the texts of one reading hold a percentage that was just measured. The app keeps showing the last
    /// percentage when newer readings fail to arrive, with its age next to it.
    static func isCurrentPercentage(_ texts: [String]) -> Bool {
        texts.contains { $0.range(of: "[0-9]+%", options: .regularExpression) != nil }
            && !texts.contains { $0.contains(readingAgePrefix) }
    }

    /// Why a sign-in that reached Continue proves nothing about host trust; nil when it does. A launch that wiped
    /// the known hosts must ask about the key. One that kept them may connect without a question.
    static func hostTrustProblem(launchArguments: [String], promptWasAnswered: Bool) -> String? {
        guard launchArguments.contains(UITestLaunchConfiguration.resetArgument), !promptWasAnswered else { return nil }
        return "Signed in after a reset without asking whether to trust the host key"
    }
}
