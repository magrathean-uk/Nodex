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
}
