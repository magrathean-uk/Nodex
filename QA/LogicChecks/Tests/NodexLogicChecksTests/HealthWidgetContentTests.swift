import Foundation
import Testing

/// What the widget shows for a snapshot, with its own HealthWidgetContent (cut by name, because its file needs
/// WidgetKit) over the summary of NodexCore.
struct HealthWidgetContentTests {
    /// Issue #274: a check without a sign-in, or without any rule, never reads as all clear.
    @Test func onlyACompleteAnswerIsAllClear() throws {
        let content = try ConnectionLifecycleRuntimeTests.declaration(
            "enum HealthWidgetContent: Equatable, Sendable {", in: "NodexWidgets/HealthWidget.swift")
        let output = try SourceHarness.run(
            sourceFiles: [],
            program: "import NodexCore\n" + content + #"""

                let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
                let refused = ["f": FiringAlert(
                    ruleID: BackgroundSignInRule.credentialRuleID, title: "Sign-in", severity: .warning)]
                func show(
                    _ label: String, _ signIn: BackgroundSignInOutcome, firing: [String: FiringAlert] = [:],
                    hasRules: Bool = true
                ) {
                    let row = HealthWidgetRow.make(
                        serverID: UUID(), checkedAt: now, outcome: BackgroundProbeOutcome(sshReachable: true),
                        findings: [], skippedRuleIDs: [], firing: firing, hasEnabledRules: hasRules, signIn: signIn)
                    let snapshot = HealthWidgetSnapshot(access: .unknown, rows: [row], expectedServerCount: 1)
                    switch HealthWidgetContent(HealthWidgetSummary(snapshot: snapshot, now: now)) {
                    case .allClear: print("\(label): all clear")
                    case .attention(let a):
                        print("\(label): \(a.worst), partial \(a.partialCount), unconfirmed \(a.unconfirmed.map { "\($0)" } ?? "none")")
                    default: print("\(label): other")
                    }
                }
                show("web check only", .notKnown, firing: refused)
                show("signed in again", .accepted, firing: refused)
                show("no rule left", .accepted, hasRules: false)
                show("web check, no warning", .notKnown)
                """#,
            linkNodexCore: true
        )
        #expect(output.split(separator: "\n").map(String.init) == [
            "web check only: clear, partial 1, unconfirmed warning",
            "signed in again: all clear",
            "no rule left: clear, partial 1, unconfirmed none",
            "web check, no warning: all clear",
        ])
    }
}
