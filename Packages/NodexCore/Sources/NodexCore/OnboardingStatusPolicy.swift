/// How the onboarding connection test is described to the user. Progress and cancellation are neutral,
/// a successful connection stays a success whatever optional limitations were found, each finding is
/// shown once, and a blocking requirement names the action that clears it.
public enum OnboardingStatusTone: Equatable, Sendable {
    case neutral
    case success
    case error
}

public struct OnboardingStatusPresentation: Equatable, Sendable {
    public var tone: OnboardingStatusTone
    public var headline: String
    /// Optional limitations and warnings, never repeating the headline.
    public var findings: [OnboardingPreflightItem]
    /// The step that clears a blocking requirement, when there is one.
    public var recovery: String?
}

public enum OnboardingStatusPolicy {
    public static let checkingHeadline = "Connecting…"
    public static let checkingToolsHeadline = "Checking server tools…"
    public static let cancelledHeadline = "Test cancelled. Your details are kept."

    public static func checking(_ headline: String = checkingHeadline) -> OnboardingStatusPresentation {
        OnboardingStatusPresentation(tone: .neutral, headline: headline, findings: [], recovery: nil)
    }

    public static func cancelled() -> OnboardingStatusPresentation {
        OnboardingStatusPresentation(tone: .neutral, headline: cancelledHeadline, findings: [], recovery: nil)
    }

    public static func failed(_ message: String) -> OnboardingStatusPresentation {
        OnboardingStatusPresentation(tone: .error, headline: message, findings: [], recovery: nil)
    }

    /// The result of a connection that authenticated and was checked. `connectedHeadline` names what was
    /// reached, for example "Connected to Debian".
    public static func checked(
        connectedHeadline: String,
        report: OnboardingPreflightReport
    ) -> OnboardingStatusPresentation {
        if let blocking = report.blockingItem {
            return OnboardingStatusPresentation(
                tone: .error,
                headline: blocking.message,
                findings: report.items.filter { $0 != blocking && $0.severity != .ready },
                recovery: recovery(for: blocking)
            )
        }
        let findings = report.items.filter { $0.severity != .ready }
        let headline = findings.isEmpty
            ? "\(connectedHeadline). Server checks look good."
            : "\(connectedHeadline). Optional limits are listed below."
        return OnboardingStatusPresentation(tone: .success, headline: headline, findings: findings, recovery: nil)
    }

    static func recovery(for item: OnboardingPreflightItem) -> String {
        item.message.hasPrefix("tmux")
            ? "Go back and turn off the tmux workspace, or install tmux on the server, then test again."
            : "Resolve this, then test the connection again."
    }
}

/// What the last onboarding step offers, and why continuing may be unavailable.
public enum OnboardingContinuationPolicy {
    public enum Credential: Equatable, Sendable {
        case password(isEmpty: Bool)
        case key(isImported: Bool)
        case later
    }

    public static func primaryTitle(credential: Credential, testPassed: Bool) -> String {
        if testPassed { return "Continue" }
        if case .later = credential { return "Save without connecting" }
        return "Test Connection"
    }

    /// The visible reason the primary action is disabled, or nil when it is available.
    public static func disabledReason(
        hasHost: Bool,
        hasUsername: Bool,
        credential: Credential
    ) -> String? {
        var missing: [String] = []
        if !hasHost { missing.append("a host") }
        if !hasUsername { missing.append("a username") }
        switch credential {
        case .password(let isEmpty): if isEmpty { missing.append("a password") }
        case .key(let isImported): if !isImported { missing.append("a private key") }
        case .later: break
        }
        guard !missing.isEmpty else { return nil }
        return "Add \(list(missing)) to continue, or choose Later to save without connecting."
    }

    /// Shown for deferred setup so it is clear what remains to do.
    public static let deferredExplanation =
        "Nothing is tested yet. Add a password or key in Settings before Nodex can connect."

    private static func list(_ items: [String]) -> String {
        switch items.count {
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }
}

/// Wording shared by the first-use and reconnect host key confirmations.
public enum HostKeyConfirmationText {
    public static let earlierLabel = "Earlier (trusted)"
    public static let presentedLabel = "Presented now"
    public static let newIdentityTitle = "New host key"
    public static let changedIdentityTitle = "Host key changed"
    public static let verification =
        "Verify the fingerprint with the server's administrator or on the server itself before trusting it."

    public static func changedMessage(
        host: String, port: Int, keyType: String, earlier: String, presented: String
    ) -> String {
        """
        The host key for \(host):\(port) no longer matches what was trusted.
        \(earlierLabel) fingerprint: \(earlier)
        \(presentedLabel) (\(keyType)): \(presented)
        \(verification) Remove the saved host key only after confirming it.
        """
    }

    public static func removalFailureTitle() -> String { "Host key not removed" }

    /// Shown when the trust store fails. Nothing was sent to the server in either case.
    public static let storeReadFailure =
        "Nodex could not read its saved host keys, so it did not sign in. Restart Nodex, then try again."

    public static func storeWriteFailure(host: String) -> String {
        "The host key for \(host) could not be saved, so Nodex did not sign in. Free some storage on this device, then try again."
    }
}

/// Where Settings keeps what other screens point to, so that a hint and the place it names cannot drift apart.
public enum SettingsPlace {
    public static let knownHostsTitle = "Known Hosts"
    public static let sshKeysTitle = "SSH Keys"

    public static let knownHosts = path(to: .knownHosts, title: knownHostsTitle)
    public static let sshKeys = path(to: .sshKeys, title: sshKeysTitle)

    private static func path(to tool: SettingsTool, title: String) -> String {
        "Settings › \(SettingsToolGroup.group(of: tool).title) › \(title)"
    }
}
