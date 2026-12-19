import Foundation
import Testing

/// Wiring guards for #49. The decisions are tested by calling NodexCore (`ServicesListingPolicyTests`).
struct ServicesListingWiringTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8))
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

    @Test func failureCountOpensFailedFilterAndActionsRereadDetail() throws {
        let text = try source("Nodex/UI/Screens/Services/ServicesView.swift")
        #expect(text.contains("filter = .failed"))
        #expect(text.contains("ServicesListingPolicy.content"))
        #expect(text.contains("detailIsPendingVerification"))
        #expect(text.contains("await loadDetails()"))
    }
}
