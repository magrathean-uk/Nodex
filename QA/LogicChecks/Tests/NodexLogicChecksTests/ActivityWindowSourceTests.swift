import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #51: service and container activity read a frozen interval once and show only the newest request.
struct ActivityWindowSourceTests {
    private static func read(_ path: String) throws -> String {
        try SourceHarness.text(path)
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

    /// One icon per kind of activity on both screens, whatever the title of the event says. Only the colour of a
    /// container event depends on its title.
    @Test
    func servicesAndContainersShareTheActivityIcons() throws {
        let icons = try ConnectionLifecycleRuntimeTests.declaration(
            "extension ContainerActivityTimelineKind {", in: "Nodex/UI/Common/UIHelpers.swift")
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: "import NodexCore\n" + icons + """

                for kind in [ContainerActivityTimelineKind.action, .event, .log] { print(kind.rawValue, kind.icon) }
                """,
            linkNodexCore: true)
        #expect(output == "action bolt.fill\nevent clock.arrow.circlepath\nlog doc.text\n")
        for (path, color) in [
            ("Nodex/UI/Screens/Services/ServiceDetailView.swift", "timelineColor(entry.kind)"),
            ("Nodex/UI/Screens/Docker/DockerContainerDetailView.swift", "timelineColor(entry.kind, title: entry.title)"),
        ] {
            let view = try Self.read(path)
            #expect(view.contains("leadingIcon: entry.kind.icon"), "\(path)")
            #expect(view.contains("leadingIconColor: \(color)"), "\(path)")
        }
    }
}
