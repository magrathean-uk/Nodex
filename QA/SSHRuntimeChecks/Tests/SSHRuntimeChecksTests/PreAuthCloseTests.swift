import NIOConcurrencyHelpers
import NIOCore
import NIOEmbedded
import Testing
@testable import SSHRuntimeChecks

/// #18: a clean close before any authentication result is a connection failure (reconnect
/// continues); a rejection the auth tracker recorded stays authenticationFailed (reconnect stops).
/// Drives the app's real SSHAuthCompletionHandler and SSHConnectionErrorMapper.
struct PreAuthCloseTests {
    enum Kind: Equatable { case connectionFailed, authenticationFailed, other }

    static func kind(_ error: SSHError) -> Kind {
        switch error {
        case .connectionFailed: return .connectionFailed
        case .authenticationFailed: return .authenticationFailed
        default: return .other
        }
    }

    /// Closes the channel before any auth result and returns (handler error, mapped error).
    static func closeBeforeAuth(tracker: AuthAttemptTracker?) throws -> (handler: Kind, mapped: Kind) {
        let channel = EmbeddedChannel()
        let promise = channel.eventLoop.makePromise(of: Void.self)
        try channel.pipeline.syncOperations.addHandler(
            SSHAuthCompletionHandler(promise: promise, tracker: tracker)
        )
        let failure = NIOLockedValueBox<SSHError?>(nil)
        promise.futureResult.whenFailure { error in failure.withLockedValue { $0 = error as? SSHError } }
        channel.pipeline.fireChannelInactive()
        let error = try #require(failure.withLockedValue { $0 }, "auth promise did not fail with an SSHError")
        let mapped = SSHConnectionErrorMapper.map(
            error,
            server: HostConfig(authMethod: .keyData(keychainID: "k")),
            authTracker: tracker
        )
        return (kind(error), kind(mapped))
    }

    @Test
    func closeBeforeAnyAuthResultIsARetryableConnectionFailure() throws {
        let noTracker = try Self.closeBeforeAuth(tracker: nil)
        #expect(noTracker.handler == .connectionFailed)
        #expect(noTracker.mapped == .connectionFailed)

        let nothingRecorded = try Self.closeBeforeAuth(tracker: AuthAttemptTracker(offerKind: .key))
        #expect(nothingRecorded.handler == .connectionFailed)
        #expect(nothingRecorded.mapped == .connectionFailed)
    }

    @Test(arguments: [AuthFailureReason.badCredentials, .unsupportedMethod])
    func recordedRejectionStillStopsAsAuthenticationFailed(_ reason: AuthFailureReason) throws {
        let tracker = AuthAttemptTracker(offerKind: .password)
        tracker.markFailure(reason)
        let result = try Self.closeBeforeAuth(tracker: tracker)
        #expect(result.handler == .authenticationFailed)
        #expect(result.mapped == .authenticationFailed)
    }
}
