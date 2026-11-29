import Foundation

public enum RedactionLogic {
    public static func redactedSSHLogMessage(_ message: String) -> String {
        var value = message
        value = redactingRegex(pattern: secretAssignmentPattern, in: value, template: "$1$2=[redacted]")
        value = redactingRegex(
            pattern: #"(?i)\b(username|user)\s*[:=]\s*([^\s,;]+)"#,
            in: value,
            template: "$1=[redacted]"
        )
        value = redactingRegex(
            pattern: #"(?i)\b(authorization)\s*:\s*bearer\s+[^\s,;]+"#,
            in: value,
            template: "Authorization: Bearer [redacted]"
        )
        value = redactingRegex(
            pattern: #"(?i)\b([a-z][a-z0-9+.-]*://)[^/\s@]*:[^/\s@]*@"#,
            in: value,
            template: "$1[redacted]@"
        )
        value = redactingRegex(
            pattern: #"(?im)^(\s*(?:cookie|set-cookie)\s*:\s*)[^\r\n]*"#,
            in: value,
            template: "$1[redacted]"
        )
        value = redactingRegex(
            pattern: #"\b(?:A3T[A-Z]|AKIA|ASIA|AGPA|AIDA|AROA|AIPA|ANPA|ANVA)[0-9A-Z]{16}\b"#,
            in: value,
            template: "[redacted AWS access key]"
        )
        value = redactingRegex(
            pattern: #"-----BEGIN [^-]*PRIVATE KEY-----[\s\S]*?-----END [^-]*PRIVATE KEY-----"#,
            in: value,
            template: "[redacted private key]"
        )
        value = redactingRegex(
            pattern: #"(?i)(ssh-rsa|ssh-ed25519|ecdsa-[^\s]+)\s+[A-Za-z0-9+/=]{40,}"#,
            in: value,
            template: "[redacted public key]"
        )
        value = redactingRegex(
            pattern: #"SHA256:[A-Za-z0-9+/=]{20,}"#,
            in: value,
            template: "SHA256:[redacted]"
        )
        return value
    }

    /// Secret-named field assignments, including env-style names (`MYSQL_ROOT_PASSWORD=`,
    /// `AWS_SECRET_ACCESS_KEY=`, `X-Api-Key:`). The keyword may end a longer name but must be
    /// followed directly by the separator, so "secretary" or "token count" stay readable; a key
    /// with no value on its line is left alone. Groups: 1 field name, 2 optional closing quote of a JSON-style key.
    static let secretAssignmentPattern =
        #"(?i)\b([a-z0-9_.-]*(?:password|passwd|passphrase|token|secret(?:[_-]?access[_-]?key)?|api[_-]?key|private[_-]?key))(["']?)[ \t]*[:=][ \t]*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,;]+)"#

    private static func redactingRegex(pattern: String, in value: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return value
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: template)
    }
}
