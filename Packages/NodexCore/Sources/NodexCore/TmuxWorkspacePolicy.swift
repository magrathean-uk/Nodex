import Foundation

public enum TmuxWorkspacePolicyLogic {
    public static func defaultSessionName(for serverID: UUID) -> String {
        TmuxSessionName.defaultName(serverIDPrefix: String(serverID.uuidString.prefix(8))).rawValue
    }

    public static func sanitizedSessionName(_ raw: String, fallbackID: UUID) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let sanitized = String(raw.unicodeScalars.filter { allowed.contains($0) })
        return sanitized.isEmpty ? defaultSessionName(for: fallbackID) : sanitized
    }

    public static func shellQuoted(_ raw: String) -> String {
        "'\(raw.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }

    public static func ensureCommand(sessionName: String) -> String {
        let name = shellQuoted(sessionName)
        return "tmux has-session -t \(name) 2>/dev/null || tmux new-session -d -s \(name)"
    }

    public static func sendLiteralCommand(sessionName: String, text: String) -> String {
        "tmux send-keys -t \(shellQuoted(sessionName)) -l -- \(shellQuoted(text))"
    }

    public static func sendEnterCommand(sessionName: String) -> String {
        "tmux send-keys -t \(shellQuoted(sessionName)) Enter"
    }

    public static func interruptCommand(sessionName: String) -> String {
        "tmux send-keys -t \(shellQuoted(sessionName)) C-c"
    }

    public static func captureCommand(sessionName: String, lines: Int) -> String {
        let clampedLines = BoundedRemoteInt.clamped(lines, min: 1, max: 5_000).value
        return "tmux capture-pane -pt \(shellQuoted(sessionName)) -S -\(clampedLines) 2>/dev/null"
    }

    public static func killCommand(sessionName: String) -> String {
        "tmux kill-session -t \(shellQuoted(sessionName)) 2>/dev/null || true"
    }
}
