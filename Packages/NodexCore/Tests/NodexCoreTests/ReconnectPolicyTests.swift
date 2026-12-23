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

    /// `#expect` cannot call a mutating member itself.
    private func observe(_ detector: inout NetworkReturnDetector, _ isUsable: Bool) -> Bool {
        detector.observe(isUsable: isUsable)
    }

    @Test func onlyANetworkThatComesBackEndsTheWait() {
        var stable = NetworkReturnDetector()
        #expect(observe(&stable, true) == false)

        var returning = NetworkReturnDetector()
        #expect(observe(&returning, false) == false)
        #expect(observe(&returning, false) == false)
        #expect(observe(&returning, true) == true)

        var changed = NetworkReturnDetector()
        #expect(observe(&changed, true) == false)
        #expect(observe(&changed, true) == true)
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
