import Foundation
import Testing

@testable import NodexLogicChecks

/// Source-level guards on the SSH algorithms that Nodex inherits from its copy of NIOSSH:
///   - **Transport protection**: AES-GCM first, then AES-CTR with HMAC-SHA2 in encrypt-then-MAC mode for servers
///     without GCM. No CBC, no RC4, no SHA-1 or MD5.
///   - **Key exchange**: ML-KEM hybrid when available, plus Curve25519 and NIST P-256 / P-384 / P-521 elliptic
///     curves (no `diffie-hellman-group1-sha1`, no `dhgroup14-sha1`).
///   - **Host keys**: Ed25519 and ECDSA from the library. The app registers RSA itself.
///
/// These tests pin two contracts:
///   1. The copy at `Packages/swift-nio-ssh/` lists exactly these algorithms, so an update that adds one fails here.
///   2. No app source changes the lists (catches a "support my old server" change).
///
/// `HostKeyExchangeTests` and `HybridNegotiationTests` in QA/SSHRuntimeChecks check the names that go over the wire.
struct NIOSSHAlgorithmAllowlistTests {
    private static let connectionStateMachinePath =
        "Packages/swift-nio-ssh/Sources/NIOSSH/Connection State Machine/SSHConnectionStateMachine.swift"
    private static let keyExchangeStateMachinePath =
        "Packages/swift-nio-ssh/Sources/NIOSSH/Key Exchange/SSHKeyExchangeStateMachine.swift"

    @Test
    func nioshhBundledTransportProtectionIsExactlyThis() throws {
        let schemes = try Self.elements(
            of: "static let bundledTransportProtectionSchemes", in: Self.connectionStateMachinePath)
        #expect(
            schemes == [
                "AES256GCMOpenSSHTransportProtection.self",
                "AES128GCMOpenSSHTransportProtection.self",
                "AES256CTRSHA256TransportProtection.self",
                "AES256CTRSHA512TransportProtection.self",
                "AES128CTRSHA256TransportProtection.self",
                "AES128CTRSHA512TransportProtection.self",
            ])
    }

    /// The classical fallback retains its existing elliptic curves; legacy DH groups must stay absent.
    @Test
    func nioshhBundledKeyExchangeKeepsModernFallback() throws {
        let exchanges = try Self.elements(
            of: "static let classicalKeyExchangeImplementations", in: Self.keyExchangeStateMachinePath)
        #expect(
            exchanges == [
                "EllipticCurveKeyExchange<P384.KeyAgreement.PrivateKey>.self",
                "EllipticCurveKeyExchange<P256.KeyAgreement.PrivateKey>.self",
                "EllipticCurveKeyExchange<P521.KeyAgreement.PrivateKey>.self",
                "EllipticCurveKeyExchange<Curve25519.KeyAgreement.PrivateKey>.self",
            ])
        let text = try SourceHarness.text(Self.keyExchangeStateMachinePath)
        #expect(text.contains("[NIOSSHMLKEM768X25519.self] + classicalKeyExchangeImplementations"))
    }

    @Test
    func nioshhBundledHostKeyAlgorithmsAreExactlyThese() throws {
        let algorithms = try Self.elements(
            of: "static let bundledServerHostKeyAlgorithms", in: Self.keyExchangeStateMachinePath)
        #expect(
            algorithms == [
                "\"ssh-ed25519\"", "\"ecdsa-sha2-nistp384\"", "\"ecdsa-sha2-nistp256\"", "\"ecdsa-sha2-nistp521\"",
            ])
    }

    /// The app takes the lists as they are: no assignment, no append and no registration of its own cipher or key
    /// exchange, in any file. The RSA key types are the one thing it registers.
    @Test
    func appDoesNotChangeTheAlgorithmLists() throws {
        let files = try SourceScan.swiftFiles(roots: ["Nodex", "NodexWidgets", "Packages/NodexCore/Sources"])
        #expect(files.contains { $0.lastPathComponent == "RealSSHExecutor.swift" })

        var registrations: [String] = []
        for file in files {
            let source = SourceScan.stripCommentsAndStrings(try String(contentsOf: file, encoding: .utf8))
            for name in [
                "transportProtectionSchemes", "transportProtectionScheme:", "keyExchangeAlgorithms", "keyExchangeAlgorithm:",
            ] {
                #expect(
                    !source.contains(name),
                    "\(file.lastPathComponent) uses '\(name)': review the algorithm lists first"
                )
            }
            if source.contains("NIOSSHAlgorithms.register(") { registrations.append(file.lastPathComponent) }
        }
        #expect(registrations == ["RSAKeySupport.swift"])
    }

    /// The elements of an array literal, without its comments.
    private static func elements(of declaration: String, in path: String) throws -> [String] {
        let source = try SourceHarness.text(path)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        // Past the type annotation, which has brackets of its own.
        let name = try #require(source.range(of: declaration), "\(declaration) not found in \(path)")
        let equals = try #require(source.range(of: "=", range: name.upperBound..<source.endIndex))
        let open = try #require(source.range(of: "[", range: equals.upperBound..<source.endIndex))
        let close = try #require(source.range(of: "]", range: open.upperBound..<source.endIndex))
        return source[open.upperBound..<close.lowerBound]
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
