import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #51: service and container activity read a frozen interval once and show only the newest request.
struct ActivityWindowSourceTests {
    private static func read(_ path: String) throws -> String {
        try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8)
    }

    @Test
    func dockerRefreshAcquiresEventsOnceAndPushesLogs() throws {
        let vm = try Self.read("Nodex/App/AppViewModel+Docker.swift")
        #expect(vm.components(separatedBy: "monitoringService.fetchDockerEvents(").count - 1 == 1)
        #expect(vm.contains("window: window"))
        let view = try Self.read("Nodex/UI/Screens/Docker/DockerView.swift")
        #expect(!view.contains("viewModel.fetchDockerEvents"))
        #expect(view.contains("activityModel.finish(request"))
        #expect(view.contains(".navigationDestination(isPresented: $showingLogs)"))
        #expect(!view.contains(".sheet(isPresented: $showingLogs)"))
    }

    @Test
    func serviceTimelineFiltersActionsByWindowAndReportsFailedReads() throws {
        let vm = try Self.read("Nodex/App/AppViewModel+Services.swift")
        #expect(vm.contains("recentActionTranscripts(for: serviceName, serverID: originServerID, window: window"))
        #expect(vm.contains("return .interrupted"))
        let view = try Self.read("Nodex/UI/Screens/Services/ServicesView.swift")
        #expect(view.contains("timelineModel.finish(request"))
        #expect(view.contains("Could not read activity"))
    }
}
