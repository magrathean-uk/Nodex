import Foundation
import Testing

/// Wiring guards for #33 and #34. The decisions themselves are tested by calling
/// NodexCore (`ForegroundChecksTests`); these only check the app routes through them.
struct ForegroundChecksWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
    }

    @Test func foregroundEvaluationUsesCoverageAndNeverDefaultFacts() throws {
        let text = try source("Nodex/App/AppViewModel+Helpers.swift")
        let start = try #require(text.range(of: "func evaluateHealthRulesOutcome"))
        let body = String(text[start.lowerBound...].prefix(1400))
        #expect(body.contains("fetchBackgroundHostFacts"))
        #expect(body.contains("ForegroundHealthEvaluator.evaluate"))
        #expect(!body.contains("currentHealthFacts"))
        #expect(!body.contains("try?"))
    }

    @Test func healthRulesToolShowsOutcomeAndDropsSupersededRuns() throws {
        let text = try source("Nodex/UI/Screens/Settings/SettingsToolsSection.swift")
        #expect(text.contains("evaluateHealthRulesOutcome"))
        #expect(text.contains("evaluationGeneration"))
        #expect(!text.contains("settings.evaluateHealthRules("))
    }

    @Test func overviewDisclosureUsesCheckStateAndReachesFullList() throws {
        let text = try source("Nodex/UI/Common/AlertsExpandableSection.swift")
        #expect(text.contains("alertsCheck.summary"))
        #expect(text.contains("NavigationLink"))
        #expect(text.contains("AlertsView()"))
        #expect(text.contains("requestAlertsPolling"))
        #expect(text.contains("releaseAlertsPolling"))
        let shown = try SourceScan.stripComments(
            SourceHarness.text("Nodex/UI/Common/AlertsExpandableSection.swift"))
        #expect(!Self.claimsHealth(shown))
    }

    /// The section once said this without having checked anything. The policy's own texts are tested in NodexCore.
    private static func claimsHealth(_ code: String) -> Bool { code.contains("System looks healthy") }

    @Test func healthClaimIsFoundInAStringButNotInAComment() throws {
        let shown = try SourceScan.stripComments("CardRow(subtitle: \"System looks healthy.\")")
        let comment = try SourceScan.stripComments("// System looks healthy.")
        #expect(Self.claimsHealth(shown))
        #expect(!Self.claimsHealth(comment))
    }

    @Test func fullAlertsViewSharesPollOwnership() throws {
        let text = try source("Nodex/UI/Common/AlertsView.swift")
        #expect(text.contains("requestAlertsPolling"))
        #expect(!text.contains("stopAlertsPolling()"))
    }
}
