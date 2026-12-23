import Testing
@testable import NodexLogicChecks

struct ServerInputNormalizerTests {
    @Test func hostNormalizationStripsSchemeUserPortAndPath() {
        #expect(
            ServerInputNormalizerLogic.host("  ssh://alice@example.com:2222/metrics  ")
                == "example.com"
        )
    }

    @Test func hostNormalizationStripsBareUserPrefix() {
        #expect(ServerInputNormalizerLogic.host("alice@example.com") == "example.com")
    }

    @Test func hostNormalizationUnwrapsBracketedIPv6() {
        #expect(
            ServerInputNormalizerLogic.host("ssh://alice@[2001:db8::1]:2222")
                == "2001:db8::1"
        )
    }

    /// Only the single colon before a port that is still missing goes; "::" ends a valid address.
    @Test func trailingColonGoesOnlyBeforeAMissingPort() {
        #expect(ServerInputNormalizerLogic.host("example.com:") == "example.com")
        #expect(ServerInputNormalizerLogic.host("2001:db8::") == "2001:db8::")
        #expect(ServerInputNormalizerLogic.host("[2001:db8::]:2222") == "2001:db8::")
    }

    /// The name of an ssh:// link lands in the username field, so the password of the link must not come with it.
    @Test func passwordInALinkIsNotPartOfTheUsername() {
        let components = ServerInputNormalizerLogic.connectionComponents(from: "ssh://alice:secret@example.com:2222")
        #expect(components.username == "alice")
        #expect(components.host == "example.com")
        #expect(components.port == 2222)
    }

    @Test func pastedSSHURLExtractsHostUsernameAndPort() {
        let components = ServerInputNormalizerLogic.connectionComponents(
            from: " ssh://alice@example.com:2222/var/log "
        )
        #expect(components.host == "example.com")
        #expect(components.username == "alice")
        #expect(components.port == 2222)
    }

    @Test func bracketedIPv6PreservesAddressAndPort() {
        let components = ServerInputNormalizerLogic.connectionComponents(
            from: "ssh://root@[2001:db8::7]:2201"
        )
        #expect(components.host == "2001:db8::7")
        #expect(components.username == "root")
        #expect(components.port == 2201)
    }

    @Test func plainUserAtHostWithoutPortParsesUsername() {
        let components = ServerInputNormalizerLogic.connectionComponents(from: "deploy@node-01.internal")
        #expect(components.host == "node-01.internal")
        #expect(components.username == "deploy")
        #expect(components.port == nil)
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

    @Test func emptyInputReturnsEmptyComponents() {
        let components = ServerInputNormalizerLogic.connectionComponents(from: "")
        #expect(components.host == "")
        #expect(components.username == nil)
        #expect(components.port == nil)
    }

    @Test func plainHostnameWithoutSchemeOrUser() {
        let components = ServerInputNormalizerLogic.connectionComponents(from: "example.com")
        #expect(components.host == "example.com")
        #expect(components.username == nil)
        #expect(components.port == nil)
    }

    @Test func hostnameWithPortOnly() {
        let components = ServerInputNormalizerLogic.connectionComponents(from: "example.com:2222")
        #expect(components.host == "example.com")
        #expect(components.username == nil)
        #expect(components.port == 2222)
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
