import Synchronization
import CryptoKit
import Foundation
import NIOConcurrencyHelpers
import NIOEmbedded
@preconcurrency import NIOSSH
import NodexCore
import Testing
@testable import SSHRuntimeChecks

/// A test key generated at test time by the system tools, with ssh-keygen's own public key
/// line and SHA256 fingerprint as independent oracles. No real secrets.
struct GeneratedKey: CustomStringConvertible {
    enum Curve: String, Sendable {
        case p256 = "prime256v1", p384 = "secp384r1", p521 = "secp521r1"

        var scalarLength: Int {
            switch self {
            case .p256: return 32
            case .p384: return 48
            case .p521: return 66
            }
        }
    }

    /// What `openssl ecparam -genkey` output is kept: its key block alone, the whole output (an
    /// EC PARAMETERS block, then the key block) or the key as PKCS#8.
    enum OpenSSLForm: String, Sendable {
        case sec1, sec1WithParameters, pkcs8
    }

    enum Recipe: Sendable, CustomStringConvertible {
        /// macOS `openssl` (LibreSSL) with a named curve. LibreSSL drops a scalar's leading zero bytes,
        /// so `fullScalar` picks a key whose scalar has the curve's full length, or one that is short.
        case openssl(Curve, OpenSSLForm, fullScalar: Bool = true)
        /// macOS `ssh-keygen -m PEM`: SEC1 with explicit curve parameters.
        case sshKeygenPEM(bits: Int)
        case sshKeygen([String])

        var description: String {
            switch self {
            case .openssl(let curve, let form, let full):
                return "openssl \(curve.rawValue) \(form.rawValue)\(full ? "" : " short scalar")"
            case .sshKeygenPEM(let bits): return "ssh-keygen -m PEM ecdsa \(bits)"
            case .sshKeygen(let arguments): return "ssh-keygen \(arguments.joined(separator: " "))"
            }
        }
    }

    let privateKey: Data
    let publicKeyLine: String
    let fingerprint: String
    var description: String { String(data: privateKey.prefix(40), encoding: .utf8) ?? "" }

    /// `encryptWith` names the openssl command (ec or rsa) that encrypts the PEM key with "secret".
    static func make(_ recipe: Recipe, encryptWith command: String? = nil) throws -> GeneratedKey {
        // A large RSA key takes seconds to make, so the tests of a run share one of each size.
        guard command == nil, case .sshKeygen(let arguments) = recipe, arguments.starts(with: ["-t", "rsa", "-b"]),
            let bits = Int(arguments[3]), bits >= 4096
        else { return try makeNew(recipe, encryptWith: command) }
        let slot = largeKeys.withLock { keys in
            let slot = keys[bits] ?? Slot()
            keys[bits] = slot
            return slot
        }
        return try slot.key.withLock { key in
            let made = try key ?? makeNew(recipe, encryptWith: nil)
            key = made
            return made
        }
    }

    private final class Slot: Sendable { let key = Mutex<GeneratedKey?>(nil) }
    private static let largeKeys = Mutex<[Int: Slot]>([:])

    private static func makeNew(_ recipe: Recipe, encryptWith command: String?) throws -> GeneratedKey {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-keyformat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("id").path
        var oracle = path
        switch recipe {
        case .openssl(let curve, let form, let fullScalar):
            var found = false
            for _ in 0..<64 where !found {
                try run("openssl", ["ecparam", "-name", curve.rawValue, "-genkey", "-out", path + ".gen"])
                try run("openssl", ["ec", "-in", path + ".gen", "-out", path + ".sec1"])
                found = (try scalarLength(path + ".sec1") == curve.scalarLength) == fullScalar
            }
            try #require(found, "no \(recipe) key in 64 tries")
            switch form {
            case .sec1: try FileManager.default.copyItem(atPath: path + ".sec1", toPath: path)
            case .sec1WithParameters: try FileManager.default.moveItem(atPath: path + ".gen", toPath: path)
            case .pkcs8: try run("openssl", ["pkcs8", "-topk8", "-nocrypt", "-in", path + ".sec1", "-out", path])
            }
            // ssh-keygen -l reads only the key block, so the oracles come from that.
            oracle = path + ".sec1"
        case .sshKeygenPEM(let bits):
            try run("ssh-keygen", ["-q", "-t", "ecdsa", "-b", "\(bits)", "-m", "PEM", "-N", "", "-C", "", "-f", path])
        case .sshKeygen(let arguments):
            try run("ssh-keygen", ["-q"] + arguments + ["-N", "", "-C", "", "-f", path])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: oracle)
        let publicLine = try run("ssh-keygen", ["-y", "-f", oracle])
        let fingerprintLine = try run("ssh-keygen", ["-l", "-E", "sha256", "-f", oracle])
        if let command {
            try run("openssl", [command, "-in", path, "-aes128", "-passout", "pass:secret", "-out", path + ".enc"])
            try FileManager.default.removeItem(atPath: path)
            try FileManager.default.moveItem(atPath: path + ".enc", toPath: path)
        }
        return GeneratedKey(
            privateKey: try Data(contentsOf: URL(fileURLWithPath: path)),
            publicKeyLine: publicLine.split(separator: " ").prefix(2).joined(separator: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines),
            fingerprint: String(fingerprintLine.split(separator: " ")[1])
        )
    }

    /// The length of a SEC1 key's scalar (its first OCTET STRING), as `openssl asn1parse` reports it.
    private static func scalarLength(_ path: String) throws -> Int {
        let output = try run("openssl", ["asn1parse", "-in", path])
        let line = try #require(output.split(separator: "\n").first { $0.contains("prim: OCTET STRING") })
        let match = try #require(line.firstMatch(of: /hl=\d+\s+l=\s*(\d+)/))
        return try #require(Int(match.1))
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/\(tool)")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(tool) \(arguments) failed: \(output)")
        return output
    }
}

/// The key the connection would offer: stored as imported key data and resolved through the
/// app's real SSHAuthenticationCoordinator.createDelegate, then asked for its first offer. The passphrase is
/// stored as the key's companion: none for nil, and an empty one as it is, which savePassphrase would leave out.
func connectionOfferedKey(_ data: Data, passphrase: String? = nil) throws -> NIOSSHPrivateKey {
    let id = "sshkey-\(UUID().uuidString)"
    defer { AppCredentialStore.live.clearAuthSecret(id: id) }  // the companion too
    try AppCredentialStore.live.saveData(data, id: id)
    if let passphrase {
        try AppCredentialStore.live.saveString(passphrase, id: CredentialIdentifiers.passphraseCompanion(for: id))
    }
    let host = HostConfig(authMethod: .keyData(keychainID: id))
    let delegate = try SSHAuthenticationCoordinator.createDelegate(for: host, tracker: nil)

    let loop = EmbeddedEventLoop()
    let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
    let offered = NIOLockedValueBox<NIOSSHPrivateKey?>(nil)
    promise.futureResult.whenSuccess { offer in
        if case .privateKey(let key)? = offer?.offer { offered.withLockedValue { $0 = key.privateKey } }
    }
    delegate.nextAuthenticationType(availableMethods: .publicKey, nextChallengePromise: promise)
    loop.run()
    return try #require(offered.withLockedValue { $0 }, "delegate offered no private key")
}

func openSSHLine(_ key: NIOSSHPrivateKey) -> String {
    String(openSSHPublicKey: key.publicKey)
}

/// Accepted at import, offered by the connection and fingerprinted by the library, all through the
/// one shared parse, with ssh-keygen's public key and fingerprint.
func expectAcceptedEverywhere(_ key: GeneratedKey) throws {
    try validatePrivateKeyData(key.privateKey)
    #expect(openSSHLine(try connectionOfferedKey(key.privateKey)) == key.publicKeyLine)
    #expect(
        try SSHKeyMaterialParser.details(key.privateKey, passphrase: nil).fingerprint
            == normalizeSSHFingerprint(key.fingerprint)
    )
}

/// Refused at import with the one message naming the formats that work and the conversion, and
/// refused by the connection and the key library too.
func expectRefusedWithConversionHint(_ data: Data, passphrase: String? = nil) {
    do {
        try validatePrivateKeyData(data, passphrase: passphrase)
        Issue.record("validate accepted a key the shared parser must refuse")
    } catch let problem as OpenSSHKeyParserError {
        // Only a missing passphrase lets the import screens keep a file that did not open.
        #expect(problem == .invalidFormat)
        let message = problem.localizedDescription
        #expect(message.contains("Unsupported private key format"), "\(message)")
        #expect(message.contains("ssh-keygen -p -f <key>"), "\(message)")
        // Low 8: true for every refused format (ssh-keygen -p cannot convert PKCS#8 Ed25519).
        #expect(message.contains("Export or re-create the key in OpenSSH format"), "\(message)")
    } catch {
        Issue.record("unexpected error \(error)")
    }
    #expect(throws: (any Error).self) { _ = try connectionOfferedKey(data, passphrase: passphrase) }
    #expect(throws: (any Error).self) {
        _ = try SSHKeyMaterialParser.details(data, passphrase: passphrase).fingerprint
    }
}

/// Hand-built DER for keys no tool writes. Test fixtures only; the app parses none of this itself.
enum DER {
    static func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
        let length: [UInt8] = body.count < 0x80
            ? [UInt8(body.count)]
            : body.count < 0x100 ? [0x81, UInt8(body.count)] : [0x82, UInt8(body.count >> 8), UInt8(body.count & 0xFF)]
        return [tag] + length + body
    }

    static func pem(_ label: String, _ der: [UInt8]) -> Data {
        let body = Data(der).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return Data("-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----\n".utf8)
    }

    static let ecPublicKey: [UInt8] = [0x06, 0x07, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]
    static let p256: [UInt8] = [0x06, 0x08, 0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
    static let p384: [UInt8] = [0x06, 0x05, 0x2B, 0x81, 0x04, 0x00, 0x22]
    static let hugeLength: [UInt8] = [0x88, 0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF]
    static let negativeLength: [UInt8] = [0x88, 0x80, 0, 0, 0, 0, 0, 0, 0]
    static let filler = [UInt8](repeating: 0x41, count: 64)

    /// SEC1 ECPrivateKey for a P-256 key, declaring `curve` in its parameters (nil: none, as inside PKCS#8).
    static func sec1(_ key: P256.Signing.PrivateKey, declaring curve: [UInt8]?) -> [UInt8] {
        tlv(0x30, tlv(0x02, [1]) + tlv(0x04, Array(key.rawRepresentation))
            + (curve.map { tlv(0xA0, $0) } ?? [])
            + tlv(0xA1, tlv(0x03, [0] + Array(key.publicKey.x963Representation))))
    }

    static func pkcs8(_ key: P256.Signing.PrivateKey, declaring curve: [UInt8]) -> [UInt8] {
        tlv(0x30, tlv(0x02, [0]) + tlv(0x30, ecPublicKey + curve) + tlv(0x04, sec1(key, declaring: nil)))
    }
}

/// #17 (D33, D39): import validation, the connection and the key library share one parser. EC PEM is
/// read only by CryptoKit, from the file's one private-key block; whatever CryptoKit refuses is
/// refused at import with the conversion hint, and hostile input throws instead of trapping.
struct ECPEMKeyFormatTests {
    static let acceptedRecipes: [GeneratedKey.Recipe] = [
        .openssl(.p256, .sec1),
        .openssl(.p384, .sec1),
        .openssl(.p521, .sec1),
        .openssl(.p256, .pkcs8),
        .openssl(.p384, .pkcs8),
        .openssl(.p521, .pkcs8),
        // Medium 6: `openssl ecparam -genkey` writes an EC PARAMETERS block before the key.
        .openssl(.p256, .sec1WithParameters),
        .openssl(.p521, .sec1WithParameters),
    ]

    @Test(arguments: acceptedRecipes)
    func ecPEMKeyIsAcceptedAtImportConnectAndLibraryWithTheSameKey(_ recipe: GeneratedKey.Recipe) throws {
        try expectAcceptedEverywhere(try GeneratedKey.make(recipe))
    }

    /// Keys CryptoKit refuses: explicit curve parameters (macOS ssh-keygen -m PEM), LibreSSL's short
    /// P-521 scalars, encrypted PEM, and PKCS#8 Ed25519 (low 7, which used to reach the RSA parser).
    enum Refused: String, CaseIterable, Sendable {
        case explicitParametersP256, explicitParametersP384, shortScalarP521, shortScalarP521PKCS8
        case encryptedEC, encryptedRSA, pkcs8Ed25519

        func keyData() throws -> Data {
            switch self {
            case .explicitParametersP256:
                return try GeneratedKey.make(.sshKeygenPEM(bits: 256)).privateKey
            case .explicitParametersP384:
                return try GeneratedKey.make(.sshKeygenPEM(bits: 384)).privateKey
            case .shortScalarP521:
                return try GeneratedKey.make(.openssl(.p521, .sec1, fullScalar: false)).privateKey
            case .shortScalarP521PKCS8:
                return try GeneratedKey.make(.openssl(.p521, .pkcs8, fullScalar: false)).privateKey
            case .encryptedEC:
                return try GeneratedKey.make(.openssl(.p256, .sec1), encryptWith: "ec").privateKey
            case .encryptedRSA:
                return try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048", "-m", "PEM"]), encryptWith: "rsa")
                    .privateKey
            case .pkcs8Ed25519:
                let ed25519: [UInt8] = [0x06, 0x03, 0x2B, 0x65, 0x70]
                let seed = Array(Curve25519.Signing.PrivateKey().rawRepresentation)
                return DER.pem("PRIVATE KEY", DER.tlv(0x30, DER.tlv(0x02, [0]) + DER.tlv(0x30, ed25519)
                    + DER.tlv(0x04, DER.tlv(0x04, seed))))
            }
        }
    }

    @Test(arguments: Refused.allCases)
    func keyCryptoKitRefusesGetsTheConversionMessage(_ input: Refused) throws {
        let data = try input.keyData()
        expectRefusedWithConversionHint(data)
        if input == .encryptedEC || input == .encryptedRSA {
            #expect(String(data: data, encoding: .utf8)?.contains("ENCRYPTED") == true)
            expectRefusedWithConversionHint(data, passphrase: "secret")
        }
    }

    enum Hostile: String, CaseIterable, Sendable {
        case sec1HugeLength, sec1NegativeLength, pkcs8HugeLength, rsaHugeLength, truncatedSEC1
        case pkcs8DeclaresP384HoldsP256, sec1DeclaresP384HoldsP256, twoKeyBlocks

        var data: Data {
            let key = P256.Signing.PrivateKey()
            switch self {
            case .sec1HugeLength:
                return DER.pem("EC PRIVATE KEY", DER.tlv(0x30, [0x02, 0x01, 0x01, 0x04] + DER.hugeLength + DER.filler))
            case .sec1NegativeLength:
                return DER.pem("EC PRIVATE KEY", DER.tlv(0x30, [0x02, 0x01, 0x01, 0x04] + DER.negativeLength + DER.filler))
            case .pkcs8HugeLength:
                return DER.pem("PRIVATE KEY", DER.tlv(0x30, [0x02, 0x01, 0x00, 0x30] + DER.hugeLength + DER.filler))
            case .rsaHugeLength:
                return DER.pem("RSA PRIVATE KEY", DER.tlv(0x30, [0x02, 0x01, 0x00, 0x02] + DER.hugeLength + DER.filler))
            case .truncatedSEC1:
                let whole = DER.sec1(key, declaring: DER.p256)
                return DER.pem("EC PRIVATE KEY", Array(whole.prefix(whole.count / 2)))
            case .pkcs8DeclaresP384HoldsP256:
                return DER.pem("PRIVATE KEY", DER.pkcs8(key, declaring: DER.p384))
            case .sec1DeclaresP384HoldsP256:
                return DER.pem("EC PRIVATE KEY", DER.sec1(key, declaring: DER.p384))
            case .twoKeyBlocks:
                return DER.pem("EC PRIVATE KEY", DER.sec1(key, declaring: DER.p256))
                    + DER.pem("EC PRIVATE KEY", DER.sec1(P256.Signing.PrivateKey(), declaring: DER.p256))
            }
        }
    }

    /// Blockers 1 and 2: corrupt lengths, truncation and a key whose declared curve disagrees with its
    /// contents are refused everywhere, by throwing, never by trapping.
    @Test(arguments: Hostile.allCases)
    func hostilePEMInputIsRefusedWithoutACrash(_ input: Hostile) {
        let data = input.data
        #expect(throws: OpenSSHKeyParserError.self) { try validatePrivateKeyData(data) }
        #expect(throws: (any Error).self) { _ = try connectionOfferedKey(data) }
        #expect(throws: (any Error).self) { _ = try SSHKeyMaterialParser.details(data, passphrase: nil).fingerprint }
    }

    /// A P-256 key whose scalar starts with `pattern`: bytes that look like a curve OID inside key data.
    static func p256Key(carrying pattern: [UInt8]) throws -> P256.Signing.PrivateKey {
        try P256.Signing.PrivateKey(rawRepresentation: pattern + (pattern.count..<32).map { _ in UInt8.random(in: 0...255) })
    }

    /// Round-2 blocker 1 (D40): the curve is read where the structure declares it, never found by
    /// scanning the payload. A key with no declared curve whose key data holds the P-256 OID is refused; a
    /// named P-256 key whose key data holds the P-384 OID is accepted with its own public key.
    @Test
    func curveComesFromWhereTheKeyDeclaresIt() throws {
        let undeclared = try Self.p256Key(carrying: DER.p256)
        expectRefusedWithConversionHint(DER.pem("EC PRIVATE KEY", DER.sec1(undeclared, declaring: nil)))
        expectRefusedWithConversionHint(DER.pem("PRIVATE KEY", DER.tlv(0x30, DER.tlv(0x02, [0])
            + DER.tlv(0x30, DER.ecPublicKey) + DER.tlv(0x04, DER.sec1(undeclared, declaring: nil)))))
        let named = try Self.p256Key(carrying: DER.p384)
        let expected = openSSHLine(NIOSSHPrivateKey(p256Key: named))
        for data in [DER.pem("EC PRIVATE KEY", DER.sec1(named, declaring: DER.p256)),
                     DER.pem("PRIVATE KEY", DER.pkcs8(named, declaring: DER.p256))] {
            try validatePrivateKeyData(data)
            #expect(openSSHLine(try connectionOfferedKey(data)) == expected)
            #expect(try SSHKeyMaterialParser.details(data, passphrase: nil).fingerprint
                == SSHKeyMaterialParser.publicKeyFingerprint(NIOSSHPrivateKey(p256Key: named)))
        }
    }

    /// Round-2 medium 6: the single-key rule counts every private-key block, OpenSSH and encrypted PKCS#8
    /// included, so a bundle is refused instead of importing whichever key the parser reads.
    @Test
    func bundleWithMoreThanOnePrivateKeyIsRefused() throws {
        let openSSH = try GeneratedKey.make(.sshKeygen(["-t", "ed25519"])).privateKey
        let ec = DER.pem("EC PRIVATE KEY", DER.sec1(P256.Signing.PrivateKey(), declaring: DER.p256))
        let encrypted = DER.pem("ENCRYPTED PRIVATE KEY", DER.tlv(0x30, DER.filler))
        for bundle in [openSSH + ec, ec + openSSH, encrypted + ec, ec + encrypted, openSSH + openSSH] {
            #expect(throws: OpenSSHKeyParserError.self) { try validatePrivateKeyData(bundle) }
            #expect(throws: (any Error).self) { _ = try connectionOfferedKey(bundle) }
            #expect(throws: (any Error).self) { _ = try SSHKeyMaterialParser.details(bundle, passphrase: nil).fingerprint }
        }
    }

    /// Round-2 low 7: an RSA key whose outer SEQUENCE declares an end before its remaining fields is
    /// refused even when the complete fields follow that end (PKCS#1 and the PKCS#8 wrapper).
    enum RSAWrapper: String, CaseIterable, Sendable {
        case pkcs1, pkcs8
        var format: String { self == .pkcs1 ? "PEM" : "PKCS8" }
        var label: String { self == .pkcs1 ? "RSA PRIVATE KEY" : "PRIVATE KEY" }
        /// The bytes the shortened SEQUENCE still covers: the version, and for PKCS#8 the AlgorithmIdentifier.
        var declared: UInt8 { self == .pkcs1 ? 3 : 18 }
    }

    @Test(arguments: RSAWrapper.allCases)
    func rsaFieldsPastTheDeclaredSequenceEndAreRefused(_ wrapper: RSAWrapper) throws {
        let (label, declared) = (wrapper.label, wrapper.declared)
        let pem = String(decoding: try GeneratedKey.make(.sshKeygen(["-t", "rsa", "-b", "2048", "-m", wrapper.format])).privateKey,
                         as: UTF8.self)
        try #require(pem.contains("BEGIN \(label)-----"))
        var der = [UInt8](try #require(Data(base64Encoded: pem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined())))
        try #require(der[0] == 0x30 && der[1] == 0x82)
        der[2] = 0
        der[3] = declared  // the remaining fields follow unchanged
        let data = DER.pem(label, der)
        #expect(throws: OpenSSHKeyParserError.self) { try validatePrivateKeyData(data) }
        #expect(throws: (any Error).self) { _ = try connectionOfferedKey(data) }
        #expect(throws: (any Error).self) { _ = try SSHKeyMaterialParser.details(data, passphrase: nil).fingerprint }
    }

    @Test(arguments: [
        GeneratedKey.Recipe.sshKeygen(["-t", "ed25519"]),
        GeneratedKey.Recipe.sshKeygen(["-t", "ecdsa", "-b", "256"]),
        GeneratedKey.Recipe.sshKeygen(["-t", "ecdsa", "-b", "521"]),
        GeneratedKey.Recipe.sshKeygen(["-t", "rsa", "-b", "2048", "-m", "PEM"]),
        GeneratedKey.Recipe.sshKeygen(["-t", "rsa", "-b", "2048", "-m", "PKCS8"]),
    ])
    func existingFormatsStillWorkEverywhere(_ recipe: GeneratedKey.Recipe) throws {
        try expectAcceptedEverywhere(try GeneratedKey.make(recipe))
    }
}
