import Crypto
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import Testing
@testable import SSHRuntimeChecks

/// Issue #26 item 3 (D74): performConnect's auth timeout must not count the time the user spends on the
/// host-key trust prompt. HostKeyVerifier stops withSSHTimeout's clock (SSHTimeoutPause) while it checks the
/// key and the wait gets a fresh window once the check ends; a stalled server with no prompt still times out,
/// and the end of the connect cancels a check still waiting on the user. The window is scaled down to 0.3 s.
@Suite(.serialized)
struct AuthTimeoutPauseTests {
    static let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    static let window = 0.3

    enum Outcome: Equatable { case succeeded, timedOut, other }

    static func wait(_ future: EventLoopFuture<Void>, pause: SSHTimeoutPause?) async -> Outcome {
        do {
            try await withSSHTimeout(seconds: window, future: future, pause: pause, onCancel: {})
            return .succeeded
        } catch SSHError.timeout {
            return .timedOut
        } catch {
            return .other
        }
    }

    /// The trust prompt, as the app's trust adapter waits on it: answers after `answerAfter`, or sees the
    /// connect withdraw it.
    final class PromptingTrust: HostKeyTrusting {
        let answerAfter: Duration
        let withdrawn = NIOLockedValueBox(false)
        init(answerAfter: Duration) { self.answerAfter = answerAfter }

        @MainActor
        func validate(host: String, port: Int, username: String, info: HostKeyInfo) async throws {
            do {
                try await Task.sleep(for: answerAfter)
            } catch {
                withdrawn.withLockedValue { $0 = true }
                throw error
            }
        }
    }

    /// One handshake as performConnect runs it: the verifier checks the key on the channel's event loop, and
    /// the auth promise succeeds once the check has passed (the rest of authentication is immediate here).
    static func handshake(trust: PromptingTrust, pause: SSHTimeoutPause) -> EventLoopFuture<Void> {
        let loop = group.next()
        let verifier = HostKeyVerifier(server: HostConfig(authMethod: .none), trust: trust, pause: pause)
        let hostKey = NIOSSHPrivateKey(ed25519Key: Curve25519.Signing.PrivateKey()).publicKey
        let validated = loop.makePromise(of: Void.self)
        let auth = loop.makePromise(of: Void.self)
        validated.futureResult.cascade(to: auth)
        loop.execute { verifier.validateHostKey(hostKey: hostKey, validationCompletePromise: validated) }
        return auth.futureResult
    }

    @Test
    func userTakingLongerThanTheWindowOnThePromptConnects() async {
        let pause = SSHTimeoutPause()
        let auth = Self.handshake(trust: PromptingTrust(answerAfter: .milliseconds(800)), pause: pause)
        #expect(await Self.wait(auth, pause: pause) == .succeeded)
        pause.finish()
    }

    @Test
    func stalledServerWithoutPromptStillTimesOut() async {
        let pause = SSHTimeoutPause()
        let started = ContinuousClock.now
        let never = Self.group.next().makePromise(of: Void.self)
        #expect(await Self.wait(never.futureResult, pause: pause) == .timedOut)
        #expect(ContinuousClock.now - started < .seconds(1))
        pause.finish()
        never.succeed(())
    }

    /// After the user's answer the server gets a fresh window, not an unbounded one.
    @Test
    func stalledServerAfterThePromptTimesOut() async throws {
        let pause = SSHTimeoutPause()
        let never = Self.group.next().makePromise(of: Void.self)
        let check = try #require(pause.begin())
        async let outcome = Self.wait(never.futureResult, pause: pause)
        try? await Task.sleep(for: .milliseconds(600))
        pause.end(check)
        #expect(await outcome == .timedOut)
        pause.finish()
        never.succeed(())
    }

    /// The connect ends (timed out, cancelled or closed) while the prompt waits: the check is withdrawn.
    @Test
    func endOfTheConnectWithdrawsAPendingPrompt() async throws {
        let pause = SSHTimeoutPause()
        let trust = PromptingTrust(answerAfter: .seconds(30))
        let auth = Self.handshake(trust: trust, pause: pause)
        try await Task.sleep(for: .milliseconds(200))
        pause.finish()
        await #expect(throws: (any Error).self) { try await auth.get() }
        #expect(trust.withdrawn.withLockedValue { $0 })
    }

    /// D75: the prompt wait is bounded (120 s in the app, scaled down here). Past the ceiling the attempt times
    /// out, and the end of the connect (performConnect's finish()) withdraws the prompt.
    @Test
    func promptOutlastingTheCeilingTimesOut() async throws {
        let pause = SSHTimeoutPause(ceiling: 0.5)
        let trust = PromptingTrust(answerAfter: .seconds(10))
        let auth = Self.handshake(trust: trust, pause: pause)
        let started = ContinuousClock.now
        #expect(await Self.wait(auth, pause: pause) == .timedOut)
        #expect(ContinuousClock.now - started < .seconds(3))
        pause.finish()
        try await Task.sleep(for: .milliseconds(200))
        #expect(trust.withdrawn.withLockedValue { $0 })
    }

    /// D75: a window timer that is already due when a host-key check starts. The loop is busy until both the
    /// pause update and the due timer are dequeued in one batch, where cancelling the timer no longer stops it;
    /// the stale callback must not end the wait. The loop is this test's own: other suites use `group`, which
    /// answers while this one is held.
    @Test
    func dueTimerDequeuedWithThePauseDoesNotTimeOut() async throws {
        let ownGroup = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        defer { ownGroup.shutdownGracefully { _ in } }
        let pause = SSHTimeoutPause()
        let promise = ownGroup.next().makePromise(of: Void.self)
        async let outcome = Self.wait(promise.futureResult, pause: pause)
        try await Task.sleep(for: .milliseconds(50))  // the window timer is armed
        let release = DispatchSemaphore(value: 0)
        let held = promise.futureResult.eventLoop.submit { release.wait(timeout: .now() + 10) }
        try await Task.sleep(for: .milliseconds(100))
        let check = try #require(pause.begin())  // queued behind the busy loop; the timer falls due meanwhile
        try await Self.group.next().submit {}.get()
        try await Task.sleep(for: .milliseconds(400))
        release.signal()
        // Released, not run into its limit: the shared loop answered while this one was held.
        #expect(try await held.get() == .success)
        try await Task.sleep(for: .milliseconds(300))
        promise.succeed(())
        #expect(await outcome == .succeeded)
        pause.end(check)
        pause.finish()
    }

    /// D75: after the connect, a host-key check (a rekey) is neither cancelled nor paused: it runs as before D74.
    @Test
    func checkAfterTheConnectRunsAsBefore() async throws {
        let pause = SSHTimeoutPause()
        pause.finish()
        let trust = PromptingTrust(answerAfter: .milliseconds(200))
        try await Self.handshake(trust: trust, pause: pause).get()
        #expect(!trust.withdrawn.withLockedValue { $0 })
        #expect(!pause.isPaused)
    }

    /// D75: onboarding's Cancel & Show Log cancels its waiter; the connect it waits on is cancelled once every
    /// waiter is (so its trust prompt is withdrawn), and not while another caller still waits.
    @Test
    func connectIsCancelledOnceEveryWaiterIs() async throws {
        let waiters = SSHConnectWaiters()
        let connect = Task<Int, Error> {
            try await Task.sleep(for: .seconds(10))
            return 1
        }
        #expect(waiters.join())
        #expect(waiters.join())
        let first = Task { try await waiters.value(of: connect) }
        let second = Task { try await waiters.value(of: connect) }
        try await Task.sleep(for: .milliseconds(100))
        first.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!connect.isCancelled)
        second.cancel()
        await #expect(throws: CancellationError.self) { try await second.value }
        #expect(connect.isCancelled)

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let raw = try String(
            contentsOf: root.appendingPathComponent("Nodex/Services/SSH/Client/RealSSHExecutor.swift"), encoding: .utf8)
        let source = raw.split(separator: "\n").map { line -> Substring in
            line.range(of: "//").map { line[..<$0.lowerBound] } ?? line
        }.joined(separator: "\n")
        // The private onboarding connection (before resolveConnection) awaits its own task directly; the pooled
        // path from resolveConnection on never does.
        let resolve = try #require(source.range(of: "func resolveConnection(for server: HostConfig)"))
        let body = String(source[resolve.lowerBound...])
        #expect(body.contains("let completed = try await waiters.value(of: task)"))
        #expect(!body.contains("try await task.value"))
        // D90: resolveConnection joins the registry the moment it finds the attempt, and a refused join drops the
        // attempt (only while it is still the one found) and falls through to starting a new one.
        let joinAt = try #require(body.range(of: "if waiters.join() {"))
        let dropAt = try #require(body.range(
            of: "if connection.connectionAttemptID == attemptID {\n                connection.connectionTask = nil"))
        let startAt = try #require(body.range(of: "let task = Task<Channel, Error> {"))
        #expect(joinAt.lowerBound < dropAt.lowerBound && dropAt.lowerBound < startAt.lowerBound)
    }

    /// D90: once the last waiter has cancelled an attempt, nobody can join it: a caller in that gap gets a refusal
    /// (and starts a fresh attempt) rather than the cancelled attempt's failure. A live waiter keeps it joinable.
    @Test
    func cancelledAttemptRefusesLaterJoins() async throws {
        let waiters = SSHConnectWaiters()
        let connect = Task<Int, Error> {
            try await Task.sleep(for: .seconds(10))
            return 1
        }
        #expect(waiters.join())
        let only = Task { try await waiters.value(of: connect) }
        try await Task.sleep(for: .milliseconds(100))
        only.cancel()
        await #expect(throws: CancellationError.self) { try await only.value }
        #expect(connect.isCancelled)
        #expect(!waiters.join())

        // One of two waiters cancelling leaves the attempt open to joins.
        let shared = SSHConnectWaiters()
        let other = Task<Int, Error> {
            try await Task.sleep(for: .seconds(10))
            return 1
        }
        #expect(shared.join())
        #expect(shared.join())
        let leaving = Task { try await shared.value(of: other) }
        let staying = Task { try await shared.value(of: other) }
        try await Task.sleep(for: .milliseconds(100))
        leaving.cancel()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!other.isCancelled)
        #expect(shared.join())
        staying.cancel()
        other.cancel()
    }

    /// A connected loopback channel standing in for the channel a completed attempt returns.
    static func openChannel() async throws -> (client: Channel, server: Channel) {
        let accepted = NIOLockedValueBox<Channel?>(nil)
        let server = try await ServerBootstrap(group: group)
            .childChannelInitializer { channel in
                accepted.withLockedValue { $0 = channel }
                return channel.eventLoop.makeSucceededVoidFuture()
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let client = try await ClientBootstrap(group: group)
            .connect(to: try #require(server.localAddress)).get()
        return (client, server)
    }

    /// D93: an attempt that completes after it was superseded, or after every waiter cancelled it, closes its
    /// channel and refuses; only the current attempt with a live waiter publishes it. Runs the real helper
    /// finishConnectionAttempt calls (SSHClient itself is not compiled into this harness).
    @Test
    func lateCompletionClosesItsChannelAndIsNotPublished() async throws {
        // Superseded: another attempt is current, so this one's channel must not leak or be reused.
        let superseded = try await Self.openChannel()
        defer { _ = superseded.server.close() }
        let live = SSHConnectWaiters()
        #expect(live.join())
        await #expect(throws: CancellationError.self) {
            _ = try await live.channelToPublish(superseded.client, isCurrent: false)
        }
        #expect(!superseded.client.isActive)

        // Every waiter cancelled it before the channel arrived.
        let cancelled = try await Self.openChannel()
        defer { _ = cancelled.server.close() }
        let gone = SSHConnectWaiters()
        let connect = Task<Int, Error> { try await Task.sleep(for: .seconds(10)); return 1 }
        #expect(gone.join())
        let only = Task { try await gone.value(of: connect) }
        try await Task.sleep(for: .milliseconds(100))
        only.cancel()
        _ = await only.result
        await #expect(throws: CancellationError.self) {
            _ = try await gone.channelToPublish(cancelled.client, isCurrent: true)
        }
        #expect(!cancelled.client.isActive)

        // The current attempt with a live waiter keeps its channel.
        let current = try await Self.openChannel()
        defer { _ = current.server.close(); _ = current.client.close() }
        let published = try await live.channelToPublish(current.client, isCurrent: true)
        #expect(published.isActive)
    }

    /// D94: two live waiters join one attempt that succeeds. The first publishes it and clears the attempt, so the
    /// second sees a finished attempt (isCurrent false) but the channel is the published one: it must get the
    /// connection back with the channel still open, not close the channel the first caller holds. Runs the real
    /// helper finishConnectionAttempt calls (SSHClient is not compiled into this harness).
    @Test
    func secondLiveWaiterOfASuccessfulAttemptKeepsTheSharedChannel() async throws {
        let shared = try await Self.openChannel()
        defer { _ = shared.server.close(); _ = shared.client.close() }
        let waiters = SSHConnectWaiters()
        #expect(waiters.join())
        #expect(waiters.join())
        let first = try await waiters.channelToPublish(shared.client, isCurrent: true)
        // The first waiter published: connection.channel is now `first` and the attempt id is cleared.
        let second = try await waiters.channelToPublish(shared.client, isCurrent: false, published: first)
        #expect(first === second)
        #expect(shared.client.isActive)

        // A superseded attempt's channel is not the published one: still closed and refused.
        let other = try await Self.openChannel()
        defer { _ = other.server.close() }
        await #expect(throws: CancellationError.self) {
            _ = try await waiters.channelToPublish(other.client, isCurrent: false, published: first)
        }
        #expect(!other.client.isActive)

        // Caller wiring (comment-stripped source): a waiter whose channel is already published returns the
        // connection before it publishes or clears the attempt again.
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let raw = try String(
            contentsOf: root.appendingPathComponent("Nodex/Services/SSH/Client/RealSSHExecutor.swift"), encoding: .utf8)
        let source = raw.split(separator: "\n").map { line -> Substring in
            line.range(of: "//").map { line[..<$0.lowerBound] } ?? line
        }.joined(separator: "\n")
        let finish = try #require(source.range(of: "func finishConnectionAttempt("))
        let body = String(source[finish.lowerBound...])
        let ask = try #require(body.range(of: "published: published)"))
        let early = try #require(body.range(of: "if published === channel { return connection }"))
        let publish = try #require(body.range(of: "connection.channel = channel"))
        #expect(ask.lowerBound < early.lowerBound && early.lowerBound < publish.lowerBound)
        #expect(body.contains("connections[serverID] === connection && connection.connectionAttemptID == nil ? connection.channel : nil"))
    }

    /// D93: a replacement attempt gets its own authentication state, so a credential rejection recorded by the
    /// cancelled attempt cannot be reported for it. The mapping is the real one; resolveConnection lives in
    /// SSHClient, which this harness does not compile, so the wiring is a comment-stripped source check.
    @Test
    func replacementAttemptDoesNotInheritACancelledAttemptsRejection() throws {
        let host = HostConfig(hostname: "example.invalid", authMethod: .password(keychainID: "s"))
        let cancelledAttempt = try #require(SSHAuthenticationCoordinator.makeTracker(for: host))
        cancelledAttempt.markFailure(.badCredentials)
        let transport = SSHError.connectionFailed("connection refused")
        let stale = SSHConnectionErrorMapper.map(transport, server: host, authTracker: cancelledAttempt)
        guard case .authenticationFailed = stale else {
            Issue.record("a recorded rejection should map to authenticationFailed, got \(stale)")
            return
        }
        let replacement = try #require(SSHAuthenticationCoordinator.makeTracker(for: host))
        #expect(replacement !== cancelledAttempt)
        let fresh = SSHConnectionErrorMapper.map(transport, server: host, authTracker: replacement)
        if case .authenticationFailed = fresh { Issue.record("replacement inherited a rejection: \(fresh)") }

        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let raw = try String(
            contentsOf: root.appendingPathComponent("Nodex/Services/SSH/Client/RealSSHExecutor.swift"), encoding: .utf8)
        let source = raw.split(separator: "\n").map { line -> Substring in
            line.range(of: "//").map { line[..<$0.lowerBound] } ?? line
        }.joined(separator: "\n")
        let resolve = try #require(source.range(of: "func resolveConnection(for server: HostConfig)"))
        let body = String(source[resolve.lowerBound...])
        let dropAt = try #require(body.range(of: "connection.connectionAttemptID = nil"))
        let freshAt = try #require(body.range(of: "let fresh = SSHAuthenticationCoordinator.makeTracker(for: server)"))
        let publishAt = try #require(body.range(of: "connection.authTracker = fresh"))
        let capture = try #require(body.range(of: "let attemptTracker = connection.authTracker"))
        let startAt = try #require(body.range(of: "let task = Task<Channel, Error> {"))
        #expect(dropAt.lowerBound < freshAt.lowerBound && freshAt.lowerBound < publishAt.lowerBound)
        #expect(publishAt.lowerBound < capture.lowerBound && capture.lowerBound < startAt.lowerBound)
        #expect(body.contains("authTrackers[id] = fresh"))
        #expect(body.contains("authTracker: attemptTracker"))
        #expect(!body.contains("authTracker: connection.authTracker"))
    }
}
