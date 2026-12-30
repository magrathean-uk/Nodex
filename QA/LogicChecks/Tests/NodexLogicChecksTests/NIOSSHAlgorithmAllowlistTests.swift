import Foundation
import Testing

/// No app source changes the SSH algorithms that Nodex inherits from its copy of NIOSSH (catches a "support my old
/// server" change). The app registers RSA itself.
///
/// `HostKeyExchangeTests` in QA/SSHRuntimeChecks checks the host key, cipher and MAC names that go over the wire,
/// and `HybridNegotiationTests` the key exchange names that a client offers by default.
struct NIOSSHAlgorithmAllowlistTests {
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
}
