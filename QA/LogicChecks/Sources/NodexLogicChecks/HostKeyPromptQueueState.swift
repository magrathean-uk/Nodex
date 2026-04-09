import Foundation

public struct PromptEnvelope: Equatable, Identifiable {
    public let id: UUID
    public let host: String

    public init(id: UUID = UUID(), host: String) {
        self.id = id
        self.host = host
    }
}

public struct HostKeyPromptQueueState {
    public private(set) var activePrompt: PromptEnvelope?
    public private(set) var queuedPrompts: [PromptEnvelope] = []

    public init() {}

    public mutating func enqueue(_ prompt: PromptEnvelope) {
        if activePrompt == nil {
            activePrompt = prompt
        } else {
            queuedPrompts.append(prompt)
        }
    }

    public mutating func respond(to id: UUID) {
        if activePrompt?.id == id {
            activePrompt = nil
            advancePromptQueueIfNeeded()
            return
        }

        if let queuedIndex = queuedPrompts.firstIndex(where: { $0.id == id }) {
            queuedPrompts.remove(at: queuedIndex)
        }
    }

    public mutating func advancePromptQueueIfNeeded() {
        guard activePrompt == nil, !queuedPrompts.isEmpty else { return }
        activePrompt = queuedPrompts.removeFirst()
    }
}
