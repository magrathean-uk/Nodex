import Foundation

/// Nodex writes POSIX shell syntax, but an account can have fish, csh or tcsh as its login shell. The text here
/// is valid in all of them.
public enum LoginShellPolicy {
    /// The first line typed into a new shell. An account whose shell is fish or a csh gets /bin/sh in its place;
    /// any other shell stays as it is. The running shell is asked for as well as $SHELL, because a start-up file
    /// can switch to another one. `begin` and `end` are the runner's markers: the end marker is printed by the
    /// shell that reads the next line, so nothing is typed ahead into a shell that is about to be replaced.
    /// The line leaves no trace in the history file, which is why it unsets HISTFILE and starts with a space.
    public static func handOverLine(begin: String, end: String) -> String {
        let needsPOSIXShell =
            #"sh -c 'case "$(cat /proc/$PPID/comm 2>/dev/null) $SHELL" in *fish*|*csh*) exit 0;; esac; exit 1'"#
        let replacement = #"exec /bin/sh -c 'printf "%s:%d\n" ""# + end + #"" 0; exec /bin/sh'"#
        return " unset HISTFILE 2>/dev/null; printf '%s\\n' '\(begin)'; "
            + "\(needsPOSIXShell) && \(replacement); printf '%s:%d\\n' '\(end)' 0"
    }

    /// A script for an exec channel, where the server hands the text to the login shell: one word that every shell
    /// passes on unchanged, run by sh. csh ends a word at a newline and fish reads a doubled backslash in quotes
    /// as one, so newlines travel as an unused control character and the rest is quoted for all three.
    public static func portableScript(_ script: String) -> String {
        var word = "'"
        for scalar in script.unicodeScalars {
            switch scalar {
            case "'": word += "'\"'\"'"
            case "\\": word += "'\\\\'"
            case "!": word += "'\\!'"
            case "\n": word += "\u{1}"
            default: word.unicodeScalars.append(scalar)
            }
        }
        word += "'"
        return #"sh -c 'eval "$(printf "%s" "$1" | tr "\001" "\012")"' sh "# + word
    }
}

/// Turns a terminal's CR LF, and a lone CR, into LF across chunks. A chunk can end between the two characters of
/// one line ending, so a CR at the end is held back until the next chunk shows whether a LF follows.
public struct TerminalLineEndings: Sendable {
    private var heldCarriageReturn = false

    public init() {}

    public mutating func normalize(_ chunk: String) -> String {
        let carriageReturn = UInt8(ascii: "\r")
        let lineFeed = UInt8(ascii: "\n")
        var normalized: [UInt8] = []
        normalized.reserveCapacity(chunk.utf8.count + 1)
        for byte in chunk.utf8 {
            if heldCarriageReturn {
                heldCarriageReturn = false
                normalized.append(lineFeed)
                if byte == lineFeed { continue }
            }
            if byte == carriageReturn {
                heldCarriageReturn = true
            } else {
                normalized.append(byte)
            }
        }
        return String(decoding: normalized, as: UTF8.self)
    }

    public mutating func reset() {
        heldCarriageReturn = false
    }
}
