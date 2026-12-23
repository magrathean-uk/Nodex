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
        ShellArgument.quoteScalars(raw)
    }

    public static func ensureCommand(sessionName: String) -> String {
        let name = shellQuoted(sessionName)
        return "tmux has-session -t \(name) 2>/dev/null || tmux new-session -d -s \(name)"
    }

    /// The longest text one send takes, in bytes. It travels as one line of terminal input, and a Linux terminal
    /// drops whatever goes past 4,095 bytes of a line.
    public static let maxTextBytes = 4_000

    /// Why `text` cannot be typed into the workspace, or nil. A control character would end the line early or be
    /// taken as a key by the terminal that carries it.
    public static func problem(withText text: String) -> String? {
        guard !text.isEmpty else { return "Command is empty." }
        guard text.utf8.count <= maxTextBytes else { return "Command is too long. The limit is 4,000 bytes." }
        let isPlainLine = text.unicodeScalars.allSatisfy {
            $0 == "\t" || $0.properties.generalCategory != .control
        }
        guard isPlainLine else { return "Command must be one line without control characters." }
        return nil
    }

    /// Types one line of terminal input, sent right behind this command, into the session. The text is never part of
    /// the command, so no process list shows it, and neither the shell nor tmux reads a quote or a `;` in it.
    /// `head` comes first, so that the line is always read, never run by the shell behind a failed step. The text and
    /// its Enter are one paste: tmux turns the newline into a carriage return, and without `submit` it is cut off.
    /// `clearingLine` first removes what an earlier insert left on the command line (Ctrl-U).
    public static func sendTextCommand(sessionName: String, submit: Bool, clearingLine: Bool) -> String {
        let name = shellQuoted(sessionName)
        let line = submit ? "{ head -n 1 || :; }" : "{ head -n 1 || :; } | tr -d '\\n'"
        // tmux runs the rest only when this step succeeds, so no text stays in a buffer for a missing session.
        let first = clearingLine ? "send-keys -t \(name) C-u" : "has-session -t \(name)"
        return "\(line) | { { tmux has-session -t \(name) </dev/null 2>/dev/null || tmux new-session -d -s \(name) </dev/null; }"
            + " && tmux \(first) \\; load-buffer - \\; paste-buffer -d -t \(name); }"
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
