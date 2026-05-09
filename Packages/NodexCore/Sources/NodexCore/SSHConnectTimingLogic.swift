import Foundation

/// Pure aggregation of SSH connection-establishment phase timings.
///
/// The app target records `start`/`end` monotonic-clock timestamps for each
/// phase via a thin actor wrapper (`SSHConnectTimingRecorder`). This type owns
/// the math and the redacted summary line — no Foundation networking, no
/// SwiftUI, no SwiftData. Pure logic so it can be exhaustively unit-tested
/// without an iOS runtime.
///
/// The summary line is suitable for logging via `SSHDiagnosticLog`; it contains
/// only phase names + millisecond counts, never user-supplied strings.
public struct SSHConnectTimingLogic: Sendable, Equatable {
    /// Connection-establishment phases instrumented in `performConnect`.
    /// Order is iteration order of the summary line.
    public enum Phase: String, CaseIterable, Sendable, Hashable {
        /// TCP connect (DNS resolve + SYN/SYN-ACK + socket activation).
        case tcp
        /// Host-key verification (NIOSSH calls our delegate; we hop to MainActor
        /// to consult the SwiftData-backed trust store).
        case hostKey
        /// SSH user-auth window — from TCP-done to `UserAuthSuccessEvent`.
        /// Implicitly includes KEX and host-key verification time; the
        /// `hostKey` span sits inside this lump.
        case auth

        /// Lowercase label used in the summary line.
        public var label: String {
            switch self {
            case .tcp: return "tcp"
            case .hostKey: return "hostkey"
            case .auth: return "auth"
            }
        }
    }

    /// Start/end timestamps in seconds since some monotonic epoch.
    public struct Span: Sendable, Equatable {
        public var start: Double?
        public var end: Double?

        public init(start: Double? = nil, end: Double? = nil) {
            self.start = start
            self.end = end
        }

        /// Duration in seconds. Negative deltas (clock regression) clamp to 0.
        /// `nil` when either bound is missing.
        public var durationSeconds: Double? {
            guard let s = start, let e = end else { return nil }
            return max(0, e - s)
        }

        /// Duration rounded to whole milliseconds. `nil` when incomplete.
        public var durationMillis: Int? {
            durationSeconds.map { Int(($0 * 1000).rounded()) }
        }
    }

    public private(set) var phases: [Phase: Span]
    /// Earliest recorded start across phases.
    public private(set) var firstStart: Double?
    /// Latest recorded end across phases.
    public private(set) var lastEnd: Double?

    public init(
        phases: [Phase: Span] = [:],
        firstStart: Double? = nil,
        lastEnd: Double? = nil
    ) {
        self.phases = phases
        self.firstStart = firstStart
        self.lastEnd = lastEnd
    }

    public mutating func recordStart(_ phase: Phase, at time: Double) {
        var span = phases[phase] ?? Span()
        span.start = time
        phases[phase] = span
        if let existing = firstStart {
            firstStart = min(existing, time)
        } else {
            firstStart = time
        }
    }

    public mutating func recordEnd(_ phase: Phase, at time: Double) {
        var span = phases[phase] ?? Span()
        span.end = time
        phases[phase] = span
        if let existing = lastEnd {
            lastEnd = max(existing, time)
        } else {
            lastEnd = time
        }
    }

    /// Wall-clock total spanning the earliest start and the latest end.
    /// Negative deltas clamp to 0. `nil` when nothing is recorded.
    public var totalMillis: Int? {
        guard let s = firstStart, let e = lastEnd else { return nil }
        return Int((max(0, e - s) * 1000).rounded())
    }

    /// Render a single-line redaction-safe summary.
    ///
    /// Format: `connect.timing tcp=12ms hostkey=8ms auth=240ms total=255ms`.
    /// Phases not recorded render as `n/a`. The string contains only phase
    /// names + integer millisecond counts — never any user-supplied data.
    public func summaryLine(prefix: String = "connect.timing") -> String {
        var parts: [String] = [prefix]
        for phase in Phase.allCases {
            let value: String
            if let ms = phases[phase]?.durationMillis {
                value = "\(ms)ms"
            } else {
                value = "n/a"
            }
            parts.append("\(phase.label)=\(value)")
        }
        if let total = totalMillis {
            parts.append("total=\(total)ms")
        } else {
            parts.append("total=n/a")
        }
        return parts.joined(separator: " ")
    }
}
