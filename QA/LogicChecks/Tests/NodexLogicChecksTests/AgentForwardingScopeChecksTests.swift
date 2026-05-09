import Foundation
import Testing

@testable import NodexLogicChecks

/// Source-level guards locking in the SSH-agent-forwarding security
/// posture: **forwarding is dormant by default and should stay that way
/// without explicit security review.**
///
/// The codebase contains a complete wire-protocol implementation
/// (`Nodex/Services/SSH/Agent/AgentServerHandler.swift`,
/// `Nodex/Services/SSH/Agent/AgentProtocol.swift`) — session-bind
/// verification, identity listing, signature parsing — but it is NOT
/// wired into any NIO channel pipeline anywhere in production. The
/// `SSHConfiguration.forwardAgent` flag (defaulting to `false`) is
/// plumbed but never read in a way that triggers handler installation.
///
/// This is the strongest possible posture: agent forwarding cannot
/// leak the user's local SSH agent identities to a remote server
/// because the handler is never installed. The flag is reserved for a
/// future per-host opt-in surface — when that lands, these tests will
/// fail and force the author to update both the assertion and
/// `docs/improvement/agent-forwarding-audit.md`.
///
/// See also `docs/improvement/agent-forwarding-audit.md`.
struct AgentForwardingScopeChecksTests {
    /// Production source roots scanned by the audit.
    private static let productionRoots = [
        "Nodex/",
        "Packages/NodexCore/Sources/",
    ]

    private func enumerateProductionSwiftFiles() throws -> [URL] {
        let fm = FileManager.default
        var collected: [URL] = []
        for root in Self.productionRoots {
            let rootURL = SourceHarness.repoFile(root)
            guard
                let enumerator = fm.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
            else {
                continue
            }
            for case let url as URL in enumerator
            where url.pathExtension == "swift" {
                collected.append(url)
            }
        }
        return collected
    }

    private func relativePath(of url: URL) -> String {
        let rootPrefix = SourceHarness.repoRoot.path + "/"
        if url.path.hasPrefix(rootPrefix) {
            return String(url.path.dropFirst(rootPrefix.count))
        }
        return url.path
    }

    /// `AgentServerHandler` must not be instantiated outside its own
    /// definition file. Today there are zero callers — the handler
    /// exists as dormant infrastructure. If any production source
    /// starts constructing one, this test fails and forces the author
    /// to add an explicit per-host opt-in gate before merging.
    @Test
    func agentServerHandlerHasNoProductionInstantiations() throws {
        let definitionFile = "Nodex/Services/SSH/Agent/AgentServerHandler.swift"
        // Match `AgentServerHandler(...)` constructor calls (not type refs).
        // The definition file mentions the type name many times; only that
        // file is allowed to use the name in any form.
        for url in try enumerateProductionSwiftFiles() {
            let relative = relativePath(of: url)
            guard relative != definitionFile else { continue }
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(
                !text.contains("AgentServerHandler("),
                "AgentServerHandler instantiated at \(relative) — agent-forwarding security review required"
            )
        }
    }

    /// `AgentServerHandler` must not be added to any NIO channel
    /// pipeline. This catches both `pipeline.addHandler(AgentServerHandler(...))`
    /// and `syncOperations.addHandler(AgentServerHandler(...))` patterns
    /// even if a future caller pre-constructs the handler in a let-binding
    /// (which the previous test catches).
    @Test
    func agentServerHandlerHasNoPipelineWiring() throws {
        for url in try enumerateProductionSwiftFiles() {
            let text = try String(contentsOf: url, encoding: .utf8)
            // Look for any addHandler invocation whose textual surroundings
            // mention AgentServerHandler — heuristic, but tight enough.
            if text.contains("addHandler") && text.contains("AgentServerHandler") {
                let relative = relativePath(of: url)
                let definitionFile = "Nodex/Services/SSH/Agent/AgentServerHandler.swift"
                guard relative != definitionFile else { continue }
                #expect(
                    Bool(false),
                    "AgentServerHandler appears alongside addHandler at \(relative) — pipeline wiring without security review"
                )
            }
        }
    }

    /// `SSHConfiguration.forwardAgent` is plumbed for a future opt-in
    /// surface but must currently default to `false` and have no
    /// consumers that trigger handler installation. This locks in:
    ///   1. The default literal in the init signature.
    ///   2. No production source reads `.forwardAgent` to drive
    ///      `AgentServerHandler` construction (i.e. no
    ///      `if config.forwardAgent { … AgentServerHandler … }` patterns).
    @Test
    func forwardAgentFlagDefaultsToFalseAndDrivesNothing() throws {
        let configText = try String(
            contentsOf: SourceHarness.repoFile("Nodex/Services/SSH/Client/SSHModels.swift"),
            encoding: .utf8
        )
        // Default is `false` in the init signature.
        #expect(
            configText.contains("forwardAgent: Bool = false"),
            "SSHConfiguration.forwardAgent default must be `false`"
        )

        // No production source reads .forwardAgent to gate AgentServerHandler.
        // We approximate "drives nothing" by asserting the flag's name
        // doesn't co-appear with AgentServerHandler in the same file.
        for url in try enumerateProductionSwiftFiles() {
            let relative = relativePath(of: url)
            let text = try String(contentsOf: url, encoding: .utf8)
            // The definition site (SSHModels.swift) is exempt — it just
            // declares the flag. AgentServerHandler.swift is also exempt
            // (it's the type itself).
            guard relative != "Nodex/Services/SSH/Client/SSHModels.swift",
                relative != "Nodex/Services/SSH/Agent/AgentServerHandler.swift"
            else {
                continue
            }
            if text.contains("forwardAgent") && text.contains("AgentServerHandler") {
                #expect(
                    Bool(false),
                    "\(relative) co-references forwardAgent + AgentServerHandler — likely an opt-in gate that needs review"
                )
            }
        }
    }
}
