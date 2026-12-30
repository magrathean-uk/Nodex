import Foundation
import Testing
@testable import NodexLogicChecks

struct SourceRedactionChecksTests {
    @Test
    func sshLoggingRoutesThroughRedaction() throws {
        let diagnosticLog = try SourceHarness.text("Nodex/Services/SSH/Client/SSHDiagnosticLog.swift")
        let diagnostic = try SourceHarness.text("Nodex/Services/SSH/Client/SSHDiagnostic.swift")

        #expect(diagnosticLog.contains("redactedSSHLogMessage("))
        #expect(diagnostic.contains("redactedSSHLogMessage("))
        // The report and the system log both get the connect line: no login name in it, and nothing about a
        // server in the system log as public text.
        let connect = try ConnectionLifecycleRuntimeTests.declaration(
            "func performConnect(", in: "Nodex/Services/SSH/Client/RealSSHExecutor.swift")
        let logged = connect.components(separatedBy: .newlines).filter { $0.contains("diagnostics.log(") }
        #expect(!logged.isEmpty)
        for line in logged { #expect(!line.contains("username"), "\(line)") }
        #expect(!diagnosticLog.contains("privacy: .public"))
    }
}
