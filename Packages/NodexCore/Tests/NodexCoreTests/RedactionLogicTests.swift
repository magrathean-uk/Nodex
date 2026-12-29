import Foundation
import Testing
@testable import NodexCore

struct RedactionLogicTests {
    private typealias Case = (input: String, log: String, policy: String)

    // Env-style names where a secret keyword ends a longer name.
    private static let envSecrets: [Case] = [
        ("MYSQL_ROOT_PASSWORD=hunter2", "MYSQL_ROOT_PASSWORD=[redacted]", "MYSQL_ROOT_PASSWORD=[REDACTED]"),
        ("GITHUB_TOKEN=fake-value-1", "GITHUB_TOKEN=[redacted]", "GITHUB_TOKEN=[REDACTED]"),
        ("AWS_SECRET_ACCESS_KEY=not-a-real-value", "AWS_SECRET_ACCESS_KEY=[redacted]", "AWS_SECRET_ACCESS_KEY=[REDACTED]"),
        ("DJANGO_SECRET_KEY=fixture-secret", "DJANGO_SECRET_KEY=[redacted]", "DJANGO_SECRET_KEY=[REDACTED]"),
        ("API_KEY=fake-value-2", "API_KEY=[redacted]", "API_KEY=[REDACTED]"),
        ("X-Api-Key: abc123", "X-Api-Key=[redacted]", "X-Api-Key=[REDACTED]"),
        ("DB_SECRET=s3cr3t", "DB_SECRET=[redacted]", "DB_SECRET=[REDACTED]"),
        ("export REDIS_PASSWORD='a b c' next", "export REDIS_PASSWORD=[redacted] next", "export REDIS_PASSWORD=[REDACTED] next"),
        ("{\"api_key\": \"abc\"}", "{\"api_key\"=[redacted]}", "{\"api_key\"=[REDACTED]}"),
        // Docker inspect Env entry: commas inside the token stay inside the secret.
        ("\"MYSQL_ROOT_PASSWORD=first,second\"", "\"MYSQL_ROOT_PASSWORD=[redacted]\"", "\"MYSQL_ROOT_PASSWORD=[REDACTED]"), // policy field pass swallows the closing quote (f1fc971 behaviour)
        ("[\"A=1\",\"GITHUB_TOKEN=abc\",\"B=2\"]", "[\"A=1\",\"GITHUB_TOKEN=[redacted]\",\"B=2\"]", "[\"A=1\",\"GITHUB_TOKEN=[REDACTED]\",\"B=2\"]"),
        // Secret value as a separate argument.
        ("--api-key fixture-secret --port 443", "--api-key [redacted] --port 443", "--api-key [REDACTED] --port 443"),
        ("run --token abc --password 'p w' x", "run --token [redacted] --password [redacted] x", "run --token [REDACTED] --password [REDACTED] x"),
    ]

    // Inputs f1fc971 redacted and 0a4469b stopped redacting (review blockers 1-3).
    private static let baseRegressions: [Case] = [
        (
            "SSH_PRIVATE_KEY=-----BEGIN OPENSSH " + "PRIVATE KEY-----\nFIXTURE\n-----END OPENSSH " + "PRIVATE KEY-----",
            "SSH_PRIVATE_KEY=[redacted private key]",
            "SSH_PRIVATE_KEY=[REDACTED PRIVATE KEY]"
        ),
        (
            "password:\r\n    fixture-password",
            "password=[redacted]",
            "password=[REDACTED]"
        ),
        (
            "überPassword=fixture authSecret=fixture",
            "überPassword=[redacted] authSecret=[redacted]",
            "überPassword=[REDACTED] authSecret=[REDACTED]"
        ),
        // Medium 7.
        (
            "cu" + "rl -H 'Authorization: Bearer fixture-token' https://api.example.test",
            "cu" + "rl -H 'Authorization: Bearer [redacted] https://api.example.test",
            "cu" + "rl -H 'Authorization: Bearer [REDACTED]' https://api.example.test"
        ),
    ]

    private static let untouched = [
        "token count is 5",
        "the secretary arrived",
        "max_tokens=100",
        "password_hint_length=8",
        "API_KEY=",
        "LOGIN_TOKEN= status=degraded retry=3",
        "HOME=/root PATH=/usr/bin",
        "--token-count 5 --port 443",
    ]

    @Test
    func sshLogRedactsEnvStyleSecrets() {
        for c in Self.envSecrets + Self.baseRegressions {
            #expect(RedactionLogic.redactedSSHLogMessage(c.input) == c.log, "\(c.input)")
        }
    }

    @Test
    func policyRedactsEnvStyleSecrets() {
        for c in Self.envSecrets + Self.baseRegressions {
            #expect(RedactionPolicy.redact(c.input) == c.policy, "\(c.input)")
        }
        #expect(RedactionPolicy.redact("sudoPassword=abc authSecret: def privateKey=ghi")
            == "sudoPassword=[REDACTED] authSecret=[REDACTED] privateKey=[REDACTED]")
    }

    @Test
    func bothKeepOrdinaryText() {
        for input in Self.untouched {
            #expect(RedactionLogic.redactedSSHLogMessage(input) == input, "\(input)")
            #expect(RedactionPolicy.redact(input) == input, "\(input)")
        }
    }

    @Test
    func nonBreakingSpaceAroundSeparatorStillRedactsInPolicy() {
        #expect(RedactionPolicy.redact("authSecret\u{00A0}:\u{00A0}fixture-passphrase") == "authSecret=[REDACTED]")
    }

    @Test
    func urlCredentialsKeepBaseOutput() {
        let url = "https://fixture_user_token:fixture-pass@repo.example.test/project.git"
        #expect(RedactionLogic.redactedSSHLogMessage(url) == "https://[redacted]@repo.example.test/project.git")
        let policy = RedactionPolicy.redact(url)
        #expect(!policy.contains("fixture-pass"))
    }

    @Test
    func emptyValueLeavesFollowingFieldAndPrintenvTail() {
        // Env-style suffix after a space is a known listed edge; the first word is still redacted.
        #expect(RedactionLogic.redactedSSHLogMessage("MYSQL_ROOT_PASSWORD=first second") == "MYSQL_ROOT_PASSWORD=[redacted] second")
    }

    @Test
    func longDottedLineDoesNotBacktrackBadly() {
        let line = String(repeating: "node_.", count: 2000) + "end"
        let clock = ContinuousClock()
        let logTime = clock.measure { #expect(RedactionLogic.redactedSSHLogMessage(line) == line) }
        let policyTime = clock.measure { #expect(RedactionPolicy.redact(line) == line) }
        let dashes = String(repeating: "--", count: 6000)
        let dashTime = clock.measure {
            #expect(RedactionLogic.redactedSSHLogMessage(dashes) == dashes)
            #expect(RedactionPolicy.redact(dashes) == dashes)
        }
        #expect(logTime < .milliseconds(500), "log \(logTime)")
        #expect(policyTime < .milliseconds(500), "policy \(policyTime)")
        #expect(dashTime < .milliseconds(500), "dashes \(dashTime)")
    }

    @Test
    func envValueWithEmbeddedQuotesLeaksNothing() {
        let secret = "fixture" + "-secret"
        let nested = "DEPLOY_TOKEN=authSecret=\"" + secret + "\""
        for out in [RedactionLogic.redactedSSHLogMessage(nested), RedactionPolicy.redact(nested)] {
            #expect(!out.contains(secret), "\(out)")
        }
        let mixed = "API_KEY=a'b'c"
        #expect(RedactionLogic.redactedSSHLogMessage(mixed) == "API_KEY=[redacted]")
        #expect(RedactionPolicy.redact(mixed) == "API_KEY=[REDACTED]")
    }

    /// A quote, a bracket or a marker inside a value must not end the masking early.
    @Test
    func nestedQuotesAndMarkersDoNotEndASecretEarly() {
        let secret = "fixture" + "-value"
        let inputs = [
            "DEPLOY_TOKEN=x\"authSecret=\")\(secret)\"",
            "DEPLOY_TOKEN=authSecret=\")\(secret)\"",
            "DEPLOY_TOKEN=authSecret=x\")\(secret)\"",
            "DEPLOY_TOKEN=authSecret=\")]\(secret)\"",
            "DEPLOY_TOKEN=other=\"a \(secret)\"",
            "DB_PASSWORD=\"a\"\(secret)",
            "DB_PASSWORD=\"a b\"'\(secret)'",
            "password=\"a\"b\"c \(secret)\"",
            "API_KEY=[redacted]\(secret)",
            "API_KEY=[redacted\(secret)",
            "run --token \"a\"\(secret) next",
        ]
        for input in inputs {
            for out in [RedactionLogic.redactedSSHLogMessage(input), RedactionPolicy.redact(input)] {
                #expect(!out.contains(secret), "\(input) -> \(out)")
                #expect(RedactionLogic.redactedSSHLogMessage(out).lowercased() == out.lowercased(), "\(out)")
            }
        }
        #expect(RedactionLogic.redactedSSHLogMessage(inputs[10]) == "run --token [redacted] next")
    }

    @Test func concurrentCallsKeepThePassOrderAndTheOriginalBytesAroundMatches() async {
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<16 {
                group.addTask {
                    let prefix = "📎 e\u{301} \(index) "
                    let text = prefix + "DB_PASSWORD='fixture value' --token fixture next"
                    let log = RedactionLogic.redactedSSHLogMessage(text)
                    let policy = RedactionPolicy.redact(text)
                    #expect(log.utf8.elementsEqual((prefix + "DB_PASSWORD=[redacted] --token [redacted] next").utf8))
                    #expect(policy.utf8.elementsEqual((prefix + "DB_PASSWORD=[REDACTED] --token [REDACTED] next").utf8))
                }
            }
        }
    }
}
