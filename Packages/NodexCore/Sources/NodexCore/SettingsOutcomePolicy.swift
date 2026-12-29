import Foundation

// MARK: - Server edit outcome (#55)

/// Why a save kept the earlier password, key or sudo password while the rest of the server was saved.
public enum ServerCredentialProblem: Equatable, Sendable, CaseIterable {
    case passwordMissing
    case keyMissing
    case keyDoesNotOpen
    case keyFileUnreadable
    case credentialWriteFailed
    case sudoWriteFailed

    public var message: String {
        switch self {
        case .passwordMissing:
            return "The sign-in method was not changed, because the password is empty."
        case .keyMissing:
            return "The sign-in method was not changed, because no key is selected."
        case .keyDoesNotOpen:
            return "The key and its passphrase were not saved, because the passphrase does not open the key. The earlier sign-in details were not changed."
        case .keyFileUnreadable:
            return "The passphrase was not saved, because the key file could not be read."
        case .credentialWriteFailed:
            return "The new sign-in details could not be written to the Keychain. The earlier ones were not changed."
        case .sudoWriteFailed:
            return "The new sudo password could not be written to the Keychain."
        }
    }

    /// The server is still saved with its earlier sign-in details, which may belong to another address.
    public var keepsEarlierSignIn: Bool { self != .sudoWriteFailed }
}

/// What the server detail screen last did with the draft. A failed save keeps the draft and offers Retry;
/// success is claimed only after the row and every credential in the draft were saved.
public enum ServerEditSaveStatus: Equatable, Sendable {
    case idle
    case saved
    /// The row was saved, but these parts of the draft were not.
    case incomplete([ServerCredentialProblem])
    case failed

    public var showsRetry: Bool { self == .failed }

    /// Part of the draft is still unsaved.
    public var isProblem: Bool {
        switch self {
        case .idle, .saved: return false
        case .incomplete, .failed: return true
        }
    }

    public func message(serverName: String) -> String? {
        switch self {
        case .idle: return nil
        case .saved: return "Changes to \(serverName) are saved."
        case .incomplete(let problems):
            return (["Not every change to \(serverName) was saved."] + problems.map(\.message)).joined(separator: " ")
        case .failed: return "Changes to \(serverName) could not be saved. Your edits are kept here. Retry to save them."
        }
    }

    /// Shown in Settings when the screen was closed with unsaved changes (the draft is gone with the screen).
    public static func leftUnsavedNotice(serverName: String) -> String {
        "Some changes to \(serverName) were not saved. Open the server to enter them again."
    }
}

/// Labels that separate app-wide preferences from the selected server's settings.
public enum SettingsScopeLabel {
    public static let globalTitle = "All servers"
    public static let globalFooter = "Applies to every server."

    public static func serverTitle(_ name: String) -> String { "Settings for \(name)" }
    public static func serverFooter(_ name: String) -> String { "These changes affect only \(name)." }
}

// MARK: - SSH config import (#55)

/// A parsed preview tied to the exact text it came from. Editing the text makes the preview stale.
public struct SSHConfigImportSession: Equatable, Sendable {
    public private(set) var parsedInput: String?
    private var contents = SSHConfigContents()

    public init() {}

    public var candidates: [SSHConfigHostCandidate] { contents.hosts }
    /// The parts of the parsed text that were not applied to its hosts; nil when there are none.
    public var notice: String? { contents.notice }

    public mutating func parse(_ raw: String) {
        parsedInput = raw
        contents = SSHConfigImportPolicy.read(raw)
    }

    public func isCurrent(for raw: String) -> Bool { parsedInput == raw }

    /// The candidates to show or import for `raw`; empty once the text has changed since parsing.
    public func currentCandidates(for raw: String) -> [SSHConfigHostCandidate] {
        isCurrent(for: raw) ? candidates : []
    }

    public func isStale(for raw: String) -> Bool { parsedInput != nil && !isCurrent(for: raw) }
}

public struct SSHConfigImportSummary: Equatable, Sendable {
    public var added: Int
    public var skipped: Int
    /// One entry for each host that was not added, with its reason.
    public var rejected: [SSHConfigHostIssue]
    /// Added hosts whose key file or local forwards were left out.
    public var withoutKeyFile: Int
    public var withoutForwards: Int
    public var demoBlocked: Bool
    /// Hosts that could be added, but whose server row could not be saved.
    public var notSaved: Int

    public init(
        added: Int = 0, skipped: Int = 0, rejected: [SSHConfigHostIssue] = [],
        withoutKeyFile: Int = 0, withoutForwards: Int = 0, demoBlocked: Bool = false, notSaved: Int = 0
    ) {
        self.added = added
        self.skipped = skipped
        self.rejected = rejected
        self.withoutKeyFile = withoutKeyFile
        self.withoutForwards = withoutForwards
        self.demoBlocked = demoBlocked
        self.notSaved = notSaved
    }

    public var message: String {
        if demoBlocked { return "Importing servers is disabled in demo mode. Nothing was added." }
        func hosts(_ n: Int) -> String { "\(n) host\(n == 1 ? "" : "s")" }
        var counts = "Added \(hosts(added)), skipped \(skipped) already saved, rejected \(rejected.count)"
        let reasons = SSHConfigHostIssue.allCases.compactMap { issue -> String? in
            let count = rejected.filter { $0 == issue }.count
            guard count > 0 else { return nil }
            switch issue {
            case .unreadableSetting: return "\(count) with a host name, user or port that could not be read"
            case .needsProxy: return "\(count) behind a jump host or proxy, which Nodex does not support"
            case .missingUser: return "\(count) without a user name"
            }
        }
        if !reasons.isEmpty { counts += " (\(reasons.joined(separator: "; ")))" }
        var sentences = [counts + "."]
        if notSaved > 0 { sentences.append("\(hosts(notSaved)) could not be saved. Parse and import again to retry.") }
        if added > 0 { sentences.append("Add a password or key to each new server before you connect.") }
        if withoutKeyFile > 0 { sentences.append("Key files were not imported for \(hosts(withoutKeyFile)).") }
        if withoutForwards > 0 { sentences.append("Local forwards were not imported for \(hosts(withoutForwards)).") }
        return sentences.joined(separator: " ")
    }
}

public struct SSHConfigImportPlan: Equatable, Sendable {
    public struct Addition: Equatable, Sendable {
        public var candidate: SSHConfigHostCandidate
        public var username: String
    }
    public var additions: [Addition] = []
    /// What the import reports when every addition is saved.
    public var summary: SSHConfigImportSummary

    /// What the import reports when only `saved`, a part of `additions`, reached the store.
    public func outcome(saved: [Addition]) -> SSHConfigImportSummary {
        var outcome = summary
        outcome.added = saved.count
        outcome.notSaved = additions.count - saved.count
        outcome.withoutKeyFile = saved.filter { $0.candidate.identityFile != nil }.count
        outcome.withoutForwards = saved.filter { !$0.candidate.localForwards.isEmpty }.count
        return outcome
    }
}

extension SSHConfigImportPolicy {
    /// Decides each candidate: added, skipped (the same host, port and user is already saved, or earlier
    /// in this batch) or rejected (it has an issue). A missing user name is never taken from another server.
    /// In demo mode nothing is added.
    public static func plan(
        candidates: [SSHConfigHostCandidate],
        saved: [(hostname: String, port: Int, username: String)],
        isDemoMode: Bool
    ) -> SSHConfigImportPlan {
        if isDemoMode {
            return SSHConfigImportPlan(summary: SSHConfigImportSummary(demoBlocked: true))
        }
        var known = saved.map { "\($0.hostname)|\($0.port)|\($0.username)" }
        var plan = SSHConfigImportPlan(summary: SSHConfigImportSummary())
        for candidate in candidates {
            if let issue = candidate.issue {
                plan.summary.rejected.append(issue)
                continue
            }
            let username = candidate.username ?? ""
            let key = "\(candidate.hostname)|\(candidate.port)|\(username)"
            if known.contains(key) {
                plan.summary.skipped += 1
                continue
            }
            known.append(key)
            plan.additions.append(.init(candidate: candidate, username: username))
        }
        plan.summary = plan.outcome(saved: plan.additions)
        return plan
    }
}

// MARK: - App Lock copy (#55)

public enum AppLockCopy {
    public static let subtitle = "Ask for device authentication when you return to Nodex."
    public static let toggleTitle = "Require device authentication"

    public static func detail(graceSeconds: Int = 30) -> String {
        "Uses Face ID, Touch ID, or the device passcode when you return after \(graceSeconds) seconds or more away. While it is on, the Shortcuts app does not list your servers, services or containers. Shortcuts you saved before still work. It does not encrypt stored data."
    }
}

// MARK: - Settings tool groups (#56)

public enum SettingsTool: String, CaseIterable, Hashable, Sendable {
    case metricsHistory, knownHosts, sshKeys, tmuxWorkspace, diagnostics, sshConfigImport
    case healthRules, backgroundChecks, appLock, supportBundle, snippets
    case logs, processes, storage, security, discovery, anomalies, uptime, integrations, shortcuts
}

public enum SettingsToolGroup: String, CaseIterable, Hashable, Sendable {
    case monitoring, inspection, workspace, connections, support

    public var title: String {
        switch self {
        case .monitoring: return "Monitoring"
        case .inspection: return "Inspection"
        case .workspace: return "Workspace"
        case .connections: return "Connection Management"
        case .support: return "Support and Automation"
        }
    }

    public var tools: [SettingsTool] {
        switch self {
        case .monitoring: return [.metricsHistory, .healthRules, .backgroundChecks, .anomalies, .uptime, .integrations]
        case .inspection: return [.logs, .processes, .storage, .security, .discovery]
        case .workspace: return [.tmuxWorkspace, .snippets]
        case .connections: return [.knownHosts, .sshKeys, .sshConfigImport, .appLock]
        case .support: return [.diagnostics, .supportBundle, .shortcuts]
        }
    }

    public static func group(of tool: SettingsTool) -> SettingsToolGroup {
        allCases.first { $0.tools.contains(tool) } ?? .support
    }
}

// MARK: - Long tool output (#56)

/// A short view of a long result: counts and the first lines. The full text lives on one dedicated screen.
public struct ToolOutputSummary: Equatable, Sendable {
    public let lineCount: Int
    public let preview: String
    public let isTruncated: Bool

    public init(output: String, previewLines: Int = 8) {
        let lines = output.split(separator: "\n", omittingEmptySubsequences: false)
        let trimmed = lines.last?.isEmpty == true ? lines.dropLast() : lines[...]
        lineCount = trimmed.count
        let limit = max(1, previewLines)
        isTruncated = trimmed.count > limit
        preview = trimmed.prefix(limit).joined(separator: "\n")
    }

    public var statusLine: String { "\(lineCount) line\(lineCount == 1 ? "" : "s")" }
}

/// Whether a shown result is the latest attempt or an earlier one.
public enum ToolResultFreshness: Equatable, Sendable {
    case latest(Date)
    case earlier(Date)

    public static func resolve(completedAt: Date, latestAttemptFailed: Bool) -> ToolResultFreshness {
        latestAttemptFailed ? .earlier(completedAt) : .latest(completedAt)
    }

    public func label(formatTime: (Date) -> String) -> String {
        switch self {
        case .latest(let date): return "Result from \(formatTime(date))"
        case .earlier(let date): return "Earlier result from \(formatTime(date)). The latest attempt did not complete."
        }
    }
}

/// The status line of a tool, stored with its outcome, so its colour never depends on the words in it.
public enum ToolStatusMessage: Equatable, Sendable {
    case success(String)
    case failure(String)

    public var text: String {
        switch self {
        case .success(let text), .failure(let text): return text
        }
    }

    public var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

/// The snippet sends that have not returned yet. A row can be tapped again while an earlier send waits, so each send
/// has its own identity: one that returns ends only its own progress, also when both came from the same row.
public struct SnippetRuns: Equatable, Sendable {
    public struct Run: Equatable, Sendable {
        let id = UUID()
        let rowID: UUID
        let label: String
    }

    private var active: [Run] = []
    private var failures: [String] = []

    public init() {}

    public func isBusy(rowID: UUID) -> Bool { active.contains { $0.rowID == rowID } }

    /// Call when the send starts, with the server it is meant for: the active one can change before it returns.
    public mutating func begin(_ snippet: QuickCommandSnippet, serverName: String) -> Run {
        if active.isEmpty { failures = [] }
        let run = Run(rowID: snippet.id, label: "\(snippet.title) on \(ActionConfirmationPolicy.serverName(serverName))")
        active.append(run)
        return run
    }

    /// Ends this send only and returns the status to show. It names the snippet and its server, and keeps the failures
    /// of the sends that overlapped with this one, because a later success would hide them.
    public mutating func end(_ run: Run, with result: ToolStatusMessage) -> ToolStatusMessage {
        active.removeAll { $0.id == run.id }
        let line = "\(run.label): \(result.text)"
        if result.isFailure { failures.append(line) }
        guard !failures.isEmpty else { return .success(line) }
        return .failure((result.isFailure ? failures : failures + [line]).joined(separator: "\n"))
    }
}
