import Foundation
import NIOCore
import NIOFoundationCompat
@preconcurrency import NIOSSH
import SSHPlatformCrypto

public struct RSAKeyMaterial: Sendable, Hashable {
    public let modulus: Data
    public let publicExponent: Data
    public let privateExponent: Data?
    public let prime1: Data?
    public let prime2: Data?
    public let coefficient: Data?

    public init(
        modulus: Data,
        publicExponent: Data,
        privateExponent: Data? = nil,
        prime1: Data? = nil,
        prime2: Data? = nil,
        coefficient: Data? = nil
    ) {
        self.modulus = modulus
        self.publicExponent = publicExponent
        self.privateExponent = privateExponent
        self.prime1 = prime1
        self.prime2 = prime2
        self.coefficient = coefficient
    }

    var publicNumbers: RSAPublicNumbers { RSAPublicNumbers(modulus: modulus, exponent: publicExponent) }

    /// The same numbers without leading zero bytes, so that a length says how large a number is.
    var withoutLeadingZeros: RSAKeyMaterial {
        func trimmed(_ data: Data) -> Data { Data(data.drop(while: { $0 == 0 })) }
        return RSAKeyMaterial(
            modulus: trimmed(modulus),
            publicExponent: trimmed(publicExponent),
            privateExponent: privateExponent.map(trimmed),
            prime1: prime1.map(trimmed),
            prime2: prime2.map(trimmed),
            coefficient: coefficient.map(trimmed)
        )
    }
}

/// The server's RSA host key is shorter or longer than the app can check.
struct UnsupportedHostKeySize: Error {
    let bytes: Int
}

public enum RSAKeySupport {
    /// 256 bytes, so also a "2048-bit" key that lacks a few bits. Shorter keys are no longer safe.
    static let minimumModulusBytes = (RSAPKCS1.supportedModulusBits.lowerBound + 7) / 8
    static let maximumModulusBytes = RSAPKCS1.supportedModulusBits.upperBound / 8

    /// The order is the preference for a server's host key. SHA-1 comes last: only a server that knows nothing else
    /// proves its key with it.
    public static func registerAlgorithms() {
        NIOSSHAlgorithms.register(
            publicKey: RSAPublicKey<RSASHA512Algorithm>.self,
            signature: RSASignature<RSASHA512Algorithm>.self)
        NIOSSHAlgorithms.register(
            publicKey: RSAPublicKey<RSASHA256Algorithm>.self,
            signature: RSASignature<RSASHA256Algorithm>.self)
        NIOSSHAlgorithms.register(
            publicKey: RSAPublicKey<RSASHA1Algorithm>.self,
            signature: RSASignature<RSASHA1Algorithm>.self)
    }

    /// What sign-in offers for an RSA key. No SHA-1 (`ssh-rsa`) signature: the server alone would decide whether
    /// it gets one, and OpenSSH has refused it by default since 8.8.
    public static func privateKeys(from material: RSAKeyMaterial) -> [NIOSSHPrivateKey] {
        [
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA512Algorithm>(material: material)),
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA256Algorithm>(material: material)),
        ]
    }

    public static func preferredPrivateKey(from material: RSAKeyMaterial) -> NIOSSHPrivateKey {
        NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA1Algorithm>(material: material))
    }

    /// Whether the key signs and its own public half accepts the signature: false for numbers that do not
    /// belong together.
    static func canSign(_ material: RSAKeyMaterial) -> Bool {
        let probe = Data("nodex".utf8)
        guard let signature = try? rsaSign(data: probe, material: material, algorithm: RSASHA256Algorithm.self)
        else { return false }
        return rsaVerify(data: probe, signature: signature, material: material, algorithm: RSASHA256Algorithm.self)
    }
}

enum RSAKeySupportError: Error {
    case invalidKey
    case missingPrivateComponents
    case keyTooSmall
}

private protocol RSAAlgorithm {
    static var publicKeyPrefix: String { get }
    static var signaturePrefix: String { get }
    static var hash: RSAPKCS1.Hash { get }
}

private enum RSASHA1Algorithm: RSAAlgorithm {
    static let publicKeyPrefix = "ssh-rsa"
    static let signaturePrefix = "ssh-rsa"
    static let hash = RSAPKCS1.Hash.sha1
}

private enum RSASHA256Algorithm: RSAAlgorithm {
    static let publicKeyPrefix = "rsa-sha2-256"
    static let signaturePrefix = "rsa-sha2-256"
    static let hash = RSAPKCS1.Hash.sha256
}

private enum RSASHA512Algorithm: RSAAlgorithm {
    static let publicKeyPrefix = "rsa-sha2-512"
    static let signaturePrefix = "rsa-sha2-512"
    static let hash = RSAPKCS1.Hash.sha512
}

private struct RSASignature<Algorithm: RSAAlgorithm>: NIOSSHSignatureProtocol, Sendable, Hashable {
    static var signaturePrefix: String { Algorithm.signaturePrefix }
    let rawRepresentation: Data

    init<D: DataProtocol>(rawRepresentation: D) {
        self.rawRepresentation = Data(rawRepresentation)
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        buffer.writeSSHString(rawRepresentation)
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSASignature<Algorithm> {
        guard let signature = buffer.readSSHString() else {
            throw RSAKeySupportError.invalidKey
        }
        return RSASignature(rawRepresentation: signature)
    }
}

private struct RSAPublicKey<Algorithm: RSAAlgorithm>: NIOSSHPublicKeyProtocol, Sendable, Hashable {
    static var publicKeyPrefix: String { Algorithm.publicKeyPrefix }
    /// RFC 8332: the key itself is encoded as ssh-rsa whatever signs with it.
    static var publicKeyBlobPrefix: String { RSASHA1Algorithm.publicKeyPrefix }
    let material: RSAKeyMaterial

    var rawRepresentation: Data {
        var buffer = ByteBuffer()
        _ = buffer.writeMPInt(material.publicExponent)
        _ = buffer.writeMPInt(material.modulus)
        return buffer.readData(length: buffer.readableBytes) ?? Data()
    }

    init(material: RSAKeyMaterial) {
        self.material = material
    }

    func isValidSignature<D: DataProtocol>(_ signature: NIOSSHSignatureProtocol, for data: D)
        -> Bool
    {
        // RFC 8332: an ssh-rsa key can verify rsa-sha2-256 and rsa-sha2-512 signatures.
        // Try all RSA algorithm variants, not just our own.
        if let sig = signature as? RSASignature<Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: Algorithm.self)
        }
        if let sig = signature as? RSASignature<RSASHA256Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: RSASHA256Algorithm.self)
        }
        if let sig = signature as? RSASignature<RSASHA512Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: RSASHA512Algorithm.self)
        }
        if let sig = signature as? RSASignature<RSASHA1Algorithm> {
            return rsaVerify(data: Data(data), signature: sig.rawRepresentation, material: material, algorithm: RSASHA1Algorithm.self)
        }
        return false
    }

    func write(to buffer: inout ByteBuffer) -> Int {
        var written = 0
        written += buffer.writeMPInt(material.publicExponent)
        written += buffer.writeMPInt(material.modulus)
        return written
    }

    static func read(from buffer: inout ByteBuffer) throws -> RSAPublicKey<Algorithm> {
        guard let publicExponent = buffer.readSSHString(),
            let modulus = buffer.readSSHString()
        else {
            throw RSAKeySupportError.invalidKey
        }
        // Said here: the check of the signature could only answer no, which reads as a wrong key.
        let size = modulus.drop(while: { $0 == 0 }).count
        guard (RSAKeySupport.minimumModulusBytes...RSAKeySupport.maximumModulusBytes).contains(size) else {
            throw UnsupportedHostKeySize(bytes: size)
        }
        return RSAPublicKey(
            material: RSAKeyMaterial(modulus: modulus, publicExponent: publicExponent))
    }
}

private struct RSAPrivateKey<Algorithm: RSAAlgorithm>: NIOSSHPrivateKeyProtocol, Sendable {
    static var keyPrefix: String { Algorithm.signaturePrefix }
    let material: RSAKeyMaterial

    var publicKey: NIOSSHPublicKeyProtocol {
        RSAPublicKey<Algorithm>(material: material)
    }

    func signature<D: DataProtocol>(for data: D) throws -> NIOSSHSignatureProtocol {
        let signature = try rsaSign(
            data: Data(data),
            material: material,
            algorithm: Algorithm.self
        )
        return RSASignature<Algorithm>(rawRepresentation: signature)
    }
}

private func rsaSign<Algorithm: RSAAlgorithm>(
    data: Data,
    material: RSAKeyMaterial,
    algorithm: Algorithm.Type
) throws -> Data {
    guard let privateExponent = material.privateExponent,
        let prime1 = material.prime1,
        let prime2 = material.prime2,
        let coefficient = material.coefficient
    else {
        throw RSAKeySupportError.missingPrivateComponents
    }

    guard material.modulus.count >= RSAKeySupport.minimumModulusBytes else {
        throw RSAKeySupportError.keyTooSmall
    }

    let key = RSAPrivateNumbers(
        publicNumbers: material.publicNumbers, privateExponent: privateExponent,
        prime1: prime1, prime2: prime2, coefficient: coefficient)
    return try RSAPKCS1.signature(for: data, hash: Algorithm.hash, key: key)
}

private func rsaVerify<Algorithm: RSAAlgorithm>(
    data: Data,
    signature: Data,
    material: RSAKeyMaterial,
    algorithm: Algorithm.Type
) -> Bool {
    guard material.modulus.count >= RSAKeySupport.minimumModulusBytes else { return false }
    return RSAPKCS1.isValid(signature, for: data, hash: Algorithm.hash, key: material.publicNumbers)
}

private func encodeMPInt(_ data: Data) -> Data {
    // One scan past the leading zero bytes (keeping the last byte of an all-zero value), never a removeFirst loop.
    let significant = data.drop(while: { $0 == 0 })
    var bytes = [UInt8](significant.isEmpty ? data.suffix(1) : significant)
    if let first = bytes.first, first & 0x80 != 0 {
        bytes.insert(0, at: 0)
    }
    return Data(bytes)
}

extension ByteBuffer {
    fileprivate mutating func writeSSHString(_ data: Data) -> Int {
        var length = UInt32(data.count).bigEndian
        let lengthBytes = withUnsafeBytes(of: &length) { Data($0) }
        writeBytes(lengthBytes)
        writeBytes(data)
        return 4 + data.count
    }

    fileprivate mutating func readSSHString() -> Data? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readData(length: Int(length))
    }

    fileprivate mutating func writeMPInt(_ data: Data) -> Int {
        writeSSHString(encodeMPInt(data))
    }
}
