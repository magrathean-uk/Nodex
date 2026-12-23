import CryptoKit
import Foundation
@preconcurrency import NIOSSH

/// What the app shows about a private key that opened.
struct SSHKeyDetails: Equatable, Sendable {
    /// SHA256 fingerprint, as `ssh-keygen -l -E sha256` prints it.
    let fingerprint: String
    /// The type and the Base64 text of the public key: a line of authorized_keys without its comment.
    let publicKey: String

    /// "rsa", "ed25519" or "ecdsa", as the key library stores it.
    var keyType: String {
        if publicKey.hasPrefix("ssh-ed25519") { return "ed25519" }
        if publicKey.hasPrefix("ecdsa") { return "ecdsa" }
        return "rsa"
    }
}

/// The answer for one key file and passphrase. Opening an encrypted key derives its AES key, which takes up to
/// seconds, so a screen asks once, off the main thread, and keeps the answer.
struct SSHKeyCheck: Sendable {
    let data: Data
    let passphrase: String?
    let result: Result<SSHKeyDetails, OpenSSHKeyParserError>

    var problem: OpenSSHKeyParserError? {
        if case .failure(let problem) = result { return problem }
        return nil
    }

    static func run(_ data: Data, passphrase: String?) async -> SSHKeyCheck {
        await Task.detached(priority: .userInitiated) {
            let result: Result<SSHKeyDetails, OpenSSHKeyParserError>
            do {
                result = .success(try SSHKeyMaterialParser.details(data, passphrase: passphrase))
            } catch {
                result = .failure(error as? OpenSSHKeyParserError ?? .invalidKeyData)
            }
            return SSHKeyCheck(data: data, passphrase: passphrase, result: result)
        }.value
    }

    /// Whether this is the answer for the given key and passphrase. The passphrase compares as bytes, which is
    /// what the key derivation reads.
    func isFor(_ data: Data, passphrase: String?) -> Bool {
        self.data == data && self.passphrase.map { Data($0.utf8) } == passphrase.map { Data($0.utf8) }
    }
}

enum SSHKeyMaterialParser {
    static func normalizedPassphrase(_ passphrase: String?) -> String? {
        guard let passphrase, !passphrase.isEmpty else { return nil }
        return passphrase
    }

    static func parseKeyVariants(_ data: Data, passphrase: String?) throws -> [NIOSSHPrivateKey] {
        try OpenSSHPrivateKeyParser.parseKeyVariants(
            data,
            passphrase: normalizedPassphrase(passphrase)
        )
    }

    /// Import validation runs the same parse as the connection, so a key accepted here is the key the
    /// connection offers (D33). Throws only OpenSSHKeyParserError. Blocks: screens use SSHKeyCheck.
    static func details(_ data: Data, passphrase: String?) throws -> SSHKeyDetails {
        let variants: [NIOSSHPrivateKey]
        do {
            variants = try parseKeyVariants(data, passphrase: passphrase)
        } catch let problem as OpenSSHKeyParserError {
            throw problem
        } catch {
            // CryptoKit's own errors say nothing a user could act on.
            throw OpenSSHKeyParserError.invalidKeyData
        }
        guard let key = variants.first else { throw OpenSSHKeyParserError.invalidKeyData }
        return SSHKeyDetails(
            fingerprint: publicKeyFingerprint(key),
            publicKey: publicKeyLine(key)
        )
    }

    /// The line for authorized_keys, as `ssh-keygen -y` prints it. Its first word is the key type inside the key
    /// data: NIOSSH writes the signature algorithm there, which for an RSA key is rsa-sha2-512.
    private static func publicKeyLine(_ privateKey: NIOSSHPrivateKey) -> String {
        let line = String(openSSHPublicKey: privateKey.publicKey)
        let words = line.split(separator: " ")
        guard words.count >= 2, let blob = Data(base64Encoded: String(words[1])), blob.count > 4 else { return line }
        let length = blob.prefix(4).reduce(0) { $0 << 8 | Int($1) }
        guard let type = String(data: blob.dropFirst(4).prefix(length), encoding: .utf8), !type.isEmpty else {
            return line
        }
        return "\(type) \(words[1])"
    }

    /// Returns a SHA256 fingerprint string matching `ssh-keygen -l -E sha256` output.
    static func publicKeyFingerprint(_ privateKey: NIOSSHPrivateKey) -> String {
        let line = String(openSSHPublicKey: privateKey.publicKey)
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count >= 2,
              let keyBytes = Data(base64Encoded: String(parts[1])) else { return "(error)" }
        let digest = SHA256.hash(data: keyBytes)
        let b64 = Data(digest).base64EncodedString()
        return normalizeSSHFingerprint("SHA256:\(b64)")
    }

    /// A new Ed25519 key as an OpenSSH private key file. It has no passphrase: the Keychain protects it.
    static func makeEd25519KeyFile() -> Data {
        func string(_ data: Data) -> Data {
            withUnsafeBytes(of: UInt32(data.count).bigEndian) { Data($0) } + data
        }
        let key = Curve25519.Signing.PrivateKey()
        let type = string(Data("ssh-ed25519".utf8))
        let publicKey = key.publicKey.rawRepresentation

        // Two equal check numbers, the key, an empty comment, then 1, 2, 3... up to a multiple of 8 bytes.
        let check = withUnsafeBytes(of: UInt32.random(in: .min ... .max)) { Data($0) }
        var section = check + check + type
        section += string(publicKey)
        section += string(key.rawRepresentation + publicKey)
        section += string(Data())
        var padding: UInt8 = 1
        while section.count % 8 != 0 {
            section.append(padding)
            padding += 1
        }

        var file = Data("openssh-key-v1\0".utf8)
        file += string(Data("none".utf8))  // cipher
        file += string(Data("none".utf8))  // key derivation
        file += string(Data())  // key derivation options
        file += withUnsafeBytes(of: UInt32(1).bigEndian) { Data($0) }  // number of keys
        file += string(type + string(publicKey))
        file += string(section)

        let body = file.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let label = "OPENSSH PRIVATE KEY"
        return Data("-----BEGIN \(label)-----\n\(body)\n-----END \(label)-----\n".utf8)
    }
}

func validatePrivateKeyData(_ data: Data, passphrase: String? = nil) throws {
    _ = try SSHKeyMaterialParser.details(data, passphrase: passphrase)
}
