import Foundation
import Testing

/// Issues #8 and #16, and the lane B follow-ups D30, D32 and D34 to D37: behaviour checks that compile the
/// app's own connection lifecycle (AppViewModel+Connection.swift whole, ServerMonitorSession with the gated
/// client every remote call goes through, FeaturePollCoordinator, the trust adapter and HostKeyPromptCenter
/// that present host-key prompts and alerts, and the lifecycle functions of the other AppViewModel files,
/// cut from their source by name) against a fake SSH transport behind that client, fake remote reads that
/// run on it (as MonitoringService does) and a fake row store.
/// Only stored state and collaborators outside the lifecycle are stand-ins, so a regression in the
/// app code turns these red.
struct ConnectionLifecycleRuntimeTests {
    /// The source of one declaration, from start through its matching closing brace.
    static func declaration(_ start: String, in path: String) throws -> String {
        try SourceHarness.declaration(start, in: path)
    }

    static let members: [(String, String)] = [
        ("Nodex/App/AppViewModel.swift", "var hostConfig: HostConfig {"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func cancelBackgroundDisconnect()"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func screensAreInFront()"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func sceneDidBecomeActive()"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func sceneDidBecomeInactive()"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func sceneDidEnterBackground()"),
        ("Nodex/App/AppViewModel+Helpers.swift", "func selectServer("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func switchServerAndReconnect("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func updateServerFields("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func commitServerCredentials("),
        ("Nodex/App/AppViewModel+Helpers.swift", "private func didSaveServer("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func addServer("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func deleteServer("),
        ("Nodex/App/AppViewModel+Helpers.swift", "func importSSHConfigHosts("),
        ("Nodex/App/AppViewModel+Polling.swift", "func startPolling()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func pollLoop("),
        ("Nodex/App/AppViewModel+Polling.swift", "func performPollOnce()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func handlePollError("),
        ("Nodex/App/AppViewModel+Polling.swift", "func displayErrorMessage("),
        ("Nodex/App/AppViewModel+Polling.swift", "func refreshCapabilities()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func detectAndUpdateDistro()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func detectDistro(from"),
        ("Nodex/App/AppViewModel+Polling.swift", "enum RefreshScope {"),
        ("Nodex/App/AppViewModel+Polling.swift", "func refreshNow(scope:"),
        ("Nodex/App/AppViewModel+Polling.swift", "private func refreshServicesAndAlerts()"),
        ("Nodex/App/AppViewModel+Polling.swift", "func refreshMetricsNow()"),
        ("Nodex/App/AppViewModel+Services.swift", "func startServicesPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func featurePollMayContinue("),
        ("Nodex/App/AppViewModel+Services.swift", "func stopServicesPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func requestServicesPolling("),
        ("Nodex/App/AppViewModel+Services.swift", "func releaseServicesPolling("),
        ("Nodex/App/AppViewModel+Services.swift", "func startAlertsPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func stopAlertsPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func refreshServices()"),
        ("Nodex/App/AppViewModel+Services.swift", "private var newerServicesAnswer:"),
        ("Nodex/App/AppViewModel+Services.swift", "func refreshServicesForPolling()"),
        ("Nodex/App/AppViewModel+Services.swift", "func forgetSudoPassword("),
        ("Nodex/App/AppViewModel+Docker.swift", "func startDockerPolling()"),
        ("Nodex/App/AppViewModel+Docker.swift", "func stopDockerPolling()"),
        ("Nodex/App/AppViewModel+Docker.swift", "func requestDockerPolling("),
        ("Nodex/App/AppViewModel+Docker.swift", "func releaseDockerPolling("),
    ]

    static let types: [(String, String)] = [
        ("Nodex/Services/SSH/Client/SSHRuntimeTypes.swift", "struct SSHServerID:"),
        ("Nodex/Models/Stores/ServerPersistenceStore.swift", "enum ServerFieldChange"),
        ("Nodex/UI/Screens/Onboarding/ServerSetupCoordinator.swift", "enum ServerReconnectPolicy"),
        ("Nodex/UI/Screens/Onboarding/ServerDraft.swift", "enum ServerInputNormalizer {"),
        ("Nodex/App/AppViewModel+Polling.swift", "extension FeaturePollCoordinator.PollResult {"),
    ]

    static let output: Result<[String], any Error> = Result { try run(prelude: prelude, scenarios: scenarios) }

    /// Runs `scenarios` against the app's lifecycle code. Another suite can pass a prelude with a stand-in replaced.
    static func run(prelude: String, scenarios: String) throws -> [String] {
        let members = try Self.members.map { try declaration($0.1, in: $0.0) }.joined(separator: "\n\n")
        let types = try Self.types.map { try declaration($0.1, in: $0.0) }.joined(separator: "\n\n")
        let trust = HostKeyPromptQueueTests.trustSupport + "\n" + (try HostKeyPromptQueueTests.trustTypes())
        let program = prelude + "\n" + trust + "\n" + types + "\n\nextension AppViewModel {\n" + members + "\n}\n"
            + scenarios
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/App/AppViewModel+Connection.swift",
                "Nodex/App/ServerMonitorSession.swift",
                "Nodex/App/FeaturePollScheduler.swift",
                "Nodex/Services/SSH/Client/HostKeyTrusting.swift",
            ],
            program: program,
            linkNodexCore: true
        )
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    static func expectLines(_ expected: [String]) throws {
        let lines = try output.get()
        for line in expected {
            #expect(lines.contains(line), "missing \(line) in \(lines)")
        }
    }

    @Test
    func equivalentUsernameSpellingsUseDifferentConnections() throws {
        let identity = try Self.declaration("struct SSHServerID:", in: "Nodex/Services/SSH/Client/SSHRuntimeTypes.swift")
        let reconnect = try Self.declaration("enum ServerReconnectPolicy", in: "Nodex/UI/Screens/Onboarding/ServerSetupCoordinator.swift")
        let result = try SourceHarness.run(sourceFiles: [], program: """
        \(identity)
        \(reconnect)

        enum AuthMethod {
            case password(keychainID: String), keyData(keychainID: String), keyFile(String), none
        }
        struct HostConfig {
            var hostname = "fixture.example"
            var port = 22
            var username: String
            var authMethod: AuthMethod = .password(keychainID: "first")
        }

        let previous = HostConfig(username: "caf\\u{E9}")
        let edited = HostConfig(username: "cafe\\u{301}")
        var changedSlot = previous
        changedSlot.authMethod = .password(keychainID: "next")
        let pool = [SSHServerID(previous): "old connection"]
        print(previous.username == edited.username)
        print(pool[SSHServerID(edited)] == nil)
        print(pool[SSHServerID(changedSlot)] != nil)
        print(ServerReconnectPolicy.requiresReconnect(from: previous, to: edited))
        print(ServerReconnectPolicy.requiresReconnect(from: previous, to: changedSlot))
        """)
        #expect(result.split(whereSeparator: \.isNewline).map(String.init) == ["true", "true", "true", "true", "false"])
    }

    /// The scenarios share the saved credentials. An item is found from the moment it is saved until it is removed,
    /// whatever other tasks save, replace and remove meanwhile. A set shared without its lock need not fail in every
    /// run, and the harness compiles it with a warning at most, so the source is checked as well.
    @Test(.timeLimit(.minutes(5)))
    func savedCredentialsStayConsistentAcrossTasks() throws {
        #expect(Self.prelude.contains("final class SecretIDs: Sendable {\n    private let ids = Mutex<Set<String>>([])\n"))
        try Self.expectLines(["secrets-wrong-answers=0"])
    }

    /// #8 (1) and (5): after onboarding's optimistic connect, a changed key at the first poll stops the
    /// poll loop, the visible Services poll and any reconnect, keeps the message (so Retry is offered)
    /// and makes no attempt on return to the app; Retry resumes the Services poll.
    @Test(.timeLimit(.minutes(5)))
    func changedKeyAtTheFirstPollStopsEveryAutomaticAttempt() throws {
        try Self.expectLines([
            "gap1-state=Host key changed. Verify the fingerprint before reconnecting.",
            "gap1-poll-loop=stopped",
            "gap1-feature-polls=none",
            "gap1-reconnect=none",
            "gap1-attempts-after-return=0",
            "gap1-after-retry=connected polls=services",
        ])
    }

    /// #8: a changed key met by the Services poll (it also runs while the connection shows an error)
    /// stops everything as well, so the poll cannot raise the alert again every 30 seconds.
    @Test(.timeLimit(.minutes(5)))
    func changedKeyAtAServicesPollStopsEveryAutomaticAttempt() throws {
        try Self.expectLines([
            "svc-state=Host key changed. Verify the fingerprint before reconnecting.",
            "svc-everything=stopped",
        ])
    }

    /// Overview and the poll loop both ask for the capabilities of a new connection. They share one probe, so a
    /// second one cannot fail after the first succeeded, and a teardown leaves none behind to join. The one that
    /// joins returns only with the result, because its caller goes on to read it.
    @Test(.timeLimit(.minutes(5)))
    func capabilityCheckRunsOncePerConnection() throws {
        try Self.expectLines([
            "caps-joiner asked=true returned-early=false ready-early=false",
            "caps-joiner-saw-ready=true",
            "caps-shared-probes=1 ready=true error=none running=false",
            "caps-shared-after-teardown=dropped error=none",
        ])
    }

    /// The feedback of a refresh on Services says how its own listing went, also when a core poll updates the metrics
    /// while the listing is under way.
    @Test(.timeLimit(.minutes(5)))
    func refreshFeedbackFollowsTheReadItMade() throws {
        try Self.expectLines([
            "feedback-overlap under-way=true metrics-updated=true",
            "feedback-listed=succeeded failed=failed offline=failed",
        ])
    }

    /// #8 (2): no distro probe after a failed connect (it could raise a second prompt or alert beside
    /// the reconnect); it runs once after the first successful connection.
    /// D30: the reconnect retry uses the server as saved now, so a password moved to the other slot
    /// during the backoff connects instead of ending at an error.
    @Test(.timeLimit(.minutes(5)))
    func failedConnectSkipsDistroAndRetryUsesTheCurrentCredentialSlot() throws {
        try Self.expectLines([
            "gap2-distro-after-failed-connect=0",
            "d30-state=connected",
            "d30-retry-used=auth-alt-slot",
            // The background pause ends with every connection of the user's, also with one that a retry made.
            "d30-sign-ins-reported=1",
            "gap2-distro-after-connect=1",
        ])
    }

    /// #18 (D39, blocker 5): a reconnect retry whose credential is rejected stops the retries (each would
    /// offer the rejected credential again) and leaves the auth error on screen with Retry offered.
    @Test(.timeLimit(.minutes(5)))
    func reconnectStopsWhenTheCredentialIsRejected() throws {
        try Self.expectLines([
            "authstop-attempts=2",
            "authstop-state=Wrong username or password.",
            "authstop-reconnect=none",
            "authstop-retry-offered=true",
            "authstop-attempts-later=2",
        ])
    }

    /// A host key that could not be saved (storage full) would raise the same trust question at every connect:
    /// the message says so, and no retry follows until the user asks for one.
    @Test(.timeLimit(.minutes(5)))
    func failedTrustStoreStopsTheReconnect() throws {
        try Self.expectLines([
            "storefail-state=The host key could not be saved. held=true",
            "storefail-reconnect=none attempts=1 retry-offered=true",
        ])
    }

    /// #18 (D40, round-2 blocker 3): a rejected credential is a hold at the gate every remote call passes, not
    /// only the end of the reconnect loop. With Services mounted and polling, a connection that drops and
    /// whose first retry meets a rejected password makes no further contact from the Services poll, a
    /// refresh or Auto-connect. A saved credential change releases the hold, and the user's Retry connects.
    @Test(.timeLimit(.minutes(5)))
    func rejectedCredentialHoldsTheServerForEveryAutomaticCaller() throws {
        try Self.expectLines([
            "credhold-attempts=2 contacts-after=0",
            "credhold-state=Wrong username or password. held=true",
            "credhold-after-credential-change=held=false",
            "credhold-after-retry=connected",
        ])
    }

    /// Settings: a corrected password signs in without a tap on Retry.
    @Test(.timeLimit(.minutes(5)))
    func aNewSecretReconnectsAndForgetsTheSessionSudoPassword() throws {
        try Self.expectLines([
            "newsecret-held=true state=connected sudo-cleared=newsecret.example",
            "newsecret-forgotten=credential,credential",
        ])
    }

    /// D40, round-2 blocker 2: the socket closes while the first-contact prompt is on screen, and the user answers
    /// before the end of the attempt has withdrawn it. The attempt ends as a retryable failure, but the answer stands:
    /// a rejection holds the server (through the real trust adapter and presenter), so no retry contacts it or shows
    /// a second prompt. An accept in the same race connects at the backoff's retry.
    @Test(.timeLimit(.minutes(5)))
    func trustPromptAnsweredAsTheSocketClosesKeepsTheAnswer() throws {
        try Self.expectLines([
            "race-first-prompt=race.example",
            "race-reject-second-prompt=none contacts=0 held=true rejections=1",
            "race-reject-state=Host key not trusted. Tap to reconnect.",
            "race-accept-state=connected prompt=none held=false",
        ])
    }

    /// D75: the end of the attempt withdraws a prompt that nobody has answered. That is no rejection, so nothing is
    /// recorded or held, and the backoff's retry asks with a prompt of its own that no answer to the old one settles.
    @Test(.timeLimit(.minutes(5)))
    func trustPromptWithdrawnByTheClosedSocketDecidesNothing() throws {
        try Self.expectLines([
            "withdrawn-prompt=gone held=false rejections=0 trusted=false reconnecting=true",
            "withdrawn-late-answer held=false rejections=0 trusted=false",
            "withdrawn-next-prompt=race-gone.example same-request=false waiting=true held=false rejections=0 trusted=false",
            "withdrawn-after-answer=connected held=false rejections=0 trusted=true",
        ])
    }

    /// AppViewModel.init's hand-off of the user's trust-prompt rejections to the gate (D40). The stand-in init
    /// below runs this same statement; the app's own init must contain it.
    static let rejectionWiring =
        "sshClient.onUserRejectedKey = { [weak self] serverID, error in self?.stopForHostKeyFailure(error, serverID: serverID) }"

    /// D40 blocker 2, the real app's wiring (AppViewModel.swift and the transport cannot be built here): the view
    /// model hands the gate its decision, the transport reads the gate's hook inside the gated call, and
    /// HostKeyVerifier binds it around the trust adapter across the event-loop hop.
    @Test
    func userRejectionReachesTheGateThroughTheRealTransport() throws {
        let model = try SourceHarness.text("Nodex/App/AppViewModel.swift")
        #expect(model.contains(Self.rejectionWiring))
        let connect = try Self.declaration("func performConnect(", in: "Nodex/Services/SSH/Client/RealSSHExecutor.swift")
        #expect(connect.contains("let userRejected = HostKeyHoldCheck.userRejected"))
        #expect(connect.contains("HostKeyVerifier(server: server, trust: trust, timing: timing, userRejected: userRejected, pause: authPause, diagnostics: diagnostics)"))
        #expect(connect.contains("let trust = KnownHostsTrustAdapter(mayPrompt: HostKeyTrustMode.mayPrompt)"))
        let verifier = try SourceHarness.text("Nodex/Services/SSH/Client/HostKeyVerifier.swift")
        #expect(verifier.contains("HostKeyHoldCheck.$userRejected.withValue(userRejected)"))
    }

    /// #8 (3) and (5): with Auto-connect on, returning to the app after rejecting an unknown key, or after
    /// the reconnect met a changed key, makes no new attempt (no new prompt); an explicit Retry does.
    @Test(.timeLimit(.minutes(5)))
    func hostKeyRejectionWaitsForTheUsersRetry() throws {
        try Self.expectLines([
            "gap3-state=Host key not trusted. Tap to reconnect.",
            "gap3-attempts-after-return=1",
            "gap3-after-retry=connected attempts=2",
            "gap5-state=Host key changed. Verify the fingerprint before reconnecting.",
            "gap5-reconnect=stopped",
            "gap5-attempts=2",
        ])
    }

    /// #16 and #8 (4): feature polls a mounted tab asked for resume after background and foreground,
    /// after the background grace disconnect and Auto-connect, after Retry and after a server switch,
    /// without onAppear; they stop for good once the tab disappears.
    @Test(.timeLimit(.minutes(5)))
    func requestedFeaturePollsResumeWithoutOnAppear() throws {
        try Self.expectLines([
            "p16-start=docker,services",
            "p16-background=none",
            "p16-foreground=docker,services docker-polled-again=true",
            "p16-after-reconnect=docker,services",
            "p16-after-retry=docker,services",
            "p16-after-switch=docker,services",
            "p16-after-leaving=none",
        ])
    }

    /// The services and containers polls run while any window shows them, and end with the last one.
    @Test(.timeLimit(.minutes(5)))
    func featurePollsLastUntilTheLastScreenLeaves() throws {
        try Self.expectLines([
            "owners one one-left=docker,services repeated=docker,services both-left=none",
            "owners two one-left=docker,services repeated=docker,services both-left=none",
        ])
    }

    /// D32: a detail-screen commit that changes the hostname clears the old host's capabilities (in
    /// memory and on the row), so the reconnect's first poll discovers the new host's runtime.
    /// Review 7 low 2: an unchanged distro detection saves nothing and republishes nothing.
    @Test(.timeLimit(.minutes(5)))
    func hostnameChangeRediscoversCapabilities() throws {
        try Self.expectLines([
            "d32-ready-after-commit=false",
            "d32-before=podman,podman,podman",
            "d32-after-commit=missing,missing,missing",
            "d32-rediscovered-on=b.example",
            "d32-runtime=docker,docker,docker ready=true",
            "low2-surface-refreshes=0",
        ])
    }

    /// D34 blocker 1: after a rejected key the hold is enforced where every remote call passes, not per
    /// screen. Opening Services (its initial load and a scheduled poll) makes no contact with the host, and
    /// a refresh of everything whose metrics call meets a changed key stops there: its public IP lookup and its
    /// services step are refused without a connection.
    @Test(.timeLimit(.minutes(5)))
    func heldServerIsNeverContactedByScreensOrLaterRefreshSteps() throws {
        try Self.expectLines([
            "hold-services-contacts=0",
            "hold-services-state=Host key not trusted. Tap to reconnect.",
            "hold-refresh-state=Host key changed. Verify the fingerprint before reconnecting.",
            "hold-refresh-contacts=a.example:fast-poll",
        ])
    }

    /// D34 medium 2: a host-key error that A's refresh returns after the user switched to B is A's: B stays
    /// connected, polled and unheld.
    @Test(.timeLimit(.minutes(5)))
    func lateHostKeyErrorFromTheOldServerLeavesTheNewOneAlone() throws {
        try Self.expectLines([
            "late-b-state=connected",
            "late-b-poll-loop=running",
            "late-b-held=false",
        ])
    }

    /// D34 medium 3: a switch to B while A's retry awaits the SSH teardown ends that retry; it never opens
    /// another connection to A.
    @Test(.timeLimit(.minutes(5)))
    func switchDuringRetryTeardownMakesNoFurtherAttemptToTheOldServer() throws {
        try Self.expectLines([
            "teardown-attempts=a.example,b.example",
            "teardown-state=connected",
        ])
    }

    /// D34 medium 4: while the scene is inactive a restarted feature poll fetches nothing (and stays
    /// scheduled); a Docker restart queued before its screen withdrew the request does not fetch.
    @Test(.timeLimit(.minutes(5)))
    func noFeatureFetchWhileInactiveOrAfterWithdrawal() throws {
        try Self.expectLines([
            "inactive-docker-fetches=0 polls=docker,services",
            "withdrawn-docker-fetches=0",
        ])
    }

    /// D35 blocker 1: only the user's Connect or Retry releases the hold. Refresh Current Server from
    /// Shortcuts whose own connect meets a rejected key makes that one attempt and leaves the hold; it
    /// connects at most once (an unreachable server gets one attempt too); a later run against the held
    /// server contacts nothing. A host-key failure that lands after Auto-connect was queued leaves the
    /// hold and the queued connect contacts nothing, nor does the reconnect after an edit of the user name.
    /// Connect and Retry release and connect. So does an edit of the address: the hold belongs to the old one.
    @Test(.timeLimit(.minutes(5)))
    func automaticCallersNeverReleaseTheHold() throws {
        try Self.expectLines([
            "shortcut-attempts=1 held=true",
            "shortcut-state=Host key not trusted. Tap to reconnect.",
            "shortcut-rerun-attempts=1",
            "shortcut-after-connect=connected attempts=2",
            "shortcut-unreachable-attempts=1",
            "queued-attempts=0 held=true",
            "queued-state=Host key changed. Verify the fingerprint before reconnecting.",
            "queued-edit-attempts=0 held=true",
            "queued-after-retry=connected held=false",
            "queued-address-edit held=true then=false state=connected",
            "queued-credential-address-edit then=false",
            "queued-forgotten=address",
        ])
    }

    /// At launch, or on a return to the app, Auto-connect replaces the attempt a Shortcut started. The Shortcut's tool
    /// opens only after the attempt that replaced it, or it would run without a connection.
    @Test(.timeLimit(.minutes(5)))
    func aShortcutWaitsForTheAttemptThatReplacedItsOwn() throws {
        try Self.expectLines([
            "overtaken-returned-early=false",
            "overtaken-state=connected",
        ])
    }

    /// D35 blocker 2: a Services request the gate admitted before the hold, still inside the transport
    /// when an Overview refresh meets a changed key, makes no contact after the hold and does not set the
    /// screen back to Connected; one whose answer arrives after the hold is discarded the same way.
    @Test(.timeLimit(.minutes(5)))
    func requestAdmittedBeforeTheHoldMakesNoContactAfterIt() throws {
        try Self.expectLines([
            "inflight-services-contacts=0",
            "inflight-state=Host key changed. Verify the fingerprint before reconnecting.",
            "late-answer-state=Host key changed. Verify the fingerprint before reconnecting. services=seeded",
        ])
    }

    /// D35 medium 3: the gate's refusal of a Services load, arriving while the user's Retry awaits its SSH
    /// teardown, is not a new host-key failure: it does not hold again or cancel the Retry, which connects.
    @Test(.timeLimit(.minutes(5)))
    func holdRefusalDuringRetryDoesNotCancelIt() throws {
        try Self.expectLines([
            "refusal-retry-state=connected attempts=2",
            "refusal-retry-held=false",
        ])
    }

    /// D36 (a), the round-3 blocker: a Services request already past the transport's hold check (its
    /// socket still opening) completes its handshake after an Overview refresh met the changed key and held
    /// the server. The handshake still fails, but no second mismatch alert shows, even after the user
    /// dismissed the first; Retry releases the hold and its own handshake shows the alert again. The same
    /// for an unknown key the user rejected: the late handshake raises no second trust prompt.
    @Test(.timeLimit(.minutes(5)))
    func heldServerShowsNoSecondHostKeyAlertOrPrompt() throws {
        try Self.expectLines([
            "alert-first=m.example held=true",
            "alert-held-second=none state=Host key changed. Verify the fingerprint before reconnecting.",
            "alert-after-retry=m.example",
            "prompt-first=u.example",
            "prompt-held-second=none held=true",
        ])
    }

    /// D36 (b), round-3 medium 2: a Services result that passed the gate's last check, still on its way
    /// to the screen when an Overview refresh holds the server, is dropped where it would apply: the
    /// state stays on the host-key message (so Retry stays) and the list is not replaced.
    @Test(.timeLimit(.minutes(5)))
    func servicesResultAfterTheHoldLeavesTheHostKeyMessage() throws {
        try Self.expectLines([
            "late-result-state=Host key changed. Verify the fingerprint before reconnecting. services=seeded",
        ])
    }

    /// D36 (c), round-3 medium 3: Connect and Retry carry the server they were tapped for. A's Connect
    /// (and A's Retry) whose task runs after a Shortcuts run selected B releases nothing and contacts
    /// nobody; both servers stay held.
    @Test(.timeLimit(.minutes(5)))
    func connectTappedForAnotherServerDoesNothing() throws {
        try Self.expectLines([
            "tap-attempts=0 a-held=true b-held=true",
            "tap-selected=b.example",
        ])
    }

    /// D37 (a), round-4 blocker 1: deleting a server takes its host-key holds with it. The user rejects the
    /// first unknown key for d.example (held), deletes the server, adds d.example:22 again with "Later" and
    /// gives it a password in Settings: that leave's reconnect (automatic) shows the new server's first
    /// trust prompt, through the real adapter and presenter.
    @Test(.timeLimit(.minutes(5)))
    func deletedServerTakesItsHostKeyHoldsWithIt() throws {
        try Self.expectLines([
            "deleted-first-prompt=d.example",
            "deleted-held=true after-delete=false",
            "deleted-readded-prompt=d.example",
        ])
    }

    /// Review finding 1 (D70): the store's refusal leaves the connection, selection, host-key holds and alert
    /// overrides alone; a later successful delete runs the teardown.
    @Test(.timeLimit(.minutes(5)))
    func refusedDeleteLeavesTheServerUntouched() throws {
        try Self.expectLines([
            "refused-delete result=false selected=true held=true overrides=true servers=2",
            "refused-delete-retry result=true selected=true held=false overrides=false servers=1",
        ])
    }

    /// The same for a connected server: the refusal keeps its connection and polling and tears nothing down, and
    /// the delete that succeeds tears down exactly once.
    @Test(.timeLimit(.minutes(5)))
    func refusedDeleteKeepsTheConnectionAndItsPolling() throws {
        try Self.expectLines([
            "refused-live result=false selected=true state=connected same-loop=true polled-again=true features=services teardowns=0",
            "refused-live-retry result=true selected=true state=disconnected polling=false features=none teardowns=1",
        ])
    }

    /// An ssh_config import adds rows only: the connected server stays selected and connected, and the new
    /// ones wait for credentials. With no server selected, the first imported one is. A key path that an
    /// earlier version imported asks for the key instead of failing at sign-in.
    @Test(.timeLimit(.minutes(5)))
    func importKeepsTheSelectedServerConnected() throws {
        try Self.expectLines([
            "import-kept selected=true state=connected polling=true manual=false servers=3",
            "import-credentials=Add credentials in Settings before connecting.",
            "import-old-key-path=The SSH key file is not on this device. Add the key in Settings.",
            "import-first selected=c.example servers=2",
        ])
    }

    /// #176: only the hosts whose row was saved count as added, become selected or name what was left out. The
    /// rest are reported, and importing the same text again adds them without a second copy of the others.
    @Test(.timeLimit(.minutes(5)))
    func importReportsOnlySavedHosts() throws {
        try Self.expectLines([
            "import-both-beside added=2 not-saved=0 skipped=0 keys=1 forwards=1 servers=a.example,c.example,d.example listed=true selected=a.example favourites=1 catalogue=true",
            "import-first-beside added=1 not-saved=1 skipped=0 keys=1 forwards=0 servers=a.example,c.example listed=true selected=a.example favourites=1 catalogue=true",
            "import-second-beside added=1 not-saved=1 skipped=0 keys=0 forwards=1 servers=a.example,d.example listed=true selected=a.example favourites=1 catalogue=true",
            "import-neither-beside added=0 not-saved=2 skipped=0 keys=0 forwards=0 servers=a.example listed=true selected=a.example favourites=1 catalogue=false",
            "import-both-alone added=2 not-saved=0 skipped=0 keys=1 forwards=1 servers=c.example,d.example listed=true selected=c.example favourites=0 catalogue=true",
            "import-first-alone added=1 not-saved=1 skipped=0 keys=1 forwards=0 servers=c.example listed=true selected=c.example favourites=0 catalogue=true",
            "import-second-alone added=1 not-saved=1 skipped=0 keys=0 forwards=1 servers=d.example listed=true selected=d.example favourites=0 catalogue=true",
            "import-neither-alone added=0 not-saved=2 skipped=0 keys=0 forwards=0 servers= listed=true selected=none favourites=0 catalogue=false",
            "import-both-again added=0 not-saved=0 skipped=2 keys=0 forwards=0 servers=a.example,c.example,d.example listed=true selected=a.example favourites=1 catalogue=false",
            "import-first-again added=1 not-saved=0 skipped=1 keys=0 forwards=1 servers=a.example,c.example,d.example listed=true selected=a.example favourites=1 catalogue=true",
            "import-second-again added=1 not-saved=0 skipped=1 keys=1 forwards=0 servers=a.example,d.example,c.example listed=true selected=a.example favourites=1 catalogue=true",
            "import-neither-again added=2 not-saved=0 skipped=0 keys=1 forwards=1 servers=a.example,c.example,d.example listed=true selected=a.example favourites=1 catalogue=true",
            "import-unread added=0 not-saved=2 skipped=0 keys=0 forwards=0 servers= listed=true selected=missing favourites=0 catalogue=false",
            "import-read-again added=1 not-saved=0 skipped=1 keys=0 forwards=1 servers=a.example,c.example,d.example listed=true selected=a.example favourites=0 catalogue=true",
        ])
    }

    /// D37 (b): onboarding's Test Connection, an explicit user action, shows the first trust prompt for a
    /// host whose saved server is held (that server stays held). The harness cannot build the SwiftUI
    /// onboarding view, so the scenario calls the view model function its Test Connection calls, then runs
    /// the test's first request on the transport as SSHClient.shared does; the source check pins that call
    /// ahead of the test's first SSH request.
    @Test(.timeLimit(.minutes(5)))
    func onboardingTestOfAHeldHostShowsTheFirstPrompt() throws {
        try Self.expectLines(["onboarding-test-prompt=o.example server-held=true"])
        let test = try Self.declaration(
            "private func testAuthentication(_ testID: UUID) async {", in: "Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        let release = try #require(test.range(of: "viewModel.allowHostKeyPromptForUserTest(of: config)"))
        let firstRequest = try #require(test.range(of: "SSHClient.shared.executeOnPrivateConnection("))
        #expect(release.lowerBound < firstRequest.lowerBound)
    }

    /// D75: onboarding's Cancel & Show Log shows the log of the server the running test captured, not that of
    /// the draft as edited since (Back, a new address, back to Authentication). Comment-stripped source checks:
    /// the SwiftUI views cannot be built here.
    @Test
    func cancelShowLogShowsTheTestedServersLog() throws {
        func code(_ path: String) throws -> String {
            try SourceHarness.text(path).split(separator: "\n")
                .map { line in line.range(of: "//").map { line[..<$0.lowerBound] } ?? line }
                .joined(separator: "\n")
        }
        let step = try code("Nodex/UI/Screens/Onboarding/OnboardingConnectionAuthStep.swift")
        let start = try #require(step.range(of: "Button(\"Cancel & Show Log\") {"))
        let end = try #require(step.range(of: ".accessibilityIdentifier(\"onboarding.cancelShowLog\")"))
        let action = step[start.upperBound..<end.lowerBound]
        #expect(action.contains("let log = cancelledTestLog()"))
        #expect(!action.contains("draft"))
        let view = try code("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        #expect(view.contains("cancelledTestLog: { authTestConfig.map { SSHDiagnosticLog.shared.dumpNewest(for: $0) } ?? \"\" }"))
        #expect(view.range(of: #"let config = testMaterial\.config\s+authTestConfig = config"#, options: .regularExpression) != nil)
    }

    /// D37 (c), round-4 medium 2: Retry on the initial-sync overlay follows the selected server's current
    /// state, not a change of it. A's Retry is in flight (Retry hidden) when a queued Shortcut selects held
    /// B with an identical message: Retry shows for B, and stays once A's discarded attempt ends. The
    /// overlay reads that state instead of latching its own.
    @Test(.timeLimit(.minutes(5)))
    func overlayRetryFollowsTheSelectedServersState() throws {
        try Self.expectLines([
            "overlay-retry-a=true",
            "overlay-retry-during-attempt=false",
            "overlay-retry-after-switch=true same-message=true",
            "overlay-retry-after-discarded-attempt=true",
        ])
        let overlay = try SourceHarness.text("Nodex/UI/Navigation/InitialSyncOverlay.swift")
        #expect(overlay.contains("viewModel.offersConnectionRetry"))
        #expect(!overlay.contains("@State private var hasError"))
    }

    /// The cause of a failed connection stays on screen while it is tried again, and a server that was never
    /// reached is not "lost". After the quick attempts Nodex goes on with long waits and offers Connect
    /// meanwhile; a network that comes back ends a wait at once.
    @Test(.timeLimit(.minutes(5)))
    func reconnectKeepsTheCauseAndNeverGivesUp() throws {
        try Self.expectLines([
            "cause-state=Could not connect. SSH connection failed. reconnecting=true",
            "longwait-state=Could not connect. No answer. Nodex tries again every 5 minutes.",
            "longwait-reconnecting=false scheduled=true retry-offered=true",
            "netreturn-state=connected attempts=2",
        ])
    }

    /// A refresh joins the running poll. When a disconnect or the background ends that poll, no connection failed.
    @Test(.timeLimit(.minutes(5)))
    func cancelledRefreshIsNoConnectionError() throws {
        try Self.expectLines([
            "cancelled-by-disconnect=disconnected",
            "cancelled-by-background=connected",
            "cancelled-after-return=connected polling=true new-attempts=0",
        ])
    }

    /// Back in the app nothing is called connected before the server answered, and Control Center during the
    /// handshake does not start it again.
    @Test(.timeLimit(.minutes(5)))
    func returnShowsConnectingAndKeepsARunningHandshake() throws {
        try Self.expectLines([
            "return-state=connecting",
            // An attempt in the background gets the grace time of an open session, not an unlimited one.
            "return-left-again grace=true attempt=connecting", "return-back grace=false",
            "return-after-second-activation=connected attempts=1",
        ])
    }

    /// A services read that works after the metric polls have ended starts them again.
    @Test(.timeLimit(.minutes(5)))
    func servicesReadAfterAnOutageRestartsMonitoring() throws {
        try Self.expectLines(["recovered-state=connected polling=true reconnect=none"])
    }

    /// Retry on the first-connection screen of a connected server asks for a reading instead of connecting again.
    @Test(.timeLimit(.minutes(5)))
    func initialSyncRetryPollsAConnectedServer() throws {
        try Self.expectLines(["syncretry-new-attempts=0 polled=true state=connected"])
    }

    /// The simulated server needs no credentials, so Auto-connect brings it back like any other.
    @Test(.timeLimit(.minutes(5)))
    func demoServerConnectsAgainOnReturn() throws {
        try Self.expectLines(["demo-after-return=connected polling=true"])
    }

    /// A Shortcut that names a server which is gone, or which demo mode refuses, connects and refreshes nothing.
    @Test(.timeLimit(.minutes(5)))
    func routeToAnUnavailableServerTouchesNoOther() throws {
        try Self.expectLines([
            "route-missing=disconnected attempts=0",
            "route-demo=disconnected selected=demo.example",
        ])
    }

    /// #161: a refresh that reads several things stops where the server is switched or the refresh is cancelled. Its
    /// later reads would ask the server selected then, which nobody wanted refreshed.
    @Test(.timeLimit(.minutes(5)))
    func aRefreshOfSeveralReadsEndsWithItsServer() throws {
        // The alerts check owns the service listing on a healthy connection. This fake records the whole check
        // as one read; AlertsRefreshListingRuntimeTests covers the listing and journal inside it.
        let reads = [
            "overview": ["fast-poll", "alerts"], "all": ["fast-poll", "alerts"],
            "alerts": ["alerts"], "docker": ["capabilities", "docker"],
        ]
        try Self.expectLines(reads.flatMap { scope, commands in
            let all = commands.map { "a.example:" + $0 }
            var lines = ["obsolete-\(scope)-none=\(all.joined(separator: ",")) succeeded"]
            // Each read but the last is held in turn.
            for held in 1..<commands.count {
                let made = all[..<held].joined(separator: ",")
                lines.append("obsolete-\(scope)-switched-in-\(commands[held - 1])=\(made) skipped")
                lines.append("obsolete-\(scope)-cancelled-in-\(commands[held - 1])=\(made) skipped")
            }
            return lines
        })
        // Nor does a refresh whose poll had not started yet when the server was switched.
        try Self.expectLines(["obsolete-before-the-poll=none"])
    }

    /// #161: a route that names a server refreshes no other, also when the switch comes while its server connects. One
    /// without a server is for whichever is selected.
    @Test(.timeLimit(.minutes(5)))
    func aNamedRouteRefreshesOnlyItsServer() throws {
        try Self.expectLines([
            "route-named-none=a.example:services", "route-named-switched=none", "route-named-cancelled=none",
            "route-open-switched=b.example:services",
        ])
    }

    /// The pool knows a connection by host, port and user, so an edit closes the one opened before it.
    @Test(.timeLimit(.minutes(5)))
    func editedServerClosesItsOldConnection() throws {
        try Self.expectLines(["edit-closed=a.example then=b.example", "edit-sudo-cleared=a.example action-noted=false"])
    }

    /// The new password or key could not be saved, so the row still names the old server's. The new address is not
    /// offered it, also not on the next return to the app, until the user connects or the save is complete.
    @Test(.timeLimit(.minutes(5)))
    func anIncompleteSaveDoesNotConnect() throws {
        try Self.expectLines([
            "incomplete-state=disconnected closed=a.example new-contacts=0 finished-after-row=true",
            "incomplete-after-return=disconnected new-contacts=0",
            "incomplete-completed=connected",
        ])
    }

    /// D35 blocker 2, the real transport (it cannot be built here): SSHClient runs the gate's hold check
    /// after its trust-store await and before it opens a connection, and before it sends a command.
    @Test
    func transportChecksTheHoldAtEachPointOfContact() throws {
        let path = "Nodex/Services/SSH/Client/RealSSHExecutor.swift"
        let resolve = try Self.declaration("func resolveConnection(for server: HostConfig)", in: path)
        let check = "try HostKeyHoldCheck.verify()"
        let afterTrustStore = resolve.range(of: "isAvailable").map { resolve[$0.upperBound...] } ?? ""
        #expect(afterTrustStore.range(of: check).map { afterTrustStore[..<$0.lowerBound].contains("connections[id]") } == false)
        #expect(resolve.contains(check + "\n            return try await performConnect("))
        let text = try SourceHarness.text(path)
        #expect(text.contains("try await resolveConnection(for: server)\n        \(check)\n        do {\n            let output = try await runDirectCommand("))
        #expect(text.contains("try await runner(for: server, channel: channel)\n        \(check)\n        do {\n            let output = try await runner.run("))
        #expect(text.contains("try await runner(for: server, channel: channel)\n        \(check)\n        do {\n            let result = try await runner.runWithStatus("))
    }

    static let prelude = #"""
    import Darwin
    import Foundation
    import NodexCore
    import Observation
    import Synchronization
    import os

    actor HealthWidgetCacheWriter {
        static let shared = HealthWidgetCacheWriter()
        func removeRows(serverIDs: Set<UUID>) {}
    }

    enum SSHError: Error, LocalizedError, Sendable {
        case notImplemented
        case connectionFailed(String)
        case commandFailed(String)
        case authenticationFailed(String)
        case parseError(String)
        case timeout
        case hostKeyMismatch(host: String, oldFingerprint: String, newFingerprint: String)
        case hostKeyNotTrusted(host: String)
        case hostKeyStoreFailed(String)
        var errorDescription: String? { "\(self)" }
    }
    enum AuthMethod: Equatable, Sendable {
        case password(keychainID: String)
        case keyFile(String)
        case keyData(keychainID: String)
        case none
    }
    enum DistroFamily: String, Sendable { case debian, rhel, fedora, opensuse, suse, arch }
    struct ServerCapabilities: Equatable, Sendable {
        var isPodman = false
        var hasDocker = true
    }
    struct HostConfig: Equatable, Sendable {
        var id = UUID()
        var displayName = ""
        var hostname = "a.example"
        var port = 22
        var username = "root"
        var authMethod: AuthMethod = .none
        var journalUseRoot = false
        var pollIntervalSeconds = 30
        var alertLookbackMinutes = 60
        var publicIPEnabled = false
        var distro: DistroFamily = .debian
        var capabilities: ServerCapabilities?
        var tmuxEnabled = false
        var tmuxSessionName: String?
    }
    enum ConnectionState: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
        case error(message: String)
    }
    enum HapticEvent { case warning }
    enum SSHCommand { case detectDistro }
    extension SSHCommand {
        func plan(timeout: TimeInterval, readOnly: Bool = false) -> RemoteCommandPlan {
            RemoteCommandPlan.shell("cat /etc/os-release", timeout: timeout, readOnly: readOnly)
        }
    }
    struct SSHDiagnostic {
        let userMessage: String
        static func from(_ error: Error) -> SSHDiagnostic { SSHDiagnostic(userMessage: "SSH connection failed.") }
    }
    final class BackgroundSessionKeeper {
        static let shared = BackgroundSessionKeeper()
        func begin(_ onExpiry: @escaping () -> Void) {}
        func end() {}
    }
    extension Logger {
        static let connection = Logger(subsystem: "nodex.harness", category: "connection")
    }

    /// Saved Keychain items by ID. The scenarios save and remove them on the main actor while the transport's
    /// actor looks them up, so the set is reachable only through its lock.
    final class SecretIDs: Sendable {
        private let ids = Mutex<Set<String>>([])
        func insert(_ id: String) { ids.withLock { _ = $0.insert(id) } }
        func remove(_ id: String) { ids.withLock { _ = $0.remove(id) } }
        func hasSecret(id: String) -> Bool { ids.withLock { $0.contains(id) } }
    }
    enum AppCredentialStore { static let live = SecretIDs() }

    func keychainID(_ server: HostConfig) -> String {
        switch server.authMethod {
        case .password(let id), .keyData(let id): return id
        case .keyFile(let path): return path
        case .none: return ""
        }
    }

    protocol RemoteCommandExecutor: Sendable {}

    /// The SSH transport behind the app's gated client (HostKeyGatedSSHClient, compiled from source).
    /// Each new connection (executeDirect) takes the next scripted outcome, then fails as the real
    /// client does when the server's saved credential is gone. Every command that reaches a host is
    /// recorded: reaching a host with an unknown or changed key is what opens a trust prompt or mismatch
    /// alert in the app. Immediately before that contact it runs the hold check the gate handed it
    /// (HostKeyHoldCheck, compiled from source), as SSHClient does before it opens a connection or sends a
    /// command. The next disconnect can be held to pause a caller inside an SSH teardown, and one named
    /// command can wait inside the transport before its contact (as SSHClient awaits the trust store
    /// first) or after it (its answer still on the way, or its socket still opening). A host given a key
    /// with present(_:on:) runs a handshake on each request after that point, through the app's
    /// KnownHostsTrustAdapter and HostKeyPromptCenter (compiled from source) in their own main-actor task,
    /// as HostKeyVerifier does: that is what raises a trust prompt or mismatch alert in the app.
    actor SSHClient {
        enum CommandChannel { case fast, ops, logs }
        private var outcomes: [Error?] = []
        private(set) var directTargets: [HostConfig] = []
        private(set) var contacts: [String] = []
        private(set) var distroProbes = 0
        private var holdsNextDisconnect = false
        private var heldDisconnect: CheckedContinuation<Void, Never>?
        var isHoldingDisconnect: Bool { heldDisconnect != nil }
        private var pausedCommand: (name: String, beforeContact: Bool)?
        private var heldCommand: CheckedContinuation<Void, Never>?
        var isHoldingCommand: Bool { heldCommand != nil }
        func script(_ next: [Error?]) { outcomes = next }
        func holdNextDisconnect() { holdsNextDisconnect = true }
        func releaseDisconnect() { heldDisconnect?.resume(); heldDisconnect = nil }
        func holdNext(_ command: String, beforeContact: Bool) { pausedCommand = (command, beforeContact) }
        private var presentedKeys: [String: String] = [:]
        func present(_ fingerprint: String, on hostname: String) { presentedKeys[hostname] = fingerprint }
        func releaseCommand() { heldCommand?.resume(); heldCommand = nil }
        private var closesDuringPrompt: String?
        /// The key check of the handshake that closeDuringNextPrompt(on:) has under way.
        private(set) var closingKeyCheck: Task<Void, any Error>?
        /// The next handshake to `hostname` loses its socket while the trust prompt is on screen: the request
        /// fails as the real client's pre-auth close does (#18) once releaseCommand() is called.
        func closeDuringNextPrompt(on hostname: String) { closesDuringPrompt = hostname }
        private func waitIfHeld(_ command: String, beforeContact: Bool) async {
            guard let paused = pausedCommand, paused.name == command, paused.beforeContact == beforeContact
            else { return }
            pausedCommand = nil
            await withCheckedContinuation { heldCommand = $0 }
        }
        private func reach(_ server: HostConfig, _ command: String) async throws {
            await waitIfHeld(command, beforeContact: true)
            try HostKeyHoldCheck.verify()
            contacts.append("\(server.hostname):\(command)")
            await waitIfHeld(command, beforeContact: false)
            guard let fingerprint = presentedKeys[server.hostname] else { return }
            let info = HostKeyInfo(keyType: "ssh-ed25519", fingerprint: fingerprint, publicKey: "pub")
            let handshake = Task { @MainActor in
                try await KnownHostsTrustAdapter(records: FakeKnownHosts.shared)
                    .validate(host: server.hostname, port: server.port, username: server.username, info: info)
            }
            // As performConnect's authPause.finish(): the end of an attempt cancels its key check, which withdraws a
            // prompt that nobody has answered.
            defer { handshake.cancel() }
            if closesDuringPrompt == server.hostname {
                closesDuringPrompt = nil
                closingKeyCheck = handshake
                await withCheckedContinuation { heldCommand = $0 }
                throw SSHError.connectionFailed("The server closed the connection before authentication completed.")
            }
            try await withTaskCancellationHandler { try await handshake.value } onCancel: { handshake.cancel() }
        }
        func executeDirect(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10) async throws -> String {
            try await reach(server, rawCommand)
            directTargets.append(server)
            if !outcomes.isEmpty, let error = outcomes.removeFirst() { throw error }
            guard AppCredentialStore.live.hasSecret(id: keychainID(server)) else {
                throw SSHError.authenticationFailed("saved credential missing")
            }
            return "ok"
        }
        func executeDirect(on server: HostConfig, command: SSHCommand, timeout: TimeInterval = 10) async throws -> String {
            try await executeDirect(on: server, rawCommand: "\(command)", timeout: timeout)
        }
        func execute(on server: HostConfig, rawCommand: String, timeout: TimeInterval = 10, channel: CommandChannel = .ops) async throws -> String {
            try await reach(server, rawCommand)
            return "ok"
        }
        func execute(on server: HostConfig, rawCommand: String, input: String, timeout: TimeInterval = 10) async throws -> String {
            try await reach(server, rawCommand)
            return "ok"
        }
        func execute(on server: HostConfig, plan: RemoteCommandPlan, sudoPassword: String? = nil) async throws -> String {
            if plan.rawCommand == "cat /etc/os-release" {  // distro detection, a read-only plan (D46)
                try await reach(server, "detectDistro")
                distroProbes += 1
                return "ID=debian"
            }
            try await reach(server, "plan")
            return "ok"
        }
        func execute(on server: HostConfig, plan: RemoteCommandPlan, sudoPassword: String?, passwordIsTyped: Bool) async throws -> String {
            try await execute(on: server, plan: plan, sudoPassword: sudoPassword)
        }
        func primeSudoTicket(on server: HostConfig, password: String, passwordIsTyped: Bool, channel: CommandChannel = .ops) async throws {
            try await reach(server, "sudo")
        }
        private(set) var closed: [String] = []
        func disconnect(server: HostConfig) async {
            closed.append(server.hostname)
            guard holdsNextDisconnect else { return }
            holdsNextDisconnect = false
            await withCheckedContinuation { heldDisconnect = $0 }
        }
        func prewarmChannels(for server: HostConfig) async {}
        func roundTrip(for server: HostConfig) async -> TimeInterval? { nil }
        func executeStream(on server: HostConfig, command: String) async throws -> AsyncThrowingStream<String, Error> {
            try await reach(server, "stream")
            return AsyncThrowingStream { $0.finish() }
        }
        func commandMetricsSnapshot() -> [CommandMetricSample] { [] }
        func getCachedSudoPassword(for server: HostConfig) async -> String? { nil }
        private(set) var clearedSudoHosts: [String] = []
        func clearCachedSudoPassword(for server: HostConfig) async { clearedSudoHosts.append(server.hostname) }
        func sudoRejected(_ password: String, for server: HostConfig) async -> Bool { false }
    }

    /// Remote reads run on the view model's gated client, as MonitoringService does, so each one
    /// reaches the host only through it. The core poll and the Services poll take scripted outcomes (the
    /// next core poll can be held until the test answers it); discovery reports Podman on a.example and
    /// Docker elsewhere.
    @MainActor final class FakeMonitoring {
        let sshClient: HostKeyGatedSSHClient
        init(sshClient: HostKeyGatedSSHClient) { self.sshClient = sshClient }
        var pollOutcomes: [Error?] = []
        var servicesOutcomes: [Error?] = []
        private(set) var polls = 0
        private(set) var capabilityProbes: [String] = []
        var capabilityOutcomes: [Error?] = []
        var holdNextPoll = false
        private var heldPoll: CheckedContinuation<Error?, Never>?
        var isHoldingPoll: Bool { heldPoll != nil }
        func releasePoll(throwing error: Error?) { heldPoll?.resume(returning: error); heldPoll = nil }
        /// The next failed Services fetch, refused or scripted, waits before its error reaches the view model (the
        /// hops back through MonitoringService and the main actor).
        var holdNextServicesFailure = false
        private var heldServicesFailure: CheckedContinuation<Void, Never>?
        var isHoldingServicesFailure: Bool { heldServicesFailure != nil }
        func releaseServicesFailure() { heldServicesFailure?.resume(); heldServicesFailure = nil }
        /// The next successful Services fetch waits after the gated client returned it, before it reaches
        /// the view model (MonitoringService's parsing and the hop back to the main actor).
        var holdNextServicesResult = false
        private var heldServicesResult: CheckedContinuation<Void, Never>?
        var isHoldingServicesResult: Bool { heldServicesResult != nil }
        func releaseServicesResult() { heldServicesResult?.resume(); heldServicesResult = nil }
        private func reach(_ host: HostConfig, _ command: String) async throws {
            _ = try await sshClient.execute(on: host, rawCommand: command, timeout: 10, channel: .fast)
        }
        func fastPoll(host: HostConfig) async throws {
            try await reach(host, "fast-poll")
            polls += 1
            if holdNextPoll {
                holdNextPoll = false
                if let error = await withCheckedContinuation({ heldPoll = $0 }) { throw error }
            }
            if !pollOutcomes.isEmpty, let error = pollOutcomes.removeFirst() { throw error }
        }
        func fetchServices(host: HostConfig) async throws -> [String] {
            do {
                try await reach(host, "services")
                if !servicesOutcomes.isEmpty, let error = servicesOutcomes.removeFirst() { throw error }
            } catch {
                if holdNextServicesFailure {
                    holdNextServicesFailure = false
                    await withCheckedContinuation { heldServicesFailure = $0 }
                }
                throw error
            }
            if holdNextServicesResult {
                holdNextServicesResult = false
                await withCheckedContinuation { heldServicesResult = $0 }
            }
            return ["sshd"]
        }
        func fetchCapabilities(host: HostConfig) async throws -> ServerCapabilities {
            try await reach(host, "capabilities")
            capabilityProbes.append(host.hostname)
            if !capabilityOutcomes.isEmpty, let error = capabilityOutcomes.removeFirst() { throw error }
            return ServerCapabilities(isPodman: host.hostname == "a.example", hasDocker: true)
        }
        func fetchServicesDirect(host: HostConfig) async throws -> [String] {
            try await reach(host, "services-direct")
            return []
        }
        func fetchPublicIPDirect(host: HostConfig) async throws -> String? {
            try await reach(host, "public-ip")
            return nil
        }
    }

    final class PollingState {
        var lastPublicIPUpdated: Date?
        var lastSlowPollDate: Date?
        var previousNetDevRaw: String?
        func reset() {}
    }

    /// Saved rows; the detail-screen commit keeps the writer-only fields as stored, as
    /// ServerPersistenceStore.commitCredentials does.
    @MainActor final class FakeServerStore {
        var servers: [HostConfig] = []
        var favoriteServerIDs: Set<UUID> = []
        var loadFailed = false
        func save() {}
        /// Hosts whose row is not saved; the list then stays as it was, as in ServerPersistenceStore.add.
        var refusedHosts: Set<String> = []
        func add(_ server: HostConfig) -> Bool {
            guard !loadFailed, !refusedHosts.contains(server.hostname) else { return false }
            servers.append(server)
            return true
        }
        /// A refused save keeps the row, as ServerPersistenceStore.delete does.
        var refuseDelete = false
        func delete(_ id: UUID, metricsStore: FakeMetricsStore) -> Bool {
            if refuseDelete { return false }
            servers.removeAll { $0.id == id }
            return true
        }
        func update(_ id: UUID, _ changes: [ServerFieldChange]) -> Bool {
            guard let index = servers.firstIndex(where: { $0.id == id }) else { return false }
            for change in changes { change.apply(to: &servers[index]) }
            return true
        }
        func commitCredentials(_ server: HostConfig) -> Bool {
            guard let index = servers.firstIndex(where: { $0.id == server.id }) else { return false }
            var row = server
            for change in ServerFieldChange.writerOnlyFields(of: servers[index]) { change.apply(to: &row) }
            servers[index] = row
            return true
        }
    }

    final class FakeMetricsStore {}
    enum NodexShortcutServiceCatalogStore { static func removeServices(for id: UUID) {} }
    enum NodexShortcutContainerCatalogStore { static func removeContainers(for id: UUID) {} }

    /// The stored state AppViewModel.swift declares, and the collaborators outside the lifecycle.
    /// Only reset by the code under test; nothing here reads it.
    struct SystemTemperatures {}

    @MainActor final class AppViewModel {
        let sshClient: HostKeyGatedSSHClient
        let monitoringService: FakeMonitoring
        init() {
            // As AppViewModel.init: the view model's client is SSHClient behind the host-key hold, and
            // the monitoring service runs on it.
            sshClient = HostKeyGatedSSHClient(base: SSHClient())
            monitoringService = FakeMonitoring(sshClient: sshClient)
            \#(ConnectionLifecycleRuntimeTests.rejectionWiring)
        }
        let pollingService = PollingState()
        let featurePollCoordinator = FeaturePollCoordinator()
        let monitorSession = ServerMonitorSession()
        var servicesPollOwners = PollOwnerSet()
        var dockerPollOwners = PollOwnerSet()
        let serverStore = FakeServerStore()
        let metricsStore = FakeMetricsStore()
        var favoriteServerIDs: Set<UUID> = []
        var serversLoadFailed = false
        /// What the next read of the saved servers finds; nil while they still cannot be read.
        var rowsAfterRetry: [HostConfig]?
        func retryServerLoad() {
            guard let rowsAfterRetry else { return }
            serverStore.loadFailed = false
            serverStore.servers = rowsAfterRetry
            serversLoadFailed = false
            servers = rowsAfterRetry
        }
        var alertHistoryByServerID: [UUID: [String]] = [:]
        var alertOverridesByServerID: [UUID: [String]] = [:]
        func saveAlertOverrides() {}
        var connectionState: ConnectionState = .disconnected
        var servers: [HostConfig] = []
        var selectedServerID: UUID?
        var services: [String] = ["seeded"]
        var servicesError: String?
        var lastServicesUpdated: Date?
        var lastServicesListed: Date?
        var hasServiceListing = false
        var lastUpdated: Date? = Date()
        var publicIP: String?
        var autoConnect = true
        var capabilities: ServerCapabilities?
        var capabilitiesReady = false
        var capabilityDetectionError: String?
        var capabilitiesCheck: (token: UUID, serverID: UUID, task: Task<Void, Never>)?
        var temperatures = SystemTemperatures()
        var isReconnecting = false
        var reconnectDeadline: Date?
        var reconnectAttempt = 0
        var journalUseRoot = false
        var runningActions = RunningActions()
        func savedCredentialsDidChange() {}
        var pollTask: Task<Void, Never>?
        var pollTaskToken = UUID()
        var inFlightPollOnceTask: Task<Void, Error>?
        var inFlightPollOnceToken = UUID()
        var heartbeatTask: Task<Void, Never>?
        var reconnectTask: Task<Void, Never>?
        var reconnectTaskToken = UUID()
        var connectionAttemptToken = UUID()
        var connectAttemptInFlight: (token: UUID, serverID: UUID)?
        var servicesSeedTask: Task<Void, Never>?
        var servicesSeedTaskToken = UUID()
        var servicesListingOrder = ListingOrder()
        var publicIPTask: Task<Void, Never>?
        var publicIPTaskToken = UUID()
        struct AlertsRead { let task: Task<Void, Never> }
        var alertsRead: AlertsRead?
        var networkStreamTask: Task<Void, Never>?
        var pendingDisconnectTeardownTask: Task<Void, Never>?
        var pendingDisconnectTeardownToken = UUID()
        var backgroundDisconnectTask: Task<Void, Never>?
        var isSceneActive = true
        var resumesPollingOnReturn = false
        var resumedPollLoop: UUID?
        var consecutiveFailures = 0
        var countedFailedPoll: UUID?
        let maxConsecutiveFailures = 5
        var isManuallyDisconnected = false
        var distroDetectionAttempted = false
        var previousCPUSummary: Double?
        var lastFastPollDate: Date?
        var lastPingLatency: TimeInterval?
        var hasConnectedOnce = false
        var isDemoMode = false
        static let demoServerConfig = HostConfig(hostname: "demo.example")
        static let backgroundGraceSeconds: TimeInterval = 45
        static func createDefaultServer() -> HostConfig { HostConfig() }
        var configuredPollInterval: TimeInterval { 2 }
        var pollingPolicyInput: PollingPolicyInput { PollingPolicyInput(serverPollIntervalSeconds: 30) }

        var featureRuns: [ServerMonitorFeature: Int] = [:]
        var surfaceRefreshes = 0
        func refreshAlertsForPolling() async -> FeaturePollCoordinator.PollResult {
            featureRuns[.alerts, default: 0] += 1
            return .success()
        }
        func refreshDockerForPolling() async -> FeaturePollCoordinator.PollResult {
            featureRuns[.docker, default: 0] += 1
            return .success()
        }
        /// Both ask the server that is selected when they start, as the app's own do.
        @discardableResult func refreshAlertsNow() async -> FeaturePollCoordinator.PollResult { await adHocRead("alerts") }
        @discardableResult func refreshDockerNow() async -> FeaturePollCoordinator.PollResult { await adHocRead("docker") }
        private func adHocRead(_ command: String) async -> FeaturePollCoordinator.PollResult {
            let read = try? await sshClient.execute(on: hostConfig, rawCommand: command, timeout: 10, channel: .fast)
            return read == nil ? .skipped : .success()
        }
        func pollOnce() async throws { try await monitoringService.fastPoll(host: hostConfig) }
        func pollDemoOnce() async {}
        func startHeartbeat() {}
        func stopNetworkStreaming() async {}
        func resumeNetworkStreaming() {}
        /// The wait before a retry; with a value here the network comes back after that many seconds.
        var networkReturnsAfter: TimeInterval?
        func waitForRetry(_ delay: TimeInterval) async -> Bool {
            try? await Task.sleep(nanoseconds: UInt64((networkReturnsAfter ?? delay) * 1_000_000_000))
            return networkReturnsAfter != nil
        }
        func stopWatchingNetwork() {}
        func resetLiveData() {}
        func clearPublicIP() { publicIP = nil }
        func recordPublicIPResult(_ ip: String?, at date: Date) { publicIP = ip ?? publicIP }
        func reconcileBackgroundAlertsWhenConnected() {}
        func forgetAlertsOfEarlierEndpoint(_ serverID: UUID) {}
        var signInsReported: [UUID] = []
        func backgroundSignInWorked(for serverID: UUID) { signInsReported.append(serverID) }
        func forgetBackgroundAlerts(for serverID: UUID) {}
        var refusalsForgotten: [String] = []
        func forgetRefusedSignIn(of serverID: UUID, addressChanged: Bool) {
            refusalsForgotten.append(addressChanged ? "address" : "credential")
        }
        func cancelFleetCheck() {}
        func removeSavedLogSearches(of serverID: UUID) {}
        func scheduleBackgroundHealthCheck() {}
        func updateSystemSurfaceCatalog() { surfaceRefreshes += 1 }
        func updateServiceShortcutCatalog(for id: UUID, services: [String]) {}
        func triggerHaptic(_ event: HapticEvent) {}
    }
    """#

    static let scenarios = #"""

    let refused = SSHError.connectionFailed("refused")
    let changedKey = SSHError.hostKeyMismatch(host: "a.example", oldFingerprint: "SHA256:old", newFingerprint: "SHA256:new")
    let rejectedKey = SSHError.hostKeyNotTrusted(host: "a.example")

    @MainActor func makeModel(_ tag: String, host: String = "a.example") -> AppViewModel {
        let model = AppViewModel()
        let server = HostConfig(hostname: host, authMethod: .password(keychainID: "auth-\(tag)"))
        AppCredentialStore.live.insert("auth-\(tag)")
        model.serverStore.servers = [server]
        model.servers = [server]
        model.selectedServerID = server.id
        return model
    }
    @MainActor func pause(_ milliseconds: UInt64 = 150) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }
    @MainActor func waitFor(_ seconds: Double, _ condition: @MainActor () async -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await condition() { return }
            await pause(20)
        }
    }
    @MainActor func state(_ model: AppViewModel) -> String {
        switch model.connectionState {
        case .connected: return "connected"
        case .connecting: return "connecting"
        case .disconnected: return "disconnected"
        case .error(let message): return message
        }
    }
    @MainActor func polls(_ model: AppViewModel) -> String {
        let features = model.featurePollCoordinator.activeFeatures.map(\.rawValue).sorted()
        return features.isEmpty ? "none" : features.joined(separator: ",")
    }
    @MainActor func attempts(_ model: AppViewModel) async -> Int { await model.sshClient.base.directTargets.count }
    func runtime(_ capabilities: ServerCapabilities?) -> String {
        guard let capabilities else { return "missing" }
        guard capabilities.hasDocker else { return "unavailable" }
        return capabilities.isPodman ? "podman" : "docker"
    }
    /// The runtime in the saved row, in the selected server's row and on screen.
    @MainActor func runtimes(_ model: AppViewModel) -> String {
        [model.serverStore.servers[0].capabilities, model.hostConfig.capabilities, model.capabilities]
            .map(runtime).joined(separator: ",")
    }
    /// Commands that reached a host (all, or one kind).
    @MainActor func contacts(_ model: AppViewModel, _ command: String? = nil) async -> Int {
        await model.sshClient.base.contacts.filter { command == nil || $0.hasSuffix(":" + command!) }.count
    }
    @MainActor func addServer(_ model: AppViewModel, _ tag: String) -> HostConfig {
        let other = HostConfig(hostname: "b.example", authMethod: .password(keychainID: "auth-\(tag)"))
        AppCredentialStore.live.insert("auth-\(tag)")
        model.serverStore.servers.append(other)
        model.servers = model.serverStore.servers
        return other
    }

    /// Writers save and replace items of their own while readers look up one that stays.
    func credentialsFromManyTasks() async {
        let store = AppCredentialStore.live
        store.insert("auth-overlap-kept")
        let wrong = await withTaskGroup(of: Int.self) { group in
            for writer in 0..<4 {
                group.addTask {
                    var wrong = 0
                    store.insert("auth-overlap-\(writer)-0")
                    for slot in 1...2_000 {
                        let (old, new) = ("auth-overlap-\(writer)-\(slot - 1)", "auth-overlap-\(writer)-\(slot)")
                        store.insert(new)
                        if !store.hasSecret(id: old) || !store.hasSecret(id: new) { wrong += 1 }
                        store.remove(old)
                        if store.hasSecret(id: old) || !store.hasSecret(id: new) { wrong += 1 }
                    }
                    store.remove("auth-overlap-\(writer)-2000")
                    return wrong
                }
                group.addTask {
                    (0..<8_000).count { _ in !store.hasSecret(id: "auth-overlap-kept") }
                }
            }
            return await group.reduce(0, +)
        }
        store.remove("auth-overlap-kept")
        print("secrets-wrong-answers=\(wrong)")
    }

    @MainActor func onboardingFirstPoll() async {
        let model = makeModel("onboard")
        model.startServicesPolling()  // ServicesView.onAppear
        model.monitoringService.pollOutcomes = [changedKey]
        await model.connect(assumeConnected: true, preservePrefetch: true)  // ContentGate after onboarding
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        print("gap1-state=\(state(model))")
        print("gap1-poll-loop=\(model.pollTask == nil ? "stopped" : "running")")
        print("gap1-feature-polls=\(polls(model))")
        print("gap1-reconnect=\(model.reconnectTask == nil ? "none" : "scheduled")")
        let before = await attempts(model)
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("gap1-attempts-after-return=\(await attempts(model) - before)")
        await model.retryConnection(serverID: model.hostConfig.id)
        await pause()
        print("gap1-after-retry=\(state(model)) polls=\(polls(model))")
    }

    @MainActor func servicesPollMeetsChangedKey() async {
        let model = makeModel("svc")
        await model.connect()
        model.startServicesPolling()
        model.monitoringService.servicesOutcomes = [changedKey]
        _ = await model.refreshServicesForPolling()  // the Services poll's next run
        await pause()
        print("svc-state=\(state(model))")
        let stopped = model.pollTask == nil && model.featurePollCoordinator.activeFeatures.isEmpty
        print("svc-everything=\(stopped ? "stopped" : "running")")
    }

    @MainActor func failedConnectThenSlotMove() async {
        let model = makeModel("slot")
        await model.sshClient.base.script([refused])
        await model.connect()
        await pause()
        print("gap2-distro-after-failed-connect=\(await model.sshClient.base.distroProbes)")
        // Settings: the same password re-entered moves it to the other slot during the backoff.
        var moved = model.hostConfig
        moved.authMethod = .password(keychainID: "auth-alt-slot")
        AppCredentialStore.live.insert("auth-alt-slot")
        saveWithoutCredentialChanges(model, moved)
        AppCredentialStore.live.remove("auth-slot")
        await waitFor(4) { model.connectionState == .connected }
        await pause()
        let retries = await model.sshClient.base.directTargets.dropFirst().map(keychainID)
        print("d30-state=\(state(model))")
        print("d30-retry-used=\(retries.joined(separator: ","))")
        print("d30-sign-ins-reported=\(model.signInsReported.filter { $0 == model.hostConfig.id }.count)")
        print("gap2-distro-after-connect=\(await model.sshClient.base.distroProbes)")
    }

    @MainActor func rejectedKeyThenReturn() async {
        let model = makeModel("reject")
        await model.sshClient.base.script([rejectedKey])
        await model.connect()
        print("gap3-state=\(state(model))")
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("gap3-attempts-after-return=\(await attempts(model))")
        await model.retryConnection(serverID: model.hostConfig.id)
        await pause()
        print("gap3-after-retry=\(state(model)) attempts=\(await attempts(model))")
    }

    @MainActor func changedKeyDuringReconnect() async {
        let model = makeModel("rekey")
        await model.sshClient.base.script([refused, changedKey])
        await model.connect()
        await waitFor(4) { await attempts(model) >= 2 }
        await pause()
        print("gap5-state=\(state(model))")
        print("gap5-reconnect=\(model.reconnectTask == nil && !model.isReconnecting ? "stopped" : "running")")
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("gap5-attempts=\(await attempts(model))")
    }

    @MainActor func featurePollsResume() async {
        let model = makeModel("tabs")
        await model.connect()
        model.startServicesPolling()  // ServicesView.onAppear
        model.startDockerPolling()  // DockerView.onAppear (polls at once)
        await pause()
        print("p16-start=\(polls(model))")
        model.sceneDidEnterBackground()
        print("p16-background=\(polls(model))")
        let dockerRuns = model.featureRuns[.docker, default: 0]
        model.sceneDidBecomeActive()
        await pause()
        print("p16-foreground=\(polls(model)) docker-polled-again=\(model.featureRuns[.docker, default: 0] > dockerRuns)")
        // The background grace ends: disconnect, then Auto-connect on return.
        model.sceneDidEnterBackground()
        model.disconnect(markManual: false, preservePrefetch: true)
        model.sceneDidBecomeActive()
        await pause()
        print("p16-after-reconnect=\(polls(model))")
        await model.retryConnection(serverID: model.hostConfig.id)
        await pause()
        print("p16-after-retry=\(polls(model))")
        let other = HostConfig(hostname: "b.example", authMethod: .password(keychainID: "auth-tabs2"))
        AppCredentialStore.live.insert("auth-tabs2")
        model.serverStore.servers.append(other)
        model.servers = model.serverStore.servers
        await model.switchServerAndReconnect(other.id)
        await pause()
        print("p16-after-switch=\(polls(model))")
        model.stopServicesPolling()  // the tabs disappear
        model.stopDockerPolling()
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause()
        print("p16-after-leaving=\(polls(model))")
    }

    /// Two windows show the same tab, then leave it in either order.
    @MainActor func overlappingScreens() async {
        for order in [["one", "two"], ["two", "one"]] {
            let model = makeModel("windows-\(order[0])")
            await model.connect()
            for owner in order {
                model.requestServicesPolling(owner: owner)
                model.requestDockerPolling(owner: owner)
            }
            await pause()
            model.releaseServicesPolling(owner: order[0])
            model.releaseDockerPolling(owner: order[0])
            // A return from the background restarts only what is still asked for.
            model.sceneDidEnterBackground()
            model.sceneDidBecomeActive()
            await pause()
            let one = polls(model)
            model.releaseServicesPolling(owner: order[0])  // it held nothing any more
            model.releaseDockerPolling(owner: "never asked")
            let again = polls(model)
            model.releaseServicesPolling(owner: order[1])
            model.releaseDockerPolling(owner: order[1])
            model.sceneDidEnterBackground()
            model.sceneDidBecomeActive()
            await pause()
            print("owners \(order[0]) one-left=\(one) repeated=\(again) both-left=\(polls(model))")
        }
    }

    @MainActor func hostnameChange() async {
        let model = makeModel("caps")
        await model.connect()
        await waitFor(2) { model.capabilitiesReady }
        print("d32-before=\(runtimes(model))")
        let probes = model.monitoringService.capabilityProbes.count
        var edited = model.hostConfig
        edited.hostname = "b.example"
        saveWithoutCredentialChanges(model, edited)  // the detail screen's leave
        print("d32-ready-after-commit=\(model.capabilitiesReady)")
        print("d32-after-commit=\(runtimes(model))")
        await waitFor(2) { model.monitoringService.capabilityProbes.count > probes }
        await pause()
        print("d32-rediscovered-on=\(model.monitoringService.capabilityProbes.dropFirst(probes).joined(separator: ","))")
        print("d32-runtime=\(runtimes(model)) ready=\(model.capabilitiesReady)")
    }

    /// The first probe waits inside the transport while a second caller asks. A second probe would fail.
    @MainActor func capabilityCheckIsShared() async {
        let model = makeModel("caps-shared")
        model.monitoringService.capabilityOutcomes = [nil, SSHError.timeout]
        model.connectionState = .connected
        await model.sshClient.base.holdNext("capabilities", beforeContact: true)
        let first = Task { await model.refreshCapabilities() }  // the poll loop, after its first poll
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }
        let asked = Flag()
        let returned = Flag()
        let second = Task { @MainActor in  // Overview, once connected
            asked.isSet = true
            await model.refreshCapabilities()
            returned.isSet = true
            return model.capabilitiesReady
        }
        await waitFor(2) { asked.isSet }
        await pause()
        print("caps-joiner asked=\(asked.isSet) returned-early=\(returned.isSet) ready-early=\(model.capabilitiesReady)")
        await model.sshClient.base.releaseCommand()
        await first.value
        print("caps-joiner-saw-ready=\(await second.value)")
        print("caps-shared-probes=\(model.monitoringService.capabilityProbes.count) ready=\(model.capabilitiesReady)"
            + " error=\(model.capabilityDetectionError ?? "none") running=\(model.capabilitiesCheck != nil)")
        // A teardown ends the running check, so the next connection does not join it.
        await model.sshClient.base.holdNext("capabilities", beforeContact: true)
        let third = Task { await model.refreshCapabilities() }
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }
        model.cancelAllTasks()
        let joined = model.capabilitiesCheck != nil
        await model.sshClient.base.releaseCommand()
        await third.value
        print("caps-shared-after-teardown=\(joined ? "kept" : "dropped") error=\(model.capabilityDetectionError ?? "none")")
    }

    /// What a refresh returns follows the read it made, not a core poll that landed in the meantime.
    @MainActor func refreshFeedbackFollowsItsRead() async {
        let model = makeModel("feedback")
        model.connectionState = .connected
        let listed = await model.refreshNow(scope: .services)
        model.monitoringService.servicesOutcomes = [SSHError.timeout]
        model.monitoringService.holdNextServicesFailure = true
        let before = model.lastUpdated
        let refresh = Task { await model.refreshNow(scope: .services) }
        await waitFor(4) { model.monitoringService.isHoldingServicesFailure }
        let underWay = model.monitoringService.isHoldingServicesFailure
        model.lastUpdated = (before ?? Date()).addingTimeInterval(1)  // a core poll lands while the listing fails
        model.monitoringService.releaseServicesFailure()
        let failed = await refresh.value
        print("feedback-overlap under-way=\(underWay) metrics-updated=\(model.lastUpdated != before)")
        model.connectionState = .disconnected
        let offline = await model.refreshNow(scope: .services)
        print("feedback-listed=\(listed) failed=\(failed) offline=\(offline)")
    }

    /// Holds one read of a refresh of a.example, ends the refresh there and lets the read answer.
    @MainActor func obsoleteRefreshes() async {
        typealias Scope = AppViewModel.RefreshScope
        let scopes: [(Scope, [String])] = [
            (.overview, ["fast-poll"]), (.all, ["fast-poll"]), (.alerts, []), (.docker, ["capabilities"]),
        ]
        func run(_ scope: Scope, hold command: String?, _ end: (AppViewModel, Task<RefreshFeedback, Never>) -> Void) async
            -> (reads: String, feedback: RefreshFeedback)
        {
            let model = makeModel("obsolete")
            model.connectionState = .connected
            model.monitorSession.requestFeature(.alerts)  // the Overview disclosure is open
            let transport = model.sshClient.base
            if let command { await transport.holdNext(command, beforeContact: false) }
            let refresh = Task { await model.refreshNow(scope: scope) }
            if command != nil {
                await waitFor(5) { await transport.isHoldingCommand }
                end(model, refresh)
                await transport.releaseCommand()
            }
            let feedback = await refresh.value
            return (await transport.contacts.joined(separator: ","), feedback)
        }
        for (scope, commands) in scopes {
            let whole = await run(scope, hold: nil) { _, _ in }
            print("obsolete-\(scope)-none=\(whole.reads) \(whole.feedback)")
            for command in commands {
                let switched = await run(scope, hold: command) { model, _ in switchToConnected(model, "obsolete-b") }
                print("obsolete-\(scope)-switched-in-\(command)=\(switched.reads) \(switched.feedback)")
                let cancelled = await run(scope, hold: command) { $1.cancel() }
                print("obsolete-\(scope)-cancelled-in-\(command)=\(cancelled.reads) \(cancelled.feedback)")
            }
        }
        // The switch is next in line behind the refresh, so it comes before the task that polls.
        let model = makeModel("obsolete")
        model.connectionState = .connected
        let refresh = Task { await model.refreshNow(scope: .network) }
        let change = Task { switchToConnected(model, "obsolete-b") }
        _ = await (refresh.value, change.value)
        let other = await model.sshClient.base.contacts.filter { $0.hasPrefix("b.example") }
        print("obsolete-before-the-poll=\(other.isEmpty ? "none" : other.joined(separator: ","))")
    }
    @MainActor func switchToConnected(_ model: AppViewModel, _ tag: String) {
        model.selectServer(addServer(model, tag).id)
        model.connectionState = .connected
    }

    @MainActor func routesWhileTheirServerConnects() async {
        func run(_ label: String, named: Bool, _ end: (AppViewModel, Task<Void, Never>) -> Void) async {
            let model = makeModel("route-connect"), transport = model.sshClient.base
            await transport.holdNext("echo ok", beforeContact: false)
            let id = named ? model.hostConfig.id : nil
            let route = Task {
                await model.performIntentRoute(serverID: id, shouldConnect: true, shouldRefresh: true, scope: .services)
            }
            await waitFor(5) { await transport.isHoldingCommand }
            end(model, route)
            await transport.releaseCommand()
            await route.value
            let reads = await transport.contacts.filter { $0.hasSuffix(":services") }
            print("\(label)=\(reads.isEmpty ? "none" : reads.joined(separator: ","))")
            model.disconnect()
        }
        await run("route-named-none", named: true) { _, _ in }
        await run("route-named-switched", named: true) { model, _ in switchToConnected(model, "route-b") }
        await run("route-named-cancelled", named: true) { $1.cancel() }
        await run("route-open-switched", named: false) { model, _ in switchToConnected(model, "route-b") }
    }

    @MainActor func unchangedDistro() async {
        let model = makeModel("distro")
        let before = model.surfaceRefreshes
        await model.detectAndUpdateDistro()  // reports debian, as saved
        print("low2-surface-refreshes=\(model.surfaceRefreshes - before)")
    }

    @MainActor func rejectedKeyThenServices() async {
        let model = makeModel("hold")
        await model.sshClient.base.script([rejectedKey])
        await model.connect()  // the user rejects the unknown key
        let before = await contacts(model)
        model.startServicesPolling()  // ServicesView.onAppear
        _ = await model.refreshServices()  // ServicesView.task: the initial load
        _ = await model.refreshServicesForPolling()  // a scheduled Services poll
        await pause()
        print("hold-services-contacts=\(await contacts(model) - before)")
        print("hold-services-state=\(state(model))")
    }

    @MainActor func refreshOfEverythingMeetsChangedKey() async {
        let model = makeModel("toolbar")
        model.serverStore.servers[0].publicIPEnabled = true
        model.servers = model.serverStore.servers
        await model.connect()
        await waitFor(4) {  // the first lookups after a connect have ended
            let probes = await model.sshClient.base.distroProbes
            return probes >= 1 && model.capabilitiesReady && model.publicIPTask == nil
        }
        await pause()
        let before = await contacts(model)
        model.monitoringService.pollOutcomes = [changedKey]
        await model.refreshNow(scope: .all)  // metrics and the public IP, then services
        await pause()
        print("hold-refresh-state=\(state(model))")
        let made = await model.sshClient.base.contacts.dropFirst(before)
        print("hold-refresh-contacts=\(made.joined(separator: ","))")
    }

    @MainActor func lateChangedKeyAfterSwitch() async {
        let model = makeModel("late")
        let other = addServer(model, "late2")
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        model.monitoringService.holdNextPoll = true  // A's next poll answers only after the switch
        let refresh = Task { await model.refreshNow(scope: .overview) }  // the toolbar refresh on A
        await waitFor(2) { model.monitoringService.isHoldingPoll }
        await model.switchServerAndReconnect(other.id)
        model.monitoringService.releasePoll(throwing: changedKey)  // A's late answer: its key changed
        await refresh.value
        await pause()
        print("late-b-state=\(state(model))")
        print("late-b-poll-loop=\(model.pollTask == nil ? "stopped" : "running")")
        print("late-b-held=\(model.sshClient.isHeld(other.id))")
    }

    @MainActor func switchDuringRetryTeardown() async {
        let model = makeModel("teardown")
        let other = addServer(model, "teardown2")
        await model.sshClient.base.script([refused])
        await model.connect()  // refused: the retry starts in about 2 s
        await model.sshClient.base.holdNextDisconnect()  // the retry's SSH teardown waits
        await waitFor(4) { await model.sshClient.base.isHoldingDisconnect }
        await model.switchServerAndReconnect(other.id)
        await model.sshClient.base.releaseDisconnect()
        await pause()
        let hosts = await model.sshClient.base.directTargets.map(\.hostname)
        print("teardown-attempts=\(hosts.joined(separator: ","))")
        print("teardown-state=\(state(model))")
    }

    @MainActor func inactiveSkipsFeatureFetches() async {
        let model = makeModel("inactive")
        await model.connect()
        model.startServicesPolling()  // ServicesView.onAppear
        model.startDockerPolling()  // DockerView.onAppear
        await pause()
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()  // restarts the requested polls; Docker fetches as soon as it runs
        model.sceneDidBecomeInactive()  // Control Center pulled down before it ran
        let runs = model.featureRuns[.docker, default: 0]
        await pause()
        print("inactive-docker-fetches=\(model.featureRuns[.docker, default: 0] - runs) polls=\(polls(model))")
    }

    @MainActor func withdrawnDockerStart() async {
        let model = makeModel("withdraw")
        await model.connect()
        model.startDockerPolling()  // DockerView.onAppear
        await pause()
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()  // queues Docker's restart; it fetches as soon as it runs
        let runs = model.featureRuns[.docker, default: 0]
        model.stopDockerPolling()  // DockerView.onDisappear before it ran
        await pause()
        print("withdrawn-docker-fetches=\(model.featureRuns[.docker, default: 0] - runs)")
    }

    @MainActor func shortcutRefreshAfterRejection() async {
        let model = makeModel("shortcut")
        await model.sshClient.base.script([rejectedKey])
        // Refresh Current Server from Shortcuts: its connect opens the trust prompt, the user rejects it.
        await model.performIntentRoute(serverID: nil, shouldConnect: true, shouldRefresh: true, scope: .overview)
        await pause()
        print("shortcut-attempts=\(await attempts(model)) held=\(model.sshClient.isHeld(model.hostConfig.id))")
        print("shortcut-state=\(state(model))")
        await model.performIntentRoute(serverID: nil, shouldConnect: true, shouldRefresh: true, scope: .overview)
        await pause()
        print("shortcut-rerun-attempts=\(await attempts(model))")
        await model.connect(releasingHoldFor: model.hostConfig.id)  // the Connect button
        await pause()
        print("shortcut-after-connect=\(state(model)) attempts=\(await attempts(model))")
    }

    @MainActor final class Flag { var isSet = false }

    @MainActor func shortcutOvertakenByAutoConnect() async {
        let model = makeModel("overtaken")
        let returned = Flag()
        await model.sshClient.base.holdNext("echo ok", beforeContact: true)
        let route = Task { @MainActor in
            await model.performIntentRoute(serverID: nil, shouldConnect: true, shouldRefresh: false, scope: .all)
            returned.isSet = true
            return state(model)
        }
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }  // the route's own attempt is under way
        await model.sshClient.base.holdNextDisconnect()
        let auto = Task { @MainActor in await model.connect() }  // Auto-connect takes over and tears it down
        await waitFor(2) { await model.sshClient.base.isHoldingDisconnect }
        await model.sshClient.base.releaseCommand()  // the replaced attempt ends
        await pause()
        print("overtaken-returned-early=\(returned.isSet)")
        await model.sshClient.base.releaseDisconnect()
        await auto.value
        print("overtaken-state=\(await route.value)")
        model.disconnect()
    }

    @MainActor func shortcutRefreshUnreachable() async {
        let model = makeModel("shortcut-down")
        await model.sshClient.base.script([refused])
        await model.performIntentRoute(serverID: nil, shouldConnect: true, shouldRefresh: true, scope: .overview)
        // Before the reconnect backoff's first retry (about 2 s later).
        print("shortcut-unreachable-attempts=\(await attempts(model))")
        model.disconnect()
    }

    @MainActor func hostKeyFailureAfterAutoConnectQueued() async {
        let model = makeModel("queued")
        await model.connect()
        model.sceneDidEnterBackground()
        model.disconnect(markManual: false, preservePrefetch: true)  // the background grace ends
        await pause()
        let before = await attempts(model)
        model.sceneDidBecomeActive()  // queues Auto-connect
        // A host-key failure from a request still out lands before the queued task runs.
        model.stopForHostKeyFailure(changedKey, serverID: model.hostConfig.id)
        await pause()
        print("queued-attempts=\(await attempts(model) - before) held=\(model.sshClient.isHeld(model.hostConfig.id))")
        print("queued-state=\(state(model))")
        var edited = model.hostConfig
        edited.username = "admin"
        saveWithoutCredentialChanges(model, edited)  // the detail screen's leave reconnects after an edit
        await pause()
        print("queued-edit-attempts=\(await attempts(model) - before) held=\(model.sshClient.isHeld(model.hostConfig.id))")
        await model.retryConnection(serverID: model.hostConfig.id)
        await pause()
        print("queued-after-retry=\(state(model)) held=\(model.sshClient.isHeld(model.hostConfig.id))")

        model.stopForHostKeyFailure(changedKey, serverID: model.hostConfig.id)
        let held = model.sshClient.isHeld(model.hostConfig.id)
        edited.port = 2222
        saveWithoutCredentialChanges(model, edited)
        let after = model.sshClient.isHeld(model.hostConfig.id)
        await waitFor(2) { model.connectionState == .connected }
        print("queued-address-edit held=\(held) then=\(after) state=\(state(model))")
        // A server that is not selected, held by a background check whose sign-in was rejected.
        let other = HostConfig(hostname: "b.example", authMethod: .password(keychainID: "auth-queued"))
        model.serverStore.servers.append(other)
        model.servers = model.serverStore.servers
        model.sshClient.hold(other.id, after: .authenticationFailed("Wrong username or password."))
        var moved = other
        moved.hostname = "c.example"
        saveWithoutCredentialChanges(model, moved)
        print("queued-forgotten=\(model.refusalsForgotten.last ?? "none")")
        print("queued-credential-address-edit then=\(model.sshClient.isHeld(other.id))")
    }

    @MainActor func servicesAdmittedBeforeHold() async {
        let model = makeModel("inflight")
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        await model.sshClient.base.holdNext("services", beforeContact: true)
        let load = Task { await model.refreshServices() }  // ServicesView.task: admitted, then waits in the transport
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }
        model.monitoringService.pollOutcomes = [changedKey]
        await model.refreshNow(scope: .overview)  // the concurrent Overview refresh meets a changed key
        let before = await contacts(model, "services")
        await model.sshClient.base.releaseCommand()
        _ = await load.value
        await pause()
        print("inflight-services-contacts=\(await contacts(model, "services") - before)")
        print("inflight-state=\(state(model))")
    }

    @MainActor func servicesAnswerAfterHold() async {
        let model = makeModel("answer")
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        await model.sshClient.base.holdNext("services", beforeContact: false)
        let load = Task { await model.refreshServices() }  // reaches the host; its answer is on the way
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }
        model.monitoringService.pollOutcomes = [changedKey]
        await model.refreshNow(scope: .overview)
        await model.sshClient.base.releaseCommand()
        _ = await load.value
        await pause()
        print("late-answer-state=\(state(model)) services=\(model.services.joined(separator: ","))")
    }

    @MainActor func refusalDuringRetry() async {
        let model = makeModel("refusal")
        await model.sshClient.base.script([rejectedKey])
        await model.connect()  // the user rejects the unknown key
        model.monitoringService.holdNextServicesFailure = true
        let load = Task { await model.refreshServices() }  // ServicesView.task: refused by the gate
        await waitFor(2) { model.monitoringService.isHoldingServicesFailure }
        await model.sshClient.base.holdNextDisconnect()
        let retry = Task { await model.retryConnection(serverID: model.hostConfig.id) }  // releases, then the teardown
        await waitFor(2) { await model.sshClient.base.isHoldingDisconnect }
        model.monitoringService.releaseServicesFailure()  // the refusal reaches the screen meanwhile
        _ = await load.value
        await model.sshClient.base.releaseDisconnect()
        await retry.value
        await pause()
        print("refusal-retry-state=\(state(model)) attempts=\(await attempts(model))")
        print("refusal-retry-held=\(model.sshClient.isHeld(model.hostConfig.id))")
    }

    /// Runs alone (HostKeyPromptCenter.shared is one presenter for the process).
    @MainActor func heldServerRaisesNoSecondAlert() async {
        let center = HostKeyPromptCenter.shared
        FakeKnownHosts.shared.fingerprints["m.example"] = "SHA256:old"
        let model = makeModel("alert", host: "m.example")
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        await model.sshClient.base.holdNext("services", beforeContact: false)
        let load = Task { await model.refreshServices() }  // past the hold check, its socket still opening
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }
        await model.sshClient.base.present("SHA256:new", on: "m.example")  // the host key changed
        await model.refreshNow(scope: .overview)
        await waitFor(2) { model.sshClient.isHeld(model.hostConfig.id) }
        print("alert-first=\(center.activeMismatch?.host ?? "none") held=\(model.sshClient.isHeld(model.hostConfig.id))")
        center.clearMismatch()  // the user dismisses it
        await model.sshClient.base.releaseCommand()  // the Services handshake meets the changed key
        _ = await load.value
        await pause()
        print("alert-held-second=\(center.activeMismatch == nil ? "none" : "shown") state=\(state(model))")
        await model.retryConnection(serverID: model.hostConfig.id)
        await pause()
        print("alert-after-retry=\(center.activeMismatch?.host ?? "none")")
        center.clearMismatch()
    }

    /// Runs alone, after heldServerRaisesNoSecondAlert.
    @MainActor func heldServerRaisesNoSecondPrompt() async {
        let center = HostKeyPromptCenter.shared
        let model = makeModel("prompt", host: "u.example")  // no saved key for u.example
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        await model.sshClient.base.holdNext("services", beforeContact: false)
        let load = Task { await model.refreshServices() }
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }
        await model.sshClient.base.present("SHA256:unknown", on: "u.example")
        await waitFor(4) { center.activePrompt != nil }  // the poll loop's next handshake asks
        print("prompt-first=\(center.activePrompt?.host ?? "none")")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }  // rejected
        await waitFor(2) { model.sshClient.isHeld(model.hostConfig.id) }
        await model.sshClient.base.releaseCommand()  // the Services handshake meets the unknown key
        await waitFor(1) { center.activePrompt != nil }
        print("prompt-held-second=\(center.activePrompt == nil ? "none" : "shown") held=\(model.sshClient.isHeld(model.hostConfig.id))")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }
        _ = await load.value
    }

    @MainActor func servicesResultAfterHold() async {
        let model = makeModel("result")
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        model.monitoringService.holdNextServicesResult = true
        let load = Task { await model.refreshServices() }  // ServicesView.task: its result is on the way
        await waitFor(2) { model.monitoringService.isHoldingServicesResult }
        model.monitoringService.pollOutcomes = [changedKey]
        await model.refreshNow(scope: .overview)
        await waitFor(2) { model.sshClient.isHeld(model.hostConfig.id) }
        model.monitoringService.releaseServicesResult()
        _ = await load.value
        await pause()
        print("late-result-state=\(state(model)) services=\(model.services.joined(separator: ","))")
    }

    @MainActor func connectTappedForAnotherServer() async {
        let model = makeModel("tap")
        let other = addServer(model, "tap2")
        let first = model.hostConfig.id
        await model.sshClient.base.script([rejectedKey, rejectedKey])
        await model.connect()  // A: the user rejects the unknown key
        await model.switchServerAndReconnect(other.id)  // B: rejected too
        await model.switchServerAndReconnect(first)  // back on A, held: no contact
        let tappedFor = model.hostConfig.id  // A's Connect button, tapped now
        // A Shortcuts run selects B before the button's task runs.
        await model.performIntentRoute(serverID: other.id, shouldConnect: true, shouldRefresh: true, scope: .overview)
        let before = await attempts(model)
        await model.connect(releasingHoldFor: tappedFor)  // the button's task
        await model.retryConnection(serverID: tappedFor)  // and A's Retry, queued the same way
        await pause()
        print("tap-attempts=\(await attempts(model) - before) a-held=\(model.sshClient.isHeld(first)) b-held=\(model.sshClient.isHeld(other.id))")
        print("tap-selected=\(model.hostConfig.hostname)")
    }

    /// Runs alone, after heldServerRaisesNoSecondPrompt.
    @MainActor func deletedServerTakesItsHolds() async {
        let center = HostKeyPromptCenter.shared
        let model = makeModel("deleted", host: "d.example")  // no saved key for d.example
        let deleted = model.hostConfig
        await model.sshClient.base.present("SHA256:first", on: "d.example")
        let first = Task { await model.connect() }
        await waitFor(4) { center.activePrompt != nil }
        print("deleted-first-prompt=\(center.activePrompt?.host ?? "none")")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }  // rejected: held
        await first.value
        let held = model.sshClient.isHeld(deleted.id)
        model.deleteServer(deleted.id)  // Settings: Delete Server
        print("deleted-held=\(held) after-delete=\(model.sshClient.isHeld(deleted.id))")
        // Add Server again for d.example:22 with "Later" (the settings screen adds it and,
        // without credentials, does not connect); the detail screen then saves a password, and its leave
        // reconnects (an automatic connect).
        var fresh = HostConfig(hostname: "d.example")
        model.addServer(fresh)
        fresh.authMethod = .password(keychainID: "auth-deleted2")
        AppCredentialStore.live.insert("auth-deleted2")
        saveWithoutCredentialChanges(model, fresh)
        await waitFor(2) { center.activePrompt != nil }
        print("deleted-readded-prompt=\(center.activePrompt?.host ?? "none")")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }
        await pause()
    }

    /// Review finding 1: a refused delete changes nothing else; the retry that succeeds does the teardown.
    @MainActor func refusedDeleteKeepsTheServer() async {
        let model = makeModel("refused")
        let other = addServer(model, "refused2")
        let id = model.hostConfig.id
        await model.sshClient.base.script([rejectedKey])
        await model.connect()  // the user rejects the unknown key: held
        model.alertOverridesByServerID[id] = ["snoozed"]
        model.serverStore.refuseDelete = true
        let refusedResult = model.deleteServer(id)
        print("refused-delete result=\(refusedResult) selected=\(model.selectedServerID == id) held=\(model.sshClient.isHeld(id)) overrides=\(model.alertOverridesByServerID[id] != nil) servers=\(model.servers.count)")
        model.serverStore.refuseDelete = false
        let retryResult = model.deleteServer(id)
        print("refused-delete-retry result=\(retryResult) selected=\(model.selectedServerID == other.id) held=\(model.sshClient.isHeld(id)) overrides=\(model.alertOverridesByServerID[id] != nil) servers=\(model.servers.count)")
    }

    /// The same with the server connected: a refused delete ends neither the connection nor its polling, and the
    /// delete that succeeds closes the connection once. `closed` records every teardown that reaches the transport.
    @MainActor func refusedDeleteKeepsTheConnection() async {
        let model = makeModel("refused-live")
        let other = addServer(model, "refused-live2")
        let id = model.hostConfig.id
        await model.connect()
        model.startServicesPolling()  // ServicesView.onAppear
        await waitFor(4) { model.monitoringService.polls >= 1 }
        await pause()
        let closed = await model.sshClient.base.closed.count
        let loop = model.pollTaskToken
        model.serverStore.refuseDelete = true
        let refusedResult = model.deleteServer(id)
        let sameLoop = model.pollTaskToken == loop && model.pollTask?.isCancelled == false
        let polled = model.monitoringService.polls
        await waitFor(8) { model.monitoringService.polls > polled }  // the loop still runs
        print("refused-live result=\(refusedResult) selected=\(model.selectedServerID == id) state=\(state(model)) same-loop=\(sameLoop) polled-again=\(model.monitoringService.polls > polled) features=\(polls(model)) teardowns=\(await model.sshClient.base.closed.count - closed)")
        model.serverStore.refuseDelete = false
        let retryResult = model.deleteServer(id)
        await waitFor(4) { model.pendingDisconnectTeardownTask == nil }
        await pause()  // a second teardown would arrive here
        print("refused-live-retry result=\(retryResult) selected=\(model.selectedServerID == other.id) state=\(state(model)) polling=\(model.pollTask != nil) features=\(polls(model)) teardowns=\(await model.sshClient.base.closed.count - closed)")
    }

    @MainActor func importBesideAConnectedServer() async {
        let hosts = [
            SSHConfigHostCandidate(alias: "c", hostname: "c.example", username: "ops", identityFile: "~/.ssh/id_ed25519"),
            SSHConfigHostCandidate(alias: "d", hostname: "d.example", username: "ops"),
        ]
        let model = makeModel("import")
        let id = model.hostConfig.id
        await model.connect()
        _ = model.importSSHConfigHosts(hosts)
        print("import-kept selected=\(model.selectedServerID == id) state=\(state(model)) polling=\(model.pollTask != nil) manual=\(model.isManuallyDisconnected) servers=\(model.servers.count)")
        print("import-credentials=\(model.servers.last.flatMap { model.connectionIssue(for: $0) } ?? "none")")
        let old = HostConfig(hostname: "e.example", authMethod: .keyFile("~/.ssh/id_ed25519"))
        print("import-old-key-path=\(model.connectionIssue(for: old) ?? "none")")
        model.disconnect()

        let empty = makeModel("import-empty")
        empty.serverStore.servers = []
        empty.servers = []
        empty.selectedServerID = nil
        _ = empty.importSSHConfigHosts(hosts)
        print("import-first selected=\(empty.servers.first { $0.id == empty.selectedServerID }?.hostname ?? "none") servers=\(empty.servers.count)")
    }

    /// Two hosts, of which the store saves both, only one, or none, beside a selected server and without one.
    @MainActor func importWithRefusedSaves() async {
        let hosts = [
            SSHConfigHostCandidate(alias: "c", hostname: "c.example", username: "ops", identityFile: "~/.ssh/id_ed25519"),
            SSHConfigHostCandidate(alias: "d", hostname: "d.example", username: "ops", localForwards: [SSHConfigForwardRule(bindPort: 8080, targetHost: "localhost", targetPort: 80)]),
        ]
        @MainActor func report(_ name: String, _ model: AppViewModel, _ summary: SSHConfigImportSummary, refreshes: Int) {
            let selected = model.servers.first { $0.id == model.selectedServerID }?.hostname
            print("import-\(name) added=\(summary.added) not-saved=\(summary.notSaved) skipped=\(summary.skipped)"
                + " keys=\(summary.withoutKeyFile) forwards=\(summary.withoutForwards)"
                + " servers=\(model.servers.map(\.hostname).joined(separator: ",")) listed=\(model.servers == model.serverStore.servers)"
                + " selected=\(selected ?? (model.selectedServerID == nil ? "none" : "missing"))"
                + " favourites=\(model.favoriteServerIDs.count) catalogue=\(model.surfaceRefreshes > refreshes)")
        }
        let schedules: [(String, Set<String>)] = [
            ("both", []), ("first", ["d.example"]), ("second", ["c.example"]), ("neither", ["c.example", "d.example"]),
        ]
        for (name, refused) in schedules {
            let model = makeModel("import-\(name)")
            model.favoriteServerIDs = [model.hostConfig.id]
            model.serverStore.refusedHosts = refused
            report("\(name)-beside", model, model.importSSHConfigHosts(hosts), refreshes: 0)

            let empty = makeModel("import-\(name)-empty")
            empty.serverStore.servers = []
            empty.servers = []
            empty.selectedServerID = nil
            empty.serverStore.refusedHosts = refused
            report("\(name)-alone", empty, empty.importSSHConfigHosts(hosts), refreshes: 0)

            // The same text again, once the store saves: only what is missing is added.
            let refreshes = model.surfaceRefreshes
            model.serverStore.refusedHosts = []
            report("\(name)-again", model, model.importSSHConfigHosts(hosts), refreshes: refreshes)
        }

        // The saved servers could not be read: nothing is added until they can, and then c is no new host.
        let unread = makeModel("import-unread")
        let rows = unread.servers + [HostConfig(hostname: "c.example", username: "ops", authMethod: .none)]
        unread.serverStore.servers = []
        unread.serverStore.loadFailed = true
        unread.servers = []
        unread.serversLoadFailed = true
        unread.selectedServerID = rows[0].id
        report("unread", unread, unread.importSSHConfigHosts(hosts), refreshes: 0)
        unread.rowsAfterRetry = rows
        report("read-again", unread, unread.importSSHConfigHosts(hosts), refreshes: 0)
    }

    /// Runs alone, after deletedServerTakesItsHolds.
    @MainActor func onboardingTestOfHeldHost() async {
        let center = HostKeyPromptCenter.shared
        let model = makeModel("onboard-test", host: "o.example")  // no saved key for o.example
        await model.sshClient.base.present("SHA256:first", on: "o.example")
        let first = Task { await model.connect() }
        await waitFor(4) { center.activePrompt != nil }
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }  // rejected: held
        await first.value
        // Add Server for o.example:22 with a password: OnboardingView.testAuthentication on its temporary
        // config, then the test's first request through SSHClient.shared (no gate: a new server ID).
        let config = HostConfig(hostname: "o.example", authMethod: .password(keychainID: "auth-onboard-temp"))
        AppCredentialStore.live.insert("auth-onboard-temp")
        model.allowHostKeyPromptForUserTest(of: config)
        let test = Task { _ = try? await model.sshClient.base.executeDirect(on: config, rawCommand: "echo ok", timeout: 12) }
        await waitFor(2) { center.activePrompt != nil }
        print("onboarding-test-prompt=\(center.activePrompt?.host ?? "none") server-held=\(model.sshClient.isHeld(model.hostConfig.id))")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }
        await test.value
    }

    @MainActor func retryOfferedAfterSwitchToHeldServer() async {
        let model = makeModel("overlay")
        let other = addServer(model, "overlay2")
        let first = model.hostConfig.id
        await model.sshClient.base.script([rejectedKey, rejectedKey])
        await model.connect()  // A: the user rejects the unknown key; the overlay shows the message
        await model.switchServerAndReconnect(other.id)  // B: rejected too
        await model.switchServerAndReconnect(first)  // back on A, held: the same message
        await pause()
        print("overlay-retry-a=\(model.offersConnectionRetry)")
        // The overlay's Retry for A (RootTabView: connect(releasingHoldFor:)): its attempt waits in A's teardown.
        await model.sshClient.base.holdNextDisconnect()
        let retry = Task { await model.connect(releasingHoldFor: first) }
        await waitFor(2) { await model.sshClient.base.isHoldingDisconnect }
        print("overlay-retry-during-attempt=\(model.offersConnectionRetry)")
        let before = state(model)
        // A queued Shortcut selects B, held: the same message as A's.
        await model.performIntentRoute(serverID: other.id, shouldConnect: true, shouldRefresh: true, scope: .overview)
        print("overlay-retry-after-switch=\(model.offersConnectionRetry) same-message=\(state(model) == before)")
        await model.sshClient.base.releaseDisconnect()
        await retry.value
        print("overlay-retry-after-discarded-attempt=\(model.offersConnectionRetry)")
    }

    @MainActor func reconnectStopsOnRejectedCredential() async {
        let model = makeModel("authstop")
        // The network drops, then the first retry meets a rotated password.
        await model.sshClient.base.script([refused, SSHError.authenticationFailed("Wrong username or password.")])
        await model.connect()
        await waitFor(4) { await attempts(model) >= 2 }  // the first retry runs after about 2 s
        await pause()
        print("authstop-attempts=\(await attempts(model))")
        print("authstop-state=\(state(model))")
        print("authstop-reconnect=\(model.reconnectTask == nil ? "none" : "scheduled")")
        print("authstop-retry-offered=\(model.offersConnectionRetry)")
        await pause(5_000)  // past the second retry's backoff (4 s, plus up to 20% jitter)
        print("authstop-attempts-later=\(await attempts(model))")
    }

    @MainActor func failedTrustStoreStopsReconnect() async {
        let model = makeModel("storefail")
        await model.sshClient.base.script([SSHError.hostKeyStoreFailed("The host key could not be saved.")])
        await model.connect()
        await pause(3_000)  // past the first retry's backoff (2 s, plus up to 20% jitter)
        print("storefail-state=\(state(model)) held=\(model.sshClient.isHeld(model.hostConfig.id))")
        let reconnect = model.reconnectTask == nil ? "none" : "scheduled"
        print("storefail-reconnect=\(reconnect) attempts=\(await attempts(model)) retry-offered=\(model.offersConnectionRetry)")
    }

    /// D40 blocker 3: Services open on a connected server, the connection drops, and the backoff's first retry
    /// meets a rotated password. The credential hold stops every automatic caller: the mounted Services poll,
    /// a refresh and Auto-connect make no contact. A saved credential change releases it; Retry connects.
    @MainActor func credentialHoldStopsAutomaticCallers() async {
        let model = makeModel("credhold")
        await model.connect()
        model.startServicesPolling()  // ServicesView.onAppear
        await model.sshClient.base.script([SSHError.authenticationFailed("Wrong username or password.")])
        model.monitoringService.pollOutcomes = Array(repeating: refused, count: 5)  // the connection drops
        // For the Services poll as well: a read that works would bring the connection back before the retry.
        model.monitoringService.servicesOutcomes = Array(repeating: refused, count: 100)
        await waitFor(20) { await attempts(model) >= 2 }  // five failed polls, then the first retry
        await pause()
        let before = await contacts(model)
        _ = await model.refreshServicesForPolling()  // the mounted Services poll's next run
        await model.refreshNow(scope: .overview)  // pull to refresh
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()  // Auto-connect
        await pause(3_000)  // past the next backoff step
        print("credhold-attempts=\(await attempts(model)) contacts-after=\(await contacts(model) - before)")
        print("credhold-state=\(state(model)) held=\(model.sshClient.isHeld(model.hostConfig.id))")
        var changed = model.hostConfig
        changed.authMethod = .password(keychainID: "auth-credhold-new")
        AppCredentialStore.live.insert("auth-credhold-new")
        saveWithoutCredentialChanges(model, changed)  // Settings: the password re-entered
        print("credhold-after-credential-change=held=\(model.sshClient.isHeld(model.hostConfig.id))")
        model.monitoringService.servicesOutcomes = []
        await model.retryConnection(serverID: model.hostConfig.id)
        await pause()
        print("credhold-after-retry=\(state(model))")
    }

    /// A corrected password (the same kind of credential, another secret) reconnects by itself and drops the sudo
    /// password kept for the session.
    @MainActor func newSecretReconnects() async {
        let model = makeModel("newsecret", host: "newsecret.example")
        await model.sshClient.base.script([SSHError.authenticationFailed("Wrong username or password.")])
        await model.connect()
        let held = model.sshClient.isHeld(model.hostConfig.id)
        var changed = model.hostConfig
        changed.authMethod = .password(keychainID: "auth-newsecret-2")
        AppCredentialStore.live.insert("auth-newsecret-2")
        _ = model.commitServerCredentials(changed) { (secretChanged: true, sudoChanged: true, signInIncomplete: false) }
        await waitFor(4) { state(model) == "connected" }
        await pause()
        let cleared = await model.sshClient.base.clearedSudoHosts.joined(separator: ",")
        print("newsecret-held=\(held) state=\(state(model)) sudo-cleared=\(cleared)")
        // The same slot again, as after a second save: nothing but the flag tells that the password is another one.
        _ = model.commitServerCredentials(model.hostConfig) { (secretChanged: true, sudoChanged: false, signInIncomplete: false) }
        var renamed = model.hostConfig
        renamed.displayName = "renamed"
        saveWithoutCredentialChanges(model, renamed)
        print("newsecret-forgotten=\(model.refusalsForgotten.joined(separator: ","))")
        model.disconnect()
    }

    /// Connects to a host with an unknown key and returns once its trust prompt is on screen, with the socket about to
    /// close: releaseCommand() ends the attempt.
    @MainActor func connectUntilThePrompt(_ tag: String, host: String) async -> (AppViewModel, Task<Void, Never>, HostKeyTrustPrompt?) {
        let model = makeModel(tag, host: host)
        await model.sshClient.base.present("SHA256:\(tag)", on: host)
        await model.sshClient.base.closeDuringNextPrompt(on: host)
        let first = Task { await model.connect() }
        await waitFor(4) {
            let holding = await model.sshClient.base.isHoldingCommand
            return holding && HostKeyPromptCenter.shared.activePrompt != nil
        }
        return (model, first, HostKeyPromptCenter.shared.activePrompt)
    }

    /// The user answers as the socket closes: the key check is cancelled, but the answer comes before the withdrawal,
    /// which needs a turn of the main actor. No await may come between the two calls.
    @MainActor func answerAsTheSocketCloses(_ model: AppViewModel, _ prompt: HostKeyTrustPrompt?, trust: Bool) async {
        let check = await model.sshClient.base.closingKeyCheck
        check?.cancel()
        if let prompt { HostKeyPromptCenter.shared.respondToPrompt(id: prompt.id, trust: trust) }
        await model.sshClient.base.releaseCommand()
    }

    /// Runs alone, after onboardingTestOfHeldHost. D40 blocker 2: the user rejects the key as the socket closes. The
    /// request itself fails as a lost connection, which is retried, so only the rejection can hold the server: no
    /// retry contacts it and no second prompt shows.
    @MainActor func closeDuringPromptThenReject() async {
        let center = HostKeyPromptCenter.shared
        let (model, first, prompt) = await connectUntilThePrompt("race", host: "race.example")
        print("race-first-prompt=\(prompt?.host ?? "none")")
        await answerAsTheSocketCloses(model, prompt, trust: false)
        await first.value
        let before = await contacts(model)
        await pause(3_000)  // past the backoff's first retry (2 s, plus up to 20% jitter)
        let second = center.activePrompt == nil ? "none" : "shown"
        let rejections = FakeKnownHosts.shared.rejections["race.example", default: 0]
        print("race-reject-second-prompt=\(second) contacts=\(await contacts(model) - before) held=\(model.sshClient.isHeld(model.hostConfig.id)) rejections=\(rejections)")
        print("race-reject-state=\(state(model))")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }
        model.disconnect()
    }

    /// Runs alone, after closeDuringPromptThenReject: the same race with the key accepted connects at the
    /// backoff's retry without another prompt.
    @MainActor func closeDuringPromptThenAccept() async {
        let center = HostKeyPromptCenter.shared
        let (model, first, prompt) = await connectUntilThePrompt("race-ok", host: "race-ok.example")
        await answerAsTheSocketCloses(model, prompt, trust: true)
        await first.value
        await waitFor(4) { model.connectionState == .connected || center.activePrompt != nil }
        let second = center.activePrompt == nil ? "none" : "shown"
        print("race-accept-state=\(state(model)) prompt=\(second) held=\(model.sshClient.isHeld(model.hostConfig.id))")
        if let prompt = center.activePrompt { center.respondToPrompt(id: prompt.id, trust: false) }
        model.disconnect()
    }

    /// Runs alone, after closeDuringPromptThenAccept: the socket closes before any answer, which withdraws the prompt.
    /// A late tap on it decides nothing, neither at once nor for the prompt that the backoff's retry shows.
    @MainActor func closeDuringPromptWithoutAnAnswer() async {
        let center = HostKeyPromptCenter.shared
        let host = "race-gone.example"
        let (model, first, prompt) = await connectUntilThePrompt("race-gone", host: host)
        func decisions() -> String {
            let rejections = FakeKnownHosts.shared.rejections[host, default: 0]
            let trusted = FakeKnownHosts.shared.fingerprints[host] != nil
            return "held=\(model.sshClient.isHeld(model.hostConfig.id)) rejections=\(rejections) trusted=\(trusted)"
        }
        await model.sshClient.base.releaseCommand()
        await first.value
        await waitFor(1) { center.activePrompt == nil }
        print("withdrawn-prompt=\(center.activePrompt == nil ? "gone" : "shown") \(decisions()) reconnecting=\(model.isReconnecting)")
        if let prompt { center.respondToPrompt(id: prompt.id, trust: false) }
        await pause()
        print("withdrawn-late-answer \(decisions())")
        await waitFor(4) { center.activePrompt != nil }  // the backoff's first retry
        let next = center.activePrompt
        if let prompt { center.respondToPrompt(id: prompt.id, trust: true) }
        await pause()
        let waiting = next != nil && center.activePrompt?.id == next?.id
        print("withdrawn-next-prompt=\(next?.host ?? "none") same-request=\(next?.id == prompt?.id) waiting=\(waiting) \(decisions())")
        if let next { center.respondToPrompt(id: next.id, trust: true) }
        await waitFor(4) { model.connectionState == .connected }
        print("withdrawn-after-answer=\(state(model)) \(decisions())")
        model.disconnect()
    }

    @MainActor func failedConnectKeepsItsCause() async {
        let model = makeModel("cause")
        await model.sshClient.base.script([refused])
        await model.connect()
        await pause()
        print("cause-state=\(state(model)) reconnecting=\(model.isReconnecting)")
        model.disconnect()

        let patient = makeModel("longwait")
        patient.reconnectAttempt = 10  // the quick attempts are used up
        await patient.reconnectWithBackoff(after: "No answer. Tap to reconnect.")
        await pause()
        print("longwait-state=\(state(patient))")
        print("longwait-reconnecting=\(patient.isReconnecting) scheduled=\(patient.reconnectTask != nil) retry-offered=\(patient.offersConnectionRetry)")
        patient.disconnect()
    }

    @MainActor func networkReturnEndsTheWait() async {
        let model = makeModel("netreturn")
        model.networkReturnsAfter = 0.1
        await model.sshClient.base.script([refused])
        await model.connect()
        await waitFor(1.2) { model.connectionState == .connected }  // the first wait alone takes 1.6 s or more
        print("netreturn-state=\(state(model)) attempts=\(await attempts(model))")
        model.disconnect()
    }

    @MainActor func refreshCancelledFromOutside() async {
        let model = makeModel("cancelled")
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        model.monitoringService.holdNextPoll = true
        let first = Task { await model.refreshNow(scope: .overview) }
        await waitFor(2) { model.monitoringService.isHoldingPoll }
        model.disconnect()  // Settings: Disconnect
        model.monitoringService.releasePoll(throwing: refused)  // the teardown breaks the poll's channel
        await first.value
        print("cancelled-by-disconnect=\(state(model))")

        let polls = model.monitoringService.polls
        await model.connect()
        await waitFor(2) { model.monitoringService.polls > polls }
        await pause()
        model.monitoringService.holdNextPoll = true
        let second = Task { await model.refreshNow(scope: .overview) }
        await waitFor(2) { model.monitoringService.isHoldingPoll }
        let before = await attempts(model)
        model.sceneDidEnterBackground()
        model.monitoringService.releasePoll(throwing: CancellationError())
        await second.value
        print("cancelled-by-background=\(state(model))")
        model.sceneDidBecomeActive()
        await pause()
        print("cancelled-after-return=\(state(model)) polling=\(model.pollTask != nil) new-attempts=\(await attempts(model) - before)")
    }

    @MainActor func returnWhileTheHandshakeRuns() async {
        let model = makeModel("return")
        await model.connect()
        await waitFor(2) { model.hasConnectedOnce }
        await pause()
        model.sceneDidEnterBackground()
        model.disconnect(markManual: false, preservePrefetch: true)  // the background grace ends
        await pause()
        let before = await attempts(model)
        await model.sshClient.base.holdNext("echo ok", beforeContact: true)
        model.sceneDidBecomeActive()
        await waitFor(2) { await model.sshClient.base.isHoldingCommand }
        print("return-state=\(state(model))")
        model.sceneDidEnterBackground()  // to approve the sign-in in another app
        print("return-left-again grace=\(model.backgroundDisconnectTask != nil) attempt=\(state(model))")
        model.sceneDidBecomeActive()
        print("return-back grace=\(model.backgroundDisconnectTask != nil)")
        model.sceneDidBecomeInactive()  // Control Center
        model.sceneDidBecomeActive()
        await pause()
        await model.sshClient.base.releaseCommand()
        await waitFor(2) { model.connectionState == .connected }
        await pause()
        print("return-after-second-activation=\(state(model)) attempts=\(await attempts(model) - before)")
    }

    @MainActor func servicesReadAfterAnOutage() async {
        let model = makeModel("recovered")
        await model.sshClient.base.script([refused])
        await model.connect()  // fails: no poll loop runs, a retry waits
        await pause()
        _ = await model.refreshServices()  // the mounted Services poll reaches the server first
        print("recovered-state=\(state(model)) polling=\(model.pollTask != nil) reconnect=\(model.reconnectTask == nil ? "none" : "scheduled")")
    }

    @MainActor func initialSyncRetryWhileConnected() async {
        let model = makeModel("syncretry")
        await model.connect()
        await waitFor(2) { model.monitoringService.polls >= 1 }
        await pause()
        let before = await attempts(model)
        let polls = model.monitoringService.polls
        await model.retryInitialSync(serverID: model.hostConfig.id)
        print("syncretry-new-attempts=\(await attempts(model) - before) polled=\(model.monitoringService.polls > polls) state=\(state(model))")
    }

    @MainActor func makeDemoModel(_ tag: String) -> (AppViewModel, HostConfig) {
        let model = makeModel(tag)
        let other = model.hostConfig
        let demo = AppViewModel.demoServerConfig
        model.serverStore.servers.append(demo)
        model.servers = model.serverStore.servers
        model.selectedServerID = demo.id
        model.isDemoMode = true
        return (model, other)
    }

    @MainActor func demoReturns() async {
        let (model, _) = makeDemoModel("demo-return")
        await model.connect()
        model.sceneDidEnterBackground()
        model.disconnect(markManual: false, preservePrefetch: true)  // the background grace ends
        await pause()
        model.sceneDidBecomeActive()
        await pause()
        print("demo-after-return=\(state(model)) polling=\(model.pollTask != nil)")
        model.disconnect()
    }

    @MainActor func routeToUnavailableServer() async {
        let model = makeModel("route")
        await model.performIntentRoute(serverID: UUID(), shouldConnect: true, shouldRefresh: true, scope: .overview)
        print("route-missing=\(state(model)) attempts=\(await attempts(model))")
        let (demo, other) = makeDemoModel("route-demo")
        await demo.performIntentRoute(serverID: other.id, shouldConnect: true, shouldRefresh: true, scope: .overview)
        print("route-demo=\(state(demo)) selected=\(demo.hostConfig.hostname)")
    }

    @MainActor func saveWithoutCredentialChanges(_ model: AppViewModel, _ edited: HostConfig) {
        model.commitServerCredentials(edited) { (secretChanged: false, sudoChanged: false, signInIncomplete: false) }
    }

    @MainActor func editClosesTheOldConnection() async {
        let model = makeModel("edit")
        await model.connect()
        await pause()
        let before = await model.sshClient.base.closed.count
        var edited = model.hostConfig
        edited.hostname = "b.example"
        _ = model.runningActions.begin(
            RunningAction(serverID: edited.id, action: "stop", target: "web", title: "Stop web"))
        saveWithoutCredentialChanges(model, edited)
        let noted = model.runningActions.action(on: edited.id) != nil
        await waitFor(2) { model.connectionState == .connected }
        let closed = await model.sshClient.base.closed.dropFirst(before)
        print("edit-closed=\(closed.first ?? "none") then=\(closed.dropFirst().first ?? "none")")
        await pause()
        let cleared = await model.sshClient.base.clearedSudoHosts.joined(separator: ",")
        print("edit-sudo-cleared=\(cleared) action-noted=\(noted)")
    }

    @MainActor func incompleteSaveDoesNotConnect() async {
        let model = makeModel("incomplete")
        await model.connect()
        await pause()
        let before = await model.sshClient.base.closed.count
        var edited = model.hostConfig
        edited.hostname = "b.example"
        var finishedAfterRow = false
        _ = model.commitServerCredentials(edited) {
            finishedAfterRow = model.serverStore.servers.first { $0.id == edited.id }?.hostname == edited.hostname
            // The new passphrase was staged successfully, but the Keychain refused its final write.
            return (secretChanged: false, sudoChanged: false, signInIncomplete: true)
        }
        await pause(500)
        func newContacts() async -> Int {
            await model.sshClient.base.contacts.filter { $0.hasPrefix("b.example") }.count
        }
        let closed = await model.sshClient.base.closed.dropFirst(before).joined(separator: ",")
        print("incomplete-state=\(state(model)) closed=\(closed) new-contacts=\(await newContacts()) finished-after-row=\(finishedAfterRow)")
        model.sceneDidEnterBackground()
        model.sceneDidBecomeActive()
        await pause(500)
        print("incomplete-after-return=\(state(model)) new-contacts=\(await newContacts())")
        edited.authMethod = .password(keychainID: "auth-incomplete-2")
        AppCredentialStore.live.insert("auth-incomplete-2")
        _ = model.commitServerCredentials(edited) { (secretChanged: true, sudoChanged: false, signInIncomplete: false) }
        await waitFor(2) { model.connectionState == .connected }
        print("incomplete-completed=\(state(model))")
        model.disconnect()
    }

    DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
        print("harness-timeout")
        exit(3)
    }
    Task { @MainActor in
        await credentialsFromManyTasks()
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await onboardingFirstPoll() }
            group.addTask { await servicesPollMeetsChangedKey() }
            group.addTask { await failedConnectThenSlotMove() }
            group.addTask { await rejectedKeyThenReturn() }
            group.addTask { await changedKeyDuringReconnect() }
            group.addTask { await featurePollsResume() }
            group.addTask { await overlappingScreens() }
            group.addTask { await hostnameChange() }
            group.addTask { await unchangedDistro() }
            group.addTask { await capabilityCheckIsShared() }
            group.addTask { await refreshFeedbackFollowsItsRead() }
            group.addTask { await rejectedKeyThenServices() }
            group.addTask { await refreshOfEverythingMeetsChangedKey() }
            group.addTask { await lateChangedKeyAfterSwitch() }
            group.addTask { await switchDuringRetryTeardown() }
            group.addTask { await inactiveSkipsFeatureFetches() }
            group.addTask { await withdrawnDockerStart() }
            group.addTask { await shortcutRefreshAfterRejection() }
            group.addTask { await shortcutRefreshUnreachable() }
            group.addTask { await shortcutOvertakenByAutoConnect() }
            group.addTask { await hostKeyFailureAfterAutoConnectQueued() }
            group.addTask { await servicesAdmittedBeforeHold() }
            group.addTask { await servicesAnswerAfterHold() }
            group.addTask { await refusalDuringRetry() }
            group.addTask {
                await heldServerRaisesNoSecondAlert()
                await heldServerRaisesNoSecondPrompt()
                await deletedServerTakesItsHolds()
                await onboardingTestOfHeldHost()
                await closeDuringPromptThenReject()
                await closeDuringPromptThenAccept()
                await closeDuringPromptWithoutAnAnswer()
            }
            group.addTask { await refusedDeleteKeepsTheServer() }
            group.addTask { await refusedDeleteKeepsTheConnection() }
            group.addTask { await importBesideAConnectedServer() }
            group.addTask { await importWithRefusedSaves() }
            group.addTask { await retryOfferedAfterSwitchToHeldServer() }
            group.addTask { await servicesResultAfterHold() }
            group.addTask { await connectTappedForAnotherServer() }
            group.addTask { await reconnectStopsOnRejectedCredential() }
            group.addTask { await failedTrustStoreStopsReconnect() }
            group.addTask { await credentialHoldStopsAutomaticCallers() }
            group.addTask { await newSecretReconnects() }
            group.addTask { await failedConnectKeepsItsCause() }
            group.addTask { await networkReturnEndsTheWait() }
            group.addTask { await refreshCancelledFromOutside() }
            group.addTask { await returnWhileTheHandshakeRuns() }
            group.addTask { await servicesReadAfterAnOutage() }
            group.addTask { await initialSyncRetryWhileConnected() }
            group.addTask { await demoReturns() }
            group.addTask { await routeToUnavailableServer() }
            group.addTask { await obsoleteRefreshes() }
            group.addTask { await routesWhileTheirServerConnects() }
            group.addTask { await editClosesTheOldConnection() }
            group.addTask { await incompleteSaveDoesNotConnect() }
        }
        exit(0)
    }
    dispatchMain()
    """#
}
