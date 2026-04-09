import Foundation
import Testing
@testable import NodexLogicChecks

struct HostKeyPromptQueueTests {
    @Test func firstPromptBecomesActiveAndNextPromptQueues() {
        var state = HostKeyPromptQueueState()
        let first = PromptEnvelope(host: "alpha")
        let second = PromptEnvelope(host: "beta")

        state.enqueue(first)
        state.enqueue(second)

        #expect(state.activePrompt == first)
        #expect(state.queuedPrompts == [second])
    }

    @Test func respondingToActivePromptAdvancesQueueFIFO() {
        var state = HostKeyPromptQueueState()
        let first = PromptEnvelope(host: "alpha")
        let second = PromptEnvelope(host: "beta")
        let third = PromptEnvelope(host: "gamma")

        state.enqueue(first)
        state.enqueue(second)
        state.enqueue(third)
        state.respond(to: first.id)

        #expect(state.activePrompt == second)
        #expect(state.queuedPrompts == [third])
    }

    @Test func respondingToQueuedPromptRemovesOnlyThatEntry() {
        var state = HostKeyPromptQueueState()
        let first = PromptEnvelope(host: "alpha")
        let second = PromptEnvelope(host: "beta")
        let third = PromptEnvelope(host: "gamma")

        state.enqueue(first)
        state.enqueue(second)
        state.enqueue(third)
        state.respond(to: second.id)

        #expect(state.activePrompt == first)
        #expect(state.queuedPrompts == [third])
    }
}
