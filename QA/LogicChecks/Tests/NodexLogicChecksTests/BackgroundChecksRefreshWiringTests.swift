import Foundation
import Testing

/// NodexCore decides when the open list is evaluated again (`BackgroundCheckRefreshTests`); this checks that the
/// screen uses it, starts it again after a change and reads no server.
struct BackgroundChecksRefreshWiringTests {
    @Test func theOpenListFollowsTheClockWithoutReadingAServer() throws {
        let text = SourceScan.stripCommentsAndStrings(
            try SourceHarness.text("Nodex/UI/Screens/Settings/Tools/BackgroundChecksView.swift"))
        #expect(text.contains(".task(id: refreshKey)"))
        #expect(text.contains("guard refreshKey.isVisible else { return }"))
        #expect(text.contains("BackgroundCheckRefresh.run { reload(now: $0) }"))
        #expect(text.contains("isVisible: scenePhase != .background"))
        #expect(text.contains("($0.id, $0.displayName)"))
        #expect(text.contains("NSSystemClockDidChange"))
        for read in ["evaluateHealthRules", "refreshAll", "scheduleBackgroundHealthCheck", "fleetCheck"] {
            #expect(!text.contains(read))
        }
    }
}
