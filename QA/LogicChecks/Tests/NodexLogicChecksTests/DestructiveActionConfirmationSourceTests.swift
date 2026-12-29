import Foundation
import Testing

@testable import NodexLogicChecks

/// Issue #13: destructive taps reach their action only through a confirmation built by
/// NodexCore's ActionConfirmationPolicy. Checks read the real view sources with comments and
/// string literals blanked, so a commented-out call or a call named in a string cannot satisfy them.
struct DestructiveActionConfirmationSourceTests {
    private static func code(_ path: String) throws -> String {
        stripCommentsAndStrings(try SourceHarness.text(path))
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
        SourceScan.block(after: "func \(name)(", in: code)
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

    /// True when the (comment- and string-stripped) code matches the regular expression.
    private static func matches(_ code: String, _ pattern: String) -> Bool {
        code.range(of: pattern, options: .regularExpression) != nil
    }

    /// The text of one `case` arm of a switch: from the label to the next `case` (or the end).
    private static func arm(_ code: String, _ label: String) -> String {
        guard let start = code.range(of: label) else { return "" }
        let rest = code[start.upperBound...]
        let end = rest.range(of: "case .")?.lowerBound ?? rest.endIndex
        return String(rest[..<end])
    }

    // MARK: Power (ServerDetailView)

    @Test
    func powerTapConfirmsBeforeUsingASavedSudoPassword() throws {
        let code = try Self.code("Nodex/UI/Screens/Settings/ServerDetailView.swift")
        let tap = Self.functionBody(code, "handlePowerActionTap")
        #expect(!tap.isEmpty)
        #expect(tap.contains("ActionConfirmationPolicy.powerRoute("))
        #expect(!tap.contains("entitled") && !tap.contains("paywall"))
        // Names the saved profile the command runs on, never the unsaved form.
        #expect(tap.contains("savedServer: settings.powerTargetName"))
        #expect(!tap.contains("workingServer"))
        #expect(Self.arm(tap, "case .confirm(").contains("pendingPowerConfirmation = "))
        #expect(!tap.contains("performPowerAction("))
        #expect(!tap.contains("getSudoPassword"))
        // The tap asks first, and the saved password is read and the action run only after confirming.
        #expect(Self.callers(of: "handlePowerActionTap", in: code) == 1)
        let confirmed = Self.functionBody(code, "confirmPowerAction")
        #expect(confirmed.contains("getSudoPassword"))
        #expect(confirmed.contains("performPowerAction("))
        #expect(Self.callers(of: "confirmPowerAction", in: code) == 1)
        // The prompt captures the server ID with the name; confirming re-checks the ID first.
        #expect(Self.arm(tap, "case .confirm(").contains("PendingPowerAction("))
        #expect(Self.arm(tap, "case .confirm(").contains("serverID: settings.powerTargetID"))
        #expect(confirmed.contains("activeServerID: settings.powerTargetID"))
        #expect(!confirmed.contains("entitled") && !confirmed.contains("paywall"))
        // A dismissed prompt leaves the function there, before the action is selected, a password read or anything sent.
        #expect(Self.matches(Self.arm(confirmed, "case .dismiss:"), #"^\s*pendingPowerConfirmation = nil\s*return\s*$"#))
        let gate = try #require(confirmed.range(of: "confirmOutcome("))
        let exit = try #require(confirmed.range(of: "return", range: gate.upperBound..<confirmed.endIndex))
        for step in ["selectedPowerAction = confirmed", "getSudoPassword", "performPowerAction(", "showPowerActionAlert = true"] {
            let first = try #require(confirmed.range(of: step), "\(step)")
            #expect(exit.upperBound < first.lowerBound, "\(step)")
        }
        // A saved password sends once and does nothing else. The sheet opens only without one, inside the else block,
        // which ends the function: open after a send as well, it would let the user send a second time.
        #expect(Self.occurrences(confirmed, "performPowerAction(") == 1)
        #expect(Self.occurrences(confirmed, "showPowerActionAlert = true") == 1)
        #expect(Self.matches(confirmed, #"if let saved = await settings\.getSudoPassword\(\) \{\s*performPowerAction\([^(){}]*\)\s*\} else \{[^{}]*\{[^{}]*showPowerActionAlert = true[^{}]*\}\s*\}\s*\}\s*$"#))
        #expect(code.contains(".sheet(isPresented: $showPowerActionAlert)"))
        // An active-server change while the prompt is open dismisses it.
        #expect(Self.matches(code, #"onChange\(of: settings\.powerTargetID\)[^}]*isCurrent\(shownServerID:[^}]*pendingPowerConfirmation = nil"#))
        // Reached from the confirmed route and from the password sheet, which only opens after it.
        #expect(Self.callers(of: "performPowerAction", in: code) == 2)
        #expect(code.contains(".confirmationDialog("))
        #expect(code.contains("role: .destructive"))
        #expect(!code.contains("PaywallView") && !code.contains("SubscriptionManager"))
    }

    /// D55: the captured server ID reaches serverPowerAction on every path, the sheet holds the confirmation (not just
    /// the action) and closes when the active server changes, and the execution layer checks the ID before it sends.
    @Test
    func powerExecutionIsBoundToTheCapturedServerOnEveryPath() throws {
        let view = try Self.code("Nodex/UI/Screens/Settings/ServerDetailView.swift")
        #expect(Self.occurrences(view, ".serverPowerAction(") == 1)
        let perform = Self.functionBody(view, "performPowerAction")
        #expect(perform.contains("expectedServerID: confirmed.pending.serverID"))
        #expect(Self.matches(view, #"selectedPowerAction: PendingPowerConfirmation\?"#))
        // Both entry points (saved password, password sheet) pass the confirmation itself, never a bare action.
        #expect(Self.occurrences(view, "performPowerAction(confirmed,") == 2)
        #expect(Self.matches(view, #"onChange\(of: settings\.powerTargetID\)[\s\S]*?if let open = selectedPowerAction, !open\.pending\.isCurrent\(shownServerID: activeID\)\s*\{[^}]*showPowerActionAlert = false[^}]*selectedPowerAction = nil"#))
        // A sudo retry prompt never reopens for a server that is no longer active.
        #expect(Self.matches(perform, #"if asksForPassword\s*&&\s*confirmed\.pending\.isCurrent\(shownServerID:"#))
        // Only sudo's own reason opens it, never words in an error text.
        #expect(Self.matches(perform, #"asksForPassword = !passwordIsTyped && SudoPasswordPolicy\.passwordCanHelp\(failure\)"#))

        Self.expectOneServer(
            for: "serverPowerAction", in: try Self.code("Nodex/App/AppViewModel+Services.swift"))
    }

    /// The function reads the active server once, checks it before anything else happens and sends to that same one,
    /// so no suspension in between can redirect the command.
    private static func expectOneServer(for name: String, in code: String) {
        let body = functionBody(code, name)
        let guardCall = "PowerExecutionGuard.allows(expected: expectedServerID, active: host.id)"
        #expect(occurrences(body, "let host = hostConfig") == 1, "\(name)")
        #expect(occurrences(body, guardCall) == 1, "\(name)")
        guard let read = body.range(of: "let host = hostConfig"), let check = body.range(of: guardCall),
            let demo = body.range(of: "if isDemoMode"), let send = body.range(of: "sshClient.execute(")
        else {
            Issue.record("\(name) must read the server, check it, and only then reach its demo path or its send")
            return
        }
        #expect(read.lowerBound < check.lowerBound && check.lowerBound < demo.lowerBound, "\(name)")
        #expect(demo.lowerBound < send.lowerBound, "\(name)")
        #expect(!body[..<check.lowerBound].contains("await"), "\(name)")
        #expect(matches(String(body[send.lowerBound...].prefix(80)), #"execute\(\s*on: host,"#), "\(name)")
        #expect(!body[check.lowerBound..<send.lowerBound].contains("hostConfig"), "\(name)")
    }

    /// Issue #26 item 33 (D87): a confirmed service action runs only on the server captured when the confirmation was
    /// created (on a tap, a Shortcut or the sudo sheet), and the execution layer checks it before it sends. The
    /// detail holds the server it was opened for, so a tap never takes the one selected meanwhile.
    @Test
    func serviceExecutionIsBoundToTheCapturedServer() throws {
        let view = try Self.code("Nodex/UI/Screens/Services/ServicesView.swift")
        let tap = Self.functionBody(view, "handleActionTap")
        #expect(view.contains("let serverID: UUID\n") && !tap.contains("hostConfig"))
        #expect(view.contains("guard !isSelected else { return }"))
        #expect(view.contains("ServiceDetailView(service: route.service, serverID: route.serverID)"))
        #expect(Self.arm(tap, "case .confirm(").contains("serverID: serverID"))
        #expect(Self.arm(tap, "case .run:").contains("beginAction(action, serverID: serverID)"))
        #expect(Self.matches(view, #"case \.run:\s*shortcutActionConfirmation = action\s*shortcutConfirmationServerID = serverID"#))
        #expect(view.contains("beginAction(action, serverID: serverID)"))
        #expect(view.contains("beginAction(pending.action, serverID: pending.serverID)"))
        #expect(Self.matches(view, #"let action = selectedAction, let serverID = passwordPromptServerID\s*\{\s*performAction\(action, expectedServerID: serverID,"#))
        #expect(Self.occurrences(view, ".manageService(") == 1)
        let perform = Self.functionBody(view, "performAction")
        #expect(perform.contains("expectedServerID: expectedServerID,"))
        #expect(perform.contains("SudoPasswordPolicy.passwordCanHelp(failure)"))
        #expect(perform.contains("if asksForPassword, isOnSelectedServer {"))

        let services = try Self.code("Nodex/App/AppViewModel+Services.swift")
        Self.expectOneServer(for: "manageService", in: services)
    }

    /// Issue #26 item 33 (D80): a Shortcut route for a container or service is armed only after the switch to its
    /// server, tagged with the selected server, and a route for another server is never acted on.
    @Test
    func shortcutRoutesAreArmedAfterTheServerSwitchAndIgnoredForAnotherServer() throws {
        let root = try Self.code("Nodex/UI/Navigation/RootTabView.swift")
        let consume = Self.functionBody(root, "consumePendingIntentRoute")
        #expect(!consume.contains("pendingServiceRoute") && !consume.contains("pendingContainerRoute"))
        #expect(!consume.contains("pendingSettingsToolRoute"), "the Settings route must not be set before the switch (#35)")
        let performAt = consume.range(of: "performIntentRoute(")
        let armAfter = performAt.flatMap { consume.range(of: "finishIntentRoute(", range: $0.upperBound..<consume.endIndex) }
        #expect(performAt != nil && armAfter != nil, "the routes must be armed after performIntentRoute switches server")
        // A busy refresh must leave the queued route in place instead of consuming it before the switch (#35).
        let busyAt = consume.range(of: "!isToolbarRefreshing")
        let consumeAt = consume.range(of: "NodexIntentRouteStore.consume()")
        #expect(busyAt != nil && consumeAt != nil && busyAt!.lowerBound < consumeAt!.lowerBound)
        let arm = Self.functionBody(root, "finishIntentRoute")
        #expect(arm.contains("IntentRouteOutcome.resolve("))
        #expect(arm.contains("case .armed(let serverID) = outcome"))
        #expect(arm.contains("pendingServiceRoute = .init(") && arm.contains("pendingContainerRoute = .init("))
        #expect(arm.contains("pendingSettingsToolRoute = .init("))
        #expect(Self.occurrences(root, "pendingSettingsToolRoute =") == 1)
        let settings = try Self.code("Nodex/UI/Screens/Settings/SettingsView.swift")
        #expect(Self.functionBody(settings, "consumePendingToolRoute").contains("IntentRouteArming.isCurrent(routeServerID: pending.serverID"))
        #expect(Self.occurrences(root, "pendingServiceRoute =") == 1 && Self.occurrences(root, "pendingContainerRoute =") == 1)
        let guardCall = "IntentRouteArming.isCurrent(routeServerID: pending.serverID, selected: viewModel.selectedServerID)"
        for path in ["Nodex/UI/Screens/Services/ServicesView.swift", "Nodex/UI/Screens/Docker/DockerView.swift"] {
            // Both readers of the pending route (the list that opens the detail and the detail that arms the action).
            #expect(Self.occurrences(try Self.code(path), guardCall) == 2, "\(path)")
        }
    }

    // MARK: Services (ServiceDetailView)

    @Test
    func serviceActionsRemainAvailableAndDestructiveOnesConfirm() throws {
        let code = try Self.code("Nodex/UI/Screens/Services/ServicesView.swift")
        let route = Self.functionBody(code, "serviceRoute")
        #expect(route.contains("ActionConfirmationPolicy.serviceRoute("))
        #expect(!route.contains("entitled") && !route.contains("paywall"))
        let tap = Self.functionBody(code, "handleActionTap")
        #expect(tap.contains("serviceRoute(for: action)"))
        #expect(Self.arm(tap, "case .confirm(").contains("pendingActionConfirmation = "))
        #expect(!Self.arm(tap, "case .confirm(").contains("beginAction("))
        #expect(Self.arm(tap, "case .run:").contains("beginAction("))
        #expect(!tap.contains("performAction("))
        // Shortcut: consumed, then the same route; a confirming action goes through the tap's gate.
        let shortcut = Self.functionBody(code, "armPendingShortcutActionIfNeeded")
        #expect(shortcut.contains("viewModel.pendingServiceRoute = nil"))
        #expect(shortcut.contains("serviceRoute(for: action)"))
        #expect(Self.matches(shortcut, #"case \.confirm:\s*handleActionTap\(action\)"#))
        #expect(Self.matches(shortcut, #"case \.run:\s*shortcutActionConfirmation = action"#))
        #expect(!shortcut.contains("beginAction("))
        // A repeated request on an already-open detail arms again (not only the task keyed by the ID).
        #expect(Self.matches(code, #"onChange\(of: viewModel\.pendingServiceRoute\)\s*\{[^}]*armPendingShortcutActionIfNeeded\(\)"#))
        #expect(Self.callers(of: "armPendingShortcutActionIfNeeded", in: code) == 2)
        #expect(Self.callers(of: "handleActionTap", in: code) >= 2)
        // beginAction: one-tap run, the Shortcut dialog (non-destructive only) and the destructive confirmation.
        #expect(Self.callers(of: "beginAction", in: code) == 3)
        #expect(Self.callers(of: "performAction", in: code) == 3)  // begin, sudo prompt sheet, nothing else
        #expect(code.contains("role: .destructive"))
    }

    // MARK: Containers (DockerContainerDetailView)

    @Test
    func containerTapAndShortcutShareOneGate() throws {
        let code = try Self.code("Nodex/UI/Screens/Docker/DockerView.swift")
        let row = Self.functionBody(code, "actionRow")
        #expect(!row.isEmpty)
        #expect(row.contains("requestAction("))
        #expect(!row.contains("runAction("))
        let route = Self.functionBody(code, "containerRoute")
        #expect(route.contains("ActionConfirmationPolicy.containerRoute("))
        #expect(!route.contains("entitled") && !route.contains("paywall"))
        let request = Self.functionBody(code, "requestAction")
        #expect(request.contains("containerRoute(for: action)"))
        #expect(Self.arm(request, "case .confirm(").contains("pendingDestructiveAction = "))
        #expect(!Self.arm(request, "case .confirm(").contains("runAction("))
        #expect(Self.arm(request, "case .run:").contains("runAction("))
        #expect(Self.occurrences(request, "runAction(") == 1)
        // Shortcut: consumed, then the same route; a confirming action goes through requestAction.
        let shortcut = Self.functionBody(code, "armPendingShortcutActionIfNeeded")
        #expect(shortcut.contains("viewModel.pendingContainerRoute = nil"))
        #expect(shortcut.contains("containerRoute(for: action)"))
        #expect(Self.matches(shortcut, #"case \.confirm:\s*requestAction\(action\)"#))
        #expect(Self.matches(shortcut, #"case \.run:\s*shortcutActionConfirmation = action"#))
        #expect(!shortcut.contains("runAction("))
        #expect(Self.matches(code, #"onChange\(of: viewModel\.pendingContainerRoute\)\s*\{[^}]*armPendingShortcutActionIfNeeded\(\)"#))
        #expect(Self.callers(of: "armPendingShortcutActionIfNeeded", in: code) == 2)
        // Other runAction callers: the confirmation's destructive button and the Shortcut dialog
        // (which only ever holds start).
        #expect(Self.callers(of: "runAction", in: code) == 3)
        #expect(code.contains(".destructive(Text("))
    }

    /// Issue #37: the detail and its confirmation stay bound to the server and container they were opened for.
    @Test
    func dockerDetailAndConfirmationStayBoundToServerAndContainer() throws {
        let code = try Self.code("Nodex/UI/Screens/Docker/DockerView.swift")
        let run = Self.functionBody(code, "runAction")
        #expect(Self.matches(run, #"performDockerAction\(action, containerID: containerID, expectedServerID: serverID\)"#))
        let request = Self.functionBody(code, "requestAction")
        #expect(request.contains("serverID: serverID, containerID: container.id"))
        #expect(code.contains("runAction(request.action, serverID: request.serverID, containerID: request.containerID)"))
        #expect(code.contains("ContainerDetailBinding"))
        #expect(Self.matches(code, #"onChange\(of: binding, initial: true\)[\s\S]{0,200}?pendingDestructiveAction = nil[\s\S]{0,40}?shortcutActionConfirmation = nil"#))
        #expect(code.contains("DockerContainerDetailView(container: container, serverID: viewModel.hostConfig.id)"))
        #expect(code.contains("ContainerActionVerification.outcome("))
        // A confirmation that the change cancels is explained on the list, before the state that proves it is cleared.
        #expect(Self.matches(code, #"reportCancelledConfirmation\(state\)\s*pendingDestructiveAction = nil"#))
        let vm = try Self.code("Nodex/App/AppViewModel+Docker.swift")
        #expect(Self.functionBody(vm, "performDockerAction").contains("PowerExecutionGuard.allows(expected: expectedServerID"))
    }

    /// The outcome of a container password reaches the screen only through `PasswordPromptTracker`, which drops it
    /// after a switch of the server or when the prompt was opened again.
    @Test
    func aLateContainerPasswordErrorPassesTheTracker() throws {
        let code = try Self.code("Nodex/UI/Screens/Docker/DockerView.swift")
        let sheet = Self.functionBody(code, "sudoPasswordSheet")
        #expect(Self.matches(sheet, #"let attempt = sudoPrompt\.begin\(selection: viewModel\.serverSelections\)\s*Task \{"#))
        #expect(Self.matches(sheet, #"let error = await viewModel\.useSudoPasswordForContainers\(password, expectedServerID: server\.id\)\s*sudoPrompt\.finish\(attempt, message: error, selection: viewModel\.serverSelections\)"#))
        #expect(Self.matches(code, #"onChange\(of: viewModel\.selectedServerID\)[^}]*sudoPrompt\.reset\(\)"#))
        #expect(Self.matches(code, #"sudoPrompt\.open\(\)\s*sudoPromptServer = SudoPromptServer\("#))
        #expect(sheet.contains("onCancel: { sudoPrompt.cancel() }"))
        #expect(Self.occurrences(code, "useSudoPasswordForContainers(") == 1)
        let model = try Self.code("Nodex/App/AppViewModel.swift")
        #expect(model.contains("didSet { if selectedServerID != oldValue { serverSelections += 1;"))
    }

    /// Issue #26 items 25, 32, 35, read from the real view sources with comments and strings blanked.
    @Test
    func dockerDetailShowsFailuresAndLogsKeepNewestLoad() throws {
        let code = try Self.code("Nodex/UI/Screens/Docker/DockerView.swift")
        // 25: the result of performDockerAction decides the failure alert and the dismissal after a remove.
        let run = Self.functionBody(code, "runAction")
        #expect(Self.matches(run, #"let result = await viewModel\.performDockerAction\("#))
        #expect(Self.matches(run, #"case \.failure\(let message\), \.sudoRefused\(_, let message\):\s*actionFailure = ActionFailure\("#))
        #expect(Self.matches(run, #"case \.unknown\(let message\):\s*actionFailure = ActionFailure\("#))
        #expect(Self.matches(run, #"if case \.success = result, action == \.remove \{\s*closeDetail\(\)\s*return\s*\}"#))
        #expect(Self.occurrences(run, "closeDetail()") == 1)
        #expect(Self.matches(run, #"guard let lifetime, detailLifetime == lifetime else \{ return \}"#))
        #expect(code.contains(".onDisappear(perform: endDetailLifetime)"))
        #expect(Self.functionBody(code, "endDetailLifetime").contains("actionFollowUp?.cancel()"))
        #expect(Self.matches(code, #"\.alert\(\s*actionFailureTitle,\s*isPresented: Binding\(\s*get: \{ actionFailure != nil \}"#))
        // 32: only the newest load assigns logs and clears loading; refresh is disabled while loading.
        let load = Self.functionBody(code, "loadLogs")
        #expect(Self.matches(load, #"loadGeneration \+= 1\s*let generation = loadGeneration"#))
        #expect(Self.matches(load, #"guard generation == loadGeneration else \{ return \}\s*switch loaded \{"#))
        #expect(Self.occurrences(load, "logs = ") == 2 && Self.matches(load, #"\}\s*isLoading = false\s*$"#))
        #expect(Self.matches(code, #"Task \{ await loadLogs\(\) \}\s*\} label: \{\s*Label\("[^"]*", systemImage: "[^"]*"\)\s*\}\s*\.disabled\(isLoading\)"#))
        // 35: the Shortcut dialog's Remove button is destructive; the other actions are not.
        #expect(Self.matches(code, #"Button\(action\.displayName, role: action == \.remove \? \.destructive : nil\)"#))
    }

    // MARK: History

    @Test
    func clearHistoryConfirmsAndClearsTheServerItNamed() throws {
        let code = try Self.code("Nodex/UI/Screens/History/HistoryView.swift")
        let request = Self.functionBody(code, "requestClearHistory")
        #expect(!request.isEmpty)
        #expect(request.contains("PendingClearHistory(serverID:"))
        #expect(!request.contains("clearRecords("))
        #expect(Self.callers(of: "requestClearHistory", in: code) == 1)
        // The only clearRecords call clears the captured ID, from the dialog's destructive button.
        #expect(Self.occurrences(code, "metricsStore.clearRecords(") == 1)
        #expect(Self.occurrences(code, "metricsStore.clearRecords(for: pending.serverID)") == 1)
        #expect(code.contains(".confirmationDialog("))
        guard let dialog = code.range(of: ".confirmationDialog("),
            let clear = code.range(of: "metricsStore.clearRecords(")
        else { Issue.record("missing dialog or clear call"); return }
        #expect(clear.lowerBound > dialog.lowerBound)
        #expect(code[dialog.lowerBound..<clear.lowerBound].contains("role: .destructive"))
        // A change of the shown server dismisses the prompt.
        #expect(Self.matches(code, #"onChange\(of: viewModel\.hostConfig\.id\)[^}]*isCurrent\(shownServerID:[^}]*pendingClearConfirmation = nil"#))
    }
}
