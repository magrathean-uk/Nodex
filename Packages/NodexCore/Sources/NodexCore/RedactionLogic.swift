import Foundation

public enum RedactionLogic {
    public static func redactedSSHLogMessage(_ message: String) -> String {
        var value = message
        value = redactingRegex(
            pattern: #"(?i)\b(password|passphrase|token|secret|api[_-]?key|private[_-]?key)\s*[:=]\s*(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s,;]+)"#,
            in: value,
            template: "$1=[redacted]"
        )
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
        return redactingEnvStyleSecrets(value, marker: "[redacted]")
    }

    /// Additional pass for env-style names where a secret keyword ends a longer name
    /// (`MYSQL_ROOT_PASSWORD=`, `AWS_SECRET_ACCESS_KEY=`, `X-Api-Key:`). It runs after the base
    /// patterns. One character class for the name, anchored by a lookbehind so each name is scanned
    /// once (no nested quantifiers). `=` takes its value directly, so an empty value leaves the next
    /// field alone; `:` allows spaces. The value is a quoted string or the rest of the token up to
    /// whitespace or `;`; a quote inside it continues the value unless a delimiter (space, `,`, `;`, `]`, `}`, `)` or another quote) follows it, so a closing JSON quote still ends it. Already-redacted markers are skipped.
    /// Groups: 1 field name, 2 optional closing quote of a JSON-style key.
    static let envStyleSecretPattern =
        #"(?i)(?<![a-z0-9_.-])([a-z0-9_.-]*(?:password|passwd|passphrase|token|secret(?:[_-]?(?:access[_-]?)?key)?|api[_-]?key|private[_-]?key))(["']?)(?:=|:[ \t]*)(?!\[redacted)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s;"'](?:[^\s;"']|["'](?=[^\s;,\]})"']))*|["'][^\r\n]*)"#

    /// Secret value given as a separate argument (`--api-key VALUE`, `--db-password VALUE`).
    /// Group 1 is the flag; the value is quoted or one token and never starts with `-`.
    static let secretFlagPattern =
        #"(?i)(?<![a-z0-9-])(--(?:[a-z0-9]+-){0,3}(?:api-?key|token|password|passwd|passphrase|secret|private-?key))[ \t]+(?!-|\[redacted)(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^\s;"']+)"#

    /// Applies the extra passes shared by the SSH log and the policy redactor.
    static func redactingEnvStyleSecrets(_ value: String, marker: String) -> String {
        var value = value
        value = redactingRegex(pattern: envStyleSecretPattern, in: value, template: "$1$2=\(marker)")
        value = redactingRegex(pattern: secretFlagPattern, in: value, template: "$1 \(marker)")
        return value
    }

    static func redactingRegex(pattern: String, in value: String, template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return value
        }
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        return regex.stringByReplacingMatches(in: value, options: [], range: range, withTemplate: template)
    }
}
