import Foundation
import Testing
@testable import SSHRuntimeChecks

/// Crafted private keys whose integer fields are longer than the key type allows must be refused with
/// invalidFormat before any normalisation (issue #26, D64). Every input is a real ssh-keygen key with one
/// field rewritten, run through the app's real OpenSSHPrivateKeyParser. The unpatched keys and fields padded
/// to exactly the limit are the controls: real keys, and keys at the boundary, still parse.
struct KeyIntegerBoundsTests {
    // MARK: OpenSSH container: rebuild a real key with one field replaced

    private struct Parts {
        var prefix: Data  // everything up to the private section's length
        var check: Data  // the two check integers
        var fields: [Data]  // key type, then the key's own strings (comment last)
        var tail: Data  // padding after the comment
    }

    private static func u32(_ data: Data, _ offset: Int) -> Int {
        data[data.startIndex + offset..<data.startIndex + offset + 4].reduce(0) { $0 << 8 | Int($1) }
    }

    private static func sshString(_ data: Data) -> Data {
        Data((0..<4).map { UInt8(truncatingIfNeeded: data.count >> (24 - 8 * $0)) }) + data
    }

    private static func parts(of key: Data, fieldCount: Int) throws -> Parts {
        let text = try #require(String(data: key, encoding: .utf8))
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        let raw = try #require(Data(base64Encoded: body))
        var offset = "openssh-key-v1".utf8.count + 1
        for _ in 0..<3 { offset += 4 + u32(raw, offset) }  // cipher, kdf, kdf options
        offset += 4  // key count
        offset += 4 + u32(raw, offset)  // the one public key
        let privateLength = u32(raw, offset)
        let prefix = raw.prefix(offset)
        let section = raw.dropFirst(offset + 4).prefix(privateLength)
        var cursor = section.startIndex + 8
        var fields: [Data] = []
        for _ in 0..<fieldCount {
            let length = u32(section, cursor - section.startIndex)
            fields.append(Data(section[cursor + 4..<cursor + 4 + length]))
            cursor += 4 + length
        }
        return Parts(prefix: Data(prefix), check: Data(section.prefix(8)), fields: fields, tail: Data(section[cursor...]))
    }

    private static func rebuild(_ parts: Parts) -> Data {
        let section = parts.check + parts.fields.reduce(Data()) { $0 + sshString($1) } + parts.tail
        let raw = parts.prefix + sshString(section)
        let lines = raw.base64EncodedString().chunks(of: 70)
        return armoured(lines, label: "OPENSSH")
    }

    /// PEM armour around Base64 lines (built from parts, so no literal key block sits in this source).
    private static func armoured(_ lines: [String], label: String) -> Data {
        let kind = "\(label) PRIVATE KEY"
        return Data("-----BEGIN \(kind)-----\n\(lines.joined(separator: "\n"))\n-----END \(kind)-----\n".utf8)
    }

    /// The field's value with leading zero bytes added until it is `length` long.
    private static func padded(_ field: Data, to length: Int) -> Data {
        Data(repeating: 0, count: max(0, length - field.count)) + field
    }

    private static func expectRejected(_ key: Data) {
        #expect(throws: OpenSSHKeyParserError.invalidFormat) { _ = try OpenSSHPrivateKeyParser.parse(key, passphrase: nil) }
    }

    // MARK: EC (OpenSSH format): fields are type, curve, point, scalar, comment

    private static let curves: [(bits: Int, size: Int)] = [(256, 32), (384, 48), (521, 66)]

    @Test(arguments: curves)
    func ecScalarBeyondFieldSizePlusLeadingZeroIsRejected(curve: (bits: Int, size: Int)) throws {
        let key = try GeneratedKey.make(.sshKeygen(["-t", "ecdsa", "-b", "\(curve.bits)"])).privateKey
        let original = try Self.parts(of: key, fieldCount: 5)
        let reference = try OpenSSHPrivateKeyParser.parse(key, passphrase: nil)
        for length in [curve.size + 1, curve.size] {  // the limit and a real key's own length still import
            var parts = original
            parts.fields[3] = Self.padded(original.fields[3], to: length)
            #expect(try OpenSSHPrivateKeyParser.parse(Self.rebuild(parts), passphrase: nil).publicKey == reference.publicKey)
        }
        for length in [curve.size + 2, 4096, 64_000] {
            var parts = original
            parts.fields[3] = Self.padded(original.fields[3], to: length)
            Self.expectRejected(Self.rebuild(parts))
        }
    }

    @Test(arguments: curves)
    func ecPointBeyondUncompressedSizeIsRejected(curve: (bits: Int, size: Int)) throws {
        let key = try GeneratedKey.make(.sshKeygen(["-t", "ecdsa", "-b", "\(curve.bits)"])).privateKey
        let original = try Self.parts(of: key, fieldCount: 5)
        for length in [2 * curve.size + 2, 64_000] {
            var parts = original
            parts.fields[2] = original.fields[2] + Data(repeating: 0, count: length - original.fields[2].count)
            Self.expectRejected(Self.rebuild(parts))
        }
    }

    // MARK: RSA (OpenSSH format): fields are type, n, e, d, iqmp, p, q, comment

    private static let rsaFieldNames = ["modulus": 1, "exponent": 2, "private exponent": 3, "coefficient": 4, "prime": 5]

    @Test(arguments: ["modulus", "exponent", "private exponent", "coefficient", "prime"])
    func rsaIntegerBeyondItsBoundIsRejected(name: String) throws {
        let key = try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048"])).privateKey
        let original = try Self.parts(of: key, fieldCount: 8)
        let index = try #require(Self.rsaFieldNames[name])
        let modulus = original.fields[1].count
        // The modulus may be up to 16384 bits (2048 bytes plus a leading zero); the rest are bounded by it.
        let limit = index == 1 ? 2049 : modulus
        var atLimit = original
        atLimit.fields[index] = Self.padded(original.fields[index], to: limit)
        _ = try OpenSSHPrivateKeyParser.parse(Self.rebuild(atLimit), passphrase: nil)
        for length in [limit + 1, 64_000] {
            var parts = original
            parts.fields[index] = Self.padded(original.fields[index], to: length)
            Self.expectRejected(Self.rebuild(parts))
        }
    }

    @Test func realRSAKeyStillImports() throws {
        _ = try OpenSSHPrivateKeyParser.parse(GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048"])).privateKey, passphrase: nil)
    }

    /// Numbers that do not belong together: the private exponent of one key with the modulus of another. Such a
    /// key cannot sign, which sign-in would report as a key the server rejected.
    @Test func rsaKeyThatCannotSignIsRefused() throws {
        let recipe = GeneratedKey.Recipe.sshKeygen(["-t", "rsa", "-b", "2048"])
        var parts = try Self.parts(of: GeneratedKey.make(recipe).privateKey, fieldCount: 8)
        parts.fields[3] = try Self.parts(of: GeneratedKey.make(recipe).privateKey, fieldCount: 8).fields[3]
        let mixed = Self.rebuild(parts)
        #expect(throws: OpenSSHKeyParserError.invalidKeyData) { _ = try OpenSSHPrivateKeyParser.parse(mixed, passphrase: nil) }
    }

    // MARK: RSA (PKCS#1 PEM): the same bounds on the DER integers

    private static func derLength(_ length: Int) -> Data {
        if length < 0x80 { return Data([UInt8(length)]) }
        var bytes: [UInt8] = []
        var rest = length
        while rest > 0 { bytes.insert(UInt8(rest & 0xFF), at: 0); rest >>= 8 }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }

    /// The nine INTEGER values of a real PKCS#1 key (version, n, e, d, p, q, dp, dq, qinv).
    private static func derIntegers(of pem: Data) throws -> [Data] {
        let text = try #require(String(data: pem, encoding: .utf8))
        let der = try #require(Data(base64Encoded: text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()))
        func read(_ index: inout Int) -> Int {
            let first = Int(der[index]); index += 1
            guard first >= 0x80 else { return first }
            let count = first & 0x7F
            defer { index += count }
            return der[index..<index + count].reduce(0) { $0 << 8 | Int($1) }
        }
        var index = 1
        _ = read(&index)
        var integers: [Data] = []
        while index < der.count {
            index += 1  // tag 0x02
            let length = read(&index)
            integers.append(Data(der[index..<index + length]))
            index += length
        }
        return integers
    }

    private static func pkcs1PEM(_ integers: [Data]) -> Data {
        let body = integers.reduce(Data()) { $0 + [0x02] + derLength($1.count) + $1 }
        let der = Data([0x30]) + derLength(body.count) + body
        let lines = der.base64EncodedString().chunks(of: 64)
        return armoured(lines, label: "RSA")
    }

    @Test(arguments: [("modulus", 1), ("exponent", 2), ("private exponent", 3), ("prime", 4), ("coefficient", 8)])
    func pkcs1IntegerBeyondItsBoundIsRejected(field: (name: String, index: Int)) throws {
        let key = try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048", "-m", "PEM"])).privateKey
        let original = try Self.derIntegers(of: key)
        _ = try OpenSSHPrivateKeyParser.parse(Self.pkcs1PEM(original), passphrase: nil)  // repacked control
        let limit = field.index == 1 ? 2049 : original[1].count
        var atLimit = original
        atLimit[field.index] = Self.padded(original[field.index], to: limit)
        _ = try OpenSSHPrivateKeyParser.parse(Self.pkcs1PEM(atLimit), passphrase: nil)
        for length in [limit + 1, 64_000] {
            var integers = original
            integers[field.index] = Self.padded(original[field.index], to: length)
            Self.expectRejected(Self.pkcs1PEM(integers))
        }
    }
}

private extension String {
    func chunks(of length: Int) -> [String] {
        var parts: [String] = []
        var index = startIndex
        while index < endIndex {
            let next = self.index(index, offsetBy: length, limitedBy: endIndex) ?? endIndex
            parts.append(String(self[index..<next]))
            index = next
        }
        return parts
    }
}
