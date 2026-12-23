import Foundation
import Testing
@testable import SSHRuntimeChecks

/// Crafted OpenSSH private keys: a huge key count or bcrypt round count must be a parse error, not a
/// trap, a multi-gigabyte reserve or a multi-hour KDF. Every input is a real ssh-keygen key with one
/// header field patched in place, run through the app's real OpenSSHPrivateKeyParser and key derivation.
struct OpenSSHKeyHeaderBoundsTests {
    private static let passphrase = "secret"

    /// Byte offsets of the two patchable header fields, found by walking the length prefixes.
    private struct Layout {
        var raw: Data
        var numberOfKeysOffset = 0
        var roundsOffset: Int?
    }

    private static func u32(_ data: Data, _ offset: Int) -> Int {
        data[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) }
    }

    private static func layout(of pem: String) throws -> Layout {
        let body = pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        let raw = try #require(Data(base64Encoded: body))
        var offset = "openssh-key-v1".utf8.count + 1
        offset += 4 + u32(raw, offset)  // cipher name
        offset += 4 + u32(raw, offset)  // kdf name
        let optionsLength = u32(raw, offset)
        let optionsStart = offset + 4
        var layout = Layout(raw: raw, numberOfKeysOffset: optionsStart + optionsLength)
        if optionsLength > 0 {
            // kdf options: string salt, uint32 rounds
            layout.roundsOffset = optionsStart + 4 + u32(raw, optionsStart)
        }
        return layout
    }

    private static func pem(_ raw: Data) -> String {
        let lines = raw.base64EncodedString().split(by: 70)
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(lines.joined(separator: "\n"))\n-----END OPENSSH PRIVATE KEY-----\n"
    }

    private static func patched(_ layout: Layout, at offset: Int, to value: UInt32) -> String {
        var raw = layout.raw
        for index in 0..<4 { raw[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(24 - 8 * index)) }
        return pem(raw)
    }

    private static func generate(encrypted: Bool) throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-hdrbounds-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("id").path
        try GeneratedKey.run(
            "ssh-keygen",
            ["-q", "-t", "ed25519", "-a", "16", "-Z", "aes256-ctr", "-N", encrypted ? passphrase : "", "-C", "", "-f", path])
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    @Test func validKeysStillParse() throws {
        _ = try OpenSSHPrivateKeyParser.parse(Self.generate(encrypted: false), passphrase: nil)
    }

    /// Control: a key re-encoded unpatched must still parse, so a rejection below is the patched field.
    @Test func repackedKeyStillParses() throws {
        let layout = try Self.layout(of: Self.generate(encrypted: false))
        _ = try OpenSSHPrivateKeyParser.parse(Self.pem(layout.raw), passphrase: nil)
    }

    @Test(arguments: [UInt32.max, 0x4000_0000, 2, 0])
    func hugeOrWrongKeyCountIsRejected(count: UInt32) throws {
        let layout = try Self.layout(of: Self.generate(encrypted: false))
        let crafted = Self.patched(layout, at: layout.numberOfKeysOffset, to: count)
        #expect(throws: OpenSSHKeyParserError.invalidFormat) {
            _ = try OpenSSHPrivateKeyParser.parse(crafted, passphrase: nil)
        }
        // The metadata-only entry points read the same header.
        #expect(throws: OpenSSHKeyParserError.invalidFormat) { _ = try OpenSSHPrivateKeyParser.publicKeyInfo(crafted) }
        #expect(throws: OpenSSHKeyParserError.invalidFormat) { _ = try OpenSSHPrivateKeyParser.isEncrypted(crafted) }
    }

    /// The key derivation options of a key with this round count: string salt, uint32 rounds.
    private static func options(rounds: UInt32) -> Data {
        let bytes = { (value: UInt32) in Data((0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32(24 - 8 * $0)) }) }
        return bytes(16) + Data(repeating: 7, count: 16) + bytes(rounds)
    }

    /// The options are read before the key derivation runs, so a refusal here costs no time.
    @Test(arguments: [UInt32.max, 0x0100_0000, 1025, 0])
    func excessiveBcryptRoundsAreRefused(rounds: UInt32) {
        #expect(throws: OpenSSHKeyParserError.invalidFormat) {
            _ = try OpenSSHPrivateKeyParser.parseBcryptOptions(from: Self.options(rounds: rounds))
        }
    }

    /// Real ssh-keygen round counts (a default of 16 or 24, a few hundred when raised) are accepted.
    @Test(arguments: [UInt32(1), 16, 24, 400, 1024])
    func realisticBcryptRoundsAreAccepted(rounds: UInt32) throws {
        #expect(try OpenSSHPrivateKeyParser.parseBcryptOptions(from: Self.options(rounds: rounds)).rounds == rounds)
    }

    private static let wholeKeyCases: [(UInt32, OpenSSHKeyParserError)] = [
        (1025, .invalidFormat), (0, .invalidFormat), (1, .wrongPassphrase),
    ]

    /// The parser applies that limit to a whole key. A round count that is allowed but not the key's own gives
    /// the wrong AES key, which reads as a wrong passphrase.
    @Test(arguments: wholeKeyCases)
    func bcryptRoundsOfAWholeKeyAreChecked(rounds: UInt32, expected: OpenSSHKeyParserError) throws {
        let layout = try Self.layout(of: Self.generate(encrypted: true))
        let offset = try #require(layout.roundsOffset)
        let crafted = Self.patched(layout, at: offset, to: rounds)
        #expect(throws: expected) {
            _ = try OpenSSHPrivateKeyParser.parse(crafted, passphrase: Self.passphrase)
        }
    }
}

private extension String {
    func split(by length: Int) -> [String] {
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
