// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0
// Added by MAGRATHEAN UK LTD for Nodex, 2026, from the copy that it wrote for Termex.

import Crypto
@testable import NIOSSH
import XCTest

final class AESCTRTests: XCTestCase {
    private func generateKeys(macKeySize: Int) -> NIOSSHSessionKeys {
        let macKeyBits = SymmetricKeySize(bitCount: macKeySize * 8)
        return NIOSSHSessionKeys(initialInboundIV: .init(randomBytes: 16),
                                 initialOutboundIV: .init(randomBytes: 16),
                                 inboundEncryptionKey: SymmetricKey(size: .bits256),
                                 outboundEncryptionKey: SymmetricKey(size: .bits256),
                                 inboundMACKey: SymmetricKey(size: macKeyBits),
                                 outboundMACKey: SymmetricKey(size: macKeyBits))
    }

    /// A short MAC key would still make a MAC, just one that no other implementation accepts.
    func testMACKeyMustHaveTheSizeOfTheScheme() throws {
        XCTAssertThrowsError(try AES256CTRSHA512TransportProtection(initialKeys: self.generateKeys(macKeySize: 32), mac: nil)) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, .invalidKeySize)
        }

        let protection = try AES256CTRSHA512TransportProtection(initialKeys: self.generateKeys(macKeySize: 64), mac: nil)
        XCTAssertThrowsError(try protection.updateKeys(self.generateKeys(macKeySize: 32))) { error in
            XCTAssertEqual((error as? NIOSSHError)?.type, .invalidKeySize)
        }
        XCTAssertNoThrow(try protection.updateKeys(self.generateKeys(macKeySize: 64)))
    }
}
