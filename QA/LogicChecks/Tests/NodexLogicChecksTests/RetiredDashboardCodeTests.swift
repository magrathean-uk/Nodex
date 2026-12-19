import Foundation
import Testing

/// Guards for #64: retired dashboard and Settings code stays retired, and nothing requests process data without a consumer.
struct RetiredDashboardCodeTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8))
    }

    @Test func noProcessRequestWithoutAConsumer() throws {
        for path in try SourceScan.swiftFiles(roots: ["Nodex/"]) {
            let text = SourceScan.stripCommentsAndStrings(try String(contentsOf: path, encoding: .utf8))
            for token in ["refreshTopProcesses", "fetchTopProcesses", "ProcessRow", "DiskChart"] {
                #expect(!text.contains(token), "\(token) in \(path.lastPathComponent)")
            }
        }
        // The only process listing is the Settings inspector, which uses NodexCore.ProcessSort.
        let helpers = try source("Nodex/UI/Screens/Dashboard/OverviewHelpers.swift")
        #expect(!helpers.contains("enum ProcessSort"))
    }

    @Test func forwardingStubsAreGoneFromDiskAndProject() throws {
        let project = try String(
            contentsOf: SourceHarness.repoFile("Nodex.xcodeproj/project.pbxproj"), encoding: .utf8)
        for name in ["SettingsConnectionSection", "SettingsInsightsSecuritySection", "SettingsPollingSection"] {
            #expect(!project.contains(name), "\(name) in project")
            #expect(!FileManager.default.fileExists(
                atPath: SourceHarness.repoFile("Nodex/UI/Screens/Settings/\(name).swift").path))
        }
    }

    @Test func onboardingWrapperTakesNoDiscardedDraft() throws {
        let text = try source("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        let start = try #require(text.range(of: "struct OnboardingView"))
        #expect(!String(text[start.lowerBound...]).contains("let draft"))
    }
}
