import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #22 (D51): the Snippets screen reaches a confirm-mode snippet only through the dialog. Reads the real
/// view source with comments and string literals blanked, so a commented-out call cannot satisfy a check.
struct SnippetConfirmationSourceTests {
    @Test
    func tapOpensTheConfirmationAndOnlyItsConfirmButtonSends() throws {
        let path = "Nodex/UI/Screens/Settings/SettingsToolsSection.swift"
        let text = try SourceHarness.text(path)
        let code = DestructiveActionConfirmationSourceTests.stripCommentsAndStrings(text)
        let body = DestructiveActionConfirmationSourceTests.functionBody
        let tap = body(code, "tap")
        #expect(!tap.isEmpty)
        // The confirm arm only opens the dialog (PendingSnippetRun builds its text from ActionConfirmationPolicy.snippet).
        let arms = tap.components(separatedBy: "case .sendWithConfirmation:")
        #expect(arms.count == 2)
        #expect(arms[0].contains("settings.runSnippet("))
        #expect(!arms[0].contains("confirmedFor"))
        #expect(arms[1].contains("pendingSnippet = PendingSnippetRun("))
        #expect(!arms[1].contains("runSnippet("))
        let confirm = body(code, "confirm")
        #expect(confirm.contains("confirmedFor: pending.serverID"))
        #expect(confirm.contains("pending.snippet"))
        // The dialog's confirm button is the only caller of confirm; a row tap is the only caller of tap.
        #expect(code.components(separatedBy: "confirm(pending)").count == 2)
        #expect(code.components(separatedBy: "tap(snippet)").count == 2)
        #expect(code.contains(".confirmationDialog("))
        // Two callers only: the insert-only tap and the confirm button.
        #expect(code.components(separatedBy: "settings.runSnippet(").count == 3)
        #expect(arms[0].components(separatedBy: "settings.runSnippet(").count == 2)
        // Within this dialog alone, because other tools have a Cancel button too: the Send button makes the one
        // confirm call and Cancel does nothing. Without white space, so that no spelling of a call is missed.
        let dialog = try ConnectionLifecycleRuntimeTests.declaration(
            "presenting: pendingSnippet", in: "Nodex/UI/Screens/Settings/Tools/SnippetsToolView.swift")
        let buttons = DestructiveActionConfirmationSourceTests.stripCommentsAndStrings(dialog)
            .filter { !$0.isWhitespace }
        #expect(buttons.contains("Button(pending.confirmation.confirmLabel){confirm(pending)}"), "\(buttons)")
        #expect(buttons.contains(#"Button("",role:.cancel){}"#), "\(buttons)")
        #expect(buttons.components(separatedBy: "confirm(").count == 2, "\(buttons)")
        #expect(!buttons.contains("runSnippet("), "\(buttons)")
    }

    @Test
    func changingTheActiveServerDismissesAnOpenConfirmation() throws {
        let path = "Nodex/UI/Screens/Settings/SettingsToolsSection.swift"
        let text = try SourceHarness.text(path)
        let code = DestructiveActionConfirmationSourceTests.stripCommentsAndStrings(text)
        let change = closure(code, after: ".onChange(of: settings.snippetTargetID)")
        #expect(change.contains("isCurrent(shownServerID: activeID)"), "\(change)")
        #expect(change.contains("pendingSnippet = nil"), "\(change)")
    }

    /// The braces after the first occurrence of `marker`: a trailing closure's body, empty when absent.
    private func closure(_ code: String, after marker: String) -> String {
        guard let start = code.range(of: marker), let open = code[start.upperBound...].firstIndex(of: "{") else { return "" }
        var depth = 0
        var index = open
        while index < code.endIndex {
            if code[index] == "{" { depth += 1 }
            if code[index] == "}" {
                depth -= 1
                if depth == 0 { return String(code[code.index(after: open)..<index]) }
            }
            index = code.index(after: index)
        }
        return ""
    }
}
