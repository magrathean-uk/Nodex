import Foundation
import Testing

@testable import NodexCore

struct ActivityWindowPolicyTests {
    private let server = UUID()
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func action(_ feature: String, target: String = "demo.service", at t: Date, server: UUID? = nil) -> ActionTranscriptEntry {
        ActionTranscriptEntry(
            serverID: server ?? self.server, feature: feature, target: target, command: "cmd", privilege: "user",
            summary: "s", evidence: "e", outcome: .success, timestamp: t, duration: 0.1)
    }

    @Test
    func movingBackwardsExcludesLaterActions() {
        let selection = ActivitySelection(minutes: 60).older(now: now)
        let window = selection.window(now: now)
        let early = action("service.restart", at: now.addingTimeInterval(-5400))
        let late = action("service.stop", at: now.addingTimeInterval(-60))
        let merged = ServiceIncidentTimelinePolicy.merge(journalLines: "", actionTranscripts: [early, late], window: window).entries
        #expect(merged.count == 1)
        #expect(merged.first?.timestamp == early.timestamp)
    }

    @Test
    func windowIsAppliedBeforeTheActionLimit() {
        let window = ActivitySelection(minutes: 60).older(now: now).window(now: now)
        let inside = action("service.restart", at: window.start.addingTimeInterval(60))
        let newer = (0..<20).map { action("service.stop", at: now.addingTimeInterval(Double(-$0))) }
        let scoped = ActionTranscriptScope.entries([inside] + newer, serverID: server, target: "demo.service", window: window, limit: 3)
        #expect(scoped.map(\.id) == [inside.id])
    }

    @Test
    func otherServersAreStillExcludedInsideAWindow() {
        let window = ActivitySelection().window(now: now)
        let other = action("service.stop", at: now.addingTimeInterval(-10), server: UUID())
        #expect(ActionTranscriptScope.entries([other], serverID: server, window: window).isEmpty)
    }

    @Test
    func shiftingNewerReturnsToLatestAtThePresent() {
        let back = ActivitySelection(minutes: 60).older(now: now)
        #expect(back.end == now.addingTimeInterval(-3600))
        #expect(back.newer(now: now).isLatest)
    }

    @Test
    func windowIsFrozenFromTheNowPassedIn() {
        let selection = ActivitySelection(minutes: 30)
        let window = selection.window(now: now)
        #expect(window.end == now)
        #expect(window.start == now.addingTimeInterval(-1800))
        #expect(selection.window(now: now.addingTimeInterval(500)) != window)
    }

    @Test
    func identicalEntriesGetDistinctStableIDs() {
        let stamp = "2026-05-31T12:00:00+0000"
        let line = "\(stamp) unit[1]: Started demo."
        let wide = ActivityWindow(start: .distantPast, end: .distantFuture)
        let first = ServiceIncidentTimelinePolicy.merge(journalLines: "\(line)\n\(line)\n\(line)", actionTranscripts: [], window: wide).entries
        let second = ServiceIncidentTimelinePolicy.merge(journalLines: "\(line)\n\(line)\n\(line)", actionTranscripts: [], window: wide).entries
        #expect(Set(first.map(\.id)).count == 3)
        #expect(first.map(\.id) == second.map(\.id))
    }

    @Test(arguments: [
        (["x", "x", "x#2"], ["x", "x#3", "x#2"]),
        (["x#2", "x", "x"], ["x#2", "x", "x#3"]),
        (["x", "x#2", "x", "x#3", "x"], ["x", "x#2", "x#4", "x#3", "x#5"]),
        (["x#2", "x#2", "x", "x"], ["x#2", "x#2#2", "x", "x#3"]),
        (["x", "x", "x#2", "x#2", "x#2#2"], ["x", "x#3", "x#2", "x#2#3", "x#2#2"]),
        (["x", "x", "x"], ["x", "x#2", "x#3"]),
        (["a", "b#2", "c"], ["a", "b#2", "c"]),
    ])
    func aSuffixInTheSourceIsNeverGivenToARepeat(ids: [String], expected: [String]) {
        let result = ActivityIdentity.disambiguate(ids)
        #expect(result == expected)
        #expect(Set(result).count == ids.count)
    }

    @Test(arguments: [["x", "x", "x#2"], ["x#2", "x", "x"], ["x", "x#2", "x"]])
    func theLimitHoldsWhenAMessageEndsInAnOrdinal(messages: [String]) {
        let lines = messages.map { "2026-11-29T04:41:54Z \($0)" }.joined(separator: "\n")
        let restart = action("service.restart", at: Date(timeIntervalSince1970: 1_795_927_314))
        for limit in 1...4 {
            let service = ServiceIncidentTimelinePolicy.merge(
                journalLines: lines, actionTranscripts: [restart], maxEntries: limit)
            #expect(service.entries.count == limit)
            #expect(Set(service.entries.map(\.id)).count == limit)
            #expect(service.isCut == (limit < 4))
            #expect(service.entries.contains { $0.kind == .action })
            #expect(service == ServiceIncidentTimelinePolicy.merge(
                journalLines: lines, actionTranscripts: [restart], maxEntries: limit))
        }
    }

    @Test
    func eventsKeepTheirPlacesWhenANameEndsInAnOrdinal() {
        let at = Date(timeIntervalSince1970: 1_795_927_314)
        let events = ["demo", "demo", "demo#2"].map {
            ContainerIncidentEvent(timestamp: at, action: "die", actorName: $0, detail: "")
        }
        let log = "2026-11-29T04:41:54Z x\n2026-11-29T04:41:54Z x\n2026-11-29T04:41:54Z x#2"
        let restart = action("docker.restart", at: at)
        for limit in 1...7 {
            let merged = ContainerIncidentTimelinePolicy.merge(
                events: events, logText: log, actionTranscripts: [restart], maxEntries: limit).entries
            #expect(merged.count == limit)
            #expect(Set(merged.map(\.id)).count == limit)
            #expect(merged.filter { $0.kind == .action }.count == 1)
            #expect(merged.filter { $0.kind == .event }.count == min(limit - 1, 3))
        }
    }

    @Test
    func containerEventsOutsideTheWindowAreDropped() {
        let window = ActivitySelection(minutes: 30).window(now: now)
        let inside = ContainerIncidentEvent(timestamp: now.addingTimeInterval(-60), action: "die", actorName: "demo", detail: "")
        let outside = ContainerIncidentEvent(timestamp: now.addingTimeInterval(-4000), action: "start", actorName: "demo", detail: "")
        let merged = ContainerIncidentTimelinePolicy.merge(events: [inside, outside], logText: "", actionTranscripts: [], window: window).entries
        #expect(merged.count == 1)
    }

    @Test
    func olderResponseCannotReplaceNewerOne() {
        var model = ActivityTimelineModel()
        let w1 = ActivitySelection(minutes: 60).window(now: now)
        let w2 = ActivitySelection(minutes: 120).window(now: now)
        let r1 = model.begin(window: w1)
        let r2 = model.begin(window: w2)
        let entry = ContainerActivityTimelineEntry(id: "a", kind: .log, title: "t", detail: "d", timestamp: now)
        let appliedNewer = model.finish(r2, outcome: .loaded(ActivityTimelineContent(entries: [entry])), now: now)
        let appliedOlder = model.finish(r1, outcome: .loaded(ActivityTimelineContent(entries: [])), now: now)
        #expect(appliedNewer)
        #expect(!appliedOlder)
        let shown = model.presentation
        #expect(shown.shownWindow == w2)
        #expect(shown.entries.count == 1)
    }

    @Test
    func emptyInterruptedAndCachedLookDifferent() {
        var model = ActivityTimelineModel()
        let w1 = ActivitySelection().window(now: now)
        let r1 = model.begin(window: w1)
        model.finish(r1, outcome: .loaded(ActivityTimelineContent(entries: [])), now: now)
        #expect(model.presentation.status == .empty)

        let entry = ContainerActivityTimelineEntry(id: "a", kind: .log, title: "t", detail: "d", timestamp: now)
        let r2 = model.begin(window: w1)
        model.finish(r2, outcome: .loaded(ActivityTimelineContent(entries: [entry])), now: now)
        let w2 = ActivitySelection(minutes: 60).older(now: now).window(now: now)
        let r3 = model.begin(window: w2)
        #expect(model.presentation.status == .loading)
        #expect(model.presentation.isShowingEarlierSelection)
        model.finish(r3, outcome: .interrupted, now: now)
        let shown = model.presentation
        #expect(shown.status == .interrupted)
        #expect(shown.isCachedAfterFailure)
        #expect(shown.shownWindow == w1)
        #expect(shown.requestedWindow == w2)
    }

    @Test
    func failureBeforeAnyResultIsNotEmpty() {
        var model = ActivityTimelineModel()
        let r = model.begin(window: ActivitySelection().window(now: now))
        model.finish(r, outcome: .interrupted, now: now)
        #expect(model.presentation.status == .interrupted)
        #expect(!model.presentation.isCachedAfterFailure)
    }
}
