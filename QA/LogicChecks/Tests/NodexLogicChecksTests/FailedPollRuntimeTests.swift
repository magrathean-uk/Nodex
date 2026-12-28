import Foundation
import Testing

/// A failed poll that does not end the session: what the background does with the polling that goes on, and how often
/// the failure counts. Runs the app's own lifecycle code in the harness of ConnectionLifecycleRuntimeTests, with short
/// intervals.
struct FailedPollRuntimeTests {
    private static func run(_ scenarios: String) throws -> [String] {
        typealias Harness = ConnectionLifecycleRuntimeTests
        func cut(_ list: [(String, String)]) throws -> String {
            try list.map { try Harness.declaration($0.1, in: $0.0) }.joined(separator: "\n\n")
        }
        var prelude = Harness.prelude
        for (long, short) in [
            ("backgroundGraceSeconds: TimeInterval = 45", "backgroundGraceSeconds: TimeInterval = 0.8"),
            ("configuredPollInterval: TimeInterval { 2 }", "configuredPollInterval: TimeInterval { 0.3 }"),
        ] {
            #expect(prelude.contains(long))
            prelude = prelude.replacingOccurrences(of: long, with: short)
        }
        let trust = try HostKeyPromptQueueTests.trustSupport + "\n" + HostKeyPromptQueueTests.trustTypes()
        let output = try SourceHarness.run(
            sourceFiles: [
                "Nodex/App/AppViewModel+Connection.swift", "Nodex/App/ServerMonitorSession.swift",
                "Nodex/App/FeaturePollScheduler.swift", "Nodex/Services/SSH/Client/HostKeyTrusting.swift",
            ],
            program: prelude + "\n" + trust + "\n" + cut(Harness.types) + "\n\nextension AppViewModel {\n"
                + cut(Harness.members) + "\n}\n" + SourceHarness.waitUntil + #"""

                let refused = SSHError.connectionFailed("refused")
                @MainActor func pause(_ milliseconds: UInt64) async { try? await Task.sleep(nanoseconds: milliseconds * 1_000_000) }
                /// A connected server whose first reading arrived.
                @MainActor func connected(_ tag: String) async -> AppViewModel {
                    let model = AppViewModel()
                    let server = HostConfig(authMethod: .password(keychainID: "auth-\(tag)"))
                    AppCredentialStore.live.ids.insert("auth-\(tag)")
                    model.serverStore.servers = [server]
                    model.servers = [server]
                    model.selectedServerID = server.id
                    await model.connect()
                    await waitUntil("the first reading") { model.hasConnectedOnce }
                    return model
                }
                @MainActor func isError(_ model: AppViewModel) -> Bool {
                    if case .error = model.connectionState { return true }
                    return false
                }
                @MainActor func attempts(_ model: AppViewModel) async -> Int { await model.sshClient.base.directTargets.count }

                """# + "\nTask { @MainActor in\n" + scenarios + "\nexit(0)\n}\ndispatchMain()\n",
            linkNodexCore: true)
        return output.split(whereSeparator: \.isNewline).map(String.init)
    }

    /// One poll fails, and the user leaves before the next one.
    @Test(.timeLimit(.minutes(5)))
    func pollingAfterAFailureEndsInTheBackgroundAndResumesOnce() throws {
        let lines = try Self.run(#"""
            for autoConnect in [true, false] {
                let model = await connected("grace-\(autoConnect)")
                model.autoConnect = autoConnect
                model.monitoringService.pollOutcomes = [refused]
                await waitUntil("a poll fails") { isError(model) }
                print("failed polling=\(model.pollTask != nil) work=\(model.hasSessionWork)")

                // Back within the grace time.
                model.sceneDidEnterBackground()
                let polls = model.monitoringService.polls, before = await attempts(model)
                await pause(500)
                print("away polls=\(model.monitoringService.polls - polls) grace=\(model.backgroundDisconnectTask != nil)")
                model.sceneDidBecomeActive()
                let resumed = model.pollTaskToken
                await waitUntil("polling works again") { model.connectionState == .connected }
                let once = model.pollTaskToken == resumed && model.pollTask != nil
                print("back once=\(once) new-attempts=\(await attempts(model) - before)")

                // Away for longer than that.
                model.monitoringService.pollOutcomes = [refused]
                await waitUntil("another poll fails") { isError(model) }
                model.sceneDidEnterBackground()
                let later = model.monitoringService.polls
                await pause(1_300)
                print("ended polls=\(model.monitoringService.polls - later) state=\(model.connectionState)")
                model.sceneDidBecomeActive()
                if autoConnect { await waitUntil("it connects again") { model.connectionState == .connected } }
                await pause(100)
                print("return auto=\(autoConnect) polling=\(model.pollTask != nil) new-attempts=\(await attempts(model) - before)")
                model.disconnect()
            }
            """#)
        #expect(lines == ["true", "false"].flatMap { auto in
            [
                "failed polling=true work=true", "away polls=0 grace=true", "back once=true new-attempts=0",
                "ended polls=0 state=disconnected",
                "return auto=\(auto) polling=\(auto) new-attempts=\(auto == "true" ? 1 : 0)",
            ]
        })
    }

    /// Two windows report the same return, and the first resumed poll has not answered yet.
    @Test(.timeLimit(.minutes(5)))
    func aSecondWindowKeepsTheResumedPolling() throws {
        let lines = try Self.run(#"""
            let model = await connected("windows")
            model.autoConnect = true
            model.monitoringService.pollOutcomes = [refused]
            await waitUntil("a poll fails") { isError(model) }
            let before = await attempts(model)
            model.sceneDidEnterBackground()
            model.monitoringService.holdNextPoll = true
            model.sceneDidBecomeActive()
            let resumed = model.pollTaskToken
            await waitUntil("the resumed poll is held") { model.monitoringService.isHoldingPoll }
            print("error=\(isError(model))")
            model.sceneDidBecomeActive()
            await pause(200)
            print("same loop=\(model.pollTaskToken == resumed && model.pollTask != nil) new-attempts=\(await attempts(model) - before)")
            model.monitoringService.releasePoll(throwing: refused)
            await waitUntil("polling works again") { model.connectionState == .connected }

            // Any later return with an error connects again, as before.
            model.monitoringService.pollOutcomes = [refused]
            await waitUntil("another poll fails") { isError(model) }
            model.sceneDidBecomeInactive()
            model.sceneDidBecomeActive()
            await waitUntil("it connects again") { model.connectionState == .connected }
            print("later new-attempts=\(await attempts(model) - before)")
            """#)
        #expect(lines == ["error=true", "same loop=true new-attempts=0", "later new-attempts=1"])
    }

    /// The user comes back within the grace time, does not unlock the app and leaves again.
    @Test(.timeLimit(.minutes(5)))
    func aReturnUnderAppLockStillEndsTheSession() throws {
        let lines = try Self.run(#"""
            let model = await connected("lock")
            model.autoConnect = false
            model.monitoringService.pollOutcomes = [refused]
            await waitUntil("a poll fails") { isError(model) }
            model.sceneDidEnterBackground()
            model.cancelBackgroundDisconnect()  // what App Lock's cover does in place of sceneDidBecomeActive()
            await pause(1_000)
            print("covered error=\(isError(model)) polling=\(model.pollTask != nil)")
            model.sceneDidEnterBackground()
            let away = model.backgroundDisconnectTask != nil
            model.sceneDidBecomeActive()
            await waitUntil("polling works again") { model.connectionState == .connected }
            print("grace=\(away) unlocked polling=\(model.pollTask != nil)")

            model.monitoringService.pollOutcomes = [refused]
            await waitUntil("another poll fails") { isError(model) }
            model.sceneDidEnterBackground()
            model.cancelBackgroundDisconnect()
            model.sceneDidEnterBackground()
            await pause(1_300)
            print("left state=\(model.connectionState)")
            model.cancelBackgroundDisconnect()
            model.sceneDidEnterBackground()
            print("ended grace=\(model.backgroundDisconnectTask != nil)")
            """#)
        #expect(lines == [
            "covered error=true polling=false", "grace=true unlocked polling=true", "left state=disconnected",
            "ended grace=false",
        ])
    }

    /// The poll loop and three refreshes wait for the same poll.
    @Test(.timeLimit(.minutes(5)))
    func aSharedFailureCountsOnce() throws {
        let lines = try Self.run(#"""
            do {
                let model = await connected("shared")
                model.monitoringService.holdNextPoll = true
                await waitUntil("a poll of the loop is held") { model.monitoringService.isHoldingPoll }
                let refreshes = (0..<3).map { _ in Task { await model.refreshMetricsNow() } }
                await pause(50)
                model.monitoringService.releasePoll(throwing: refused)
                var feedback: [RefreshFeedback] = []
                for refresh in refreshes { feedback.append(await refresh.value) }
                print("joined=\(model.consecutiveFailures) feedback=\(feedback.map { "\($0)" }) error=\(isError(model))")
                await waitUntil("the next poll works") { model.connectionState == .connected }
                print("cleared=\(model.consecutiveFailures)")
            }
            // Started by a refresh, and the loop joins.
            do {
                let model = await connected("refresh")
                let polls = model.monitoringService.polls
                model.monitoringService.holdNextPoll = true
                let refresh = Task { await model.refreshMetricsNow() }
                await waitUntil("the poll is held") { model.monitoringService.isHoldingPoll }
                await pause(500)  // the loop's own turn comes meanwhile
                model.monitoringService.releasePoll(throwing: refused)
                print("feedback=\(await refresh.value) counted=\(model.consecutiveFailures) polls=\(model.monitoringService.polls - polls)")
            }
            // Five polls fail one after the other.
            do {
                let model = await connected("five")
                let polls = model.monitoringService.polls
                model.monitoringService.pollOutcomes = Array(repeating: refused, count: 5)
                var counts: [Int] = []
                await waitUntil("a reconnect starts") {
                    if counts.last != model.consecutiveFailures { counts.append(model.consecutiveFailures) }
                    return model.reconnectTask != nil
                }
                print("five counts=\(counts.filter { $0 > 0 }) polls=\(model.monitoringService.polls - polls)")
            }
            """#)
        #expect(lines == [
            "joined=1 feedback=[\"failed\", \"failed\", \"failed\"] error=true", "cleared=0",
            "feedback=failed counted=1 polls=1", "five counts=[1, 2, 3, 4, 5] polls=5",
        ])
    }
}
