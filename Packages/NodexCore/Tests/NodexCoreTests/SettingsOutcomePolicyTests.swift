import Foundation
import Testing

@testable import NodexCore

struct SettingsOutcomePolicyTests {
    private let raw = "Host alpha\n  HostName alpha.example.test\n  User ops\n"

    @Test func editingImportTextInvalidatesThePreview() {
        var session = SSHConfigImportSession()
        session.parse(raw)
        #expect(session.currentCandidates(for: raw).count == 1)
        #expect(session.currentCandidates(for: raw + "x").isEmpty)
        #expect(session.isStale(for: raw + "x"))
        #expect(!session.isStale(for: raw))
    }

    @Test func importDistinguishesAddedSkippedAndRejected() {
        let candidates = [
            SSHConfigHostCandidate(alias: "a", hostname: "a.example.test", username: "ops"),
            SSHConfigHostCandidate(alias: "b", hostname: "b.example.test", username: "ops"),
            SSHConfigHostCandidate(alias: "c", hostname: " ", username: "ops"),
            SSHConfigHostCandidate(alias: "d", hostname: "a.example.test", username: "ops"),
            SSHConfigHostCandidate(alias: "e", hostname: "e.example.test"),
        ]
        let plan = SSHConfigImportPolicy.plan(
            candidates: candidates,
            saved: [(hostname: "b.example.test", port: 22, username: "ops")],
            isDemoMode: false
        )
        #expect(plan.summary == SSHConfigImportSummary(added: 1, skipped: 2, rejected: [.unreadableSetting, .missingUser]))
        #expect(plan.additions.map(\.candidate.alias) == ["a"])
        #expect(plan.summary.message == "Added 1 host, skipped 2 already saved, rejected 2 (1 with a host name, user or port that could not be read; "
            + "1 without a user name). Add a password or key to each new server before you connect.")
    }

    /// #176: a host whose row was not saved is not counted as added, nor in what was left out of the added ones.
    @Test func importReportsOnlySavedHosts() {
        let plan = SSHConfigImportPolicy.plan(
            candidates: [
                SSHConfigHostCandidate(alias: "a", hostname: "a.example.test", username: "ops", identityFile: "~/.ssh/id_ed25519"),
                SSHConfigHostCandidate(alias: "b", hostname: "b.example.test", username: "ops", localForwards: [SSHConfigForwardRule(bindPort: 8080, targetHost: "localhost", targetPort: 80)]),
                SSHConfigHostCandidate(alias: "c", hostname: "c.example.test", username: "ops"),
                SSHConfigHostCandidate(alias: "d", hostname: "d.example.test"),
            ],
            saved: [(hostname: "c.example.test", port: 22, username: "ops")],
            isDemoMode: false
        )
        #expect(plan.outcome(saved: plan.additions) == plan.summary)
        #expect(plan.summary == SSHConfigImportSummary(added: 2, skipped: 1, rejected: [.missingUser], withoutKeyFile: 1, withoutForwards: 1))

        let second = plan.outcome(saved: [plan.additions[1]])
        #expect(second == SSHConfigImportSummary(added: 1, skipped: 1, rejected: [.missingUser], withoutForwards: 1, notSaved: 1))
        #expect(second.message == "Added 1 host, skipped 1 already saved, rejected 1 (1 without a user name). "
            + "1 host could not be saved. Parse and import again to retry. "
            + "Add a password or key to each new server before you connect. Local forwards were not imported for 1 host.")

        let none = plan.outcome(saved: [])
        #expect(none == SSHConfigImportSummary(skipped: 1, rejected: [.missingUser], notSaved: 2))
        #expect(none.message == "Added 0 hosts, skipped 1 already saved, rejected 1 (1 without a user name). "
            + "2 hosts could not be saved. Parse and import again to retry.")
    }

    @Test func demoModeAddsNothingAndSaysSo() {
        let plan = SSHConfigImportPolicy.plan(
            candidates: [SSHConfigHostCandidate(alias: "a", hostname: "a.example.test", username: "ops")],
            saved: [], isDemoMode: true)
        #expect(plan.additions.isEmpty)
        #expect(plan.summary.added == 0)
        #expect(plan.summary.message.contains("demo mode"))
    }

    @Test func everyToolSitsInExactlyOneNamedGroup() {
        for tool in SettingsTool.allCases {
            let owners = SettingsToolGroup.allCases.filter { $0.tools.contains(tool) }
            #expect(owners.count == 1, "\(tool)")
        }
        #expect(SettingsTool.allCases.count == 20)
        #expect(SettingsToolGroup.allCases.allSatisfy { !$0.title.isEmpty && !$0.tools.isEmpty })
    }

    @Test func longOutputGetsAConciseSummary() {
        let text = (1...50).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let summary = ToolOutputSummary(output: text, previewLines: 5)
        #expect(summary.lineCount == 50)
        #expect(summary.isTruncated)
        #expect(summary.preview.split(separator: "\n").count == 5)
        #expect(!ToolOutputSummary(output: "one").isTruncated)
    }

    @Test func anEarlierResultIsNotLabelledAsFresh() {
        let date = Date(timeIntervalSince1970: 0)
        let earlier = ToolResultFreshness.resolve(completedAt: date, latestAttemptFailed: true)
        #expect(earlier.label { _ in "t" }.hasPrefix("Earlier result"))
        #expect(ToolResultFreshness.resolve(completedAt: date, latestAttemptFailed: false).label { _ in "t" } == "Result from t")
    }

    /// A server name can hold any word, so the outcome is stored, not read from the text.
    @Test func aStatusMessageKeepsItsOutcomeWhateverItsWords() {
        #expect(!ToolStatusMessage.success("Bundle ready for failover-1.").isFailure)
        #expect(ToolStatusMessage.failure("Title is required.").isFailure)
        #expect(ToolStatusMessage.failure("Title is required.").text == "Title is required.")
    }

    private let disk = QuickCommandSnippet(title: "Disk", command: "df -h", mode: .insertOnly)
    private let load = QuickCommandSnippet(title: "Load", command: "uptime", mode: .sendWithConfirmation)

    @Test func onlyRowsWithAnOutstandingSendAreBusy() {
        var runs = SnippetRuns()
        #expect(!runs.isBusy(rowID: disk.id))
        let first = runs.begin(disk, serverName: "web-1")
        #expect(runs.isBusy(rowID: disk.id))
        #expect(!runs.isBusy(rowID: load.id))
        let second = runs.begin(load, serverName: "web-1")
        _ = runs.end(first, with: .success("Typed."))
        #expect(!runs.isBusy(rowID: disk.id))
        #expect(runs.isBusy(rowID: load.id))
        _ = runs.end(second, with: .success("Sent."))
        #expect(!runs.isBusy(rowID: load.id))
    }

    @Test func aRowStaysBusyUntilEachOfItsSendsReturned() {
        var runs = SnippetRuns()
        let first = runs.begin(disk, serverName: "web-1")
        let second = runs.begin(disk, serverName: "web-1")
        _ = runs.end(first, with: .success("Typed."))
        #expect(runs.isBusy(rowID: disk.id))
        // Ending the same send again does not end the other one.
        _ = runs.end(first, with: .success("Typed."))
        #expect(runs.isBusy(rowID: disk.id))
        _ = runs.end(second, with: .success("Typed."))
        #expect(!runs.isBusy(rowID: disk.id))
    }

    @Test func aResultNamesItsSnippetAndTheServerItWasMeantFor() {
        var runs = SnippetRuns()
        let first = runs.begin(disk, serverName: "web-1")
        let second = runs.begin(load, serverName: " ")
        #expect(runs.end(first, with: .success("Typed.")) == .success("Disk on web-1: Typed."))
        #expect(runs.end(second, with: .success("Sent.")) == .success("Load on this server: Sent."))
    }

    @Test func aFailureOutlivesTheSuccessOfAnOverlappingSendOnly() {
        var runs = SnippetRuns()
        let first = runs.begin(disk, serverName: "web-1")
        let second = runs.begin(load, serverName: "web-1")
        #expect(runs.end(first, with: .failure("Timed out.")) == .failure("Disk on web-1: Timed out."))
        let third = runs.begin(disk, serverName: "web-1")
        #expect(runs.end(second, with: .success("Sent.")) == .failure("Disk on web-1: Timed out.\nLoad on web-1: Sent."))
        #expect(runs.end(third, with: .failure("Lost.")) == .failure("Disk on web-1: Timed out.\nDisk on web-1: Lost."))
        let next = runs.begin(load, serverName: "web-1")
        #expect(runs.end(next, with: .success("Sent.")) == .success("Load on web-1: Sent."))
    }

    @Test func failedEditOffersRetryAndNeverClaimsSuccess() {
        #expect(ServerEditSaveStatus.failed.showsRetry)
        #expect(ServerEditSaveStatus.failed.message(serverName: "web")?.contains("Retry") == true)
        #expect(ServerEditSaveStatus.failed.message(serverName: "web")?.contains("are saved") == false)
        #expect(ServerEditSaveStatus.idle.message(serverName: "web") == nil)
    }

    @Test func aCredentialThatWasNotSavedIsNamedAndNeverReportedAsSaved() {
        for problem in ServerCredentialProblem.allCases {
            let status = ServerEditSaveStatus.incomplete([problem])
            let message = status.message(serverName: "web") ?? ""
            #expect(status.isProblem)
            #expect(message.contains(problem.message))
            #expect(!message.contains("are saved"))
        }
        #expect(ServerEditSaveStatus.failed.isProblem)
        #expect(!ServerEditSaveStatus.saved.isProblem)
    }

    @Test func appLockCopyDescribesTheReturnPrompt() {
        #expect(AppLockCopy.detail().contains("return"))
        #expect(AppLockCopy.detail().contains("30 seconds"))
        #expect(AppLockCopy.detail().contains("Shortcuts app does not list"))
        #expect(!AppLockCopy.subtitle.contains("screenshots"))
    }
}
