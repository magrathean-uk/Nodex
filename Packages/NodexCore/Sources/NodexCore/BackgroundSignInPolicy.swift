import Foundation

/// How the sign-in of a check that runs without the user went: in the background, or for the Fleet Board. Such a
/// check never asks anything and never offers a rejected credential again.
public enum BackgroundSignInOutcome: String, Codable, Equatable, Sendable {
    /// No credential went out (locked phone, no connection): nothing is known.
    case notKnown
    case accepted
    case credentialRejected
    /// The credential went out and no answer came in time, or the connection ended without one twice in a row.
    /// Offering it again could mean another approval prompt or another counted failure.
    case signInNotAnswered
    /// The connection ended after the credential went out, before an answer. A lost connection looks the same as
    /// a server that hangs up, so one such end proves nothing yet.
    case signInCutOff
    case hostKeyChanged
    /// No host key is stored for the server, so the user has to connect once and look at it.
    case hostKeyNotTrusted

    /// What is known of a sign-in that ended, or whose time ran out, given how far its credential got.
    public static func ofCredential(
        offered: Bool, accepted: Bool, refused: Bool, ranOutOfTime: Bool
    ) -> BackgroundSignInOutcome {
        if accepted { return .accepted }
        if refused { return .credentialRejected }
        guard offered else { return .notKnown }
        return ranOutOfTime ? .signInNotAnswered : .signInCutOff
    }

    var isAboutHostKey: Bool { self == .hostKeyChanged || self == .hostKeyNotTrusted }

    /// The fixed rules of `BackgroundSignInRule` that this outcome says nothing about: they keep their state.
    public var unjudgedRuleIDs: Set<UUID> {
        switch self {
        case .accepted, .credentialRejected, .signInNotAnswered: return []
        case .hostKeyChanged: return [BackgroundSignInRule.credentialRuleID]
        case .notKnown, .signInCutOff, .hostKeyNotTrusted:
            return [BackgroundSignInRule.credentialRuleID, BackgroundSignInRule.hostKeyRuleID]
        }
    }
}

/// A sign-in that the server or the host-key check refused, kept between runs and launches.
public struct BackgroundSignInProblem: Codable, Equatable, Sendable {
    public var outcome: BackgroundSignInOutcome
    /// Identifies the address and credential that were refused, never what they are. While it still matches,
    /// no such check signs in; nil means that the next one tries again.
    public var pausedFor: String?
    /// The same for a sign-in that was cut off: the next one in a row for this address and credential pauses.
    public var cutOffFor: String?

    public init(outcome: BackgroundSignInOutcome, pausedFor: String? = nil, cutOffFor: String? = nil) {
        self.outcome = outcome
        self.pausedFor = pausedFor
        self.cutOffFor = cutOffFor
    }

    /// What to keep after a sign-in that a check tried, or nil when nothing stands in the way of the next one.
    /// `marker` identifies the address and credential it used.
    public static func after(
        _ outcome: BackgroundSignInOutcome, marker: String, host: String, previous: BackgroundSignInProblem?
    ) -> BackgroundSignInProblem? {
        switch outcome {
        case .notKnown: return previous
        case .accepted: return nil
        case .credentialRejected, .signInNotAnswered:
            return BackgroundSignInProblem(outcome: outcome, pausedFor: marker)
        case .signInCutOff:
            return previous?.cutOffFor == marker
                ? BackgroundSignInProblem(outcome: .signInNotAnswered, pausedFor: marker)
                : BackgroundSignInProblem(outcome: .signInCutOff, cutOffFor: marker)
        case .hostKeyChanged:
            let pauses = BackgroundSignInRule.pausesAfterHostKeyChange(host: host)
            return BackgroundSignInProblem(outcome: outcome, pausedFor: pauses ? marker : nil)
        case .hostKeyNotTrusted:
            return BackgroundSignInProblem(outcome: outcome)
        }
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
        case .notKnown, .accepted, .signInCutOff, .hostKeyNotTrusted:
            return nil
        case .credentialRejected:
            return HealthFinding(
                ruleID: credentialRuleID,
                title: "Sign-in rejected",
                message: "\(serverDisplayName) did not accept the saved sign-in. "
                    + "Rules that need a sign-in are paused until you connect in Nodex.",
                severity: .warning)
        case .signInNotAnswered:
            return HealthFinding(
                ruleID: credentialRuleID,
                title: "Sign-in not answered",
                message: "\(serverDisplayName) did not answer the saved sign-in. "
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
        case .signInNotAnswered?:
            sentences.append("The server did not answer the saved sign-in: connect to resume the rules that need it.")
        case .signInCutOff?:
            sentences.append("The connection ended during the last sign-in: the next check tries again.")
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
