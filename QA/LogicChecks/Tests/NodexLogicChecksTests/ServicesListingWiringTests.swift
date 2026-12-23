import Foundation
import Testing

/// Wiring guards for #49. The decisions are tested by calling NodexCore (`ServicesListingPolicyTests`).
struct ServicesListingWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
    }

    @Test func failedRefreshNeverAdvancesTheListedTime() throws {
        for path in ["Nodex/App/AppViewModel+Services.swift", "Nodex/App/AppViewModel+Connection.swift"] {
            let text = try source(path)
            for part in text.components(separatedBy: "catch {").dropFirst() {
                let body = String(part.prefix(900))
                #expect(!body.contains("lastServicesListed ="), "\(path)")
            }
        }
    }

    @Test func freshnessUsesListingTimeAndServicesCadence() throws {
        let text = try source("Nodex/App/AppViewModel.swift")
        let start = try #require(text.range(of: "func servicesFreshnessPresentation"))
        let body = String(text[start.lowerBound...].prefix(500))
        #expect(body.contains("lastServicesListed"))
        #expect(body.contains("ServicesListingPolicy.freshness"))
        #expect(!body.contains("configuredPollInterval"))
    }

    /// A retry can take 25 seconds; until it answers, the earlier failure must stay on screen.
    @Test func aRetryKeepsTheEarlierErrorUntilItAnswers() throws {
        let body = DestructiveActionConfirmationSourceTests.functionBody(
            try source("Nodex/App/AppViewModel+Services.swift"), "refreshServices")
        let attempt = try #require(body.range(of: "let host = hostConfig"))
        let answer = try #require(body.range(of: "monitoringService.fetchServices("))
        let cleared = try #require(body.range(of: "servicesError = nil", range: attempt.upperBound..<body.endIndex))
        #expect(cleared.lowerBound > answer.lowerBound)
        #expect(!body[attempt.upperBound..<answer.lowerBound].contains("servicesError"))
        #expect(body[..<attempt.lowerBound].components(separatedBy: "servicesError = nil").count == 2)
    }

    @Test func aServerSwitchStartsTheFilterOver() throws {
        let text = try source("Nodex/UI/Screens/Services/ServicesView.swift")
        #expect(text.contains(".onChange(of: viewModel.selectedServerID)"))
        let body = DestructiveActionConfirmationSourceTests.functionBody(text, "startOverForNewServer")
        #expect(body.contains("filterIsSettled = false") && body.contains("searchText ="))
    }

    @Test func failureCountOpensFailedFilterAndActionsRereadDetail() throws {
        let text = try source("Nodex/UI/Screens/Services/ServicesView.swift")
        #expect(text.contains("filter = .failed"))
        #expect(text.contains("ServicesListingPolicy.content"))
        #expect(text.contains("detailIsPendingVerification"))
        #expect(text.contains("await loadDetails()"))
    }
}
