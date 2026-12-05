import XCTest
@testable import NIOSSH

final class HybridPreferenceTests: XCTestCase {
    func testEligibleAndIneligibleOffers() {
        func names(_ enabled: Bool) -> [String] {
            SSHKeyExchangeStateMachine.keyExchangeImplementations(hybridEnabled: enabled)
                .flatMap { $0.keyExchangeAlgorithmNames.map(String.init) }
        }
        let classical = ["ecdh-sha2-nistp384", "ecdh-sha2-nistp256", "ecdh-sha2-nistp521", "curve25519-sha256", "curve25519-sha256@libssh.org"]
        XCTAssertEqual(names(false), classical)
        #if canImport(CryptoKit) && compiler(>=6.2)
        if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) {
            XCTAssertEqual(names(true), ["mlkem768x25519-sha256"] + classical)
        } else {
            XCTAssertEqual(names(true), classical)
        }
        #else
        XCTAssertEqual(names(true), classical)
        #endif
    }
}
