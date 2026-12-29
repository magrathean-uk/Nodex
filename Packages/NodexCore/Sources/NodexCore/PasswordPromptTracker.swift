import Foundation

/// Which answer to a password prompt may be shown, and when. An attempt can take long enough for the user to switch
/// the server or to open the prompt again, and its error then says nothing about what is on screen.
public struct PasswordPromptTracker: Equatable, Sendable {
    /// One password that was sent.
    public struct Attempt: Equatable, Sendable {
        /// Which selection of a server it was typed under; A, then B, then A again are three.
        fileprivate let selection: Int
        fileprivate let number: Int
    }

    /// What went wrong with the newest attempt.
    public private(set) var message: String?
    private var number = 0
    private var isOpen = false
    /// An answer that came while the prompt was open again; it waits, because the user may send another password.
    private var waiting: Answer?

    private struct Answer: Equatable, Sendable { var message: String? }

    public init() {}

    /// The prompt opens, also again. The message stays as it is until the prompt is closed.
    public mutating func open() {
        isOpen = true
    }

    /// The prompt closed without a password: what the last one came to can be said now.
    public mutating func cancel() {
        isOpen = false
        if let waiting { message = waiting.message }
        waiting = nil
    }

    /// Another server was selected: message and attempts belong to the one before.
    public mutating func reset() {
        number += 1
        message = nil
        waiting = nil
        isOpen = false
    }

    public mutating func begin(selection: Int) -> Attempt {
        number += 1
        message = nil
        waiting = nil
        isOpen = false
        return Attempt(selection: selection, number: number)
    }

    /// `message` is nil when the password was accepted. `selection` is the one of now.
    public mutating func finish(_ attempt: Attempt, message: String?, selection: Int) {
        guard attempt.number == number, attempt.selection == selection else { return }
        if isOpen { waiting = Answer(message: message) } else { self.message = message }
    }
}
