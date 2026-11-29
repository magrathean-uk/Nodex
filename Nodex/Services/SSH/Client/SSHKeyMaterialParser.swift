import CryptoKit
import Foundation
@preconcurrency import NIOSSH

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

    /// Import validation runs the same parse as the connection and the key library, so a key
    /// accepted here is the key the connection offers (D33).
    static func validate(_ data: Data, passphrase: String? = nil) throws {
        let keys: [NIOSSHPrivateKey]
        do {
            keys = try parseKeyVariants(data, passphrase: passphrase)
        } catch OpenSSHKeyParserError.invalidFormat {
            throw SSHError.connectionFailed(
                "Unsupported private key format. Supported: OpenSSH Ed25519/RSA/ECDSA, PEM RSA and unencrypted PEM ECDSA (P-256, P-384, P-521)."
            )
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
            throw SSHError.connectionFailed(
                "This private key is encrypted. Enter its passphrase and try again."
            )
        } catch {
            throw SSHError.connectionFailed(error.localizedDescription)
        }
        guard !keys.isEmpty else {
            throw SSHError.connectionFailed("No valid SSH key found in the imported file.")
        }
    }

    /// The key library's fingerprint for imported key data, from the shared parse.
    static func keyLibraryFingerprint(_ data: Data, passphrase: String?) throws -> String {
        guard let key = try parseKeyVariants(data, passphrase: passphrase).last else {
            throw SSHError.connectionFailed("No valid SSH key found in the imported file.")
        }
        return publicKeyFingerprint(key)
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

}

func validatePrivateKeyData(_ data: Data, passphrase: String? = nil) throws {
    try SSHKeyMaterialParser.validate(data, passphrase: passphrase)
}
