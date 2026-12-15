// Fuzz target: Nodex OpenSSHPrivateKeyParser (Nodex/Services/SSH/Encryption) including BcryptKDF, the C bcrypt_pbkdf,
// the AES-CTR path (CommonCrypto on device, a swift-crypto shim here), the traditional PEM paths (PKCS#1 RSA, SEC1 EC,
// PKCS#8) and RSAKeySupport.
// Input: the text of a private key file ("-----BEGIN OPENSSH PRIVATE KEY-----" ... base64 ..., or a PEM block).
//
// KDF cap: the product caps the bcrypt `rounds` field of a key file at 1024, which is still seconds of CPU per
// parse (a KDF benchmark, not a parser test). Before parsing, the harness decodes the key envelope and rewrites any
// bcrypt rounds above 2 to 2; keys with rounds <= 2 are passed untouched. The product's own cap (rounds 0 and
// > 1024 rejected) is therefore only reachable at the boundary values the harness leaves alone (0, 1, 2).
// The passphrase is the fixed string "fuzz" (the seeds are encrypted with it) and the same input is also parsed
// with no passphrase. Input cap 8 KiB; RSA keys are parsed but never used to sign (RSA signing and key
// validation cost grows with the modulus the fuzzer invents).
//
// Oracles beyond crashes: parse() with no passphrase must not succeed on a key isEncrypted() calls encrypted;
// parse(Data) and parse(String) agree; parse() success implies parseKeyVariants() returns at least one key and
// parseSigner() succeeds; publicKeyBlob() of a signer is never empty.
import Foundation
import NIOCore
import NIOSSH
import CommonCrypto
@testable import NodexSSH

private let beginMarker = "-----BEGIN OPENSSH PRIVATE KEY-----"
private let endMarker = "-----END OPENSSH PRIVATE KEY-----"

/// Returns the key text with a bcrypt rounds field above 2 replaced by 2, or the original text.
private func clampBcryptRounds(_ text: String) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.hasPrefix(beginMarker) else { return text }
    let payload = trimmed
        .replacingOccurrences(of: beginMarker, with: "")
        .replacingOccurrences(of: endMarker, with: "")
        .replacingOccurrences(of: "\n", with: "")
        .replacingOccurrences(of: "\r", with: "")
    guard var raw = Data(base64Encoded: payload) else { return text }
    let magic = Array("openssh-key-v1".utf8) + [0]
    guard raw.count > magic.count, Array(raw.prefix(magic.count)) == magic else { return text }
    var offset = magic.count

    func readU32(_ at: Int) -> Int? {
        guard at >= 0, at + 4 <= raw.count else { return nil }
        return Int(raw[raw.startIndex + at]) << 24 | Int(raw[raw.startIndex + at + 1]) << 16
            | Int(raw[raw.startIndex + at + 2]) << 8 | Int(raw[raw.startIndex + at + 3])
    }
    func skipString() -> (start: Int, length: Int)? {
        guard let length = readU32(offset), length <= raw.count - offset - 4 else { return nil }
        let start = offset + 4
        offset = start + length
        return (start, length)
    }

    guard skipString() != nil, let kdf = skipString(), let options = skipString() else { return text }
    guard String(decoding: raw[(raw.startIndex + kdf.start)..<(raw.startIndex + kdf.start + kdf.length)], as: UTF8.self) == "bcrypt",
          let saltLength = readU32(options.start), saltLength <= options.length - 8
    else { return text }
    let roundsAt = options.start + 4 + saltLength
    guard let rounds = readU32(roundsAt), rounds > 2 else { return text }
    raw[raw.startIndex + roundsAt] = 0
    raw[raw.startIndex + roundsAt + 1] = 0
    raw[raw.startIndex + roundsAt + 2] = 0
    raw[raw.startIndex + roundsAt + 3] = 2
    return beginMarker + "\n" + raw.base64EncodedString() + "\n" + endMarker + "\n"
}

// Known-answer mode: NODEX_FUZZ_KAT=<dir> parses every file in <dir> (passphrase "fuzz", no rounds clamp), prints the
// outcome per file and exits. Used to prove that the seeds decrypt through the CommonCrypto shim and BcryptKDF.
@_cdecl("LLVMFuzzerInitialize")
public func fuzzInitialize(_ argc: UnsafeMutablePointer<CInt>?, _ argv: UnsafeMutablePointer<UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>?>?) -> CInt {
    guard let dir = ProcessInfo.processInfo.environment["NODEX_FUZZ_KAT"] else { return 0 }
    if dir == "selftest" {
        // Fixed-input outputs of BcryptKDF and the AES-CTR shim, compared by the caller against python bcrypt/cryptography.
        let salt = Data((0..<16).map { UInt8($0 + 1) })
        for rounds in [1, 2, 3] as [UInt32] {
            for length in [32, 48] {
                let key = try? BcryptKDF.deriveKey(password: Data("fuzz".utf8), salt: salt, rounds: rounds, length: length)
                print("bcrypt rounds=\(rounds) len=\(length) \(key.map { $0.map { String(format: "%02x", $0) }.joined() } ?? "error")")
            }
        }
        let key = Data((0..<32).map { UInt8($0) }), iv = Data((0..<16).map { UInt8(0xf0 + $0) })
        var cryptor: CCCryptorRef?
        _ = key.withUnsafeBytes { k in iv.withUnsafeBytes { i in
            CCCryptorCreateWithMode(CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES128), CCPadding(ccNoPadding),
                                    i.baseAddress, k.baseAddress, key.count, nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor) } }
        var out = [UInt8](repeating: 0, count: 80), moved = 0
        let input = [UInt8](repeating: 0, count: 80)
        _ = CCCryptorUpdate(cryptor!, input, 80, &out, 80, &moved)
        print("aes256ctr keystream \(out.map { String(format: "%02x", $0) }.joined())")
        exit(0)
    }
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted()
    for name in names {
        guard let text = try? String(contentsOfFile: dir + "/" + name, encoding: .utf8) else { continue }
        func outcome(_ passphrase: String?) -> String {
            do {
                let signer = try OpenSSHPrivateKeyParser.parseSigner(text, passphrase: passphrase)
                return "ok(\(String(describing: signer).prefix(12)))"
            } catch { return "error(\(error))" }
        }
        print("\(name): none=\(outcome(nil)) fuzz=\(outcome("fuzz"))")
    }
    exit(0)
}

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ data: UnsafePointer<UInt8>?, _ size: Int) -> CInt {
    guard let data, size >= 1, size <= 8192 else { return 0 }
    let bytes = Data(UnsafeBufferPointer(start: data, count: size))
    guard let original = String(data: bytes, encoding: .utf8) else {
        // Data overloads must reject invalid UTF-8 without trapping.
        _ = try? OpenSSHPrivateKeyParser.parse(bytes, passphrase: nil)
        _ = try? OpenSSHPrivateKeyParser.publicKeyInfo(bytes)
        _ = try? OpenSSHPrivateKeyParser.isEncrypted(bytes)
        return 0
    }
    let text = clampBcryptRounds(original)

    let encrypted = try? OpenSSHPrivateKeyParser.isEncrypted(text)
    _ = try? OpenSSHPrivateKeyParser.publicKeyInfo(text)

    for passphrase in [nil, "fuzz"] as [String?] {
        let key = try? OpenSSHPrivateKeyParser.parse(text, passphrase: passphrase)
        let variants = try? OpenSSHPrivateKeyParser.parseKeyVariants(text, passphrase: passphrase)
        if key != nil {
            if passphrase == nil, encrypted == true {
                fatalError("parse() without a passphrase succeeded although isEncrypted is true")
            }
            guard let variants, !variants.isEmpty else { fatalError("parse() succeeded but parseKeyVariants() is empty") }
            guard (try? OpenSSHPrivateKeyParser.parse(Data(text.utf8), passphrase: passphrase)) != nil else {
                fatalError("parse(String) succeeded but parse(Data) failed")
            }
            guard let signer = try? OpenSSHPrivateKeyParser.parseSigner(text, passphrase: passphrase) else {
                fatalError("parse() succeeded but parseSigner() failed")
            }
            if let blob = try? signer.publicKeyBlob(), blob.isEmpty { fatalError("empty public key blob") }
            switch signer {
            case .rsa: break
            default: _ = try? signer.sign(data: Data("nodex fuzz".utf8))
            }
        }
    }
    return 0
}
