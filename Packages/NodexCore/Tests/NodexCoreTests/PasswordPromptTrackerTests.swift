import Foundation
import Testing

@testable import NodexCore

struct PasswordPromptTrackerTests {
    private let a = UUID()
    private let b = UUID()

    @Test func theNewestAttemptSaysWhatWentWrong() {
        var prompt = PasswordPromptTracker()
        prompt.open()
        let wrong = prompt.begin(serverID: a)
        prompt.finish(wrong, message: "wrong", currentServerID: a)
        #expect(prompt.message == "wrong")
        prompt.open()
        #expect(prompt.message == "wrong", "it stays readable until another password is sent")
        let right = prompt.begin(serverID: a)
        #expect(prompt.message == nil)
        prompt.finish(right, message: nil, currentServerID: a)
        #expect(prompt.message == nil)
    }

    @Test func aLateErrorStaysWithTheServerItWasTypedFor() {
        var prompt = PasswordPromptTracker()
        prompt.open()
        let late = prompt.begin(serverID: a)
        prompt.reset()
        prompt.finish(late, message: "wrong on A", currentServerID: b)
        #expect(prompt.message == nil)

        prompt.open()
        let onB = prompt.begin(serverID: b)
        prompt.finish(onB, message: "wrong on B", currentServerID: b)
        prompt.finish(late, message: "wrong on A", currentServerID: b)
        #expect(prompt.message == "wrong on B")

        // Back on A: what was sent before the switch is not about the prompt that is open now.
        prompt.reset()
        prompt.finish(late, message: "wrong on A", currentServerID: a)
        #expect(prompt.message == nil)
    }

    /// The selection has changed, and the screen has not heard of it yet.
    @Test func anErrorForAnotherServerThanTheSelectedOneIsDropped() {
        var prompt = PasswordPromptTracker()
        let late = prompt.begin(serverID: a)
        prompt.finish(late, message: "wrong on A", currentServerID: b)
        #expect(prompt.message == nil)
    }

    @Test func aPromptOpenedAgainKeepsItsMessageFromAnEarlierAttempt() {
        var prompt = PasswordPromptTracker()
        let first = prompt.begin(serverID: a)
        prompt.finish(first, message: "first", currentServerID: a)
        let second = prompt.begin(serverID: a)
        prompt.open()
        prompt.finish(second, message: "second", currentServerID: a)
        #expect(prompt.message == nil)

        let third = prompt.begin(serverID: a)
        let fourth = prompt.begin(serverID: a)
        prompt.finish(fourth, message: "fourth", currentServerID: a)
        prompt.finish(third, message: nil, currentServerID: a)
        #expect(prompt.message == "fourth")
    }
}
