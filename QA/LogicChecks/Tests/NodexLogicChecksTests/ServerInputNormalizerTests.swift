import Testing
@testable import NodexLogicChecks

struct ServerInputNormalizerTests {
    @Test func hostNormalizationStripsSchemeWhitespaceAndPath() {
        #expect(ServerInputNormalizerLogic.host("  ssh://example.com/metrics  ") == "example.com")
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
