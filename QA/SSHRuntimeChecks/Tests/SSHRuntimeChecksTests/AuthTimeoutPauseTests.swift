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
    func stalledServerAfterThePromptTimesOut() async {
        let pause = SSHTimeoutPause()
        let never = Self.group.next().makePromise(of: Void.self)
        let check = pause.begin()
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
}
