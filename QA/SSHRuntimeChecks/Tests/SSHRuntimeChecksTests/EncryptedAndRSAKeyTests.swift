import Crypto
import Foundation
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// Encrypted keys and RSA signatures through the app's own code: the real bcrypt key derivation, the real
/// decryption and the real signing. ssh-keygen makes every key and names its fingerprint.
struct EncryptedAndRSAKeyTests {
    private static let passphrase = "correct horse"

    /// A key file from ssh-keygen with its fingerprint, encrypted unless `cipher` is nil.
    private static func makeKey(
        _ arguments: [String], cipher: String?, rounds: [String] = ["-a", "16"], comment: String = ""
    ) throws -> (file: Data, fingerprint: String) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("nodex-encrypted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("id").path
        let encryption = cipher.map { rounds + ["-Z", $0, "-N", passphrase] } ?? ["-N", ""]
        try GeneratedKey.run("ssh-keygen", ["-q"] + arguments + encryption + ["-C", comment, "-f", path])
        let line = try GeneratedKey.run("ssh-keygen", ["-l", "-E", "sha256", "-f", path + ".pub"])
        return (try Data(contentsOf: URL(fileURLWithPath: path)), String(line.split(separator: " ")[1]))
    }

    @Test(arguments: [
        ["-t", "ed25519"], ["-t", "ecdsa", "-b", "256"], ["-t", "rsa", "-b", "2048"],
    ], ["aes256-ctr", "aes128-ctr"])
    func encryptedKeyOpensWithItsPassphraseOnly(arguments: [String], cipher: String) async throws {
        let key = try Self.makeKey(arguments, cipher: cipher)
        let opened = await SSHKeyCheck.run(key.file, passphrase: Self.passphrase)
        #expect(try opened.result.get().fingerprint == normalizeSSHFingerprint(key.fingerprint))
        #expect(await SSHKeyCheck.run(key.file, passphrase: "incorrect horse").problem == .wrongPassphrase)
        #expect(await SSHKeyCheck.run(key.file, passphrase: nil).problem == .encryptedKeyUnsupported)
        #expect(await SSHKeyCheck.run(key.file, passphrase: "").problem == .encryptedKeyUnsupported)
    }

    /// Sign-in reads the passphrase that is stored beside the key, and says which of the two is missing or wrong.
    @Test
    func signInOpensAnEncryptedKeyWithItsStoredPassphrase() throws {
        let key = try Self.makeKey(["-t", "ed25519"], cipher: "aes256-ctr")
        let offered = try connectionOfferedKey(key.file, passphrase: Self.passphrase)
        #expect(SSHKeyMaterialParser.publicKeyFingerprint(offered) == normalizeSSHFingerprint(key.fingerprint))
        for (passphrase, expected) in [
            (nil, "Enter its passphrase"), ("", "Enter its passphrase"), ("incorrect horse", "The passphrase is wrong"),
        ] as [(String?, String)] {
            let error = #expect(throws: SSHError.self) { try connectionOfferedKey(key.file, passphrase: passphrase) }
            guard case .connectionFailed(let message)? = error else {
                Issue.record("unexpected error \(String(describing: error))")
                continue
            }
            #expect(message.contains(expected), "\(message)")
        }
    }

    /// As most people make their key: the tool's own number of rounds, and a comment.
    @Test(arguments: [["-t", "ed25519"], ["-t", "ecdsa"], ["-t", "rsa", "-b", "4096"]])
    func encryptedKeyWithDefaultRoundsAndACommentOpens(arguments: [String]) async throws {
        let key = try Self.makeKey(arguments, cipher: "aes256-ctr", rounds: [], comment: "me@laptop.example")
        let opened = await SSHKeyCheck.run(key.file, passphrase: Self.passphrase)
        #expect(try opened.result.get().fingerprint == normalizeSSHFingerprint(key.fingerprint))
    }

    /// No passphrase helps with a cipher that cannot be read, so the refusal comes before the question.
    @Test
    func unsupportedCipherIsRefusedBeforeThePassphraseIsAskedFor() async throws {
        let key = try Self.makeKey(["-t", "ed25519"], cipher: "aes256-cbc")
        for passphrase in [nil, Self.passphrase] {
            let problem = await SSHKeyCheck.run(key.file, passphrase: passphrase).problem
            #expect(problem == .unsupportedCipher)
            #expect(problem?.localizedDescription.contains("ssh-keygen -p -Z aes256-ctr -f <key>") == true)
        }
    }

    /// The .pub file beside a key is the easiest wrong choice. Nothing may ask for its passphrase.
    @Test
    func publicKeyFileIsRefusedWithTheConversionHint() {
        expectRefusedWithConversionHint(
            Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA user@example.com\n".utf8))
    }

    /// Every variant that sign-in offers makes a signature that its public key accepts, and only for its data.
    @Test
    func rsaKeySignsForItsPublicKey() throws {
        let key = try Self.makeKey(["-t", "rsa", "-b", "2048"], cipher: nil)
        let variants = try SSHKeyMaterialParser.parseKeyVariants(key.file, passphrase: nil)
        #expect(variants.count == 2)
        let digest = SHA256.hash(data: Data("sign-in".utf8))
        for variant in variants {
            let signature = try variant.sign(digest: digest)
            #expect(variant.publicKey.isValidSignature(signature, for: digest))
            #expect(!variant.publicKey.isValidSignature(signature, for: SHA256.hash(data: Data("other".utf8))))
        }
    }

    /// Too small to sign with: said at import, not at sign-in as a key the server rejected.
    @Test
    func smallRSAKeyIsRefusedAtImport() async throws {
        let key = try Self.makeKey(["-t", "rsa", "-b", "1024"], cipher: nil)
        let problem = await SSHKeyCheck.run(key.file, passphrase: nil).problem
        #expect(problem == .rsaKeyTooSmall)
        #expect(problem?.localizedDescription.contains("2048") == true)
    }

    /// Some programs made "2048-bit" keys that lack a bit.
    @Test
    func rsaKeyThatLacksABitIsTaken() async throws {
        let key = try Self.makeKey(["-t", "rsa", "-b", "2047"], cipher: nil)
        #expect(await SSHKeyCheck.run(key.file, passphrase: nil).problem == nil)
    }

    /// Apple's frameworks stop at 8192 bits. The message says so, instead of calling the key damaged.
    @Test
    func largeRSAKeyIsRefusedAtImport() async throws {
        let largest = try Self.makeKey(["-t", "rsa", "-b", "8192"], cipher: nil)
        #expect(await SSHKeyCheck.run(largest.file, passphrase: nil).problem == nil)
        let key = try Self.makeKey(["-t", "rsa", "-b", "8200"], cipher: nil)
        let problem = await SSHKeyCheck.run(key.file, passphrase: nil).problem
        #expect(problem == .rsaKeyTooLarge)
        #expect(problem?.localizedDescription.contains("8192") == true)
    }

    /// A key made in the app is one that ssh-keygen reads, with the public line that the library copies.
    @Test
    func createdKeyIsReadBySSHKeygen() throws {
        let file = SSHKeyMaterialParser.makeEd25519KeyFile()
        let details = try SSHKeyMaterialParser.details(file, passphrase: nil)
        #expect(details.keyType == "ed25519")
        #expect(SSHKeyMaterialParser.makeEd25519KeyFile() != file)

        let path = FileManager.default.temporaryDirectory.appendingPathComponent("nodex-created-\(UUID().uuidString)").path
        #expect(FileManager.default.createFile(atPath: path, contents: file, attributes: [.posixPermissions: 0o600]))
        defer { try? FileManager.default.removeItem(atPath: path) }
        let publicLine = try GeneratedKey.run("ssh-keygen", ["-y", "-f", path])
        #expect(publicLine.trimmingCharacters(in: .whitespacesAndNewlines) == details.publicKey)
    }
}
