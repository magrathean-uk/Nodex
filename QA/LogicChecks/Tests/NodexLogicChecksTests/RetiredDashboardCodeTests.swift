import Foundation
import Testing

/// Guards for #64: retired dashboard and Settings code stays retired, and nothing requests process data without a consumer.
struct RetiredDashboardCodeTests {
    private func source(_ path: String) throws -> String {
        SourceScan.stripCommentsAndStrings(try SourceHarness.text(path))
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
        let project = try SourceHarness.text("Nodex.xcodeproj/project.pbxproj")
        for name in ["SettingsConnectionSection", "SettingsInsightsSecuritySection", "SettingsPollingSection"] {
            #expect(!project.contains(name), "\(name) in project")
            #expect(!FileManager.default.fileExists(
                atPath: SourceHarness.repoFile("Nodex/UI/Screens/Settings/\(name).swift").path))
        }
    }

    /// First launch, the last deletion, a reset and the end of the demo all reach the one onboarding of the gate.
    /// The other one is the sheet in Settings that adds a server.
    @Test func onlyTheGateShowsOnboardingInPlaceOfTheTabs() throws {
        let gate = try source("Nodex/UI/Navigation/ContentGate.swift")
        let onboarding = try #require(gate.range(of: "} else if !hasCompletedOnboarding || !viewModel.hasAnyServers {"))
        let tabs = try #require(gate.range(of: "RootTabView()"))
        let between = gate[onboarding.upperBound..<tabs.lowerBound]
        #expect(between.contains("onboardingFlow") && between.contains("} else {"))
        #expect(try source("Nodex/App/AppViewModel.swift").contains("var hasAnyServers: Bool { !servers.isEmpty }"))
        var users: [String: Int] = [:]
        for path in try SourceScan.swiftFiles(roots: ["Nodex/"]) {
            let text = SourceScan.stripCommentsAndStrings(try String(contentsOf: path, encoding: .utf8))
            for call in ["RootTabView()", "OnboardingFlow(", "OnboardingView("] where text.contains(call) {
                users["\(call) \(path.lastPathComponent)", default: 0] += text.components(separatedBy: call).count - 1
            }
        }
        #expect(users == [
            "RootTabView() ContentGate.swift": 1, "OnboardingFlow( ContentGate.swift": 1,
            "OnboardingFlow( OnboardingView.swift": 1, "OnboardingView( SettingsView.swift": 1,
        ])
    }

    @Test func onboardingWrapperTakesNoDiscardedDraft() throws {
        let text = try source("Nodex/UI/Screens/Onboarding/OnboardingView.swift")
        let start = try #require(text.range(of: "struct OnboardingView"))
        #expect(!String(text[start.lowerBound...]).contains("let draft"))
    }

    /// Only Welcome staggers its cards. The connection steps move with the transition of the flow.
    @Test func onlyWelcomeTakesAnAnimationTrigger() throws {
        let folder = "Nodex/UI/Screens/Onboarding"
        for step in ["OnboardingConnectionDetailsStep", "OnboardingConnectionAuthStep"] {
            #expect(!(try source("\(folder)/\(step).swift")).contains("animationTrigger"), "\(step)")
        }
        #expect(try source("\(folder)/OnboardingWelcomeStep.swift").contains("trigger: animationTrigger"))
    }
}
