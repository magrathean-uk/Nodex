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
            d.distro = .fedora  // as the test on testedFor detected it
            return d
        }
        let tested = ServerCapabilities(passwordlessSudo: true, tmuxWorks: false)
        let testedFor = ServerSetupTestIdentity(draft: draft())
        func saved(_ label: String, _ d: ServerDraft) throws {
            let result = try env.coordinator.submit(draft: d, testedCapabilities: tested, testedFor: testedFor, testPassed: true)
            let server = result.server
            print("i11:\\(label):caps=\\(server.capabilities != nil),sudo=\\(server.passwordlessSudo),tmux=\\(server.tmuxEnabled),connect=\\(result.shouldConnect),distro=\\(server.distro.rawValue)")
        }
        try saved("sameHost", draft())
        try saved("otherHost", draft(host: "b.example"))
        try saved("otherPort", draft(port: 2222))
        try saved("otherUser", draft(user: "admin"))
        try saved("otherPassword", draft(password: "pw-b"))
        // After a passed test the host is edited and "Later" is chosen.
        var later = draft(host: "b.example")
        later.authChoice = .none
        try saved("later", later)

        // The distribution was read, but not the capabilities.
        let half = try env.coordinator.submit(draft: draft(), testedCapabilities: nil, testedFor: testedFor, testPassed: false)
        print("i11:onlyDistro:caps=\\(half.server.capabilities != nil),connect=\\(half.shouldConnect),distro=\\(half.server.distro.rawValue)")

        // Item 2: a test that started on A completes after the password was edited to a wrong one.
        let startedA = ServerSetupTestIdentity(draft: draft())
        print("i11:currentSame:\\(env.coordinator.testStillCurrent(startedA, for: draft()))")
        print("i11:currentAfterWrongPassword:\\(env.coordinator.testStillCurrent(startedA, for: draft(password: "wrong")))")
        print("i11:currentAfterHostEdit:\\(env.coordinator.testStillCurrent(startedA, for: draft(host: "b.example")))")
        // Item 3: a canonically equivalent Unicode spelling is a different SSH username (different bytes).
        let composed = draft(user: "caf\\u{E9}")
        let decomposed = draft(user: "cafe\\u{301}")
        print("i11:unicodeUserSameIdentity:\\(ServerSetupTestIdentity(draft: composed) == ServerSetupTestIdentity(draft: decomposed))")
        print("i11:unicodeUserCurrent:\\(env.coordinator.testStillCurrent(ServerSetupTestIdentity(draft: composed), for: decomposed))")
        // The field compares both spellings as equal text, so no edit clears the passed test: the save must.
        for (label, d) in [("composed", composed), ("decomposed", decomposed)] {
            let result = try env.coordinator.submit(
                draft: d, testedCapabilities: tested, testedFor: ServerSetupTestIdentity(draft: composed), testPassed: true)
            print("i11:unicode:\\(label):caps=\\(result.server.capabilities != nil),connect=\\(result.shouldConnect)")
        }

        // The readings of a test on "root" go to the server saved from it, whichever comes first.
        do {
            func other(_ user: String) throws -> HostConfig {
                try env.coordinator.submit(draft: draft(user: user), testedCapabilities: nil, testPassed: false).server
            }
            let mine = try env.coordinator.submit(draft: draft(), testedCapabilities: tested, testedFor: testedFor, testPassed: true).server
            let prefetch = ServerSetupPrefetch<String>(testedFor: testedFor)
            prefetch.readings = "readings"
            print("i11:prefetch:unsaved=\\(prefetch.readings(for: mine) ?? "nil")")
            prefetch.serverSaved(mine, from: draft())
            print("i11:prefetch:mine=\\(prefetch.readings(for: mine) ?? "nil"),none=\\(prefetch.readings(for: nil) ?? "nil")")
            print("i11:prefetch:sameEndpoint=\\(prefetch.readings(for: try other("root")) ?? "nil"),otherCase=\\(prefetch.readings(for: try other("Root")) ?? "nil")")
            @MainActor func edited(_ change: (inout HostConfig) -> Void) -> String {
                var server = mine
                change(&server)
                return prefetch.readings(for: server) ?? "nil"
            }
            print("i11:prefetch:renamed=\\(edited { $0.displayName = "x" }),host=\\(edited { $0.hostname = "b.example" }),port=\\(edited { $0.port = 23 }),case=\\(edited { $0.username = "Root" }),key=\\(edited { $0.authMethod = .none })")
            let late = ServerSetupPrefetch<String>(testedFor: testedFor)
            late.serverSaved(mine, from: draft())
            let before = late.readings(for: mine) ?? "nil"
            late.readings = "late"
            print("i11:prefetch:before=\\(before),late=\\(late.readings(for: mine) ?? "nil"),lateOther=\\(late.readings(for: try other("root")) ?? "nil")")
            late.serverSaved(mine, from: draft(user: "Root"))
            print("i11:prefetch:savedFromOtherDraft=\\(late.readings(for: mine) ?? "nil")")
        }
        // Item 4: a byte moved from the end of the key to the start of the passphrase is a different credential.
        func keyDraft(_ key: String, _ pass: String) -> ServerDraft {
            var d = draft()
            d.authChoice = .sshKey; d.keyData = Data(key.utf8); d.sshKeyPassphrase = pass
            return d
        }
        print("i11:movedByteSameIdentity:\\(ServerSetupTestIdentity(draft: keyDraft("KEY ", "x")) == ServerSetupTestIdentity(draft: keyDraft("KEY", " x")))")
    }
""")

    static let expected = [
        "i11:sameHost:caps=true,sudo=true,tmux=false,connect=true,distro=fedora",
        "i11:otherHost:caps=false,sudo=false,tmux=true,connect=false,distro=debian",
        "i11:otherPort:caps=false,sudo=false,tmux=true,connect=false,distro=debian",
        "i11:otherUser:caps=false,sudo=false,tmux=true,connect=false,distro=debian",
        "i11:otherPassword:caps=false,sudo=false,tmux=true,connect=false,distro=debian",
        "i11:later:caps=false,sudo=false,tmux=true,connect=false,distro=debian",
        "i11:onlyDistro:caps=false,connect=false,distro=fedora",
        "i11:currentSame:true",
        "i11:currentAfterWrongPassword:false",
        "i11:currentAfterHostEdit:false",
        "i11:unicodeUserSameIdentity:false",
        "i11:unicodeUserCurrent:false",
        "i11:unicode:composed:caps=true,connect=true",
        "i11:unicode:decomposed:caps=false,connect=false",
        "i11:prefetch:unsaved=nil",
        "i11:prefetch:mine=readings,none=nil",
        "i11:prefetch:sameEndpoint=nil,otherCase=nil",
        "i11:prefetch:renamed=readings,host=nil,port=nil,case=nil,key=nil",
        "i11:prefetch:before=nil,late=late,lateOther=nil",
        "i11:prefetch:savedFromOtherDraft=nil",
        "i11:movedByteSameIdentity:false",
    ]

    /// Items 1 and 2 (the SwiftUI view and the real transport cannot be built here, so these are
    /// comment- and string-stripped source checks): the onboarding test runs every command on private
    /// connections, never on the shared pool, and applies a result only while it is the running test and the draft
    /// still matches the identity it started with.
    @Test
    func onboardingTestStaysOutOfThePoolAndDropsStaleResults() throws {
        let view = SourceScan.stripCommentsAndStrings(
            try SourceHarness.text("Nodex/UI/Screens/Onboarding/OnboardingView.swift"))
        let test = try #require(view.range(of: "private func testAuthentication(_ testID: UUID) async {"))
        let end = try #require(view.range(of: "private func preflightCapabilities("))
        let body = String(view[test.upperBound..<end.lowerBound])
        func index(_ needle: String) throws -> String.Index { try #require(body.range(of: needle)?.lowerBound, "missing \(needle)") }
        // No disconnect of the saved server's session, no command and no reading through the pool anywhere in the
        // flow: a pooled connection would stay open after the user cancels.
        #expect(!view.contains("disconnect(server:"), "the test must not tear down a saved server's session")
        #expect(!view.contains("SSHClient.shared.executeDirect"))
        #expect(!view.contains("viewModel.monitoringService"))
        let echo = try index("SSHClient.shared.executeOnPrivateConnection(")
        let session = try index("SSHClient.shared.openPrivateSession(on: config)")
        #expect(echo < session, "the credential is proved before anything is read")
        #expect(body.contains("defer { if !isHandedOver { session.close() } }"))
        #expect(body.contains("MonitoringService(sshClient: session)"))
        // The identity rule is one function, which also knows a cancelled or replaced test.
        let current = try #require(view.range(of: "private func isCurrent("))
        #expect(view[current.upperBound...].prefix(200)
            .contains("authTestID == testID && setup.testStillCurrent(identity, for: draft)"))
        // After the echo, after the distro probe, after the capability probe, and in the failure path.
        #expect(body.components(separatedBy: "guard isCurrent(testID,").count - 1 == 4, "each result path must check the test")
        let caps = try index("testedCapabilities = caps")
        let probe = try index("fetchCapabilities(host: config)")
        let firstCheckAfterProbe = try #require(body[probe...].range(of: "guard isCurrent(")?.lowerBound)
        #expect(firstCheckAfterProbe < caps)
        // The failure path checks before it writes the failure state.
        let catchRange = try #require(body.range(of: "} catch {", options: .backwards))
        #expect(body[catchRange.upperBound...].prefix(80).contains("guard isCurrent("))
    }

    /// Cancel, the swiped sheet, every edit and a new test drop the last test whole, with its connection.
    @Test
    func anEndedTestLeavesNoResultAndNoConnection() throws {
        let view = SourceScan.stripCommentsAndStrings(
            try SourceHarness.text("Nodex/UI/Screens/Onboarding/OnboardingView.swift"))
        let start = try #require(view.range(of: "private func clearTest() {"))
        let end = try #require(view.range(of: "private func isCurrent("))
        let clear = view[start.upperBound..<end.lowerBound]
        for reset in [
            "authTask?.cancel()", "authTestID = nil", "test = OnboardingTestResult()", "onboardingPrefetchTask?.cancel()",
            "onboardingPrefetch = nil", "draft.distro = ServerDraft.prefilled().distro",
        ] {
            #expect(clear.contains(reset), "missing \(reset)")
        }
        #expect(view.contains("if !didCompleteOnboarding { clearTest() }"))
        // The readings reach the app only through the check of the server they belong to.
        #expect(view.components(separatedBy: "viewModel.applyOnboardingPrefetch(").count - 1 == 1)
        #expect(view.contains("guard let readings = prefetch.readings(for: selected) else { return }"))
        #expect(view.contains("onboardingPrefetch.serverSaved(result.server, from: draft)"))
        #expect(view.components(separatedBy: "onEdit: clearTest").count - 1 == 2, "both steps clear on an edit")
        let session = SourceScan.stripCommentsAndStrings(
            try SourceHarness.text("Nodex/Services/SSH/Client/PrivateSSHSession.swift"))
        for pooled in ["connections[", "authTrackers", "shellRunners", "resolveConnection(", "disconnect("] {
            #expect(!session.contains(pooled), "a private session must not touch \(pooled)")
        }
        #expect(session.contains("KnownHostsStore.shared.isAvailable"))
        #expect(session.components(separatedBy: "HostKeyHoldCheck.verify()").count - 1 == 3)
    }

    /// The save tells two spellings of one text apart, so an edit from one to the other must end the test as well.
    @Test
    func anotherSpellingIsAnEdit() throws {
        let path = "Nodex/UI/Screens/Onboarding/OnboardingConnectionAuthStep.swift"
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: ConnectionLifecycleRuntimeTests.declaration("struct SentText: Equatable {", in: path) + #"""

                print("caf\u{E9}" == "cafe\u{301}", SentText("caf\u{E9}") == SentText("cafe\u{301}"), SentText("a") == SentText("a"))
                """#)
        #expect(output == "true false true\n")
        let step = try SourceHarness.text(path)
        for field in ["ServerInputNormalizer.username(draft.username)", "draft.password", "draft.sshKeyPassphrase"] {
            #expect(step.contains(".onChange(of: SentText(\(field)))"), "\(field)")
        }
    }

    /// The private connection method keeps out of the pool: it never reads or writes `connections`,
    /// `authTrackers` or the runners, builds its own connection and tracker, and closes in a defer.
    @Test
    func privateConnectionNeverEntersThePool() throws {
        let source = SourceScan.stripCommentsAndStrings(
            try SourceHarness.text("Nodex/Services/SSH/Client/RealSSHExecutor+PrivateConnection.swift"))
        let start = try #require(source.range(of: "func executeOnPrivateConnection("))
        let body = String(source[start.lowerBound...])
        for pooled in ["connections", "authTrackers", "shellRunners", "resolveConnection(", "disconnect("] {
            #expect(!body.contains(pooled), "private connection must not touch \(pooled)")
        }
        #expect(body.contains("SSHActiveConnection("))
        #expect(body.contains("SSHAuthenticationCoordinator.makeTracker(for: server)"))
        #expect(body.contains("performConnect("))
        #expect(body.contains("runDirectCommand("))
        #expect(body.contains("KnownHostsStore.shared.isAvailable"))
        #expect(body.components(separatedBy: "HostKeyHoldCheck.verify()").count - 1 >= 3)
        let deferRange = try #require(body.range(of: "defer { Task { await connection.close() } }"))
        #expect(deferRange.lowerBound < (try #require(body.range(of: "performConnect("))).lowerBound)
    }

    @Test(.timeLimit(.minutes(5)))
    func testedCapabilitiesSaveOnlyForTheConnectionTested() throws {
        let lines = try ServerDetailPersistenceTests.run(scenarios: Self.scenarios)
        for line in Self.expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }
}
