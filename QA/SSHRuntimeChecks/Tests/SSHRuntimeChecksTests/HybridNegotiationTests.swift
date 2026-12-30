#if canImport(CryptoKit) && compiler(>=6.2)
@preconcurrency import NIOSSH
import Testing

/// The hybrid exchange is offered from macOS 26 on. The package runs from macOS 15, so the expected list depends on
/// the system.
struct HybridNegotiationTests {
    @Test func defaultPreferenceRetainsClassicalOrder() {
        let config = SSHClientConfiguration(userAuthDelegate: SimplePasswordDelegate(username: "test", password: "test"), serverAuthDelegate: AcceptAnyHostKey())
        let names = config.keyExchangeAlgorithms.flatMap { $0.keyExchangeAlgorithmNames.map(String.init) }
        let classical = ["ecdh-sha2-nistp384", "ecdh-sha2-nistp256", "ecdh-sha2-nistp521", "curve25519-sha256", "curve25519-sha256@libssh.org"]
        if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, *) {
            #expect(names == ["mlkem768x25519-sha256"] + classical)
        } else {
            #expect(names == classical)
        }
    }
}
#endif
