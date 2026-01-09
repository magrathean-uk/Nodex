import Crypto
import Foundation
import NIOCore
import NIOFoundationCompat
@preconcurrency import NIOSSH
import Security

public enum RSAKeyAlgorithm: Sendable {
    case sshRsa
    case rsaSha256
    case rsaSha512

    var signaturePrefix: String {
        switch self {
        case .sshRsa:
            return "ssh-rsa"
        case .rsaSha256:
            return "rsa-sha2-256"
        case .rsaSha512:
            return "rsa-sha2-512"
        }
    }
}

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
}

public enum RSAKeySupport {
    public static func registerAlgorithms() {
        NIOSSHAlgorithms.register(
            publicKey: RSAPublicKey<RSASHA1Algorithm>.self,
            signature: RSASignature<RSASHA1Algorithm>.self)
        NIOSSHAlgorithms.register(
            publicKey: RSAPublicKey<RSASHA256Algorithm>.self,
            signature: RSASignature<RSASHA256Algorithm>.self)
        NIOSSHAlgorithms.register(
            publicKey: RSAPublicKey<RSASHA512Algorithm>.self,
            signature: RSASignature<RSASHA512Algorithm>.self)
    }

    public static func privateKeys(from material: RSAKeyMaterial) -> [NIOSSHPrivateKey] {
        [
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA512Algorithm>(material: material)),
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA256Algorithm>(material: material)),
            NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA1Algorithm>(material: material)),
        ]
    }

    public static func preferredPrivateKey(from material: RSAKeyMaterial) -> NIOSSHPrivateKey {
        NIOSSHPrivateKey(custom: RSAPrivateKey<RSASHA1Algorithm>(material: material))
    }

    public static func sign(data: Data, material: RSAKeyMaterial, algorithm: RSAKeyAlgorithm) throws
        -> Data
    {
        switch algorithm {
        case .sshRsa:
            return try rsaSign(data: data, material: material, algorithm: RSASHA1Algorithm.self)
        case .rsaSha256:
            return try rsaSign(data: data, material: material, algorithm: RSASHA256Algorithm.self)
        case .rsaSha512:
            return try rsaSign(data: data, material: material, algorithm: RSASHA512Algorithm.self)
        }
    }

    public static func verify(
        signature: Data,
        data: Data,
        material: RSAKeyMaterial,
        algorithm: RSAKeyAlgorithm
    ) -> Bool {
        switch algorithm {
        case .sshRsa:
            return rsaVerify(
                data: data,
                signature: signature,
                material: material,
                algorithm: RSASHA1Algorithm.self
            )
        case .rsaSha256:
            return rsaVerify(
                data: data,
                signature: signature,
                material: material,
                algorithm: RSASHA256Algorithm.self
            )
        case .rsaSha512:
            return rsaVerify(
                data: data,
                signature: signature,
                material: material,
                algorithm: RSASHA512Algorithm.self
            )
        }
    }
}

enum RSAKeySupportError: Error {
    case invalidKey
    case missingPrivateComponents
    case keyCreationFailed
    case unsupportedAlgorithm
}

private protocol RSAAlgorithm {
    associatedtype Hash: Digest
    static var publicKeyPrefix: String { get }
    static var signaturePrefix: String { get }
    static func digest(data: Data) -> Hash
}

private enum RSASHA1Algorithm: RSAAlgorithm {
    typealias Hash = Insecure.SHA1.Digest
    static let publicKeyPrefix = "ssh-rsa"
    static let signaturePrefix = "ssh-rsa"

    static func digest(data: Data) -> Insecure.SHA1.Digest {
        Insecure.SHA1.hash(data: data)
    }
}

private enum RSASHA256Algorithm: RSAAlgorithm {
    typealias Hash = SHA256.Digest
    static let publicKeyPrefix = "rsa-sha2-256"
    static let signaturePrefix = "rsa-sha2-256"

    static func digest(data: Data) -> SHA256.Digest {
        SHA256.hash(data: data)
    }
}

private enum RSASHA512Algorithm: RSAAlgorithm {
    typealias Hash = SHA512.Digest
    static let publicKeyPrefix = "rsa-sha2-512"
    static let signaturePrefix = "rsa-sha2-512"

    static func digest(data: Data) -> SHA512.Digest {
        SHA512.hash(data: data)
    }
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
        guard let signature = signature as? RSASignature<Algorithm> else {
            return false
        }
        return rsaVerify(
            data: Data(data),
            signature: signature.rawRepresentation,
            material: material,
            algorithm: Algorithm.self
        )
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
    let key = try makePrivateKey(from: material)
    let secAlgorithm = secKeyAlgorithm(for: algorithm)
    guard SecKeyIsAlgorithmSupported(key, .sign, secAlgorithm) else {
        throw RSAKeySupportError.unsupportedAlgorithm
    }

    var error: Unmanaged<CFError>?
    guard let signature = SecKeyCreateSignature(key, secAlgorithm, data as CFData, &error) else {
        throw RSAKeySupportError.keyCreationFailed
    }
    return signature as Data
}

private func rsaVerify<Algorithm: RSAAlgorithm>(
    data: Data,
    signature: Data,
    material: RSAKeyMaterial,
    algorithm: Algorithm.Type
) -> Bool {
    do {
        let key = try makePublicKey(from: material)
        let secAlgorithm = secKeyAlgorithm(for: algorithm)
        guard SecKeyIsAlgorithmSupported(key, .verify, secAlgorithm) else {
            return false
        }

        var error: Unmanaged<CFError>?
        return SecKeyVerifySignature(
            key,
            secAlgorithm,
            data as CFData,
            signature as CFData,
            &error
        )
    } catch {
        return false
    }
}

private func secKeyAlgorithm<Algorithm: RSAAlgorithm>(for _: Algorithm.Type) -> SecKeyAlgorithm {
    if Algorithm.self == RSASHA1Algorithm.self {
        return .rsaSignatureMessagePKCS1v15SHA1
    }
    if Algorithm.self == RSASHA256Algorithm.self {
        return .rsaSignatureMessagePKCS1v15SHA256
    }
    return .rsaSignatureMessagePKCS1v15SHA512
}

private func makePrivateKey(from material: RSAKeyMaterial) throws -> SecKey {
    guard material.privateExponent != nil,
        material.prime1 != nil,
        material.prime2 != nil
    else {
        throw RSAKeySupportError.missingPrivateComponents
    }

    let keyData = try RSADER.privateKey(from: material)
    let keySize = BigUInt(material.modulus).bitWidth
    let attributes: [String: Any] = [
        kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        kSecAttrKeySizeInBits as String: keySize,
    ]

    var error: Unmanaged<CFError>?
    guard let key = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, &error) else {
        throw RSAKeySupportError.keyCreationFailed
    }
    return key
}

private func makePublicKey(from material: RSAKeyMaterial) throws -> SecKey {
    let keyData = RSADER.publicKey(from: material)
    let keySize = BigUInt(material.modulus).bitWidth
    let attributes: [String: Any] = [
        kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        kSecAttrKeyClass as String: kSecAttrKeyClassPublic,
        kSecAttrKeySizeInBits as String: keySize,
    ]

    var error: Unmanaged<CFError>?
    guard let key = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, &error) else {
        throw RSAKeySupportError.keyCreationFailed
    }
    return key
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

private enum RSADER {
    static func publicKey(from material: RSAKeyMaterial) -> Data {
        let modulus = BigUInt(material.modulus)
        let exponent = BigUInt(material.publicExponent)
        return sequence([integer(modulus), integer(exponent)])
    }

    static func privateKey(from material: RSAKeyMaterial) throws -> Data {
        guard let privateExponent = material.privateExponent,
            let prime1 = material.prime1,
            let prime2 = material.prime2
        else {
            throw RSAKeySupportError.missingPrivateComponents
        }

        let n = BigUInt(material.modulus)
        let e = BigUInt(material.publicExponent)
        let d = BigUInt(privateExponent)
        let p = BigUInt(prime1)
        let q = BigUInt(prime2)
        let one = BigUInt.one
        let pMinusOne = p.subtracting(one)
        let qMinusOne = q.subtracting(one)
        let exponent1 = d.mod(pMinusOne)
        let exponent2 = d.mod(qMinusOne)
        let coefficient: BigUInt
        if let coefficientData = material.coefficient {
            coefficient = BigUInt(coefficientData)
        } else if let inverse = q.modInverse(modulus: p) {
            coefficient = inverse
        } else {
            throw RSAKeySupportError.invalidKey
        }

        let parts = [
            integer(BigUInt.zero),
            integer(n),
            integer(e),
            integer(d),
            integer(p),
            integer(q),
            integer(exponent1),
            integer(exponent2),
            integer(coefficient),
        ]
        return sequence(parts)
    }

    private static func integer(_ value: BigUInt) -> Data {
        var bytes = value.toData()
        if bytes.isEmpty {
            bytes = Data([0])
        } else if let first = bytes.first, first & 0x80 != 0 {
            bytes.insert(0, at: 0)
        }
        return wrap(tag: 0x02, payload: bytes)
    }

    private static func sequence(_ parts: [Data]) -> Data {
        let payload = parts.reduce(into: Data()) { $0.append($1) }
        return wrap(tag: 0x30, payload: payload)
    }

    private static func wrap(tag: UInt8, payload: Data) -> Data {
        var data = Data([tag])
        data.append(length(payload.count))
        data.append(payload)
        return data
    }

    private static func length(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }

        var value = length
        var bytes: [UInt8] = []
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        var data = Data([UInt8(0x80 | bytes.count)])
        data.append(contentsOf: bytes)
        return data
    }
}

private struct BigUInt: Equatable, Comparable {
    static let zero = BigUInt(words: [])
    static let one = BigUInt(words: [1])

    private var words: [UInt32]

    init(_ data: Data) {
        var words: [UInt32] = []
        var current: UInt32 = 0
        var shift: UInt32 = 0

        for byte in data.reversed() {
            current |= UInt32(byte) << shift
            shift += 8
            if shift == 32 {
                words.append(current)
                current = 0
                shift = 0
            }
        }
        if shift > 0 {
            words.append(current)
        }

        self.words = words
        trim()
    }

    private init(words: [UInt32]) {
        self.words = words
        trim()
    }

    var isZero: Bool {
        words.isEmpty
    }

    var isEven: Bool {
        words.first.map { ($0 & 1) == 0 } ?? true
    }

    var bitWidth: Int {
        guard let last = words.last else { return 0 }
        return (words.count - 1) * 32 + (32 - last.leadingZeroBitCount)
    }

    func toData() -> Data {
        guard !words.isEmpty else { return Data() }
        var bytes: [UInt8] = []
        for word in words.reversed() {
            bytes.append(UInt8((word >> 24) & 0xFF))
            bytes.append(UInt8((word >> 16) & 0xFF))
            bytes.append(UInt8((word >> 8) & 0xFF))
            bytes.append(UInt8(word & 0xFF))
        }
        while bytes.first == 0 && bytes.count > 1 {
            bytes.removeFirst()
        }
        return Data(bytes)
    }

    static func < (lhs: BigUInt, rhs: BigUInt) -> Bool {
        if lhs.words.count != rhs.words.count {
            return lhs.words.count < rhs.words.count
        }
        for (a, b) in zip(lhs.words.reversed(), rhs.words.reversed()) {
            if a != b {
                return a < b
            }
        }
        return false
    }

    func adding(_ other: BigUInt) -> BigUInt {
        let count = max(words.count, other.words.count)
        var result: [UInt32] = []
        result.reserveCapacity(count + 1)
        var carry: UInt64 = 0
        for index in 0..<count {
            let a = index < words.count ? UInt64(words[index]) : 0
            let b = index < other.words.count ? UInt64(other.words[index]) : 0
            let sum = a + b + carry
            result.append(UInt32(sum & 0xFFFF_FFFF))
            carry = sum >> 32
        }
        if carry > 0 {
            result.append(UInt32(carry))
        }
        return BigUInt(words: result)
    }

    func subtracting(_ other: BigUInt) -> BigUInt {
        var result: [UInt32] = words
        var borrow: Int64 = 0
        for index in 0..<result.count {
            let a = Int64(result[index])
            let b = index < other.words.count ? Int64(other.words[index]) : 0
            var value = a - b - borrow
            if value < 0 {
                value += Int64(1) << 32
                borrow = 1
            } else {
                borrow = 0
            }
            result[index] = UInt32(value)
        }
        return BigUInt(words: result)
    }

    func shiftedLeft(by bits: Int) -> BigUInt {
        guard bits > 0, !words.isEmpty else { return self }
        let wordShift = bits / 32
        let bitShift = bits % 32
        var result = [UInt32](repeating: 0, count: wordShift)
        result.reserveCapacity(words.count + wordShift + 1)
        var carry: UInt32 = 0
        for word in words {
            let shifted = bitShift == 0 ? word : (word << bitShift)
            let combined = shifted | carry
            result.append(combined)
            carry = bitShift == 0 ? 0 : (word >> (32 - bitShift))
        }
        if carry > 0 {
            result.append(carry)
        }
        return BigUInt(words: result)
    }

    func shiftedRight(by bits: Int) -> BigUInt {
        guard bits > 0, !words.isEmpty else { return self }
        let wordShift = bits / 32
        let bitShift = bits % 32
        if wordShift >= words.count {
            return .zero
        }

        var result = Array(words[wordShift...])
        var carry: UInt32 = 0
        for index in stride(from: result.count - 1, through: 0, by: -1) {
            let word = result[index]
            let shifted = bitShift == 0 ? word : (word >> bitShift)
            result[index] = shifted | carry
            carry = bitShift == 0 ? 0 : (word << (32 - bitShift))
        }
        return BigUInt(words: result)
    }

    func mod(_ modulus: BigUInt) -> BigUInt {
        guard !modulus.isZero else { return self }
        if self < modulus { return self }

        var remainder = self
        var shift = remainder.bitWidth - modulus.bitWidth
        var shifted = modulus.shiftedLeft(by: shift)
        while true {
            if remainder >= shifted {
                remainder = remainder.subtracting(shifted)
            }
            if shift == 0 { break }
            shifted = shifted.shiftedRight(by: 1)
            shift -= 1
        }
        return remainder
    }

    func modInverse(modulus: BigUInt) -> BigUInt? {
        guard !modulus.isZero else { return nil }
        var u = self.mod(modulus)
        var v = modulus
        var x1 = SignedBigInt(1)
        var x2 = SignedBigInt(0)

        if u.isZero {
            return nil
        }

        while u != .one && v != .one {
            while u.isEven {
                u = u.shiftedRight(by: 1)
                x1 = x1.isEven ? x1.dividedBy2() : x1.addingUnsigned(modulus).dividedBy2()
            }
            while v.isEven {
                v = v.shiftedRight(by: 1)
                x2 = x2.isEven ? x2.dividedBy2() : x2.addingUnsigned(modulus).dividedBy2()
            }
            if u >= v {
                u = u.subtracting(v)
                x1 = x1 - x2
            } else {
                v = v.subtracting(u)
                x2 = x2 - x1
            }
        }

        let result = (u == .one) ? x1.mod(modulus) : x2.mod(modulus)
        return result
    }

    private mutating func trim() {
        while words.last == 0 {
            words.removeLast()
        }
    }
}

private struct SignedBigInt: Equatable {
    private var sign: Int
    private var magnitude: BigUInt

    init(_ value: Int) {
        if value == 0 {
            sign = 0
            magnitude = .zero
        } else if value > 0 {
            sign = 1
            magnitude = BigUInt(Data([UInt8(value)]))
        } else {
            sign = -1
            magnitude = BigUInt(Data([UInt8(-value)]))
        }
    }

    private init(sign: Int, magnitude: BigUInt) {
        if magnitude.isZero {
            self.sign = 0
            self.magnitude = .zero
        } else {
            self.sign = sign < 0 ? -1 : 1
            self.magnitude = magnitude
        }
    }

    var isEven: Bool {
        magnitude.isEven
    }

    func addingUnsigned(_ other: BigUInt) -> SignedBigInt {
        if sign >= 0 {
            return SignedBigInt(sign: 1, magnitude: magnitude.adding(other))
        }
        if magnitude > other {
            return SignedBigInt(sign: -1, magnitude: magnitude.subtracting(other))
        }
        if other > magnitude {
            return SignedBigInt(sign: 1, magnitude: other.subtracting(magnitude))
        }
        return SignedBigInt(sign: 0, magnitude: .zero)
    }

    func dividedBy2() -> SignedBigInt {
        guard sign != 0 else { return self }
        let shifted = magnitude.shiftedRight(by: 1)
        return SignedBigInt(sign: sign, magnitude: shifted)
    }

    func mod(_ modulus: BigUInt) -> BigUInt {
        let remainder = magnitude.mod(modulus)
        if sign >= 0 || remainder.isZero {
            return remainder
        }
        return modulus.subtracting(remainder)
    }

    static func + (lhs: SignedBigInt, rhs: SignedBigInt) -> SignedBigInt {
        if lhs.sign == 0 { return rhs }
        if rhs.sign == 0 { return lhs }
        if lhs.sign == rhs.sign {
            return SignedBigInt(sign: lhs.sign, magnitude: lhs.magnitude.adding(rhs.magnitude))
        }
        if lhs.magnitude > rhs.magnitude {
            return SignedBigInt(sign: lhs.sign, magnitude: lhs.magnitude.subtracting(rhs.magnitude))
        }
        if rhs.magnitude > lhs.magnitude {
            return SignedBigInt(sign: rhs.sign, magnitude: rhs.magnitude.subtracting(lhs.magnitude))
        }
        return SignedBigInt(sign: 0, magnitude: .zero)
    }

    static func - (lhs: SignedBigInt, rhs: SignedBigInt) -> SignedBigInt {
        SignedBigInt(sign: -rhs.sign, magnitude: rhs.magnitude) + lhs
    }
}
