import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #26 item 27 (D80): capabilities and passwordlessSudo tested for one connection are saved with
/// a server only when it is that same connection (host, port, user, credential). Runs the real
/// ServerSetupCoordinator.submit.
struct OnboardingTestedCapabilitiesTests {
    static let scenarios = ServerDetailPersistenceTests.fileStoreProgram("""
    do {
        let container = try open("i11")
        let env = Env(context: container.mainContext)
        func draft(host: String = "a.example", port: Int = 22, user: String = "root", password: String = "pw-a") -> ServerDraft {
            var d = ServerDraft.prefilled()
            d.host = host; d.port = port; d.username = user; d.password = password; d.tmuxEnabled = true
            return d
        }
        let tested = ServerCapabilities(passwordlessSudo: true, tmuxWorks: false)
        let testedFor = ServerSetupTestIdentity(draft: draft())
        func saved(_ label: String, _ d: ServerDraft) throws {
            let server = try env.coordinator.submit(draft: d, testedCapabilities: tested, testedFor: testedFor, testPassed: true).server
            print("i11:\\(label):caps=\\(server.capabilities != nil),sudo=\\(server.passwordlessSudo),tmux=\\(server.tmuxEnabled)")
        }
        try saved("sameHost", draft())
        try saved("otherHost", draft(host: "b.example"))
        try saved("otherPort", draft(port: 2222))
        try saved("otherUser", draft(user: "admin"))
        try saved("otherPassword", draft(password: "pw-b"))
    }
""")

    static let expected = [
        "i11:sameHost:caps=true,sudo=true,tmux=false",
        "i11:otherHost:caps=false,sudo=false,tmux=true",
        "i11:otherPort:caps=false,sudo=false,tmux=true",
        "i11:otherUser:caps=false,sudo=false,tmux=true",
        "i11:otherPassword:caps=false,sudo=false,tmux=true",
    ]

    @Test(.timeLimit(.minutes(5)))
    func testedCapabilitiesSaveOnlyForTheConnectionTested() throws {
        let lines = try ServerDetailPersistenceTests.run(scenarios: Self.scenarios)
        for line in Self.expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
