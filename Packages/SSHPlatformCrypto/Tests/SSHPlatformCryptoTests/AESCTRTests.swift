import Crypto
import CryptoExtras
import Foundation
import Testing

import SSHPlatformCrypto

struct AESCTRTests {
    private static func bytes(_ hex: String) -> [UInt8] {
        stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }

    private static let counter = bytes("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
    private static let plaintext = bytes(
        "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e51"
            + "30c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710")

    /// NIST SP 800-38A, F.5.1, F.5.3 and F.5.5.
    @Test(arguments: [
        (
            "2b7e151628aed2a6abf7158809cf4f3c",
            "874d6191b620e3261bef6864990db6ce9806f66b7970fdff8617187bb9fffdff"
                + "5ae4df3edbd5d35e5b4f09020db03eab1e031dda2fbe03d1792170a0f3009cee"
        ),
        (
            "8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b",
            "1abc932417521ca24f2b0459fe7e6e0b090339ec0aa6faefd5ccc2c6f4ce8e94"
                + "1e36b26bd1ebc670d1bd1d665620abf74f78a7f6d29809585a97daec58c6b050"
        ),
        (
            "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4",
            "601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c5"
                + "2b0930daa23de94ce87017ba2d84988ddfc9c58db67aada613c2dd08457941a6"
        ),
    ])
    func matchesTheNISTVectors(key: String, ciphertext: String) throws {
        let key = Data(Self.bytes(key)), ciphertext = Self.bytes(ciphertext)
        #expect(try AESCTR.apply(to: Self.plaintext, key: key, counterBlock: Self.counter) == ciphertext)
        #expect(try AESCTR.apply(to: ciphertext, key: key, counterBlock: Self.counter) == Self.plaintext)
    }

    /// The same bytes as the library that did this before, at every length around a block, and where the counter runs
    /// over its low 32 bits, its low 64 bits (CommonCrypto drops that carry) and all of its 128.
    @Test(arguments: [16, 24, 32])
    func matchesCryptoExtras(keySize: Int) throws {
        let zero = [UInt8](repeating: 0, count: 8), full = [UInt8](repeating: 0xff, count: 8)
        var generator = SystemRandomNumberGenerator()
        func random(_ count: Int) -> [UInt8] { (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) } }
        let counters: [[UInt8]] = [
            zero + zero,
            zero + full,
            full + full,
            zero + Array(full.dropLast()) + [0xfd],
            full + Array(full.dropLast()) + [0xfe],
            random(8) + full,
            random(12) + Array(full.prefix(4)),
            random(16),
        ]
        for counter in counters {
            for length in Array(0...50) + [4_095, 4_096, 35_000] {
                let key = SymmetricKey(data: random(keySize)), input = random(length)
                let expected = try AES._CTR.encrypt(input, using: key, nonce: AES._CTR.Nonce(nonceBytes: counter))
                let output = try AESCTR.apply(to: input, key: key, counterBlock: counter)
                #expect(output == Array(expected), "counter \(counter), length \(length)")
            }
        }
    }

    @Test
    func refusesOtherSizes() {
        for size in [0, 15, 17, 33] {
            #expect(throws: AESCTR.Failure.invalidKeySize) {
                try AESCTR.apply(to: [1], key: Data(count: size), counterBlock: Self.counter)
            }
            #expect(throws: AESCTR.Failure.invalidCounterSize) {
                try AESCTR.apply(to: [1], key: Data(count: 16), counterBlock: [UInt8](repeating: 0, count: size))
            }
        }
    }
}
