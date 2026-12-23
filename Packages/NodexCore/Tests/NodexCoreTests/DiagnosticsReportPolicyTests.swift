import Foundation
import Testing
@testable import NodexCore

struct DiagnosticsReportPolicyTests {
    /// One recorder keeps the commands of every server; a report counts only its own.
    @Test
    func commandMetricsOfAnotherServerStayOutOfAReport() {
        let healthy = UUID()
        let slow = UUID()
        func sample(_ server: UUID?, timedOut: Bool) -> CommandMetricSample {
            CommandMetricSample(
                serverID: server, label: "direct", duration: timedOut ? 10 : 1, outputBytes: 0,
                timedOut: timedOut, fallbackUsed: false, timestamp: Date(timeIntervalSince1970: 0))
        }
        let all = [
            sample(slow, timedOut: true), sample(healthy, timedOut: false), sample(nil, timedOut: true),
            sample(slow, timedOut: true),
        ]
        let summary = CommandMetricsSummary(CommandMetricScope.samples(all, serverID: healthy))
        #expect(summary.totalCommands == 1)
        #expect(summary.timeoutCount == 0)
        #expect(summary.averageDuration == 1)
        #expect(CommandMetricsSummary(CommandMetricScope.samples(all, serverID: slow)).timeoutCount == 2)
    }

    @Test
    func supportEmailNamesTheVersion() throws {
        let label = SupportContactPolicy.versionLabel(version: "9.8.7", build: "3")
        #expect(label == "9.8.7 (3)")
        #expect(SupportContactPolicy.versionLabel(version: nil, build: nil) == "unknown (unknown)")
        let url = try #require(SupportContactPolicy.mailURL(versionLabel: label))
        #expect(url.absoluteString.hasPrefix("mailto:contact+nodex@magrathean.uk?subject=Nodex%209.8.7"))
    }
}
