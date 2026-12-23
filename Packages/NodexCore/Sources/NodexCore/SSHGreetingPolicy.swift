import Foundation

/// Tells an SSH server from a port that only accepts connections. A server names itself first, in a line
/// that starts with "SSH-"; it may send a few lines of text before it (RFC 4253, section 4.2).
public enum SSHGreetingPolicy {
    public static let maximumBytes = 8 * 1024

    /// True once the greeting line has begun, false when what came cannot be one, nil while more is needed.
    public static func isSSHServer(_ received: Data) -> Bool? {
        let marker = Data("SSH-".utf8)
        for line in received.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: true)
        where line.starts(with: marker) {
            return true
        }
        return received.count >= maximumBytes ? false : nil
    }

    /// The whole of what newer versions of sshd say when they turn a connection away: too many others are signing
    /// in, or this address is held back for a while. Older versions close without a word.
    private static let refusals: Set<String> = ["Exceeded MaxStartups", "Not allowed at this time"]
    /// sshd decides as soon as it accepts. A later close is that of a proxy that gave up on the server behind it.
    static let refusalWindow: TimeInterval = 2

    /// What a connection says that the other side closed before a greeting, `seconds` after it opened.
    public static func dialOutcome(closedAfter seconds: TimeInterval, received: Data) -> BackgroundDialOutcome {
        let text = String(decoding: received, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let isRefusal = refusals.contains(text) || (text.isEmpty && seconds < refusalWindow)
        return isRefusal ? .closedAtOnce : .sshNotAnswering
    }
}
