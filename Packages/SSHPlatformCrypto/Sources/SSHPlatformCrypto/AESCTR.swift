// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import Foundation

#if canImport(Darwin)
import CommonCrypto
#else
import Crypto
import CryptoExtras
#endif

/// AES in counter mode with the 128-bit big-endian counter that SSH uses (RFC 4344). Encryption and decryption are the
/// same operation.
public enum AESCTR {
    public enum Failure: Error { case invalidKeySize, invalidCounterSize, cipherFailed }

    /// - Parameters:
    ///   - key: 16, 24 or 32 bytes.
    ///   - counterBlock: the 16 bytes of the first counter value.
    public static func apply(
        to input: some Collection<UInt8>, key: some ContiguousBytes, counterBlock: some Collection<UInt8>
    ) throws -> [UInt8] {
        let input = Array(input)
        let counterBlock = Array(counterBlock)
        guard counterBlock.count == 16 else { throw Failure.invalidCounterSize }
        guard [16, 24, 32].contains(key.withUnsafeBytes({ $0.count })) else { throw Failure.invalidKeySize }

        #if canImport(Darwin)
        // CommonCrypto counts in the low 64 bits only and drops the carry, so the blocks after a wrap are a run of their own.
        let (high, low) = (integer(counterBlock[..<8]), integer(counterBlock[8...]))
        let blocksToWrap = 0 &- low  // 0: a whole 2^64 blocks
        let blocks = UInt64((input.count + 15) / 16)
        guard blocksToWrap != 0, blocks > blocksToWrap else {
            return try run(input[...], key: key, counterBlock: counterBlock)
        }
        let split = Int(blocksToWrap) * 16
        let next = bytes(high &+ 1) + [UInt8](repeating: 0, count: 8)
        return try run(input[..<split], key: key, counterBlock: counterBlock)
            + run(input[split...], key: key, counterBlock: next)
        #else
        guard !input.isEmpty else { return [] }
        let nonce = try AES._CTR.Nonce(nonceBytes: counterBlock)
        return Array(try AES._CTR.encrypt(input, using: SymmetricKey(data: key), nonce: nonce))
        #endif
    }

    #if canImport(Darwin)
    private static func integer(_ bytes: ArraySlice<UInt8>) -> UInt64 {
        bytes.reduce(0) { $0 << 8 | UInt64($1) }
    }

    private static func bytes(_ value: UInt64) -> [UInt8] {
        (0..<8).map { UInt8(truncatingIfNeeded: value >> (56 - 8 * $0)) }
    }

    private static func run(_ input: ArraySlice<UInt8>, key: some ContiguousBytes, counterBlock: [UInt8]) throws -> [UInt8] {
        guard !input.isEmpty else { return [] }
        var cryptor: CCCryptorRef?
        var status = key.withUnsafeBytes { key in
            CCCryptorCreateWithMode(
                CCOperation(kCCEncrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES), CCPadding(ccNoPadding),
                counterBlock, key.baseAddress, key.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
        }
        guard status == kCCSuccess, let cryptor else { throw Failure.cipherFailed }
        defer { CCCryptorRelease(cryptor) }
        let output = [UInt8](unsafeUninitializedCapacity: input.count) { output, count in
            status = input.withUnsafeBytes { input in
                CCCryptorUpdate(cryptor, input.baseAddress, input.count, output.baseAddress, output.count, &count)
            }
        }
        // Counter mode is a stream: every byte comes out of the one update.
        guard status == kCCSuccess, output.count == input.count else { throw Failure.cipherFailed }
        return output
    }
    #endif
}
