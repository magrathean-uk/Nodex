import Testing
@testable import NodexCore

struct RedactionLogicTests {
    private static let envSecrets: [(input: String, expected: String)] = [
        ("MYSQL_ROOT_PASSWORD=hunter2", "MYSQL_ROOT_PASSWORD=[redacted]"),
        ("GITHUB_TOKEN=fake-value-1", "GITHUB_TOKEN=[redacted]"),
        ("AWS_SECRET_ACCESS_KEY=not-a-real-value", "AWS_SECRET_ACCESS_KEY=[redacted]"),
        ("API_KEY=fake-value-2", "API_KEY=[redacted]"),
        ("X-Api-Key: abc123", "X-Api-Key=[redacted]"),
        ("DB_SECRET=s3cr3t", "DB_SECRET=[redacted]"),
        ("export REDIS_PASSWORD='a b c' next", "export REDIS_PASSWORD=[redacted] next"),
        ("{\"api_key\": \"abc\"}", "{\"api_key\"=[redacted]}"),
    ]

    private static let untouched = [
        "token count is 5",
        "the secretary arrived",
        "max_tokens=100",
        "password_hint_length=8",
        "API_KEY=",
        "TOKEN= \nnext line",
        "HOME=/root PATH=/usr/bin",
    ]

    @Test
    func sshLogRedactsEnvStyleSecrets() {
        for (input, expected) in Self.envSecrets {
            #expect(RedactionLogic.redactedSSHLogMessage(input) == expected, "\(input)")
        }
    }

    @Test
    func sshLogKeepsOrdinaryText() {
        for input in Self.untouched {
            #expect(RedactionLogic.redactedSSHLogMessage(input) == input, "\(input)")
        }
    }

    @Test
    func policyRedactsEnvStyleSecrets() {
        for (input, expected) in Self.envSecrets {
            #expect(RedactionPolicy.redact(input) == expected.replacingOccurrences(of: "[redacted]", with: "[REDACTED]"), "\(input)")
        }
        #expect(RedactionPolicy.redact("sudoPassword=abc authSecret: def privateKey=ghi")
            == "sudoPassword=[REDACTED] authSecret=[REDACTED] privateKey=[REDACTED]")
    }

    @Test
    func policyKeepsOrdinaryText() {
        for input in Self.untouched {
            #expect(RedactionPolicy.redact(input) == input, "\(input)")
        }
    }
}
