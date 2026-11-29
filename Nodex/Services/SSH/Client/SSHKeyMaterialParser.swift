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

    /// The key library's fingerprint for imported key data, from the shared parse.
    static func keyLibraryFingerprint(_ data: Data, passphrase: String?) throws -> String {
        guard let key = try parseKeyVariants(data, passphrase: passphrase).last else {
            throw SSHError.connectionFailed("No valid SSH key found in the imported file.")
        }
        return publicKeyFingerprint(key)
    }

    /// Import validation runs the same parse as the connection and the key library, so a key
    /// accepted here is the key the connection offers (D33).
    private static func parsePrivateKey(from data: Data, passphrase: String? = nil) throws -> NIOSSHPrivateKey {
        do {
            if let key = try parseKeyVariants(data, passphrase: passphrase).first { return key }
        } catch OpenSSHKeyParserError.invalidFormat {
            throw SSHError.connectionFailed(
                "Unsupported private key format. Nodex reads OpenSSH keys (Ed25519, ECDSA, RSA) and unencrypted PEM keys (RSA, or ECDSA on the named P-256, P-384 or P-521 curve). Export or re-create the key in OpenSSH format, for example with ssh-keygen -p -f <key> for PEM RSA and ECDSA keys."
            )
        } catch OpenSSHKeyParserError.encryptedKeyUnsupported {
            throw SSHError.connectionFailed(
                "This private key is encrypted. Enter its passphrase and try again."
            )
        } catch {
            throw SSHError.connectionFailed(error.localizedDescription)
        }
        throw SSHError.connectionFailed("No valid SSH key found in the imported file.")
    }
}

func validatePrivateKeyData(_ data: Data, passphrase: String? = nil) throws {
    try SSHKeyMaterialParser.validate(data, passphrase: passphrase)
}
