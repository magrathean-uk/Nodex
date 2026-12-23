import Foundation

/// When an action needs a sudo password, whether the app can use sudo at all, and what a password sheet says.
/// Every prompt asks here, so a root login is treated the same everywhere.
public enum SudoPasswordPolicy {
    /// A root login has the rights already: sudo is never used for it, and there is no password to ask for.
    public static func isRootLogin(_ username: String) -> Bool {
        username.lowercased() == "root"
    }

    public static func needsPassword(username: String, passwordlessSudo: Bool) -> Bool {
        !isRootLogin(username) && !passwordlessSudo
    }

    /// Whether a command can run with root's rights; without them it is sent as the login user.
    public static func canRunPrivileged(username: String, passwordlessSudo: Bool, password: String?) -> Bool {
        !needsPassword(username: username, passwordlessSudo: passwordlessSudo) || password?.isEmpty == false
    }

    /// Whether privileged readings are set up. `savedPassword` is nil for a server that has none saved. A password
    /// that is saved but gone from this device (a restore to another one) counts as not set up, and only then: a
    /// locked device cannot say whether the item exists.
    public static func hasAccess(
        passwordlessSudo: Bool, savedPassword: SecureItemPresence?, journalUsesSudo: Bool
    ) -> Bool {
        if passwordlessSudo { return true }
        guard let savedPassword else { return journalUsesSudo }
        return savedPassword != .absent
    }

    // MARK: - Texts

    public static let missingPasswordNotice = "Saved sudo password is missing. Enter it again."
    public static let journalPasswordNotice =
        "The journal is read with sudo, and sudo needs its password. Enter it under Journal in Alerts."

    public enum PromptReason: Equatable, Sendable {
        case savedPasswordMissing
        case savedPasswordRejected
        /// The password typed earlier in this session no longer works.
        case enteredPasswordRejected
        /// The server is set to passwordless sudo, but sudo asked for a password.
        case notPasswordless
    }

    /// Why the sheet asks, for a user who expects that Nodex already has the password.
    public static func promptNotice(_ reason: PromptReason) -> String {
        switch reason {
        case .savedPasswordMissing:
            return "The saved sudo password is not on this device."
        case .savedPasswordRejected:
            return "The saved sudo password was rejected."
        case .enteredPasswordRejected:
            return "The sudo password entered earlier was rejected."
        case .notPasswordless:
            return "This server is set to passwordless sudo, but sudo asks for a password."
        }
    }

    /// Only a wrong or missing password is helped by asking for one. An account that may not use sudo, or a server
    /// without sudo, gets the plain error.
    public static func passwordCanHelp(_ failure: SudoPrimeFailure) -> Bool {
        failure == .wrongPassword
    }
}
