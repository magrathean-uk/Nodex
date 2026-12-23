import Foundation

/// How the sign-in of a background check went. The check runs without the user, so it never asks anything
/// and never offers a rejected credential again.
public enum BackgroundSignInOutcome: String, Codable, Equatable, Sendable {
    /// No sign-in was tried, or it ended without an answer (locked phone, timeout): nothing is known.
    case notKnown
    case accepted
    case credentialRejected
    case hostKeyChanged
    /// No host key is stored for the server, so the user has to connect once and look at it.
    case hostKeyNotTrusted

    /// The fixed rules of `BackgroundSignInRule` that this outcome says nothing about: they keep their state.
    public var unjudgedRuleIDs: Set<UUID> {
        switch self {
        case .accepted, .credentialRejected: return []
        case .hostKeyChanged: return [BackgroundSignInRule.credentialRuleID]
        case .notKnown, .hostKeyNotTrusted:
            return [BackgroundSignInRule.credentialRuleID, BackgroundSignInRule.hostKeyRuleID]
        }
    }
}

/// A sign-in that the server or the host-key check refused, kept between runs and launches.
public struct BackgroundSignInProblem: Codable, Equatable, Sendable {
    public var outcome: BackgroundSignInOutcome
    /// Identifies the address and credential that were refused, never what they are. While it still matches,
    /// no background check signs in; nil means that the next one tries again.
    public var pausedFor: String?

    public init(outcome: BackgroundSignInOutcome, pausedFor: String? = nil) {
        self.outcome = outcome
        self.pausedFor = pausedFor
    }

    /// The outcome to report without contacting the server, or nil when a sign-in may be tried.
    public func standingOutcome(for marker: String) -> BackgroundSignInOutcome? {
        pausedFor == marker ? outcome : nil
    }
}

/// The implicit rules for a refused sign-in. Their fixed identities let the ordinary delivery policy alert
/// once, honour a snooze and notice the recovery.
public enum BackgroundSignInRule {
    public static let credentialRuleID = UUID(
        uuid: (0xB6, 0xAC, 0x4E, 0x55, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02)
    )
    public static let hostKeyRuleID = UUID(
        uuid: (0xB6, 0xAC, 0x4E, 0x55, 0x00, 0x00, 0x40, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03)
    )

    public static func finding(
        for outcome: BackgroundSignInOutcome, serverDisplayName: String, host: String
    ) -> HealthFinding? {
        switch outcome {
        case .notKnown, .accepted, .hostKeyNotTrusted:
            return nil
        case .credentialRejected:
            return HealthFinding(
                ruleID: credentialRuleID,
                title: "Sign-in rejected",
                message: "\(serverDisplayName) did not accept the saved sign-in. "
                    + "Rules that need a sign-in are paused until you connect in Nodex.",
                severity: .warning)
        case .hostKeyChanged:
            let advice = pausesAfterHostKeyChange(host: host)
                ? "Rules that need a sign-in are paused until you check the key and connect in Nodex."
                : "On another network this address can belong to a different device. Check the key before you connect."
            return HealthFinding(
                ruleID: hostKeyRuleID,
                title: "Host key changed",
                message: "\(serverDisplayName) does not show the host key you trusted. The sign-in was not sent. \(advice)",
                severity: .warning)
        }
    }

    /// A private address can lead to another device on another network, so its next check looks again.
    /// Elsewhere a changed key stays a reason to stop until the user has seen it.
    public static func pausesAfterHostKeyChange(host: String) -> Bool {
        BackgroundProbePlanner.isPublicHost(host)
    }
}

/// The Health Rules line about past checks. "Last checked" alone would suggest that every rule was read.
public enum BackgroundCheckNote {
    public static func text(
        lastChecked: Date, rulesChecked: Date?, hasEnabledRules: Bool, signIn: BackgroundSignInOutcome?,
        relative: (Date) -> String
    ) -> String {
        var sentences = ["Last checked \(relative(lastChecked))."]
        if !hasEnabledRules {
            sentences.append("No rule is on, so only the connection is checked.")
            return sentences.joined(separator: " ")
        }
        if rulesChecked != lastChecked {
            sentences.append(
                rulesChecked.map { "All rules last checked \(relative($0))." } ?? "Some rules have not been checked yet.")
        }
        switch signIn {
        case .credentialRejected?:
            sentences.append("The server rejected the saved sign-in: connect to resume the rules that need it.")
        case .hostKeyChanged?:
            sentences.append("The server's host key changed: connect to check it.")
        case .hostKeyNotTrusted?:
            sentences.append("The server's host key is not trusted yet: connect once to check it.")
        case .accepted?, .notKnown?, nil:
            break
        }
        return sentences.joined(separator: " ")
    }
}
