import Testing
@testable import NodexLogicChecks

struct ServerInputNormalizerTests {
    @Test(arguments: [
        // Only the single colon before a port that is still missing goes; "::" ends a valid address.
        ("example.com:", .init(host: "example.com", username: nil, port: nil)),
        ("2001:db8::", .init(host: "2001:db8::", username: nil, port: nil)),
        ("[2001:db8::]:2222", .init(host: "2001:db8::", username: nil, port: 2222)),
        // The name of an ssh:// link lands in the username field, so the password of the link must not come with it.
        ("ssh://alice:secret@example.com:2222", .init(host: "example.com", username: "alice", port: 2222)),
        // Pasted SSH URL with spaces and a path
        (" ssh://alice@example.com:2222/var/log ", .init(host: "example.com", username: "alice", port: 2222)),
        // Bracketed IPv6 keeps address and port
        ("ssh://root@[2001:db8::7]:2201", .init(host: "2001:db8::7", username: "root", port: 2201)),
        // user@host without a port
        ("deploy@node-01.internal", .init(host: "node-01.internal", username: "deploy", port: nil)),
        // Empty input
        ("", .init(host: "", username: nil, port: nil)),
        // Host name alone, and with a port only
        ("example.com", .init(host: "example.com", username: nil, port: nil)),
        ("example.com:2222", .init(host: "example.com", username: nil, port: 2222)),
    ] as [(String, ServerInputConnectionComponentsLogic)])
    func connectionComponentsTable(input: String, expected: ServerInputConnectionComponentsLogic) {
        #expect(ServerInputNormalizerLogic.connectionComponents(from: input) == expected)
        #expect(ServerInputNormalizerLogic.host(input) == expected.host)
    }

    @Test func usernameNormalizationTrimsWhitespace() {
        #expect(ServerInputNormalizerLogic.username("  root\n") == "root")
    }

    @Test func displayNameFallsBackToHost() {
        #expect(ServerInputNormalizerLogic.displayName("   ", fallbackHost: "srv-01") == "srv-01")
    }

    @Test func sanitizedPortClampsHighValues() {
        let result = ServerInputNormalizerLogic.sanitizedPort(from: "70000", fallback: 22)
        #expect(result.port == 65_535)
        #expect(result.text == "65535")
    }

    @Test func sanitizedPortPreservesBlankInputAsBlankText() {
        let result = ServerInputNormalizerLogic.sanitizedPort(from: "  ", fallback: 2222)
        #expect(result.port == 2222)
        #expect(result.text.isEmpty)
    }

    @Test func clampedPortBoundsToValidRange() {
        #expect(ServerInputNormalizerLogic.clampedPort(0) == 1)
        #expect(ServerInputNormalizerLogic.clampedPort(-100) == 1)
        #expect(ServerInputNormalizerLogic.clampedPort(.min) == 1)
        #expect(ServerInputNormalizerLogic.clampedPort(1) == 1)
        #expect(ServerInputNormalizerLogic.clampedPort(22) == 22)
        #expect(ServerInputNormalizerLogic.clampedPort(65_535) == 65_535)
        #expect(ServerInputNormalizerLogic.clampedPort(65_536) == 65_535)
        #expect(ServerInputNormalizerLogic.clampedPort(.max) == 65_535)
    }

    @Test func sanitizedPortStripsNonDigitCharacters() {
        // User pastes "22/tcp" or "22 (custom)" — non-digits filtered out,
        // numeric prefix kept.
        let r1 = ServerInputNormalizerLogic.sanitizedPort(from: "22/tcp", fallback: 22)
        #expect(r1.port == 22)
        let r2 = ServerInputNormalizerLogic.sanitizedPort(from: " 2222 (alt) ", fallback: 22)
        #expect(r2.port == 2222)
    }

    @Test func displayNamePreservesNonEmptyInput() {
        #expect(
            ServerInputNormalizerLogic.displayName("Production DB", fallbackHost: "db.example")
                == "Production DB"
        )
        #expect(
            ServerInputNormalizerLogic.displayName("  trimmed  ", fallbackHost: "fallback")
                == "trimmed"
        )
    }
}
