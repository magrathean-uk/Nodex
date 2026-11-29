import Foundation
import NIOConcurrencyHelpers
import NIOEmbedded
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// A test key generated at test time by the system tools, with ssh-keygen's own public key
/// line and SHA256 fingerprint as independent oracles. No real secrets.
struct GeneratedKey: CustomStringConvertible {
    enum Recipe: Sendable, CustomStringConvertible {
        /// `openssl ecparam`: SEC1 "BEGIN EC PRIVATE KEY" with a named curve, optionally as PKCS#8.
        case openssl(curve: String, pkcs8: Bool)
        /// macOS `ssh-keygen -m PEM`: SEC1 with explicit curve parameters.
        case sshKeygenPEM(bits: Int)
        case sshKeygen([String])

        var description: String {
            switch self {
            case .openssl(let curve, let pkcs8): return "openssl \(curve)\(pkcs8 ? " pkcs8" : "")"
            case .sshKeygenPEM(let bits): return "ssh-keygen -m PEM ecdsa \(bits)"
            case .sshKeygen(let arguments): return "ssh-keygen \(arguments.joined(separator: " "))"
            }
        }
    }

    let privateKey: Data
    let publicKeyLine: String
    let fingerprint: String
    var description: String { String(data: privateKey.prefix(40), encoding: .utf8) ?? "" }

    static func make(_ recipe: Recipe, encryptWith passphrase: String? = nil) throws -> GeneratedKey {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-keyformat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("id").path
        switch recipe {
        case .openssl(let curve, let pkcs8):
            try run("openssl", ["ecparam", "-name", curve, "-genkey", "-noout", "-out", path + ".sec1"])
            if pkcs8 {
                try run("openssl", ["pkcs8", "-topk8", "-nocrypt", "-in", path + ".sec1", "-out", path])
            } else {
                try FileManager.default.moveItem(atPath: path + ".sec1", toPath: path)
            }
        case .sshKeygenPEM(let bits):
            try run("ssh-keygen", ["-q", "-t", "ecdsa", "-b", "\(bits)", "-m", "PEM", "-N", "", "-C", "", "-f", path])
        case .sshKeygen(let arguments):
            try run("ssh-keygen", ["-q"] + arguments + ["-N", "", "-C", "", "-f", path])
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let publicLine = try run("ssh-keygen", ["-y", "-f", path])
        let fingerprintLine = try run("ssh-keygen", ["-l", "-E", "sha256", "-f", path])
        if let passphrase {
            try run("openssl", ["ec", "-in", path, "-aes128", "-passout", "pass:\(passphrase)", "-out", path + ".enc"])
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

    @discardableResult
    private static func run(_ tool: String, _ arguments: [String]) throws -> String {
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
/// app's real SSHAuthenticationCoordinator.createDelegate, then asked for its first offer.
func connectionOfferedKey(_ data: Data) throws -> NIOSSHPrivateKey {
    let id = "sshkey-\(UUID().uuidString)"
    try AppCredentialStore.live.saveData(data, id: id)
    defer { AppCredentialStore.live.clearAuthSecret(id: id) }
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

/// #17 (D33): import validation, the connection and the key library share one parser, so an EC
/// PEM key accepted at import is the key the connection offers and the library fingerprints.
struct ECPEMKeyFormatTests {
    static let ecRecipes: [GeneratedKey.Recipe] = [
        .openssl(curve: "prime256v1", pkcs8: false),
        .openssl(curve: "secp384r1", pkcs8: false),
        .openssl(curve: "secp521r1", pkcs8: false),
        .openssl(curve: "prime256v1", pkcs8: true),
        .openssl(curve: "secp521r1", pkcs8: true),
        .sshKeygenPEM(bits: 256),
        .sshKeygenPEM(bits: 384),
    ]

    @Test(arguments: ecRecipes)
    func ecPEMKeyIsAcceptedAtImportConnectAndLibraryWithTheSameKey(_ recipe: GeneratedKey.Recipe) throws {
        let key = try GeneratedKey.make(recipe)
        try SSHKeyMaterialParser.validate(key.privateKey)
        #expect(openSSHLine(try connectionOfferedKey(key.privateKey)) == key.publicKeyLine)
        #expect(
            try SSHKeyMaterialParser.keyLibraryFingerprint(key.privateKey, passphrase: nil)
                == normalizeSSHFingerprint(key.fingerprint)
        )
    }

    /// LibreSSL (macOS openssl) drops the leading zero byte of about half its P-521 scalars, which
    /// CryptoKit refuses; sixteen keys cover that case with near certainty.
    @Test
    func p521KeysWithUnpaddedScalarsAreAccepted() throws {
        for index in 0..<16 {
            let key = try GeneratedKey.make(.openssl(curve: "secp521r1", pkcs8: index.isMultiple(of: 2)))
            try SSHKeyMaterialParser.validate(key.privateKey)
            #expect(openSSHLine(try connectionOfferedKey(key.privateKey)) == key.publicKeyLine)
        }
    }

    @Test
    func encryptedECPEMKeyIsRejectedAtImportWithAClearMessage() throws {
        let key = try GeneratedKey.make(.openssl(curve: "prime256v1", pkcs8: false), encryptWith: "secret")
        #expect(String(data: key.privateKey, encoding: .utf8)?.contains("ENCRYPTED") == true)
        do {
            try SSHKeyMaterialParser.validate(key.privateKey, passphrase: "secret")
            Issue.record("validate accepted an encrypted PEM key the connection cannot use")
        } catch SSHError.connectionFailed(let message) {
            #expect(message.contains("Unsupported private key format"))
        }
        #expect(throws: SSHError.self) { _ = try connectionOfferedKey(key.privateKey) }
        #expect(throws: (any Error).self) {
            _ = try SSHKeyMaterialParser.keyLibraryFingerprint(key.privateKey, passphrase: "secret")
        }
    }

    @Test(arguments: [
        GeneratedKey.Recipe.sshKeygen(["-t", "ed25519"]),
        GeneratedKey.Recipe.sshKeygen(["-t", "ecdsa", "-b", "256"]),
        GeneratedKey.Recipe.sshKeygen(["-t", "rsa", "-b", "2048", "-m", "PEM"]),
    ])
    func existingFormatsStillWorkEverywhere(_ recipe: GeneratedKey.Recipe) throws {
        let key = try GeneratedKey.make(recipe)
        try SSHKeyMaterialParser.validate(key.privateKey)
        #expect(
            try SSHKeyMaterialParser.keyLibraryFingerprint(key.privateKey, passphrase: nil)
                == normalizeSSHFingerprint(key.fingerprint)
        )
        _ = try connectionOfferedKey(key.privateKey)
    }
}
