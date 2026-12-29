import Foundation

/// Which answer to a password prompt may still be shown. An attempt can take long enough for the user to switch the
/// server or to open the prompt again, and its error then says nothing about what is on screen.
public struct PasswordPromptTracker: Equatable, Sendable {
    /// One password that was sent, for the server it was typed for.
    public struct Attempt: Equatable, Sendable {
        public let serverID: UUID
        fileprivate let number: Int
    }

    /// What went wrong with the newest attempt.
    public private(set) var message: String?
    private var number = 0

    public init() {}

    /// The prompt opens, also again: an attempt from before no longer changes the message.
    public mutating func open() {
        number += 1
    }

    /// Another server was selected: message and attempts belong to the one before.
    public mutating func reset() {
        number += 1
        message = nil
    }

    public mutating func begin(serverID: UUID) -> Attempt {
        number += 1
        message = nil
        return Attempt(serverID: serverID, number: number)
    }

    /// `message` is nil when the password was accepted.
    public mutating func finish(_ attempt: Attempt, message: String?, currentServerID: UUID) {
        guard attempt.number == number, attempt.serverID == currentServerID else { return }
        self.message = message
    }
}
