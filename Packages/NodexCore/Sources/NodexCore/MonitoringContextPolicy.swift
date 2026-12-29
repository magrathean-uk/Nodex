import Foundation

/// The connection as a monitoring screen sees it, apart from how old its readings are (#38).
public enum MonitoringConnectionKind: Equatable, Sendable {
    case connected
    case connecting
    case reconnecting
    case offline
    case failed(message: String)
}

public struct MonitoringStatusText: Equatable, Sendable {
    public let title: String
    public let detail: String
}

/// Wording that keeps the selected server, the connection and the age of the last reading apart (#38).
public enum MonitoringContextPolicy {
    /// A navigation subtitle: the reading's state and age first, because a long line is cut at its end, then the
    /// selected server. `serverName` is nil where the title is already that name.
    public static func subtitle(
        serverName: String?, kind: MonitoringConnectionKind, lastUpdatedAge: TimeInterval?, expectedInterval: TimeInterval
    ) -> String {
        let status = statusText(
            kind: kind, lastUpdatedAge: lastUpdatedAge, expectedInterval: expectedInterval, retryRemaining: nil)
        let detail = shortDetail(kind: kind, lastUpdatedAge: lastUpdatedAge, expectedInterval: expectedInterval)
        return [status.title, detail, serverName].compactMap { $0 }.joined(separator: " · ")
    }

    /// What stands in the place of a reading that has not arrived. Without a connection nothing is on its way, so
    /// nothing is being waited for.
    public static func pendingReadingText(kind: MonitoringConnectionKind) -> String {
        awaitsReadings(kind) ? "Waiting" : "Not read yet"
    }

    /// Whether a reading can still arrive without the user doing anything.
    public static func awaitsReadings(_ kind: MonitoringConnectionKind) -> Bool {
        switch kind {
        case .connected, .connecting, .reconnecting: return true
        case .offline, .failed: return false
        }
    }

    private static func shortDetail(
        kind: MonitoringConnectionKind, lastUpdatedAge: TimeInterval?, expectedInterval: TimeInterval
    ) -> String {
        guard let age = lastUpdatedAge else { return "no reading yet" }
        let text = PollingFreshnessPresentationPolicy.ageDescription(lastUpdatedAge: age)
        if kind == .connected,
            PollingLifecyclePolicy.freshnessState(lastUpdatedAge: age, expectedInterval: expectedInterval) == .live
        {
            return text
        }
        return "last reading \(text)"
    }

    /// The connection strip text. A connection that is up never claims "Live" for readings that are late.
    public static func statusText(
        kind: MonitoringConnectionKind, lastUpdatedAge: TimeInterval?, expectedInterval: TimeInterval,
        retryRemaining: TimeInterval?
    ) -> MonitoringStatusText {
        let last = lastUpdatedAge.map { PollingFreshnessPresentationPolicy.ageDescription(lastUpdatedAge: $0) }
        switch kind {
        case .connected:
            let state = PollingLifecyclePolicy.freshnessState(
                lastUpdatedAge: lastUpdatedAge, expectedInterval: expectedInterval)
            switch state {
            case .unavailable: return .init(title: "Waiting", detail: "Connected. Waiting for the first reading.")
            case .live: return .init(title: "Live", detail: "Connected and receiving updates.")
            case .delayed: return .init(title: "Delayed", detail: "Connected, but the last reading was \(last ?? "never").")
            case .stale: return .init(title: "Stale", detail: "Connected, but nothing new since \(last ?? "never").")
            }
        case .connecting:
            return .init(title: "Connecting", detail: last.map { "Showing the last reading, \($0)." } ?? "Negotiating SSH session.")
        case .reconnecting:
            let retry = retryRemaining.map { "Retrying in \(max(0, Int($0.rounded(.up))))s." } ?? "Retrying."
            return .init(title: "Reconnecting", detail: last.map { "\(retry) Last reading \($0)." } ?? retry)
        case .offline:
            return .init(
                title: "Offline",
                detail: last.map { "Showing saved readings from \($0)." } ?? "Not connected to the selected server.")
        case .failed(let message):
            return .init(title: "Error", detail: last.map { "\(message) Last reading \($0)." } ?? message)
        }
    }

    /// Seconds until the status text changes next: its age each second under a minute, then each minute, and its
    /// state as soon as the reading stops being live or delayed, which can fall between two minutes.
    public static func secondsUntilAgeLabelChange(
        lastUpdatedAge: TimeInterval?, expectedInterval: TimeInterval
    ) -> TimeInterval? {
        guard let age = lastUpdatedAge.map({ max(0, $0) }) else { return nil }
        let step: Double = age < 60 ? 1 : (age < 3_600 ? 60 : 3_600)
        let limits = PollingLifecyclePolicy.freshnessLimits(expectedInterval: expectedInterval)
        let toStateChange = [limits.live, limits.delayed].filter { $0 >= age }.map { $0 - age }
        return ([step - age.truncatingRemainder(dividingBy: step)] + toStateChange).reduce(.infinity, min) + 0.05
    }

    /// The remaining wait to a real retry deadline; never negative, and nil without one.
    public static func retryRemaining(deadline: Date?, now: Date) -> TimeInterval? {
        deadline.map { max(0, $0.timeIntervalSince(now)) }
    }

    /// A chooser entry: the display name, with the host (and user when hosts match too) only when another
    /// server shares the name.
    public static func chooserTitle(
        name: String, hostname: String, username: String, port: Int,
        others: [(name: String, hostname: String, username: String, port: Int)]
    ) -> String {
        let sameName = others.filter { $0.name == name }
        guard !sameName.isEmpty else { return name }
        let sameHost = sameName.filter { $0.hostname == hostname }
        if sameHost.isEmpty { return "\(name) (\(hostname))" }
        return "\(name) (\(username)@\(hostname):\(port))"
    }
}

/// How far the first connection of an attempt has got, by what was observed (#39).
public enum InitialSyncStepState: Equatable, Sendable {
    case pending
    case done
    case failed
}

public enum InitialSyncPolicy {
    /// After this long without a first reading the screen offers Retry, another server and Settings.
    public static let stallAfter: TimeInterval = 10

    /// The first usable reading of this attempt reveals the app at once. A reading from before the attempt began
    /// (a saved or previous one) never does.
    public static func shouldReveal(firstReadingAt: Date?, attemptStart: Date) -> Bool {
        guard let firstReadingAt else { return false }
        return firstReadingAt >= attemptStart
    }

    /// Controls appear on a stall or a failure; neither needs a sample.
    public static func offersEscape(hasStalled: Bool, hasFailed: Bool) -> Bool {
        hasFailed || hasStalled
    }

    /// Sleeps once, until the attempt has stalled. False when it was cancelled before, because the attempt ended.
    /// A wall clock that was set back does not make the wait longer than a whole one.
    public static func waitForStall(
        attemptStart: Date, now: Date = Date(), clock: some Clock<Duration> = ContinuousClock()
    ) async -> Bool {
        let left = min(stallAfter, stallAfter - now.timeIntervalSince(attemptStart))
        if left > 0 { try? await clock.sleep(until: clock.now.advanced(by: .seconds(left)), tolerance: nil) }
        return !Task.isCancelled
    }

    /// An optional step is ticked only by a success observed in this attempt. `failed` is the outcome of the
    /// latest check, so it counts before an earlier success.
    public static func optionalStep(succeededAt: Date?, failed: Bool, attemptStart: Date) -> InitialSyncStepState {
        if failed { return .failed }
        guard let succeededAt, succeededAt >= attemptStart else { return .pending }
        return .done
    }

    /// Observed progress: finished steps over all steps.
    public static func progress(_ states: [InitialSyncStepState]) -> (done: Int, total: Int) {
        (states.filter { $0 == .done }.count, max(1, states.count))
    }
}

/// What a refresh did, so feedback never calls skipped or failed work a success (#39).
public enum RefreshFeedback: Equatable, Sendable {
    case succeeded
    case skipped
    case failed

    /// The outcome of a refresh that read several things: a success only when nothing failed and something is new.
    public static func combined(_ parts: [RefreshFeedback]) -> RefreshFeedback {
        if parts.contains(.failed) { return .failed }
        return parts.contains(.succeeded) ? .succeeded : .skipped
    }
}
