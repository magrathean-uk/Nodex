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
/// Tests grouped by the regex pattern they exercise:
///   1. password / passphrase / token / secret / api_key / private_key keyword + separator
///   2. username / user keyword
///   3. Authorization: Bearer <token>
///   4. -----BEGIN ... PRIVATE KEY----- blocks
///   5. ssh-rsa / ssh-ed25519 / ecdsa-... public-key lines
///   6. SHA256:<base64> fingerprints
///
/// Plus: quoted values, URL credentials, cookie headers, AWS access-key IDs,
/// idempotency, non-secret content preservation, and sweep "no leak".
struct RedactionPropertyTests {
    private func redact(_ s: String) -> String {
        RedactionLogic.redactedSSHLogMessage(s)
    }

    // MARK: - Pattern 1: secret-keyword + separator

    @Test
    func redactsPasswordEqualsValue() {
        #expect(redact("password=topsecret") == "password=[redacted]")
        #expect(redact("PASSWORD=Top$ecret!") == "PASSWORD=[redacted]")
        #expect(redact("Password=hunter2") == "Password=[redacted]")
    }

    @Test
    func redactsPasswordColonValue() {
        #expect(redact("password: topsecret") == "password=[redacted]")
        #expect(redact("password:topsecret") == "password=[redacted]")
    }

    @Test
    func redactsPassphrase() {
        #expect(redact("passphrase=correcthorsebattery") == "passphrase=[redacted]")
        #expect(redact("Passphrase: foobar") == "Passphrase=[redacted]")
    }

    @Test
    func redactsToken() {
        #expect(redact("token=abc.def.ghi") == "token=[redacted]")
        #expect(redact("token: jwt-payload-xyz") == "token=[redacted]")
    }

    @Test
    func redactsSecret() {
        #expect(redact("secret=value123") == "secret=[redacted]")
    }

    @Test
    func redactsApiKeyVariants() {
        // Hyphenated, underscored, and squashed forms must all match.
        #expect(redact("api_key=AAAA-BBBB") == "api_key=[redacted]")
        #expect(redact("api-key=AAAA-BBBB") == "api-key=[redacted]")
        #expect(redact("apikey=AAAA-BBBB") == "apikey=[redacted]")
        #expect(redact("API_KEY: AAAA-BBBB") == "API_KEY=[redacted]")
    }

    @Test
    func redactsPrivateKeyKeyword() {
        // Keyword-form "private_key=value" — distinct from BEGIN/END key block.
        #expect(redact("private_key=abcdef") == "private_key=[redacted]")
        #expect(redact("private-key=abcdef") == "private-key=[redacted]")
        #expect(redact("privatekey=abcdef") == "privatekey=[redacted]")
    }

    @Test
    func redactsCommandLineFlagPasswordEquals() {
        // Real-world: mysql --password=topsecret -h db.example
        let input = "mysql --password=topsecret -h db.example"
        let output = redact(input)
        #expect(output == "mysql --password=[redacted] -h db.example")
        #expect(!output.contains("topsecret"))
    }

    @Test
    func redactsExportEnvVarWithSecret() {
        // Shell-style env var assignment.
        let input = "export TOKEN=abc123-xyz; run.sh"
        let output = redact(input)
        // Note: the regex uses \b(token|...) — TOKEN matches case-insensitive.
        #expect(output.contains("TOKEN=[redacted]"))
        #expect(!output.contains("abc123-xyz"))
    }

    @Test
    func redactionStopsAtWhitespaceCommaSemicolon() {
        // The regex captures up to but not including space, comma, semicolon.
        // Other tokens after the secret must be preserved verbatim.
        #expect(redact("password=secret cmd=foo") == "password=[redacted] cmd=foo")
        #expect(redact("password=secret,user=bob") == "password=[redacted],user=[redacted]")
        #expect(redact("password=secret;next=1") == "password=[redacted];next=1")
    }

    @Test
    func redactsQuotedSecretValuesWithSpaces() {
        let doubleQuoted = "password=\"correct horse battery staple\" next=1"
        #expect(redact(doubleQuoted) == "password=[redacted] next=1")

        let singleQuoted = "passphrase: 'a secret with spaces'; next=1"
        #expect(redact(singleQuoted) == "passphrase=[redacted]; next=1")
    }

    // MARK: - Pattern 2: username / user

    @Test
    func redactsUsernameAndUserKeywords() {
        #expect(redact("user=bob") == "user=[redacted]")
        #expect(redact("username=alice") == "username=[redacted]")
        #expect(redact("USER: charlie") == "USER=[redacted]")
        #expect(redact("Username: dave") == "Username=[redacted]")
    }

    // MARK: - Pattern 3: Authorization: Bearer

    @Test
    func redactsAuthorizationBearer() {
        #expect(
            redact("Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload.sig")
                == "Authorization: Bearer [redacted]"
        )
        // Case insensitivity on the header keyword
        #expect(
            redact("authorization: bearer abc.def.ghi")
                == "Authorization: Bearer [redacted]"
        )
        #expect(
            redact("AUTHORIZATION: BEARER short_token")
                == "Authorization: Bearer [redacted]"
        )
    }

    @Test
    func redactsBearerWithLongJWT() {
        let jwt = String(repeating: "x", count: 200)
        let input = "Authorization: Bearer \(jwt)"
        let output = redact(input)
        #expect(output == "Authorization: Bearer [redacted]")
        #expect(!output.contains(jwt))
    }

    // MARK: - Pattern 4: PRIVATE KEY blocks

    @Test
    func redactsOpenSSHPrivateKeyBlock() {
        let block = """
            -----BEGIN OPENSSH PRIVATE KEY-----
            b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1nY20AAAAGYmNyeXB0AAAA
            KEY DATA HERE
            -----END OPENSSH PRIVATE KEY-----
            """
        #expect(redact(block) == "[redacted private key]")
    }

    @Test
    func redactsRSAPrivateKeyBlock() {
        let block = """
            -----BEGIN RSA PRIVATE KEY-----
            MIIEowIBAAKCAQEAxxxx
            -----END RSA PRIVATE KEY-----
            """
        #expect(redact(block) == "[redacted private key]")
    }

    @Test
    func redactsED25519PrivateKeyBlock() {
        let block = """
            -----BEGIN ED25519 PRIVATE KEY-----
            multi
            line
            payload
            -----END ED25519 PRIVATE KEY-----
            """
        #expect(redact(block) == "[redacted private key]")
    }

    @Test
    func redactsPrivateKeyBlockEmbeddedInLog() {
        let log = """
            connecting...
            -----BEGIN OPENSSH PRIVATE KEY-----
            payload
            -----END OPENSSH PRIVATE KEY-----
            done
            """
        let output = redact(log)
        #expect(output.contains("[redacted private key]"))
        #expect(!output.contains("payload"))
        #expect(output.contains("connecting..."))
        #expect(output.contains("done"))
    }

    // MARK: - Pattern 5: SSH public keys

    @Test
    func redactsSSHRSAPublicKey() {
        // Real-world ssh-rsa line is base64 of ~370 chars; 50 chars suffices.
        let key = String(repeating: "AB", count: 25)  // 50 base64 chars
        let input = "ssh-rsa \(key) user@host"
        let output = redact(input)
        #expect(output.contains("[redacted public key]"))
        #expect(!output.contains(key))
    }

    @Test
    func redactsSSHED25519PublicKey() {
        let key = String(repeating: "C", count: 50)
        let input = "host alpha ssh-ed25519 \(key)"
        let output = redact(input)
        #expect(output.contains("[redacted public key]"))
        #expect(!output.contains(key))
    }

    @Test
    func redactsECDSAPublicKey() {
        let key = String(repeating: "D", count: 50)
        let input = "ecdsa-sha2-nistp256 \(key) comment"
        let output = redact(input)
        #expect(output.contains("[redacted public key]"))
        #expect(!output.contains(key))
    }

    // MARK: - Pattern 6: SHA256 fingerprints

    @Test
    func redactsSHA256Fingerprint() {
        let fp = "SHA256:" + String(repeating: "x", count: 43) + "="
        let input = "host fingerprint \(fp)"
        let output = redact(input)
        #expect(output.contains("SHA256:[redacted]"))
        #expect(!output.contains(String(repeating: "x", count: 30)))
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

    @Test
    func redactedOutputNeverContainsSecretForCoveredPatterns() {
        // For each (input, secret) pair, after redaction the output must NOT
        // contain the secret. This is the strongest no-leak guarantee for
        // patterns the regex covers.
        struct Case { let input: String; let secret: String }
        let cases: [Case] = [
            Case(input: "password=topsecret", secret: "topsecret"),
            Case(input: "PASSPHRASE: hunter2", secret: "hunter2"),
            Case(input: "token=abcdef.ghi.jkl", secret: "abcdef.ghi.jkl"),
            Case(input: "secret=mysecret123", secret: "mysecret123"),
            Case(input: "api_key=AKIA1234567890", secret: "AKIA1234567890"),
            Case(input: "private_key=keystuff", secret: "keystuff"),
            Case(input: "Authorization: Bearer eyJpayload", secret: "eyJpayload"),
            Case(input: "user=bob password=hunter2", secret: "hunter2"),
            Case(input: "user=bob password=hunter2", secret: "bob"),
            Case(
                input: "password=\"correct horse battery staple\"",
                secret: "correct horse battery staple"
            ),
            Case(
                input: "fetching from https://alice:secret123@example.com/path",
                secret: "alice:secret123"
            ),
            Case(
                input: "Cookie: session=abc123-xyz; theme=dark",
                secret: "abc123-xyz"
            ),
            Case(
                input: "aws config: AKIAIOSFODNN7EXAMPLE",
                secret: "AKIAIOSFODNN7EXAMPLE"
            ),
            Case(
                input: "ssh-rsa \(String(repeating: "S", count: 50)) comment",
                secret: String(repeating: "S", count: 50)
            ),
            Case(
                input: "fingerprint SHA256:\(String(repeating: "F", count: 43))=",
                secret: String(repeating: "F", count: 30)  // partial match check
            ),
            Case(
                input: "-----BEGIN OPENSSH PRIVATE KEY-----\nKEYBYTES\n-----END OPENSSH PRIVATE KEY-----",
                secret: "KEYBYTES"
            ),
        ]
        for c in cases {
            let output = redact(c.input)
            #expect(
                !output.contains(c.secret),
                "secret leaked: input=\(c.input) output=\(output) secret=\(c.secret)"
            )
        }
    }

    @Test
    func redactsURLEmbeddedCredentials() {
        let input = "fetching from https://alice:secret123@example.com/path"
        let output = redact(input)
        #expect(output == "fetching from https://[redacted]@example.com/path")
        #expect(!output.contains("alice"))
        #expect(!output.contains("secret123"))
    }

    @Test
    func redactsHTTPCookieHeadersWithoutAffectingOtherLines() {
        let input = "Cookie: session=abc123-xyz; theme=dark\nHost: example.com"
        let output = redact(input)
        #expect(output == "Cookie: [redacted]\nHost: example.com")
        #expect(!output.contains("abc123-xyz"))
    }

    @Test
    func redactsAWSAccessKeyIDs() {
        let input = "aws config: AKIAIOSFODNN7EXAMPLE / wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        let output = redact(input)
        #expect(output.contains("[redacted AWS access key]"))
        #expect(!output.contains("AKIAIOSFODNN7EXAMPLE"))
        #expect(output.contains("aws config:"))
    }
}
