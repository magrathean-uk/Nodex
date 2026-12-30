#if canImport(CryptoKit) && compiler(>=6.2)
import Crypto
import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing

struct DenyHybridAuth: NIOSSHServerUserAuthenticationDelegate {
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .all }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) { responsePromise.succeed(.failure) }
}

/// Accepts every sign-in and remembers that one was asked for.
struct AcceptAndRecordHybridAuth: NIOSSHServerUserAuthenticationDelegate {
    let wasAsked = NIOLockedValueBox(false)
    var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .all }
    func requestReceived(request: NIOSSHUserAuthenticationRequest, responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
        wasAsked.withLockedValue { $0 = true }
        responsePromise.succeed(.success)
    }
}

/// The hybrid exchange needs macOS 26. The package runs from macOS 15, where `@available` makes a test count as
/// skipped; a guard that returns would count it as passed.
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
