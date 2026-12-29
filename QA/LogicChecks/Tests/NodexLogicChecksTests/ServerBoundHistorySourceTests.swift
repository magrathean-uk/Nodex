import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #36: action history and support bundles stay with the server that produced them.
struct ServerBoundHistorySourceTests {
    private static func read(_ path: String) throws -> String {
        try SourceHarness.text(path)
    }

    @Test
    func everyRecordedActionCarriesItsServerAndLookupsAreScoped() throws {
        for path in ["Nodex/App/AppViewModel+Services.swift", "Nodex/App/AppViewModel+Docker.swift"] {
            let code = try Self.read(path)
            // Every entry is made from a subject, and every subject names the confirmed server.
            #expect(!code.contains("ActionTranscriptEntry("), "\(path)")
            let subjects = code.components(separatedBy: "ActionTranscriptSubject(").count - 1
            let stamped = code.components(separatedBy: "serverID: expectedServerID,").count - 1
            #expect(subjects > 0 && subjects == stamped, "\(path)")
        }
        let helpers = try Self.read("Nodex/App/AppViewModel+Helpers.swift")
        #expect(helpers.contains("ActionTranscriptScope.entries("))
        #expect(!helpers.contains("func recentActionTranscripts(for target: String? = nil, limit"))
        let view = try Self.read("Nodex/UI/Screens/Services/ServicesView.swift")
        #expect(view.contains("recentActionTranscripts(for: service.name, serverID:"))
    }

    @Test
    func supportBundleBindsToOriginalServerAndShareIsRetiredPerAttempt() throws {
        let helpers = try Self.read("Nodex/App/AppViewModel+Helpers.swift")
        #expect(helpers.contains("localDiagnosticsReport(forServer: host.id)"))
        let ui = try Self.read("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        #expect(ui.contains("requests.begin(serverID:"))
        #expect(ui.contains("bundleURL = nil"))
        #expect(ui.contains("guard requests.isCurrent(token)"))
    }
}
