import CryptoKit
import Foundation
@preconcurrency import NIOSSH

enum SSHKeyMaterialParser {
    static func normalizedPassphrase(_ passphrase: String?) -> String? {
        guard let passphrase else { return nil }
        let trimmed = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func parseKeyVariants(_ data: Data, passphrase: String?) throws -> [NIOSSHPrivateKey] {
        try OpenSSHPrivateKeyParser.parseKeyVariants(
            data,
            passphrase: normalizedPassphrase(passphrase)
        )
    }

    static func validate(_ data: Data, passphrase: String? = nil) throws {
        _ = try parsePrivateKey(from: data, passphrase: passphrase)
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

    private static func parsePrivateKey(from data: Data, passphrase: String? = nil) throws -> NIOSSHPrivateKey {
        do {
            return try OpenSSHPrivateKeyParser.parse(
                data,
                passphrase: normalizedPassphrase(passphrase)
            )
        } catch OpenSSHKeyParserError.invalidFormat {
            // Fall back to traditional PEM parsing below.
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
            throw SSHError.connectionFailed(
                "This private key is encrypted. Enter its passphrase and try again."
            )
        } catch {
            throw SSHError.connectionFailed(error.localizedDescription)
        }

        guard let pem = String(data: data, encoding: .utf8) else {
            throw SSHError.connectionFailed("SSH key must be UTF-8 text data.")
        }
        return try parsePrivateKey(from: pem)
    }

    private static func parsePrivateKey(from pem: String) throws -> NIOSSHPrivateKey {
        if let key = try? P256.Signing.PrivateKey(pemRepresentation: pem) {
            return NIOSSHPrivateKey(p256Key: key)
        }
        if let key = try? P384.Signing.PrivateKey(pemRepresentation: pem) {
            return NIOSSHPrivateKey(p384Key: key)
        }
        if let key = try? P521.Signing.PrivateKey(pemRepresentation: pem) {
            return NIOSSHPrivateKey(p521Key: key)
        }
        throw SSHError.connectionFailed(
            "Unsupported private key format. Supported: OpenSSH Ed25519/RSA/ECDSA and unencrypted ECDSA PEM."
        )
    }
}

func validatePrivateKeyData(_ data: Data, passphrase: String? = nil) throws {
    try SSHKeyMaterialParser.validate(data, passphrase: passphrase)
}
