import Foundation
import Testing
@testable import NodexCore

/// What the activity timeline keeps when a log is busy, and what it says when a log cannot be read.
struct IncidentTimelineContentTests {
    private let start = Date(timeIntervalSince1970: 1_780_000_000)

    private func journal(_ count: Int) -> String {
        let format = ISO8601DateFormatter()
        return (0..<count).map { index in
            "\(format.string(from: start.addingTimeInterval(Double(100 + index)))) web[1]: request \(index)"
        }
        .joined(separator: "\n")
    }

    private func action(_ feature: String) -> ActionTranscriptEntry {
        ActionTranscriptEntry(
            feature: feature, target: "web", command: "", privilege: "sudo", summary: "Done", evidence: "",
            outcome: .success, timestamp: start, duration: 1)
    }

    @Test func aBusyJournalKeepsTheRestart() {
        let content = ServiceIncidentTimelinePolicy.merge(
            journalLines: journal(30), actionTranscripts: [action("service.restart")], maxEntries: 24)
        #expect(content.entries.count == 24)
        #expect(content.entries.last?.kind == .action)
        #expect(content.entries.first?.detail.contains("request 29") == true)
        #expect(content.isCut)
    }

    @Test func aBusyContainerLogKeepsTheCrash() {
        let content = ContainerIncidentTimelinePolicy.merge(
            events: [ContainerIncidentEvent(timestamp: start, action: "die", actorName: "web", detail: "")],
            logText: journal(30), actionTranscripts: [], maxEntries: 24)
        #expect(content.entries.contains { $0.kind == .event })
        #expect(content.isCut)
    }

    @Test func aListThatFitsIsNotCut() {
        let content = ServiceIncidentTimelinePolicy.merge(
            journalLines: journal(3), actionTranscripts: [action("service.restart")], maxEntries: 4)
        #expect(content.entries.count == 4)
        #expect(!content.isCut)
    }

    @Test func aNoticeInsteadOfEntriesIsNotAnEmptyPeriod() {
        let hint = """
            Hint: You are currently not seeing messages from other users and the system.
                  Users in groups 'adm', 'systemd-journal' can see all messages.
                  Pass -q to turn off this notice.
            -- No entries --
            """
        let content = ServiceIncidentTimelinePolicy.merge(journalLines: hint, actionTranscripts: [])
        #expect(content.logWasUnreadable)
        var model = ActivityTimelineModel()
        let request = model.begin(window: ActivityWindow(start: start, end: start.addingTimeInterval(60)))
        model.finish(request, outcome: .loaded(content), now: start)
        #expect(model.presentation.status == .unreadable)
    }

    @Test func aQuietPeriodStaysQuiet() {
        for text in ["", "-- No entries --", "-- Logs begin at Mon 2026-01-05 08:00:00 UTC. --\n-- No entries --\n"] {
            #expect(!ServiceIncidentTimelinePolicy.merge(journalLines: text, actionTranscripts: []).logWasUnreadable)
        }
        // Lines outside the interval were read, so the log is readable.
        let window = ActivityWindow(start: start.addingTimeInterval(-60), end: start)
        let outside = ServiceIncidentTimelinePolicy.merge(
            journalLines: journal(2), actionTranscripts: [], window: window)
        #expect(outside.entries.isEmpty && !outside.logWasUnreadable)
    }

    @Test func mixedTimeZonesAndInvalidLinesDoNotAffectTheNextEntry() async {
        let journal = """
            2026-11-29T05:41:54+0100 first
            not-a-date skipped
            2026-11-29T01:11:54-03:30 second
            2026-11-29T04:41:54Z third
            """
        let log = """
            2026-11-29T05:41:54.125+01:00 first
            not-a-date skipped
            2026-11-29T04:41:54Z second
            2026-11-29T01:11:54.125000000-03:30 third
            """
        let whole = Date(timeIntervalSince1970: 1_795_927_314)
        let fraction = whole.addingTimeInterval(0.125)
        #expect(ServiceJournalPage(raw: journal, limit: 3).oldest == whole)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let service = ServiceIncidentTimelinePolicy.merge(journalLines: journal, actionTranscripts: [])
                    let container = ContainerIncidentTimelinePolicy.merge(events: [], logText: log, actionTranscripts: [])
                    #expect(service.entries.map(\.timestamp) == [whole, whole, whole])
                    #expect(container.entries.map(\.timestamp) == [fraction, fraction, whole])
                    #expect(container.entries.first?.detail.hasSuffix("first") == true)
                }
            }
        }
    }
}
