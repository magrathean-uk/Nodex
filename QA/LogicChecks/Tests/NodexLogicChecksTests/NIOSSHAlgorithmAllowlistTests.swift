import Foundation
import Testing

@testable import NodexLogicChecks

/// Source-level guards on the SSH algorithm allowlist that Nodex inherits
/// from NIOSSH's `bundledTransportProtectionSchemes` and
/// `bundledKeyExchangeImplementations`.
///
/// NIOSSH 2.x ships a deliberately tight default set:
///   - **Transport protection**: AES-GCM 256 + AES-GCM 128 (AEAD ciphers
///     only — no CBC, no RC4, no separate HMAC needed).
///   - **Key exchange**: Curve25519 + NIST P-256 / P-384 / P-521 elliptic
///     curves (no `diffie-hellman-group1-sha1`, no `dhgroup14-sha1`).
///
/// These tests pin two contracts:
///   1. The NIOSSH version vendored at `Packages/swift-nio-ssh/` still
///      ships the modern-only defaults (catches a regression on bump).
///   2. `RealSSHExecutor` does NOT override the allowlists with weaker
///      sets (catches a future "let me add legacy support" mistake).
///
/// See `docs/improvement/nioshh-algorithm-audit.md` for rationale and
/// the full inherited posture.
struct NIOSSHAlgorithmAllowlistTests {
    private static let connectionStateMachinePath =
        "Packages/swift-nio-ssh/Sources/NIOSSH/Connection State Machine/SSHConnectionStateMachine.swift"
    private static let constantsPath =
        "Packages/swift-nio-ssh/Sources/NIOSSH/Constants.swift"
    private static let keyExchangeStateMachinePath =
        "Packages/swift-nio-ssh/Sources/NIOSSH/Key Exchange/SSHKeyExchangeStateMachine.swift"
    private static let executorPath =
        "Nodex/Services/SSH/Client/RealSSHExecutor.swift"

    /// `bundledTransportProtectionSchemes` includes both AES-GCM
    /// variants and explicitly excludes legacy ciphers / separate-MAC
    /// schemes. NIOSSH only ships AEAD modes by design — this test
    /// fails if a future bump adds something else.
    @Test
    func nioshhBundledTransportProtectionIsAEADOnly() throws {
        let text = try Self.firstReadableSource([Self.connectionStateMachinePath, Self.constantsPath])

        // The bundled list section is short — slice out just the array
        // literal body. Skip past the type annotation by anchoring on the
        // `=` that introduces the value.
        guard
            let nameRange = text.range(of: "public static let bundledTransportProtectionSchemes")
                ?? text.range(of: "static let bundledTransportProtectionSchemes"),
            let equalsRange = text.range(of: "=", range: nameRange.upperBound..<text.endIndex),
            let openBracket = text.range(of: "[", range: equalsRange.upperBound..<text.endIndex),
            let closeBracket = text.range(of: "]", range: openBracket.upperBound..<text.endIndex)
        else {
            #expect(Bool(false), "bundledTransportProtectionSchemes literal not found in vendored NIOSSH")
            return
        }
        let listBody = String(text[openBracket.upperBound..<closeBracket.lowerBound])

        // Modern AEAD ciphers MUST be present.
        #expect(listBody.contains("AES256GCMOpenSSHTransportProtection"))
        #expect(listBody.contains("AES128GCMOpenSSHTransportProtection"))

        // Legacy/weak schemes MUST NOT appear.
        let forbidden = [
            "CBC",
            "RC4",
            "TripleDES",
            "Plain",
            "NULL",
            "HMACSHA1",  // NIOSSH doesn't use HMAC at all (AEAD only) but guard anyway
            "HMACMD5",
        ]
        for term in forbidden {
            #expect(
                !listBody.contains(term),
                "weak/legacy scheme '\(term)' appears in bundledTransportProtectionSchemes"
            )
        }
    }

    /// `bundledKeyExchangeImplementations` is elliptic-curve only.
    /// All four curves NIOSSH ships are modern; legacy DH groups must
    /// stay absent.
    @Test
    func nioshhBundledKeyExchangeIsEllipticCurveOnly() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile(Self.keyExchangeStateMachinePath),
            encoding: .utf8
        )

        guard
            let nameRange = text.range(of: "static let supportedKeyExchangeImplementations")
                ?? text.range(of: "static let bundledKeyExchangeImplementations"),
            let equalsRange = text.range(of: "=", range: nameRange.upperBound..<text.endIndex),
            let openBracket = text.range(of: "[", range: equalsRange.upperBound..<text.endIndex),
            let closeBracket = text.range(of: "]", range: openBracket.upperBound..<text.endIndex)
        else {
            #expect(Bool(false), "key exchange implementations literal not found in vendored NIOSSH")
            return
        }
        let listBody = String(text[openBracket.upperBound..<closeBracket.lowerBound])

        // Modern KEX MUST be present (Curve25519 + NIST P-256/384/521).
        #expect(listBody.contains("Curve25519"))
        #expect(listBody.contains("P256"))
        #expect(listBody.contains("P384"))
        #expect(listBody.contains("P521"))
        #expect(listBody.contains("EllipticCurveKeyExchange"))

        // Legacy DH groups / SHA1-based KEX MUST NOT appear.
        let forbidden = [
            "DiffieHellman",
            "DHGroup1",
            "DHGroup14",
            "SHA1KeyExchange",
            "RSAKeyExchange",
        ]
        for term in forbidden {
            #expect(
                !listBody.contains(term),
                "legacy KEX '\(term)' appears in bundledKeyExchangeImplementations"
            )
        }
    }

    /// `RealSSHExecutor` constructs `SSHClientConfiguration` via its
    /// 2-arg init (just the auth delegates) and does NOT mutate the
    /// algorithm-allowlist fields. This is the safe default — we
    /// inherit NIOSSH's bundled lists. If a future change starts
    /// overriding either field with a custom set, this test fails
    /// and forces the author to update both the assertion AND the
    /// audit doc.
    @Test
    func realSSHExecutorDoesNotOverrideAlgorithmAllowlists() throws {
        let text = try String(
            contentsOf: SourceHarness.repoFile(Self.executorPath),
            encoding: .utf8
        )

        // Direct mutations of the bundled-list fields would drop us out
        // of the inherited defaults. Forbid both the lvalue and the
        // shorthand-init keyword forms.
        let forbiddenPatterns = [
            ".transportProtectionSchemes =",
            ".transportProtectionSchemes:",
            ".keyExchangeAlgorithms =",
            ".keyExchangeAlgorithms:",
            "transportProtectionSchemes:",
            "keyExchangeAlgorithms:",
        ]
        for pattern in forbiddenPatterns {
            #expect(
                !text.contains(pattern),
                "RealSSHExecutor overrides '\(pattern)' — algorithm allowlist review required"
            )
        }

        // Positive sanity check: the file must construct
        // `SSHClientConfiguration` (or `.init(`) with just the two
        // auth delegates, inheriting the bundled lists.
        #expect(text.contains("userAuthDelegate"))
        #expect(text.contains("serverAuthDelegate"))
    }

    private static func firstReadableSource(_ paths: [String]) throws -> String {
        for path in paths {
            let url = SourceHarness.repoFile(path)
            if FileManager.default.fileExists(atPath: url.path) {
                return try String(contentsOf: url, encoding: .utf8)
            }
        }
        throw CocoaError(.fileNoSuchFile)
    }
}
