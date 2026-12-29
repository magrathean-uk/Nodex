import Foundation
import Testing

@testable import NodexCore

struct PasswordPromptTrackerTests {
    @Test func theNewestAttemptSaysWhatWentWrong() {
        var prompt = PasswordPromptTracker()
        prompt.open()
        let wrong = prompt.begin(selection: 1)
        prompt.finish(wrong, message: "wrong", selection: 1)
        #expect(prompt.message == "wrong")
        prompt.open()
        #expect(prompt.message == "wrong", "it stays readable until another password is sent")
        let right = prompt.begin(selection: 1)
        #expect(prompt.message == nil)
        prompt.finish(right, message: nil, selection: 1)
        #expect(prompt.message == nil)
    }

    @Test func aLateErrorStaysWithTheServerItWasTypedFor() {
        var prompt = PasswordPromptTracker()
        prompt.open()
        let late = prompt.begin(selection: 1)
        prompt.reset()
        prompt.finish(late, message: "wrong on A", selection: 2)
        #expect(prompt.message == nil)

        prompt.open()
        let onB = prompt.begin(selection: 2)
        prompt.finish(onB, message: "wrong on B", selection: 2)
        prompt.finish(late, message: "wrong on A", selection: 2)
        #expect(prompt.message == "wrong on B")
    }

    /// From A to B and back to A while the screen was hidden, so that nobody told the tracker.
    @Test func anErrorFromBeforeAnUnseenSwitchIsDropped() {
        var prompt = PasswordPromptTracker()
        let late = prompt.begin(selection: 1)
        prompt.finish(late, message: "wrong on A", selection: 2)
        prompt.finish(late, message: "wrong on A", selection: 3)
        #expect(prompt.message == nil)
    }

    /// The open prompt keeps its message. What came meanwhile shows once it is cancelled, and is gone with a new password.
    @Test func anAnswerDuringAReopenedPromptWaitsForItsEnd() {
        var prompt = PasswordPromptTracker()
        let first = prompt.begin(selection: 1)
        prompt.open()
        prompt.finish(first, message: "first", selection: 1)
        #expect(prompt.message == nil)
        prompt.cancel()
        #expect(prompt.message == "first")

        let second = prompt.begin(selection: 1)
        prompt.open()
        prompt.finish(second, message: "second", selection: 1)
        let third = prompt.begin(selection: 1)
        #expect(prompt.message == nil)
        prompt.finish(second, message: "second", selection: 1)
        prompt.finish(third, message: nil, selection: 1)
        prompt.open()
        prompt.cancel()
        #expect(prompt.message == nil)

        let fourth = prompt.begin(selection: 1)
        prompt.open()
        prompt.finish(fourth, message: "fourth", selection: 1)
        prompt.reset()
        prompt.cancel()
        #expect(prompt.message == nil, "a switch of the server takes the waiting answer as well")
    }

    @Test func attemptsThatEndInTheWrongOrderShowTheNewest() {
        var prompt = PasswordPromptTracker()
        let first = prompt.begin(selection: 1)
        let second = prompt.begin(selection: 1)
        prompt.finish(second, message: "second", selection: 1)
        prompt.finish(first, message: nil, selection: 1)
        #expect(prompt.message == "second")
    }
}
