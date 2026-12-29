/// The text of a command field. It counts edits, because equal text does not show that nobody typed since a send:
/// the same command can be typed again, and `String` compares canonically, so `==` misses a change of bytes.
public struct CommandDraft: Equatable, Sendable {
    private var typed = ""
    private var edits = 0

    public init() {}

    /// Bound to the field. SwiftUI also writes back the text that is already there, which is no edit.
    public var text: String {
        get { typed }
        set {
            guard !newValue.utf8.elementsEqual(typed.utf8) else { return }
            typed = newValue
            edits += 1
        }
    }

    /// Empties the field after `sent`, a copy taken when the send began, has arrived. A newer draft stays.
    public mutating func clear(afterSending sent: CommandDraft) {
        guard edits == sent.edits else { return }
        text = ""
    }
}
