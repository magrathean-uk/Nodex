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

    /// ssh-keygen defaults to 16 rounds and users raise it to a few hundred; anything far above that is a
    /// crafted file that would keep the KDF busy for minutes.
    private static let maxBcryptRounds: UInt32 = 1024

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

        guard let numberOfKeys = buffer.readInteger(as: UInt32.self), numberOfKeys == 1 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        var publicKeys: [Data] = []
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
            let rounds = buffer.readInteger(as: UInt32.self),
            (1...maxBcryptRounds).contains(rounds)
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

        // Traditional PEM (SEC1, PKCS#1, PKCS#8) before the OpenSSH path, from its one private-key block.
        if let block = try traditionalPEMBlock(in: trimmed) {
            if block.label != "RSA PRIVATE KEY", let key = parseECPEMKeyMaterial(block) {
                return key
            }
            guard block.label != "EC PRIVATE KEY" else { throw OpenSSHKeyParserError.invalidFormat }
            return try parseRSAPEMKeyMaterial(from: block.pem)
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
        guard let point = buffer.readSSHString(),
            let privateKeyMPInt = buffer.readSSHString()
        else {
            throw OpenSSHKeyParserError.invalidKeyData
        }
        // Sizes first (D64): an uncompressed point is 1 + 2 field elements, a scalar one field element
        // plus the usual leading zero, so a longer field is refused before it is scanned or copied.
        guard point.count <= 1 + 2 * curve.keySize, privateKeyMPInt.count <= curve.keySize + 1 else {
            throw OpenSSHKeyParserError.invalidFormat
        }

        let raw = try normalizeBigInt(privateKeyMPInt, to: curve.keySize)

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

        return try checkedRSAMaterial(RSAKeyMaterial(
            modulus: modulus,
            publicExponent: publicExponent,
            privateExponent: privateExponent,
            prime1: prime1,
            prime2: prime2,
            coefficient: coefficient
        ))
    }

    /// Largest RSA modulus accepted: 16384 bits plus the leading zero of a mpint (D64).
    private static let maxRSAModulusBytes = 16384 / 8 + 1

    /// Refuses an RSA integer longer than the key allows (the modulus beyond 16384 bits; the exponents,
    /// primes and coefficient beyond the modulus' own length), before anything walks or copies it.
    private static func checkedRSAMaterial(_ material: RSAKeyMaterial) throws -> RSAKeyMaterial {
        let limit = material.modulus.count
        let others = [material.publicExponent, material.privateExponent, material.prime1, material.prime2, material.coefficient]
        guard limit <= maxRSAModulusBytes, others.allSatisfy({ ($0?.count ?? 0) <= limit }) else {
            throw OpenSSHKeyParserError.invalidFormat
        }
        return material
    }

    /// The scalar without leading zero bytes, left-padded to `size`; a value that needs more is refused.
    fileprivate static func normalizeBigInt(_ data: Data, to size: Int) throws -> Data {
        let significant = data.drop(while: { $0 == 0 })
        guard significant.count <= size else { throw OpenSSHKeyParserError.invalidFormat }
        return Data(repeating: 0, count: size - significant.count) + significant
    }

    // MARK: - Traditional PEM blocks and EC keys (SEC1 and PKCS#8)

    private struct PEMBlock {
        let label: String
        let lines: [String]  // between BEGIN and END, headers included
        var pem: String { (["-----BEGIN \(label)-----"] + lines + ["-----END \(label)-----"]).joined(separator: "\n") }
        /// The DER body; nil when the block has headers (encrypted PEM) or bad Base64.
        var der: Data? { lines.contains { $0.contains(":") } ? nil : Data(base64Encoded: lines.joined()) }
    }

    /// The file's one SEC1, PKCS#1 or PKCS#8 private-key block, or nil when it has none. Other blocks
    /// are ignored and bodies of separate blocks are never joined; two key blocks of any kind (OpenSSH and
    /// encrypted PKCS#8 included) are refused (D40).
    private static func traditionalPEMBlock(in text: String) throws -> PEMBlock? {
        var found: [PEMBlock] = []
        var keyBlocks = 0
        var open: (label: String, lines: [String])?
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("-----BEGIN "), line.hasSuffix("PRIVATE KEY-----") { keyBlocks += 1 }
            if let block = open {
                if line == "-----END \(block.label)-----" {
                    if ["EC PRIVATE KEY", "PRIVATE KEY", "RSA PRIVATE KEY"].contains(block.label) {
                        found.append(PEMBlock(label: block.label, lines: block.lines))
                    }
                    open = nil
                } else {
                    open?.lines.append(line)
                }
            } else if line.hasPrefix("-----BEGIN "), line.hasSuffix("-----") {
                open = (String(line.dropFirst(11).dropLast(5)), [])
            }
        }
        guard keyBlocks <= 1 else { throw OpenSSHKeyParserError.invalidFormat }
        return found.first
    }

    /// Unencrypted EC keys on the curves NIOSSH supports, read only by CryptoKit. CryptoKit does not check
    /// the curve the key declares, so the curve is read where the structure declares it (SEC1 [0], PKCS#8
    /// AlgorithmIdentifier parameters; never searched for in the payload) and only that curve's
    /// initialiser is tried. Absent or explicit parameters, another curve, any other structure and keys
    /// CryptoKit refuses (LibreSSL's short P-521 scalars) are refused (D39, D40).
    private static func parseECPEMKeyMaterial(_ block: PEMBlock) -> ParsedKeyMaterial? {
        guard let der = block.der,
            let curve = block.label == "EC PRIVATE KEY" ? sec1Curve(der) : pkcs8ECCurve(der)
        else { return nil }
        switch curve {
        case p256CurveOID:
            return (try? P256.Signing.PrivateKey(pemRepresentation: block.pem)).map { .ecdsaP256($0) }
        case p384CurveOID:
            return (try? P384.Signing.PrivateKey(pemRepresentation: block.pem)).map { .ecdsaP384($0) }
        case p521CurveOID:
            return (try? P521.Signing.PrivateKey(pemRepresentation: block.pem)).map { .ecdsaP521($0) }
        default:
            return nil
        }
    }

    /// SEC1 SEQUENCE { INTEGER 1, OCTET STRING, [0] OID OPTIONAL, [1] OPTIONAL }: its [0] curve, else the
    /// one PKCS#8 declared (`inherited`); both present must agree. nil for any other structure.
    private static func sec1Curve(_ der: Data, inherited: Data? = nil) -> Data? {
        var end = 0, idx = 0, inner = 0
        guard let key = derElement(&end, der, tag: 0x30), end == der.count,
            derElement(&idx, key, tag: 0x02) == Data([1]), derElement(&idx, key, tag: 0x04) != nil
        else { return nil }
        var curve = inherited
        if let parameters = derElement(&idx, key, tag: 0xA0) {
            guard let declared = derElement(&inner, parameters, tag: 0x06), inner == parameters.count,
                inherited == nil || inherited == declared
            else { return nil }
            curve = declared
        }
        _ = derElement(&idx, key, tag: 0xA1)  // the public key, which CryptoKit reads
        return idx == key.count ? curve : nil
    }

    /// PKCS#8 SEQUENCE { INTEGER, SEQUENCE { OID id-ecPublicKey, OID curve }, OCTET STRING (SEC1), ... }.
    private static func pkcs8ECCurve(_ der: Data) -> Data? {
        var end = 0, idx = 0, inner = 0
        guard let info = derElement(&end, der, tag: 0x30), end == der.count, derElement(&idx, info, tag: 0x02) != nil,
            let algorithm = derElement(&idx, info, tag: 0x30), derElement(&inner, algorithm, tag: 0x06) == ecPublicKeyOID,
            let curve = derElement(&inner, algorithm, tag: 0x06), inner == algorithm.count,
            let key = derElement(&idx, info, tag: 0x04)
        else { return nil }
        return sec1Curve(key, inherited: curve)
    }

    // Object identifier contents: prime256v1, secp384r1, secp521r1, id-ecPublicKey.
    private static let p256CurveOID = Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07])
    private static let p384CurveOID = Data([0x2B, 0x81, 0x04, 0x00, 0x22])
    private static let p521CurveOID = Data([0x2B, 0x81, 0x04, 0x00, 0x23])
    private static let ecPublicKeyOID = Data([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01])
    private static let rsaEncryptionOID: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]

    // MARK: - Traditional PEM RSA key parsing (PKCS#1 and PKCS#8)

    private static func parseRSAPEMKeyMaterial(from text: String) throws -> ParsedKeyMaterial {
        // Encrypted traditional PEM cannot be read with a passphrase here; it gets the conversion hint.
        if text.contains("Proc-Type") && text.contains("ENCRYPTED") {
            throw OpenSSHKeyParserError.invalidFormat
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
            // PKCS#8 wraps the PKCS#1 blob in an OCTET STRING; other algorithms (Ed25519) are unsupported.
            guard let inner = extractPKCS8RSAInner(der) else {
                throw OpenSSHKeyParserError.invalidFormat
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

        // Every field is read inside the SEQUENCE's declared end (low 7).
        guard let der = derElement(&idx, der, tag: 0x30) else { throw OpenSSHKeyParserError.invalidKeyData }
        idx = 0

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

        return try checkedRSAMaterial(RSAKeyMaterial(
            modulus: n,
            publicExponent: e,
            privateExponent: d,
            prime1: p,
            prime2: q,
            coefficient: coeff
        ))
    }

    /// Extracts the inner PKCS#1 DER blob from a PKCS#8 SEQUENCE, or nil when it is not RSA.
    /// PKCS#8 structure: SEQUENCE { INTEGER version, SEQUENCE AlgorithmId, OCTET STRING key }
    private static func extractPKCS8RSAInner(_ der: Data) -> Data? {
        var idx = 0
        guard let der = derElement(&idx, der, tag: 0x30) else { return nil }
        idx = 0
        // Skip version INTEGER (value 0)
        guard derReadTag(&idx, der) == 0x02, let versionLen = derReadLength(&idx, der) else { return nil }
        idx += versionLen
        // AlgorithmIdentifier SEQUENCE: rsaEncryption only
        guard derReadTag(&idx, der) == 0x30, let algLen = derReadLength(&idx, der),
            der.dropFirst(idx).prefix(algLen).starts(with: rsaEncryptionOID)
        else { return nil }
        idx += algLen
        // OCTET STRING containing the PKCS#1 blob
        guard derReadTag(&idx, der) == 0x04, let octetLen = derReadLength(&idx, der) else { return nil }
        return Data(der[idx..<idx + octetLen])
    }

    /// The contents of the element at `idx` when it has `tag` (nil, nothing read, otherwise), never past
    /// `data`'s end, so a caller reading inside it stays inside the element's declared end (D40).
    private static func derElement(_ idx: inout Int, _ data: Data, tag: UInt8) -> Data? {
        var next = idx
        guard derReadTag(&next, data) == tag, let length = derReadLength(&next, data) else { return nil }
        idx = next + length
        return Data([UInt8](data.dropFirst(next).prefix(length)))
    }

    @discardableResult
    private static func derReadTag(_ idx: inout Int, _ data: Data) -> UInt8? {
        guard idx < data.count else { return nil }
        defer { idx += 1 }
        return data[data.index(data.startIndex, offsetBy: idx)]
    }

    /// A DER length that fits in the bytes after it, or nil, so hostile lengths throw instead of trapping.
    private static func derReadLength(_ idx: inout Int, _ data: Data) -> Int? {
        guard let first = derReadTag(&idx, data) else { return nil }
        var length = Int(first)
        if first >= 0x80 {
            guard (1...4).contains(first & 0x7F) else { return nil }
            length = 0
            for _ in 0..<(first & 0x7F) {
                guard let byte = derReadTag(&idx, data) else { return nil }
                length = length << 8 | Int(byte)
            }
        }
        return length <= data.count - idx ? length : nil
    }

    private static func derReadInteger(_ idx: inout Int, _ data: Data) throws -> Data {
        guard idx < data.count,
            data[data.index(data.startIndex, offsetBy: idx)] == 0x02
        else { throw OpenSSHKeyParserError.invalidKeyData }
        idx += 1
        guard let length = derReadLength(&idx, data), length > 0, idx + length <= data.count else {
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
    // One scan past the leading zero bytes (keeping the last byte of an all-zero value), never a removeFirst loop.
    let significant = data.drop(while: { $0 == 0 })
    var bytes = [UInt8](significant.isEmpty ? data.suffix(1) : significant)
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
