import Foundation
import Testing
@testable import NodexCore

struct ReportShareTests {
    @Test
    func aWrittenReportIsSharedWithoutAProblem() {
        let server = UUID()
        let file = URL(fileURLWithPath: "/demo/report.txt")
        var asked: [UUID] = []
        let share = ReportShare(serverID: server) { asked.append($0); return file }
        #expect(share == .ready(file))
        #expect(share.url == file)
        #expect(share.problem == nil)
        #expect(asked == [server])
    }

    @Test
    func aRefusedWriteOffersARetryAndKeepsTheErrorOut() throws {
        let share = ReportShare(serverID: UUID()) { _ in
            throw CocoaError(.fileWriteOutOfSpace, userInfo: [NSFilePathErrorKey: "/private/demo"])
        }
        #expect(share == .notWritten)
        #expect(share.url == nil)
        let problem = try #require(share.problem)
        #expect(problem.contains("Generate it again"))
        #expect(!problem.contains("/private/demo"))
    }

    @Test
    func withoutAServerNothingIsWrittenAndTheReasonIsAnother() throws {
        var writes = 0
        let share = ReportShare(serverID: nil) { _ in writes += 1; return URL(fileURLWithPath: "/demo") }
        #expect(share == .noServer)
        #expect(share.url == nil)
        #expect(writes == 0)
        #expect(try #require(share.problem).contains("Select a server"))
        #expect(share.problem != ReportShare.notWritten.problem)
    }
}
