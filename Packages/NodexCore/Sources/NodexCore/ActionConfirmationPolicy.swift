import Foundation

/// Text for a confirmation dialog: the title and message name the server and the target.
public struct ActionConfirmation: Equatable, Sendable {
    public let title: String
    public let message: String
    public let confirmLabel: String

    public init(title: String, message: String, confirmLabel: String) {
        self.title = title
        self.message = message
        self.confirmLabel = confirmLabel
    }
}

/// Which destructive actions must be confirmed before they run, and the wording of the dialog.
/// Every view asks here, so coverage and wording live in one place. A `nil` result means the
/// action stays one tap. Actions are passed by their raw value (the app's own enums); an action
/// this policy does not know confirms, never runs silently.
public enum ActionConfirmationPolicy {
    private static func serverName(_ server: String) -> String {
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "this server" : trimmed
    }

    /// Reboot, shutdown and power off always confirm, whether or not a sudo password is saved.
    public static func power(action: String, server: String) -> ActionConfirmation {
        let server = serverName(server)
        switch action {
        case "reboot":
            return ActionConfirmation(
                title: "Reboot \(server)?",
                message: "\(server) restarts now and Nodex loses its connection until it is back.",
                confirmLabel: "Reboot")
        case "shutdown":
            return ActionConfirmation(
                title: "Shut down \(server)?",
                message: "\(server) shuts down in about a minute and stays off until someone starts it.",
                confirmLabel: "Shut Down")
        case "poweroff":
            return ActionConfirmation(
                title: "Power off \(server)?",
                message: "\(server) powers off now and stays off until someone starts it.",
                confirmLabel: "Power Off")
        default:
            return ActionConfirmation(
                title: "Run \(action) on \(server)?",
                message: "This runs a power action on \(server) and cannot be undone.",
                confirmLabel: "Run")
        }
    }

    /// Stop and disable confirm; start, enable, restart and status stay one tap.
    public static func service(action: String, service: String, server: String) -> ActionConfirmation? {
        let server = serverName(server)
        switch action {
        case "start", "enable", "restart", "status":
            return nil
        case "stop":
            return ActionConfirmation(
                title: "Stop \(service) on \(server)?",
                message: "This stops \(service) on \(server). Anything that depends on it stops working until it is started again.",
                confirmLabel: "Stop")
        case "disable":
            return ActionConfirmation(
                title: "Disable \(service) on \(server)?",
                message: "This disables \(service) on \(server), so it no longer starts at boot.",
                confirmLabel: "Disable")
        default:
            return ActionConfirmation(
                title: "Run \(action) on \(service) on \(server)?",
                message: "This runs \(action) for \(service) on \(server).",
                confirmLabel: "Run")
        }
    }

    /// Stop, restart and force remove confirm; start stays one tap.
    public static func container(
        action: DockerCommandAction, container: String, server: String
    ) -> ActionConfirmation? {
        let server = serverName(server)
        switch action {
        case .start:
            return nil
        case .stop:
            return ActionConfirmation(
                title: "Stop \(container) on \(server)?",
                message: "This stops container \(container) on \(server).",
                confirmLabel: "Stop")
        case .restart:
            return ActionConfirmation(
                title: "Restart \(container) on \(server)?",
                message: "This restarts container \(container) on \(server) and interrupts what it is serving.",
                confirmLabel: "Restart")
        case .removeForce:
            return ActionConfirmation(
                title: "Remove \(container) on \(server)?",
                message: "This permanently deletes container \(container) on \(server).",
                confirmLabel: "Remove")
        }
    }

    /// Where a tap or a Shortcut lands, decided before anything is shown or run: the paywall comes first
    /// (no confirmation, password lookup or sheet for a free user), then the confirmation, then the action.
    public enum Route: Equatable, Sendable {
        case paywall
        case confirm(ActionConfirmation)
        case run
    }

    /// `savedServer` is the profile the command runs on, never the unsaved form.
    public static func powerRoute(entitled: Bool, action: String, savedServer: String) -> Route {
        entitled ? .confirm(power(action: action, server: savedServer)) : .paywall
    }

    public static func serviceRoute(entitled: Bool, action: String, service: String, server: String) -> Route {
        guard entitled else { return .paywall }
        return self.service(action: action, service: service, server: server).map(Route.confirm) ?? .run
    }

    public static func containerRoute(
        entitled: Bool, action: DockerCommandAction, container: String, server: String
    ) -> Route {
        guard entitled else { return .paywall }
        return self.container(action: action, container: container, server: server).map(Route.confirm) ?? .run
    }

    public static func clearHistory(server: String) -> ActionConfirmation {
        let server = serverName(server)
        return ActionConfirmation(
            title: "Clear history for \(server)?",
            message: "This deletes every saved metric record for \(server) on this device. It cannot be undone.",
            confirmLabel: "Clear History")
    }
}

extension ActionConfirmationPolicy {
    /// The longest command the dialog shows; a longer one is cut for display only, the sent text is never altered.
    static let snippetDisplayLimit = 200

    /// A send-with-confirmation snippet types its command into the tmux workspace and presses Enter.
    public static func snippet(command: String, server: String) -> ActionConfirmation {
        let server = serverName(server)
        let shown =
            command.count > snippetDisplayLimit ? String(command.prefix(snippetDisplayLimit)) + "…" : command
        return ActionConfirmation(
            title: "Send snippet to \(server)?",
            message: "This types \(shown) into the tmux workspace on \(server) and presses Enter.",
            confirmLabel: "Send")
    }
}

/// A snippet prompt: it holds the snippet and the server it named, so confirming sends exactly that command there.
public struct PendingSnippetRun: Equatable, Sendable {
    public let snippet: QuickCommandSnippet
    public let serverID: UUID
    public let confirmation: ActionConfirmation

    public init(snippet: QuickCommandSnippet, serverID: UUID, serverName: String) {
        self.snippet = snippet
        self.serverID = serverID
        self.confirmation = ActionConfirmationPolicy.snippet(command: snippet.command, server: serverName)
    }

    /// False once the active server is another one: the prompt is dismissed, never confirmed.
    public func isCurrent(shownServerID: UUID) -> Bool { serverID == shownServerID }
}

/// A Clear History prompt: it holds the server it named and clears exactly that one.
public struct PendingClearHistory: Equatable, Sendable {
    public let serverID: UUID
    public let confirmation: ActionConfirmation

    public init(serverID: UUID, serverName: String) {
        self.serverID = serverID
        self.confirmation = ActionConfirmationPolicy.clearHistory(server: serverName)
    }

    /// False once the shown server is another one: the prompt is dismissed, never confirmed.
    public func isCurrent(shownServerID: UUID) -> Bool { serverID == shownServerID }
}

/// A power prompt: it holds the server it named (and its action), so confirming can never run on another one.
public struct PendingPowerAction: Equatable, Sendable {
    public let serverID: UUID
    public let action: String
    public let confirmation: ActionConfirmation

    public init(serverID: UUID, action: String, confirmation: ActionConfirmation) {
        self.serverID = serverID
        self.action = action
        self.confirmation = confirmation
    }

    /// False once the active server is another one: the prompt is dismissed, never confirmed.
    public func isCurrent(shownServerID: UUID) -> Bool { serverID == shownServerID }

    public enum ConfirmOutcome: Equatable, Sendable {
        /// The active server changed: run nothing, read no saved password.
        case dismiss
        /// The entitlement lapsed while the prompt was open.
        case paywall
        case proceed
    }

    /// Decided on the confirm tap, before any saved-password read or password sheet.
    public func confirmOutcome(activeServerID: UUID, entitled: Bool) -> ConfirmOutcome {
        guard isCurrent(shownServerID: activeServerID) else { return .dismiss }
        return entitled ? .proceed : .paywall
    }
}

/// The execution-layer rule for a confirmed power action: it runs only on the server whose ID the
/// confirmation captured. `serverPowerAction` asks here when it resolves its target and again just
/// before it sends the command, so no path (direct confirm, saved password, password sheet) can reach
/// another server, whatever happened during an await in between.
public enum PowerExecutionGuard {
    public static let refusal = "The active server changed. Nothing was sent."

    public static func allows(expected: UUID, active: UUID) -> Bool { expected == active }
}
