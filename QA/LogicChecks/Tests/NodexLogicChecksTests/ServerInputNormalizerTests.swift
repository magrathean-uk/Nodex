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
}
