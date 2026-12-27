// Copyright 2026 MAGRATHEAN UK LTD.
// SPDX-License-Identifier: Apache-2.0

import Foundation

#if canImport(Security)
import Security
#else
import Crypto
import CryptoExtras
#endif

/// The numbers of a public RSA key, big-endian; leading zero bytes do not matter.
public struct RSAPublicNumbers: Sendable, Hashable {
    public let modulus: Data
    public let exponent: Data

    public init(modulus: Data, exponent: Data) {
        self.modulus = modulus
        self.exponent = exponent
    }
}

/// The numbers of a private RSA key as an OpenSSH key file holds them.
public struct RSAPrivateNumbers: Sendable {
    public let publicNumbers: RSAPublicNumbers
    public let privateExponent: Data
    public let prime1: Data
    public let prime2: Data
    /// The inverse of `prime2` modulo `prime1`.
    public let coefficient: Data

    public init(publicNumbers: RSAPublicNumbers, privateExponent: Data, prime1: Data, prime2: Data, coefficient: Data) {
        self.publicNumbers = publicNumbers
        self.privateExponent = privateExponent
        self.prime1 = prime1
        self.prime2 = prime2
        self.coefficient = coefficient
    }
}

/// RSA signatures with PKCS#1 v1.5 padding, the only ones that SSH has (RFC 4253, RFC 8332).
public enum RSAPKCS1 {
    public enum Hash: Sendable, CaseIterable { case sha1, sha256, sha512 }

    public enum Failure: Error {
        /// The size of the modulus is outside `supportedModulusBits`.
        case unsupportedKeySize
        /// The numbers are not an RSA key, or do not belong together.
        case invalidKey
        case signingFailed
    }

    /// Shorter keys are no longer safe, and Security makes no key from a longer modulus. The range starts at 2041 bits,
    /// the shortest modulus of 256 bytes, because some programs, old PuTTYgen versions among them, made "2048-bit" keys
    /// that lack a bit or more. CryptoExtras, which serves Linux here, takes none of those.
    #if canImport(Security)
    public static let supportedModulusBits = 2041...8192
    #else
    public static let supportedModulusBits = 2048...8192
    #endif

    /// The signature, as long as the modulus. It is checked against the public numbers first: one made from numbers that
    /// do not belong together never leaves, because it could give the private key away.
    public static func signature(for message: Data, hash: Hash, key: RSAPrivateNumbers) throws -> Data {
        let (modulus, exponent) = try checked(key.publicNumbers)
        let secrets = [key.privateExponent, key.prime1, key.prime2, key.coefficient].map(BigNumber.significant)
        guard secrets.allSatisfy({ !$0.isEmpty && $0.count <= modulus.count }),
            secrets[1] != [1], secrets[2] != [1],
            BigNumber.product(secrets[1], secrets[2]) == modulus
        else { throw Failure.invalidKey }
        func signature(_ secrets: [[UInt8]]) throws -> Data {
            let signature = try sign(message, hash, modulus: modulus, exponent: exponent, secrets: secrets)
            guard isValid(signature, for: message, hash: hash, key: key.publicNumbers) else { throw Failure.signingFailed }
            return signature
        }
        do { return try signature(secrets) } catch {
            // OpenPGP keeps the inverse of the first prime modulo the second one, and a converted key may still have it.
            // It belongs to the same primes in the other order.
            guard let other = try? signature([secrets[0], secrets[2], secrets[1], secrets[3]]) else { throw error }
            return other
        }
    }

    public static func isValid(_ signature: Data, for message: Data, hash: Hash, key: RSAPublicNumbers) -> Bool {
        guard let (modulus, exponent) = try? checked(key), signature.count == modulus.count else { return false }
        return verify(signature, message, hash, modulus: modulus, exponent: exponent)
    }

    /// The rules BoringSSL has for a public key: an odd modulus, and an odd exponent from 3 up to 33 bits. Security takes
    /// even ones, 1 and an exponent as long as the modulus, which lets a server make a check slow.
    private static func checked(_ key: RSAPublicNumbers) throws -> (modulus: [UInt8], exponent: [UInt8]) {
        let modulus = BigNumber.significant(key.modulus)
        let exponent = BigNumber.significant(key.exponent)
        guard supportedModulusBits.contains(BigNumber.bitCount(modulus)) else { throw Failure.unsupportedKeySize }
        guard BigNumber.isOdd(modulus), BigNumber.isOdd(exponent), (2...33).contains(BigNumber.bitCount(exponent))
        else { throw Failure.invalidKey }
        return (modulus, exponent)
    }
}

#if canImport(Security)
extension RSAPKCS1.Hash {
    fileprivate var algorithm: SecKeyAlgorithm {
        switch self {
        case .sha1: .rsaSignatureMessagePKCS1v15SHA1
        case .sha256: .rsaSignatureMessagePKCS1v15SHA256
        case .sha512: .rsaSignatureMessagePKCS1v15SHA512
        }
    }
}

extension RSAPKCS1 {
    private static func sign(
        _ message: Data, _ hash: Hash, modulus: [UInt8], exponent: [UInt8], secrets: [[UInt8]]
    ) throws -> Data {
        // Security signs with the two CRT exponents, which an OpenSSH key file leaves out.
        let exponent1 = BigNumber.remainder(secrets[0], dividingBy: BigNumber.decrementingOdd(secrets[1]))
        let exponent2 = BigNumber.remainder(secrets[0], dividingBy: BigNumber.decrementingOdd(secrets[2]))
        let numbers = [[0], modulus, exponent, secrets[0], secrets[1], secrets[2], exponent1, exponent2, secrets[3]]
        guard let key = makeKey(numbers, class: kSecAttrKeyClassPrivate) else { throw Failure.invalidKey }
        guard let signature = SecKeyCreateSignature(key, hash.algorithm, message as CFData, nil) else {
            throw Failure.signingFailed
        }
        return signature as Data
    }

    private static func verify(_ signature: Data, _ message: Data, _ hash: Hash, modulus: [UInt8], exponent: [UInt8]) -> Bool {
        guard let key = makeKey([modulus, exponent], class: kSecAttrKeyClassPublic) else { return false }
        return SecKeyVerifySignature(key, hash.algorithm, message as CFData, signature as CFData, nil)
    }

    /// A key in memory from its PKCS#1 form: a SEQUENCE of INTEGERs. Nothing enters the Keychain.
    private static func makeKey(_ numbers: [[UInt8]], class keyClass: CFString) -> SecKey? {
        let body = numbers.flatMap { number in
            // An INTEGER is signed, so a set top bit needs a zero byte before it.
            element(0x02, number.first.map { $0 < 0x80 } == true ? number : [0] + number)
        }
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: keyClass] as CFDictionary
        return SecKeyCreateWithData(Data(element(0x30, body)) as CFData, attributes, nil)
    }

    private static func element(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
        guard content.count >= 0x80 else { return [tag, UInt8(content.count)] + content }
        let length = BigNumber.significant(withUnsafeBytes(of: UInt64(content.count).bigEndian) { Data($0) })
        return [tag, 0x80 | UInt8(length.count)] + length + content
    }
}
#else
extension RSAPKCS1 {
    private static func sign(
        _ message: Data, _ hash: Hash, modulus: [UInt8], exponent: [UInt8], secrets: [[UInt8]]
    ) throws -> Data {
        guard let key = try? _RSA.Signing.PrivateKey(n: modulus, e: exponent, d: secrets[0], p: secrets[1], q: secrets[2])
        else { throw Failure.invalidKey }
        do {
            switch hash {
            case .sha1:
                return try key.signature(for: Insecure.SHA1.hash(data: message), padding: .insecurePKCS1v1_5).rawRepresentation
            case .sha256: return try key.signature(for: SHA256.hash(data: message), padding: .insecurePKCS1v1_5).rawRepresentation
            case .sha512: return try key.signature(for: SHA512.hash(data: message), padding: .insecurePKCS1v1_5).rawRepresentation
            }
        } catch { throw Failure.signingFailed }
    }

    private static func verify(_ signature: Data, _ message: Data, _ hash: Hash, modulus: [UInt8], exponent: [UInt8]) -> Bool {
        guard let key = try? _RSA.Signing.PublicKey(n: modulus, e: exponent) else { return false }
        let signature = _RSA.Signing.RSASignature(rawRepresentation: signature)
        return switch hash {
        case .sha1: key.isValidSignature(signature, for: Insecure.SHA1.hash(data: message), padding: .insecurePKCS1v1_5)
        case .sha256: key.isValidSignature(signature, for: SHA256.hash(data: message), padding: .insecurePKCS1v1_5)
        case .sha512: key.isValidSignature(signature, for: SHA512.hash(data: message), padding: .insecurePKCS1v1_5)
        }
    }
}
#endif
