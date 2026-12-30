import Testing
@testable import NodexLogicChecks

/// Property + edge tests for `RedactionLogic.redactedSSHLogMessage`.
///
/// `SSHDiagnosticLog` routes every log line through this redactor (see
/// `sshLoggingRoutesThroughRedaction` in SourceRedactionChecksTests). These
/// tests pin the redaction contract so log/diagnostic emissions never leak
/// secrets — sacred rule per docs/SSH_COMMAND_PIPELINE.md:21 ("passwords are
/// not placed in command text, SwiftData, or logs").
///
/// The exact table covers these patterns:
///   1. password / passphrase / token / secret / api_key / private_key keyword + separator
///   2. username / user keyword
///   3. Authorization: Bearer <token>
///   4. -----BEGIN ... PRIVATE KEY----- blocks
///   5. ssh-rsa / ssh-ed25519 / ecdsa-... public-key lines
///   6. SHA256:<base64> fingerprints
///
/// Plus: quoted values, URL credentials, cookie headers and AWS access-key IDs.
/// Separate tests cover idempotency and non-secret content preservation.
struct RedactionPropertyTests {
    private func redact(_ s: String) -> String {
        RedactionLogic.redactedSSHLogMessage(s)
    }

    // MARK: - Exact redaction table

    /// An invented key block, laid out like a file, which is the form that the secret scanner knows to be harmless.
    private static let openSSHBlock = """
        -----BEGIN OPENSSH PRIVATE KEY-----
        b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1nY20AAAAGYmNyeXB0AAAA
        KEY DATA HERE
        -----END OPENSSH PRIVATE KEY-----
        """

    /// Input and the whole redacted output.
    private static let exactRows: [(String, String)] = [
        // Secret keyword and separator
        ("password=topsecret", "password=[redacted]"),
        ("PASSWORD=Top$ecret!", "PASSWORD=[redacted]"),
        ("Password=hunter2", "Password=[redacted]"),
        ("password: topsecret", "password=[redacted]"),
        ("password:topsecret", "password=[redacted]"),
        ("passphrase=correcthorsebattery", "passphrase=[redacted]"),
        ("Passphrase: foobar", "Passphrase=[redacted]"),
        ("token=abc.def.ghi", "token=[redacted]"),
        ("token: jwt-payload-xyz", "token=[redacted]"),
        ("secret=value123", "secret=[redacted]"),
        // API key: hyphenated, underscored and squashed forms all match
        ("api_key=AAAA-BBBB", "api_key=[redacted]"),
        ("api-key=AAAA-BBBB", "api-key=[redacted]"),
        ("apikey=AAAA-BBBB", "apikey=[redacted]"),
        ("API_KEY: AAAA-BBBB", "API_KEY=[redacted]"),
        // Keyword form, distinct from a BEGIN/END key block
        ("private_key=abcdef", "private_key=[redacted]"),
        ("private-key=abcdef", "private-key=[redacted]"),
        ("privatekey=abcdef", "privatekey=[redacted]"),
        // Command-line flag and shell env var
        ("mysql --password=topsecret -h db.example", "mysql --password=[redacted] -h db.example"),
        ("export TOKEN=abc123-xyz; run.sh", "export TOKEN=[redacted]; run.sh"),
        // The value stops at a space, comma or semicolon; what follows stays
        ("password=secret cmd=foo", "password=[redacted] cmd=foo"),
        ("password=secret,user=bob", "password=[redacted],user=[redacted]"),
        ("password=secret;next=1", "password=[redacted];next=1"),
        // Quoted values with spaces
        ("password=\"correct horse battery staple\" next=1", "password=[redacted] next=1"),
        ("passphrase: 'a secret with spaces'; next=1", "passphrase=[redacted]; next=1"),
        // User name
        ("user=bob", "user=[redacted]"),
        ("username=alice", "username=[redacted]"),
        ("USER: charlie", "USER=[redacted]"),
        ("Username: dave", "Username=[redacted]"),
        // Authorization header, in any case, and a long JWT
        ("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig", "Authorization: Bearer [redacted]"),
        ("authorization: bearer abc.def.ghi", "Authorization: Bearer [redacted]"),
        ("AUTHORIZATION: BEARER short_token", "Authorization: Bearer [redacted]"),
        ("Authorization: Bearer \(String(repeating: "x", count: 200))", "Authorization: Bearer [redacted]"),
        // Private key blocks: OpenSSH, RSA, ED25519 and one inside a log
        (openSSHBlock, "[redacted private key]"),
        ("-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAxxxx\n-----END RSA PRIVATE KEY-----", "[redacted private key]"),
        ("-----BEGIN ED25519 PRIVATE KEY-----\nmulti\nline\npayload\n-----END ED25519 PRIVATE KEY-----", "[redacted private key]"),
        (
            "connecting...\n-----BEGIN OPENSSH PRIVATE KEY-----\npayload\n-----END OPENSSH PRIVATE KEY-----\ndone",
            "connecting...\n[redacted private key]\ndone"
        ),
        // Public keys; 50 base64 characters are enough to match
        ("ssh-rsa \(String(repeating: "AB", count: 25)) user@host", "[redacted public key] user@host"),
        ("host alpha ssh-ed25519 \(String(repeating: "C", count: 50))", "host alpha [redacted public key]"),
        ("ecdsa-sha2-nistp256 \(String(repeating: "D", count: 50)) comment", "[redacted public key] comment"),
        // Fingerprint
        ("host fingerprint SHA256:\(String(repeating: "x", count: 43))=", "host fingerprint SHA256:[redacted]"),
        // URL credentials
        ("fetching from https://alice:secret123@example.com/path", "fetching from https://[redacted]@example.com/path"),
        // Cookie header; the other lines stay
        ("Cookie: session=abc123-xyz; theme=dark\nHost: example.com", "Cookie: [redacted]\nHost: example.com"),
        // AWS access key ID. The secret beside it has no name to find it by.
        (
            "aws config: AKIAIOSFODNN7EXAMPLE / wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            "aws config: [redacted AWS access key] / wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        ),
    ]

    @Test("exact redaction table", arguments: exactRows)
    func exactRedaction(input: String, expected: String) {
        #expect(redact(input) == expected)
    }

    // MARK: - Cross-cutting properties

    @Test
    func redactionIsIdempotent() {
        // Redacting twice produces the same output as redacting once.
        let inputs: [String] = [
            "password=topsecret",
            "Authorization: Bearer abc.def.ghi",
            "password=\"correct horse battery staple\"",
            "fetching from https://alice:secret123@example.com/path",
            "Cookie: session=abc123-xyz; theme=dark",
            "aws config: AKIAIOSFODNN7EXAMPLE",
            "ssh-rsa \(String(repeating: "X", count: 50)) user@host",
            "user=alice password=hunter2 token=tok123",
            "no secrets here, just a regular log line",
        ]
        for input in inputs {
            let once = redact(input)
            let twice = redact(once)
            #expect(once == twice, "input=\(input)")
        }
    }

    @Test
    func redactionPreservesNonSecretContent() {
        let benign: [String] = [
            "connecting to host",
            "TCP connected, waiting for SSH auth...",
            "exit code: 0 stdout: hello",
            "loadavg: 0.5 0.3 0.2",
            "/etc/passwd has 25 entries",
            "service nginx active (running)",
        ]
        for input in benign {
            #expect(redact(input) == input, "input=\(input)")
        }
    }
}
