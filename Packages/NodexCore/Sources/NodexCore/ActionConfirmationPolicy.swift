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

/// Which disruptive actions must be confirmed before they run, and the wording of the dialog.
/// Every view asks here, so coverage and wording live in one place. A `nil` result means the
/// action stays one tap. Actions are passed by their raw value (the app's own enums); an action
/// this policy does not know confirms, never runs silently.
public enum ActionConfirmationPolicy {
    static func serverName(_ server: String) -> String {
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

    /// What a service carries for the user's own access to the server.
    private enum AccessRole {
        /// The SSH service, or a tunnel that many servers are reached through.
        case login
        case network

        /// By unit name, with or without its suffix. A template instance (`sshd@22`) counts as its template.
        init?(service: String) {
            let unit = service.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let base = String(unit.split(separator: "@").first ?? "")
            let name = [".service", ".socket"].first { base.hasSuffix($0) }.map { String(base.dropLast($0.count)) } ?? base
            switch name {
            case "ssh", "sshd", "openssh-server", "dropbear", "tailscaled", "wg-quick":
                self = .login
            case "networkmanager", "systemd-networkd", "networking", "network", "netctl", "wicked", "wickedd", "connman",
                "dhcpcd", "wpa_supplicant", "iwd":
                self = .network
            default:
                return nil
            }
        }
    }

    /// An open session usually survives a stopped SSH service, so the action reports success and the lock-out only
    /// shows at the next login. The prompt has to say it before.
    private static func lockOutWarning(stopping service: String, server: String) -> String? {
        switch AccessRole(service: service) {
        case .login:
            return "Nodex and every other SSH login can lose access to \(server). Starting it again then needs the server's console."
        case .network:
            return "\(server) can lose its network, and with it Nodex and every other SSH login. Starting it again then needs the server's console."
        case nil:
            return nil
        }
    }

    private static func lockOutWarning(disabling service: String, server: String) -> String? {
        AccessRole(service: service).map { _ in
            "After the next boot Nodex and every other SSH login can lose access to \(server). Enabling it again then needs the server's console."
        }
    }

    private static func lockOutWarning(restarting service: String) -> String? {
        AccessRole(service: service).map { _ in
            "If it does not start again, Nodex and every other SSH login lose access, and only the server's console helps."
        }
    }

    private static func message(_ parts: String?...) -> String {
        parts.compactMap { $0 }.joined(separator: " ")
    }

    /// Stop, restart and disable confirm; start, enable and status stay one tap.
    public static func service(action: String, service: String, server: String) -> ActionConfirmation? {
        let server = serverName(server)
        switch action {
        case "start", "enable", "status":
            return nil
        case "stop":
            return ActionConfirmation(
                title: "Stop \(service) on \(server)?",
                message: message(
                    "This stops \(service) on \(server). Anything that depends on it stops working until it is started again.",
                    lockOutWarning(stopping: service, server: server)),
                confirmLabel: "Stop")
        case "restart":
            return ActionConfirmation(
                title: "Restart \(service) on \(server)?",
                message: message(
                    "This restarts \(service) on \(server) and interrupts what it is serving.",
                    lockOutWarning(restarting: service)),
                confirmLabel: "Restart")
        case "disable":
            return ActionConfirmation(
                title: "Disable \(service) on \(server)?",
                message: message(
                    "This disables \(service) on \(server), so it no longer starts at boot.",
                    lockOutWarning(disabling: service, server: server)),
                confirmLabel: "Disable")
        default:
            return ActionConfirmation(
                title: "Run \(action) on \(service) on \(server)?",
                message: "This runs \(action) for \(service) on \(server).",
                confirmLabel: "Run")
        }
    }

    /// Stop, restart and remove confirm; start and resume stay one tap.
    public static func container(
        action: DockerCommandAction, container: String, server: String
    ) -> ActionConfirmation? {
        let server = serverName(server)
        switch action {
        case .start, .unpause:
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
        case .remove:
            return ActionConfirmation(
                title: "Remove \(container) on \(server)?",
                message: "This permanently deletes container \(container) on \(server). Nothing is deleted if it has started again.",
                confirmLabel: "Remove")
        }
    }

    /// Whether a tap or Shortcut needs a safety confirmation before running the action.
    public enum Route: Equatable, Sendable {
        case confirm(ActionConfirmation)
        case run
    }

    /// `savedServer` is the profile the command runs on, never the unsaved form.
    public static func powerRoute(action: String, savedServer: String) -> Route {
        .confirm(power(action: action, server: savedServer))
    }

    public static func serviceRoute(action: String, service: String, server: String) -> Route {
        return self.service(action: action, service: service, server: server).map(Route.confirm) ?? .run
    }

    public static func containerRoute(action: DockerCommandAction, container: String, server: String) -> Route {
        return self.container(action: action, container: container, server: server).map(Route.confirm) ?? .run
    }

    /// For an action that a tap runs at once. A Shortcut may have just switched servers, so its dialog names the
    /// server as well. `action` is the action's name on its button.
    public static func shortcut(action: String, target: String, server: String) -> ActionConfirmation {
        let server = serverName(server)
        let question = action == "Status" ? "Check the status of" : action
        return ActionConfirmation(
            title: "\(question) \(target) on \(server)?",
            message: "A Shortcut asked for this on \(server). Nothing has been sent yet.",
            confirmLabel: action == "Status" ? "Check" : action)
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
    public let serverName: String
    public let confirmation: ActionConfirmation

    public init(snippet: QuickCommandSnippet, serverID: UUID, serverName: String) {
        self.snippet = snippet
        self.serverID = serverID
        self.serverName = serverName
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
        case proceed
    }

    /// Decided on the confirm tap, before any saved-password read or password sheet.
    public func confirmOutcome(activeServerID: UUID) -> ConfirmOutcome {
        isCurrent(shownServerID: activeServerID) ? .proceed : .dismiss
    }
}

/// The execution-layer rule for a confirmed action: it runs only on the server whose ID the confirmation captured.
/// The function that sends the command reads the active server once, asks here, and sends to the server it asked
/// about, so no path (direct confirm, saved password, password sheet) can reach another one.
public enum PowerExecutionGuard {
    public static let refusal = "The active server changed. Nothing was sent."

    public static func allows(expected: UUID, active: UUID) -> Bool { expected == active }
}
