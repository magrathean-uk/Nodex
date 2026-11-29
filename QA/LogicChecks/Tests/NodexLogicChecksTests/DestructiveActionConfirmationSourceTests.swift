import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #13: destructive taps reach their action only through a confirmation built by
/// NodexCore's ActionConfirmationPolicy. Checks read the real view sources with comments and
/// string literals blanked, so a commented-out call or a call named in a string cannot satisfy them.
struct DestructiveActionConfirmationSourceTests {
    private static func code(_ path: String) throws -> String {
        stripCommentsAndStrings(try String(contentsOf: SourceHarness.repoFile(path), encoding: .utf8))
    }

    /// Replaces comments and string literal contents with spaces (newlines kept), so braces and
    /// call names inside them do not count.
    static func stripCommentsAndStrings(_ text: String) -> String {
        let chars = Array(text)
        var out = [Character]()
        out.reserveCapacity(chars.count)
        var i = 0
        func blank(_ c: Character) -> Character { c == "\n" ? "\n" : " " }
        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if c == "/", next == "/" {
                while i < chars.count, chars[i] != "\n" { out.append(" "); i += 1 }
            } else if c == "/", next == "*" {
                var depth = 0
                while i < chars.count {
                    if chars[i] == "/", i + 1 < chars.count, chars[i + 1] == "*" { depth += 1; out += [" ", " "]; i += 2 }
                    else if chars[i] == "*", i + 1 < chars.count, chars[i + 1] == "/" {
                        depth -= 1; out += [" ", " "]; i += 2
                        if depth == 0 { break }
                    } else { out.append(blank(chars[i])); i += 1 }
                }
            } else if c == "\"" {
                out.append("\"")
                i += 1
                while i < chars.count, chars[i] != "\"" {
                    if chars[i] == "\\", i + 1 < chars.count { out += [" ", blank(chars[i + 1])]; i += 2 }
                    else { out.append(blank(chars[i])); i += 1 }
                }
                if i < chars.count { out.append("\""); i += 1 }
            } else {
                out.append(c)
                i += 1
            }
        }
        return String(out)
    }

    /// The braces-balanced body of `func name(`, or "" when missing (so every check still fails loudly).
    static func functionBody(_ code: String, _ name: String) -> String {
        guard let start = code.range(of: "func \(name)("),
            let open = code[start.upperBound...].firstIndex(of: "{")
        else { return "" }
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

    private static func occurrences(_ code: String, _ needle: String) -> Int {
        code.components(separatedBy: needle).count - 1
    }

    /// Every place that calls `call(` (not its declaration) as a function name of its own.
    private static func callers(of call: String, in code: String) -> Int {
        occurrences(code, "\(call)(") - occurrences(code, "func \(call)(")
    }

    @Test
    func stripperIgnoresCommentedAndQuotedCalls() {
        let stripped = Self.stripCommentsAndStrings(
            "// performAction(a)\n/* performAction(b) /* nested */ performAction(c) */\nlet s = \"performAction(d)\"\nperformAction(e)\n")
        #expect(Self.occurrences(stripped, "performAction(") == 1)
    }

    // MARK: Power (ServerDetailView)

    @Test
    func powerTapConfirmsBeforeUsingASavedSudoPassword() throws {
        let code = try Self.code("Nodex/UI/Screens/Settings/ServerDetailView.swift")
        let tap = Self.functionBody(code, "handlePowerActionTap")
        #expect(!tap.isEmpty)
        #expect(tap.contains("ActionConfirmationPolicy.power("))
        #expect(!tap.contains("performPowerAction("))
        #expect(!tap.contains("getSudoPassword"))
        // The saved password is read, and the action run, only after the confirmation.
        let confirmed = Self.functionBody(code, "confirmPowerAction")
        #expect(!confirmed.isEmpty)
        #expect(confirmed.contains("getSudoPassword"))
        #expect(confirmed.contains("performPowerAction("))
        #expect(Self.callers(of: "confirmPowerAction", in: code) == 1)
        // Reached from the confirmed route and from the password sheet, which only opens after it.
        #expect(Self.callers(of: "performPowerAction", in: code) == 2)
        #expect(code.contains(".confirmationDialog("))
        #expect(code.contains("role: .destructive"))
    }

    // MARK: Services (ServiceDetailView)

    @Test
    func serviceTapConfirmsDestructiveActionsOnTheNormalRoute() throws {
        let code = try Self.code("Nodex/UI/Screens/Services/ServicesView.swift")
        let tap = Self.functionBody(code, "handleActionTap")
        #expect(!tap.isEmpty)
        #expect(tap.contains("ActionConfirmationPolicy.service("))
        #expect(!tap.contains("performAction("))
        #expect(!tap.contains("getSudoPassword"))
        let begin = Self.functionBody(code, "beginAction")
        #expect(!begin.isEmpty)
        #expect(begin.contains("performAction("))
        // Callers of beginAction: the tap (non-destructive branch), the Shortcut dialog (non-destructive
        // only) and the destructive confirmation.
        #expect(Self.callers(of: "beginAction", in: code) == 3)
        #expect(Self.callers(of: "performAction", in: code) == 3)  // begin, sudo prompt sheet, nothing else
        #expect(code.contains("role: .destructive"))
    }

    // MARK: Containers (DockerContainerDetailView)

    @Test
    func containerTapConfirmsStopRestartAndRemove() throws {
        let code = try Self.code("Nodex/UI/Screens/Docker/DockerView.swift")
        let row = Self.functionBody(code, "actionRow")
        #expect(!row.isEmpty)
        #expect(row.contains("requestAction("))
        #expect(!row.contains("runAction("))
        // The gate: runAction appears in it only after the policy decided there is nothing to confirm.
        let request = Self.functionBody(code, "requestAction")
        let policyAt = request.range(of: "ActionConfirmationPolicy.container(")
        let runAt = request.range(of: "runAction(")
        #expect(policyAt != nil && runAt != nil)
        if let policyAt, let runAt {
            #expect(policyAt.lowerBound < runAt.lowerBound)
            #expect(request[policyAt.upperBound..<runAt.lowerBound].contains("} else {"))
        }
        #expect(Self.occurrences(request, "runAction(") == 1)
        // Other runAction callers: the confirmation's destructive button and the Shortcut dialog
        // (which only ever holds start).
        #expect(Self.callers(of: "runAction", in: code) == 3)
        #expect(code.contains(".destructive(Text("))
    }

    // MARK: History

    @Test
    func clearHistoryConfirmsBeforeClearing() throws {
        let code = try Self.code("Nodex/UI/Screens/History/HistoryView.swift")
        #expect(code.contains("ActionConfirmationPolicy.clearHistory("))
        #expect(Self.occurrences(code, "metricsStore.clearRecords(") == 1)
        let request = Self.functionBody(code, "requestClearHistory")
        #expect(!request.isEmpty)
        #expect(!request.contains("clearRecords("))
        #expect(code.contains(".confirmationDialog("))
        // The only clearRecords call sits inside the confirmation's destructive button.
        guard let dialog = code.range(of: ".confirmationDialog("),
            let clear = code.range(of: "metricsStore.clearRecords(")
        else { Issue.record("missing dialog or clear call"); return }
        #expect(clear.lowerBound > dialog.lowerBound)
        let between = String(code[dialog.lowerBound..<clear.lowerBound])
        #expect(between.contains("role: .destructive"))
    }
}
