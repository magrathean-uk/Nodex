import Foundation
import Testing

@testable import NodexCore

struct ActionTranscriptScopeTests {
    private let serverA = UUID()
    private let serverB = UUID()

    private func entry(_ server: UUID?, target: String = "demo.service", feature: String = "service.restart", at t: TimeInterval) -> ActionTranscriptEntry {
        ActionTranscriptEntry(
            serverID: server, feature: feature, target: target, command: "cmd", privilege: "user",
            summary: "s", evidence: "e", outcome: .success, timestamp: Date(timeIntervalSince1970: t), duration: 0.1)
    }

    @Test
    func sameUnitNameOnTwoServersStaysSeparate() {
        let all = [entry(serverA, at: 1), entry(serverB, at: 2), entry(serverA, at: 3)]
        #expect(ActionTranscriptScope.entries(all, serverID: serverA, target: "demo.service").map(\.timestamp.timeIntervalSince1970) == [3, 1])
        #expect(ActionTranscriptScope.entries(all, serverID: serverB, target: "demo.service").count == 1)
        // switching back shows the same history again
        #expect(ActionTranscriptScope.entries(all, serverID: serverA, target: "demo.service").count == 2)
    }

    @Test
    func unattributedEntriesAreNeverAssignedToAServer() {
        let all = [entry(nil, at: 1), entry(serverA, at: 2)]
        #expect(ActionTranscriptScope.entries(all, serverID: serverA).count == 1)
        #expect(ActionTranscriptScope.entries(all, serverID: serverB).isEmpty)
    }

    @Test
    func featureNarrowsAndLimitKeepsNewest() {
        let all = [entry(serverA, feature: "a", at: 1), entry(serverA, feature: "b", at: 2), entry(serverA, feature: "b", at: 3)]
        #expect(ActionTranscriptScope.entries(all, serverID: serverA, feature: "b", limit: 1).first?.timestamp.timeIntervalSince1970 == 3)
    }

    /// A server that is named like one of its services: its power actions fill no place among those of the service.
    @Test
    func aKindOfActionIsChosenBeforeTheLimit() {
        let service = (1...2).map { entry(serverA, target: "nginx.service", feature: "service.restart", at: Double($0)) }
        let power = (3...20).map { entry(serverA, target: "nginx.service", feature: "server.reboot", at: Double($0)) }
        let shown = ActionTranscriptScope.entries(
            service + power, serverID: serverA, target: "nginx.service", featurePrefix: "service.", limit: 12)
        #expect(shown == Array(service.reversed()))
        #expect(ActionTranscriptScope.entries(service + power, serverID: serverA, target: "nginx.service", limit: 12).count == 12)
    }

    @Test
    func newShareAttemptRetiresOlderOne() {
        var tracker = ShareRequestTracker()
        let first = tracker.begin(serverID: serverA)
        #expect(tracker.isCurrent(first))
        let second = tracker.begin(serverID: serverB)
        #expect(!tracker.isCurrent(first))
        #expect(tracker.isCurrent(second))
        #expect(second.serverID == serverB)
    }
}
