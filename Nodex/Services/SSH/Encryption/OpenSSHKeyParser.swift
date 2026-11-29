import CommonCrypto
import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
@preconcurrency import NIOSSH

public enum OpenSSHKeyParserError: LocalizedError {
    case invalidFormat
    case unsupportedCipher
    case invalidKeyType
    case invalidKeyData
    case encryptedKeyUnsupported

    public var errorDescription: String? {
        switch self {
        case .invalidFormat:
            return "Invalid OpenSSH private key format."
        case .unsupportedCipher:
            return "Unsupported OpenSSH key cipher."
        case .invalidKeyType:
            return "Unsupported key type in OpenSSH key."
        case .invalidKeyData:
            return "OpenSSH key data is invalid."
        case .encryptedKeyUnsupported:
            return "Passphrase required for encrypted OpenSSH keys."
        }
    }
}

public struct OpenSSHPublicKeyInfo: Sendable {
    public let type: String
    public let data: Data

    public init(type: String, data: Data) {
        self.type = type
        self.data = data
    }
}

public struct OpenSSHPrivateKeyParser {
    public static func parse(_ data: Data, passphrase: String?) throws -> NIOSSHPrivateKey {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try parse(text, passphrase: passphrase)
    }

    public static func parse(_ text: String, passphrase: String?) throws -> NIOSSHPrivateKey {
        let parsed = try parseKeyMaterial(from: text, passphrase: passphrase)
        return preferredPrivateKey(from: parsed)
    }

    public static func parseKeyVariants(_ data: Data, passphrase: String?) throws
        -> [NIOSSHPrivateKey]
    {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try parseKeyVariants(text, passphrase: passphrase)
    }

    public static func parseKeyVariants(_ text: String, passphrase: String?) throws
        -> [NIOSSHPrivateKey]
    {
        let parsed = try parseKeyMaterial(from: text, passphrase: passphrase)
        return privateKeys(from: parsed)
    }

    public static func publicKeyInfo(_ data: Data) throws -> OpenSSHPublicKeyInfo {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try publicKeyInfo(text)
    }

    public static func publicKeyInfo(_ text: String) throws -> OpenSSHPublicKeyInfo {
        let header = try parseHeader(from: text)
        guard header.publicKeys.count == 1,
            let publicKeyData = header.publicKeys.first
        else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        guard let keyType = readKeyType(from: publicKeyData) else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        return OpenSSHPublicKeyInfo(type: keyType, data: publicKeyData)
    }

    public static func isEncrypted(_ data: Data) throws -> Bool {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try isEncrypted(text)
    }

    public static func isEncrypted(_ text: String) throws -> Bool {
        let header = try parseHeader(from: text)
        return header.cipherName != "none"
    }

    private enum ParsedKeyMaterial {
        case ed25519(Curve25519.Signing.PrivateKey)
        case ecdsaP256(P256.Signing.PrivateKey)
        case ecdsaP384(P384.Signing.PrivateKey)
        case ecdsaP521(P521.Signing.PrivateKey)
        case rsa(RSAKeyMaterial)
    }

    private struct OpenSSHKeyHeader {
        let cipherName: String
        let kdfName: String
        let kdfOptions: Data
        let publicKeys: [Data]
        let privateKeyData: Data
    }

    private struct CipherInfo {
        let name: String
        let keyLength: Int
        let ivLength: Int

        static func info(for name: String) -> CipherInfo? {
            switch name {
            case "aes128-ctr":
                return CipherInfo(name: name, keyLength: 16, ivLength: 16)
            case "aes256-ctr":
                return CipherInfo(name: name, keyLength: 32, ivLength: 16)
            default:
                return nil
            }
        }
    }

    private struct BcryptOptions {
        let salt: Data
        let rounds: UInt32
    }

    private static func parseHeader(from text: String) throws -> OpenSSHKeyHeader {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        let base64Payload =
            trimmed
            .replacingOccurrences(of: "-----BEGIN OPENSSH PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "-----END OPENSSH PRIVATE KEY-----", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")

        guard let raw = Data(base64Encoded: base64Payload) else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        var buffer = ByteBuffer(data: raw)
        guard buffer.readString(length: "openssh-key-v1".utf8.count) == "openssh-key-v1",
            buffer.readInteger(as: UInt8.self) == 0x00
        else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let cipherName = buffer.readSSHStringAsString(),
            let kdfName = buffer.readSSHStringAsString(),
            let kdfOptions = buffer.readSSHString()
        else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        guard let numberOfKeys = buffer.readInteger(as: UInt32.self), numberOfKeys > 0 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        var publicKeys: [Data] = []
        publicKeys.reserveCapacity(Int(numberOfKeys))
        for _ in 0..<numberOfKeys {
            guard let publicKey = buffer.readSSHString() else {
                throw OpenSSHKeyParserError.invalidFormat
            }
            publicKeys.append(publicKey)
        }

        guard let privateKeyData = buffer.readSSHString() else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        return OpenSSHKeyHeader(
            cipherName: cipherName,
            kdfName: kdfName,
            kdfOptions: kdfOptions,
            publicKeys: publicKeys,
            privateKeyData: privateKeyData
        )
    }

    private static func parseBcryptOptions(from data: Data) throws -> BcryptOptions {
        var buffer = ByteBuffer(data: data)
        guard let salt = buffer.readSSHString(),
            let rounds = buffer.readInteger(as: UInt32.self)
        else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return BcryptOptions(salt: salt, rounds: rounds)
    }

    private static func aesCTRDecrypt(_ data: Data, key: Data, iv: Data) throws -> Data {
        guard iv.count == kCCBlockSizeAES128 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        var cryptor: CCCryptorRef?
        let status = key.withUnsafeBytes { keyBytes in
            iv.withUnsafeBytes { ivBytes in
                CCCryptorCreateWithMode(
                    CCOperation(kCCDecrypt),
                    CCMode(kCCModeCTR),
                    CCAlgorithm(kCCAlgorithmAES128),
                    CCPadding(ccNoPadding),
                    ivBytes.baseAddress,
                    keyBytes.baseAddress,
                    key.count,
                    nil,
                    0,
                    0,
                    CCModeOptions(kCCModeOptionCTR_BE),
                    &cryptor
                )
            }
        }

        guard status == kCCSuccess, let cryptor else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        defer { CCCryptorRelease(cryptor) }

        var output = Data(count: data.count + kCCBlockSizeAES128)
        let outputCapacity = output.count
        var outputLength = 0
        let updateStatus = output.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                CCCryptorUpdate(
                    cryptor,
                    inBytes.baseAddress,
                    data.count,
                    outBytes.baseAddress,
                    outputCapacity,
                    &outputLength
                )
            }
        }

        guard updateStatus == kCCSuccess else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        var finalLength = 0
        let remainingCapacity = outputCapacity - outputLength
        let finalStatus = output.withUnsafeMutableBytes { outBytes in
            CCCryptorFinal(
                cryptor,
                outBytes.baseAddress?.advanced(by: outputLength),
                remainingCapacity,
                &finalLength
            )
        }

        guard finalStatus == kCCSuccess else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        output.count = outputLength + finalLength
        return output
    }

    private static func readKeyType(from publicKeyData: Data) -> String? {
        var buffer = ByteBuffer(data: publicKeyData)
        return buffer.readSSHStringAsString()
    }

    private static func parseKeyMaterial(from text: String, passphrase: String?) throws
        -> ParsedKeyMaterial
    {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // Handle traditional PEM formats (SEC1, PKCS#1 and PKCS#8) before the OpenSSH path.
        if trimmed.contains("BEGIN EC PRIVATE KEY") || trimmed.contains("BEGIN PRIVATE KEY") {
            if let key = parseECPEMKeyMaterial(from: trimmed) {
                return key
            }
            if trimmed.contains("BEGIN EC PRIVATE KEY") {
                throw OpenSSHKeyParserError.invalidFormat
            }
        }
        if trimmed.contains("BEGIN RSA PRIVATE KEY") || trimmed.contains("BEGIN PRIVATE KEY") {
            return try parseRSAPEMKeyMaterial(from: trimmed)
        }

        var privateKeyBuffer = try parsePrivateKeyBuffer(from: text, passphrase: passphrase)
        guard let keyType = privateKeyBuffer.readSSHStringAsString() else {
            throw OpenSSHKeyParserError.invalidKeyType
        }

        switch keyType {
        case "ssh-ed25519":
            return .ed25519(try parseEd25519Key(from: &privateKeyBuffer))
        case "ecdsa-sha2-nistp256":
            return try parseECDSAKey(from: &privateKeyBuffer, curve: .p256)
        case "ecdsa-sha2-nistp384":
            return try parseECDSAKey(from: &privateKeyBuffer, curve: .p384)
        case "ecdsa-sha2-nistp521":
            return try parseECDSAKey(from: &privateKeyBuffer, curve: .p521)
        case "ssh-rsa":
            return .rsa(try parseRSAKey(from: &privateKeyBuffer))
        default:
            throw OpenSSHKeyParserError.invalidKeyType
        }
    }

    private static func parsePrivateKeyBuffer(from text: String, passphrase: String?) throws
        -> ByteBuffer
    {
        let header = try parseHeader(from: text)
        if header.cipherName != "none", passphrase == nil {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        guard header.publicKeys.count == 1 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        let privateKeyData: Data
        switch header.cipherName {
        case "none":
            guard header.kdfName == "none" else {
                throw OpenSSHKeyParserError.unsupportedCipher
            }
            privateKeyData = header.privateKeyData
        default:
            guard let cipher = CipherInfo.info(for: header.cipherName),
                header.kdfName == "bcrypt"
            else {
                throw OpenSSHKeyParserError.unsupportedCipher
            }
            guard let passphrase else {
                throw OpenSSHKeyParserError.encryptedKeyUnsupported
            }

            let options = try parseBcryptOptions(from: header.kdfOptions)
            let passwordData = Data(passphrase.utf8)
            let keyMaterial = try BcryptKDF.deriveKey(
                password: passwordData,
                salt: options.salt,
                rounds: options.rounds,
                length: cipher.keyLength + cipher.ivLength
            )
            let key = Data(keyMaterial.prefix(cipher.keyLength))
            let iv = Data(keyMaterial.suffix(cipher.ivLength))
            privateKeyData = try aesCTRDecrypt(
                header.privateKeyData,
                key: key,
                iv: iv
            )
        }

        var privateKeyBuffer = ByteBuffer(data: privateKeyData)

        guard let check1 = privateKeyBuffer.readInteger(as: UInt32.self),
            let check2 = privateKeyBuffer.readInteger(as: UInt32.self),
            check1 == check2
        else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        return privateKeyBuffer
    }

    private static func privateKeys(from parsed: ParsedKeyMaterial) -> [NIOSSHPrivateKey] {
        switch parsed {
        case .ed25519(let key):
            return [NIOSSHPrivateKey(ed25519Key: key)]
        case .ecdsaP256(let key):
            return [NIOSSHPrivateKey(p256Key: key)]
        case .ecdsaP384(let key):
            return [NIOSSHPrivateKey(p384Key: key)]
        case .ecdsaP521(let key):
            return [NIOSSHPrivateKey(p521Key: key)]
        case .rsa(let material):
            return RSAKeySupport.privateKeys(from: material)
        }
    }

    private static func preferredPrivateKey(from parsed: ParsedKeyMaterial) -> NIOSSHPrivateKey {
        switch parsed {
        case .ed25519(let key):
            return NIOSSHPrivateKey(ed25519Key: key)
        case .ecdsaP256(let key):
            return NIOSSHPrivateKey(p256Key: key)
        case .ecdsaP384(let key):
            return NIOSSHPrivateKey(p384Key: key)
        case .ecdsaP521(let key):
            return NIOSSHPrivateKey(p521Key: key)
        case .rsa(let material):
            return RSAKeySupport.preferredPrivateKey(from: material)
        }
    }

    private static func parseEd25519Key(from buffer: inout ByteBuffer) throws
        -> Curve25519.Signing.PrivateKey
    {
        guard buffer.readSSHString() != nil,
            let privateKeyData = buffer.readSSHString()
        else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        guard privateKeyData.count >= 32 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        let seed = Data(privateKeyData.prefix(32))
        return try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    }

    fileprivate enum ECDSACurve {
        case p256
        case p384
        case p521

        var curveName: String {
            switch self {
            case .p256: return "nistp256"
            case .p384: return "nistp384"
            case .p521: return "nistp521"
            }
        }

        var keySize: Int {
            switch self {
            case .p256: return 32
            case .p384: return 48
            case .p521: return 66
            }
        }
    }

    private static func parseECDSAKey(from buffer: inout ByteBuffer, curve: ECDSACurve) throws
        -> ParsedKeyMaterial
    {
        guard let curveName = buffer.readSSHStringAsString(), curveName == curve.curveName else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        guard buffer.readSSHString() != nil,
            let privateKeyMPInt = buffer.readSSHString()
        else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        let raw = normalizeBigInt(privateKeyMPInt, to: curve.keySize)

        switch curve {
        case .p256:
            return .ecdsaP256(try P256.Signing.PrivateKey(rawRepresentation: raw))
        case .p384:
            return .ecdsaP384(try P384.Signing.PrivateKey(rawRepresentation: raw))
        case .p521:
            return .ecdsaP521(try P521.Signing.PrivateKey(rawRepresentation: raw))
        }
    }

    private static func parseRSAKey(from buffer: inout ByteBuffer) throws -> RSAKeyMaterial {
        guard let modulus = buffer.readSSHString(),
            let publicExponent = buffer.readSSHString(),
            let privateExponent = buffer.readSSHString(),
            let coefficient = buffer.readSSHString(),
            let prime1 = buffer.readSSHString(),
            let prime2 = buffer.readSSHString()
        else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        return RSAKeyMaterial(
            modulus: modulus,
            publicExponent: publicExponent,
            privateExponent: privateExponent,
            prime1: prime1,
            prime2: prime2,
            coefficient: coefficient
        )
    }

    fileprivate static func normalizeBigInt(_ data: Data, to size: Int) -> Data {
        var bytes = [UInt8](data)
        while bytes.first == 0 && bytes.count > 1 {
            bytes.removeFirst()
        }
        if bytes.count < size {
            let padding = Array(repeating: UInt8(0), count: size - bytes.count)
            bytes = padding + bytes
        }
        return Data(bytes.prefix(size))
    }

    // MARK: - Traditional PEM EC key parsing (SEC1 and PKCS#8)

    /// Unencrypted EC keys on the curves NIOSSH supports (P-256, P-384, P-521). Named-curve keys
    /// go through CryptoKit. Keys CryptoKit refuses, SEC1 with explicit curve parameters (macOS
    /// `ssh-keygen -m PEM`) or an unpadded scalar (LibreSSL P-521), are rebuilt from the scalar
    /// and accepted only when the embedded public key matches it on that curve.
    private static func parseECPEMKeyMaterial(from pem: String) -> ParsedKeyMaterial? {
        if let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) { return .ecdsaP256(key) }
        if let key = try? P384.Signing.PrivateKey(pemRepresentation: pem) { return .ecdsaP384(key) }
        if let key = try? P521.Signing.PrivateKey(pemRepresentation: pem) { return .ecdsaP521(key) }

        guard !pem.contains("ENCRYPTED") else { return nil }
        let b64 = pem.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-----") }
            .joined()
        // The PKCS#8 wrapper is algorithm-agnostic: its OCTET STRING holds the SEC1 key.
        guard let der = Data(base64Encoded: b64),
            let sec1 = pem.contains("BEGIN PRIVATE KEY") ? extractPKCS8RSAInner(der) : der,
            let (scalar, point) = sec1Components(sec1)
        else {
            return nil
        }
        func padded(to size: Int) -> Data? {
            scalar.count <= size ? Data(repeating: 0, count: size - scalar.count) + scalar : nil
        }
        if let raw = padded(to: 32), let key = try? P256.Signing.PrivateKey(rawRepresentation: raw),
            key.publicKey.x963Representation == point
        {
            return .ecdsaP256(key)
        }
        if let raw = padded(to: 48), let key = try? P384.Signing.PrivateKey(rawRepresentation: raw),
            key.publicKey.x963Representation == point
        {
            return .ecdsaP384(key)
        }
        if let raw = padded(to: 66), let key = try? P521.Signing.PrivateKey(rawRepresentation: raw),
            key.publicKey.x963Representation == point
        {
            return .ecdsaP521(key)
        }
        return nil
    }

    /// SEC1 ECPrivateKey: SEQUENCE { INTEGER 1, OCTET STRING scalar, [0] params, [1] BIT STRING point }.
    private static func sec1Components(_ der: Data) -> (scalar: Data, point: Data)? {
        let der = Data(der)
        var idx = 0
        guard derReadTag(&idx, der) == 0x30 else { return nil }
        _ = derReadLength(&idx, der)
        guard (try? derReadInteger(&idx, der)) == Data([1]), derReadTag(&idx, der) == 0x04 else {
            return nil
        }
        let scalarLength = derReadLength(&idx, der)
        guard idx + scalarLength <= der.count else { return nil }
        let scalar = der.subdata(in: idx..<idx + scalarLength)
        idx += scalarLength
        while idx < der.count {
            let tag = derReadTag(&idx, der)
            let length = derReadLength(&idx, der)
            guard idx + length <= der.count else { return nil }
            if tag == 0xA1 {
                guard derReadTag(&idx, der) == 0x03 else { return nil }
                let bitsLength = derReadLength(&idx, der)
                guard bitsLength > 1, idx + bitsLength <= der.count, der[idx] == 0 else { return nil }
                return (scalar, der.subdata(in: idx + 1..<idx + bitsLength))
            }
            idx += length
        }
        return nil
    }

    // MARK: - Traditional PEM RSA key parsing (PKCS#1 and PKCS#8)

    private static func parseRSAPEMKeyMaterial(from text: String) throws -> ParsedKeyMaterial {
        // Reject encrypted traditional PEM keys early.
        if text.contains("Proc-Type") && text.contains("ENCRYPTED") {
            throw OpenSSHKeyParserError.encryptedKeyUnsupported
        }

        let b64 = text.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-----") }
            .joined()
        guard let der = Data(base64Encoded: b64) else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        let pkcs1DER: Data
        if text.contains("BEGIN PRIVATE KEY") && !text.contains("BEGIN RSA PRIVATE KEY") {
            // PKCS#8 wraps the PKCS#1 blob in an OCTET STRING.
            guard let inner = extractPKCS8RSAInner(der) else {
                throw OpenSSHKeyParserError.invalidKeyData
            }
            pkcs1DER = inner
        } else {
            pkcs1DER = der
        }

        return .rsa(try parsePKCS1RSA(pkcs1DER))
    }

    /// Parses a PKCS#1 RSA DER blob into `RSAKeyMaterial`.
    private static func parsePKCS1RSA(_ der: Data) throws -> RSAKeyMaterial {
        var idx = 0

        guard derReadTag(&idx, der) == 0x30 else { throw OpenSSHKeyParserError.invalidKeyData }
        _ = derReadLength(&idx, der)

        // version must be 0
        let version = try derReadInteger(&idx, der)
        guard version.count == 1, version[version.startIndex] == 0 else {
            throw OpenSSHKeyParserError.invalidKeyData
        }

        let n = try derReadInteger(&idx, der)
        let e = try derReadInteger(&idx, der)
        let d = try derReadInteger(&idx, der)
        let p = try derReadInteger(&idx, der)
        let q = try derReadInteger(&idx, der)
        _ = try derReadInteger(&idx, der)  // exponent1 (d mod p-1) — unused
        _ = try derReadInteger(&idx, der)  // exponent2 (d mod q-1) — unused
        let coeff = try derReadInteger(&idx, der)

        return RSAKeyMaterial(
            modulus: n,
            publicExponent: e,
            privateExponent: d,
            prime1: p,
            prime2: q,
            coefficient: coeff
        )
    }

    /// Extracts the inner PKCS#1 DER blob from a PKCS#8 SEQUENCE.
    /// PKCS#8 structure: SEQUENCE { INTEGER version, SEQUENCE AlgorithmId, OCTET STRING key }
    private static func extractPKCS8RSAInner(_ der: Data) -> Data? {
        var idx = 0
        guard derReadTag(&idx, der) == 0x30 else { return nil }
        _ = derReadLength(&idx, der)
        // Skip version INTEGER (value 0)
        guard derReadTag(&idx, der) == 0x02 else { return nil }
        let versionLen = derReadLength(&idx, der)
        idx += versionLen
        // Skip AlgorithmIdentifier SEQUENCE
        guard derReadTag(&idx, der) == 0x30 else { return nil }
        let algLen = derReadLength(&idx, der)
        idx += algLen
        // OCTET STRING containing the PKCS#1 blob
        guard derReadTag(&idx, der) == 0x04 else { return nil }
        let octetLen = derReadLength(&idx, der)
        guard idx + octetLen <= der.count else { return nil }
        return Data(der[idx..<idx + octetLen])
    }

    @discardableResult
    private static func derReadTag(_ idx: inout Int, _ data: Data) -> UInt8? {
        guard idx < data.count else { return nil }
        defer { idx += 1 }
        return data[data.index(data.startIndex, offsetBy: idx)]
    }

    private static func derReadLength(_ idx: inout Int, _ data: Data) -> Int {
        guard idx < data.count else { return 0 }
        let first = Int(data[data.index(data.startIndex, offsetBy: idx)])
        idx += 1
        if first < 0x80 { return first }
        let numBytes = first & 0x7F
        var length = 0
        for _ in 0..<numBytes {
            guard idx < data.count else { return 0 }
            length = (length << 8) | Int(data[data.index(data.startIndex, offsetBy: idx)])
            idx += 1
        }
        return length
    }

    private static func derReadInteger(_ idx: inout Int, _ data: Data) throws -> Data {
        guard idx < data.count,
            data[data.index(data.startIndex, offsetBy: idx)] == 0x02
        else { throw OpenSSHKeyParserError.invalidKeyData }
        idx += 1
        let length = derReadLength(&idx, data)
        guard length > 0, idx + length <= data.count else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        let bytes = Data(data[data.index(data.startIndex, offsetBy: idx)..<data.index(data.startIndex, offsetBy: idx + length)])
        idx += length
        return bytes
    }
}

public enum SSHKeySigner {
    case ed25519(Curve25519.Signing.PrivateKey)
    case ecdsaP256(P256.Signing.PrivateKey)
    case ecdsaP384(P384.Signing.PrivateKey)
    case ecdsaP521(P521.Signing.PrivateKey)
    case rsa(RSAKeyMaterial)

    public func publicKeyBlob() throws -> Data {
        var writer = SSHWireWriter()
        switch self {
        case .ed25519(let key):
            writer.writeString("ssh-ed25519".utf8)
            writer.writeString(key.publicKey.rawRepresentation)
        case .ecdsaP256(let key):
            writer.writeString("ecdsa-sha2-nistp256".utf8)
            writer.writeString("nistp256".utf8)
            writer.writeString(key.publicKey.x963Representation)
        case .ecdsaP384(let key):
            writer.writeString("ecdsa-sha2-nistp384".utf8)
            writer.writeString("nistp384".utf8)
            writer.writeString(key.publicKey.x963Representation)
        case .ecdsaP521(let key):
            writer.writeString("ecdsa-sha2-nistp521".utf8)
            writer.writeString("nistp521".utf8)
            writer.writeString(key.publicKey.x963Representation)
        case .rsa(let material):
            writer.writeString("ssh-rsa".utf8)
            writer.writeString(encodeMPInt(material.publicExponent))
            writer.writeString(encodeMPInt(material.modulus))
        }
        return writer.data
    }

    public func sign(data: Data, rsaAlgorithm: RSAKeyAlgorithm? = nil) throws -> Data {
        var writer = SSHWireWriter()
        switch self {
        case .ed25519(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ssh-ed25519".utf8)
            writer.writeString(signature)
        case .ecdsaP256(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ecdsa-sha2-nistp256".utf8)
            writer.writeString(encodeECDSASignature(signature.rawRepresentation, partSize: 32))
        case .ecdsaP384(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ecdsa-sha2-nistp384".utf8)
            writer.writeString(encodeECDSASignature(signature.rawRepresentation, partSize: 48))
        case .ecdsaP521(let key):
            let signature = try key.signature(for: data)
            writer.writeString("ecdsa-sha2-nistp521".utf8)
            writer.writeString(encodeECDSASignature(signature.rawRepresentation, partSize: 66))
        case .rsa(let material):
            let algorithm = rsaAlgorithm ?? .rsaSha256
            let signature = try RSAKeySupport.sign(
                data: data, material: material, algorithm: algorithm)
            writer.writeString(algorithm.signaturePrefix.utf8)
            writer.writeString(signature)
        }
        return writer.data
    }
}

extension OpenSSHPrivateKeyParser {
    public static func parseSigner(_ data: Data, passphrase: String?) throws -> SSHKeySigner {
        guard let text = String(data: data, encoding: .utf8) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return try parseSigner(text, passphrase: passphrase)
    }

    public static func parseSigner(_ text: String, passphrase: String?) throws -> SSHKeySigner {
        let parsed = try OpenSSHPrivateKeyParser.parseKeyMaterial(
            from: text, passphrase: passphrase)
        switch parsed {
        case .ed25519(let key):
            return .ed25519(key)
        case .ecdsaP256(let key):
            return .ecdsaP256(key)
        case .ecdsaP384(let key):
            return .ecdsaP384(key)
        case .ecdsaP521(let key):
            return .ecdsaP521(key)
        case .rsa(let material):
            return .rsa(material)
        }
    }
}

private func encodeECDSASignature(_ raw: Data, partSize: Int) -> Data {
    let r = raw.prefix(partSize)
    let s = raw.suffix(partSize)
    var writer = SSHWireWriter()
    writer.writeString(encodeMPInt(Data(r)))
    writer.writeString(encodeMPInt(Data(s)))
    return writer.data
}

private func encodeMPInt(_ data: Data) -> Data {
    var bytes = [UInt8](data)
    while bytes.first == 0 && bytes.count > 1 {
        bytes.removeFirst()
    }
    if let first = bytes.first, first & 0x80 != 0 {
        bytes.insert(0, at: 0)
    }
    return Data(bytes)
}

private struct SSHWireWriter {
    private(set) var data = Data()

    mutating func writeUInt32(_ value: UInt32) {
        var bigEndian = value.bigEndian
        data.append(Data(bytes: &bigEndian, count: MemoryLayout<UInt32>.size))
    }

    mutating func writeString<S: Collection>(_ bytes: S) where S.Element == UInt8 {
        writeUInt32(UInt32(bytes.count))
        data.append(contentsOf: bytes)
    }

    mutating func writeString(_ dataValue: Data) {
        writeUInt32(UInt32(dataValue.count))
        data.append(dataValue)
    }
}

extension ByteBuffer {
    fileprivate mutating func readSSHString() -> Data? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readData(length: Int(length))
    }

    fileprivate mutating func readSSHStringAsString() -> String? {
        guard let data = readSSHString() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    fileprivate mutating func readSSHStringBuffer() -> ByteBuffer? {
        guard let length = readInteger(as: UInt32.self) else { return nil }
        return readSlice(length: Int(length)).map { ByteBuffer(buffer: $0) }
    }
}
