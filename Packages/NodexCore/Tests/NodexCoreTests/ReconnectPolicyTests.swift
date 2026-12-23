import Foundation
import Testing

@testable import NodexCore

struct ReconnectPolicyTests {
    @Test func waitsGrowAndThenStayLongInsteadOfEnding() {
        #expect((1...7).map { ReconnectPolicy.delay(beforeAttempt: $0) } == [2, 4, 8, 16, 32, 60, 60])
        #expect(ReconnectPolicy.delay(beforeAttempt: 10) == 60)
        #expect(ReconnectPolicy.delay(beforeAttempt: 11) == 300)
        #expect(ReconnectPolicy.delay(beforeAttempt: 5_000) == 300)
    }

    @Test func theCauseStaysOnScreen() {
        #expect(
            ReconnectPolicy.message(
                hasConnected: false, reason: "The server refused the connection. Verify the port.", waitsLong: false)
                == "Could not connect. The server refused the connection. Verify the port.")
        #expect(
            ReconnectPolicy.message(
                hasConnected: true, reason: "SSH command timed out. Tap to reconnect.", waitsLong: true)
                == "Connection lost. SSH command timed out. Nodex tries again every 5 minutes.")
        #expect(ReconnectPolicy.message(hasConnected: true, reason: "", waitsLong: false) == "Connection lost.")
    }

    @Test func onlyANetworkThatComesBackEndsTheWait() {
        var stable = NetworkReturnDetector()
        #expect(!stable.observe(isUsable: true))

        var returning = NetworkReturnDetector()
        #expect(!returning.observe(isUsable: false))
        #expect(!returning.observe(isUsable: false))
        #expect(returning.observe(isUsable: true))

        var changed = NetworkReturnDetector()
        #expect(!changed.observe(isUsable: true))
        #expect(changed.observe(isUsable: true))
    }

    @Test func countersFromBeforeAnAbsenceAreNoBaseline() {
        let now = Date(timeIntervalSince1970: 100_000)
        func interval(_ age: TimeInterval, poll: TimeInterval = 10) -> TimeInterval? {
            RateBaselinePolicy.interval(since: now.addingTimeInterval(-age), to: now, pollInterval: poll)
        }
        #expect(interval(10) == 10)
        #expect(interval(60, poll: 2) == 60)
        #expect(interval(61) == nil)
        #expect(interval(130, poll: 120) == 130)
        #expect(interval(8 * 3_600, poll: 120) == nil)
        #expect(interval(0) == nil)
        #expect(interval(-5) == nil)
        #expect(RateBaselinePolicy.interval(since: nil, to: now, pollInterval: 10) == nil)
    }
}
