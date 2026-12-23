import Foundation
import Testing

@testable import NodexCore

struct SudoPasswordMemoryTests {
    private let server = "ops@a.example"

    /// The saved password was rejected, and then a typing error as well: the saved one is still not sent by itself.
    @Test func everyRejectedPasswordStaysRejected() {
        var memory = SudoPasswordMemory<String>()
        memory.reject("saved", for: server)
        memory.reject("typo", for: server)
        #expect(memory.wasRejected("saved", for: server))
        #expect(!memory.maySend("saved", typed: false, to: server))
        #expect(!memory.maySend("typo", typed: false, to: server))
        #expect(memory.maySend("other", typed: false, to: server))
        #expect(memory.maySend("saved", typed: false, to: "ops@b.example"))
    }

    @Test func aTypedPasswordIsAlwaysTried() {
        var memory = SudoPasswordMemory<String>()
        memory.reject("saved", for: server)
        #expect(memory.maySend("saved", typed: true, to: server))
    }

    @Test func anAcceptedPasswordClearsOnlyItsOwnRejection() {
        var memory = SudoPasswordMemory<String>()
        memory.reject("one", for: server)
        memory.reject("two", for: server)
        memory.accept("two", for: server, since: memory.moment(of: server))
        #expect(memory.acceptedPassword(for: server) == "two")
        #expect(!memory.wasRejected("two", for: server))
        #expect(memory.wasRejected("one", for: server))
    }

    /// A reconnect ends what was kept for the connection, not what sudo said.
    @Test func aConnectionThatEndsKeepsTheRejections() {
        var memory = SudoPasswordMemory<String>()
        memory.accept("good", for: server, since: memory.moment(of: server))
        memory.reject("saved", for: server)
        memory.connectionEnded(for: server)
        #expect(memory.acceptedPassword(for: server) == nil)
        #expect(memory.wasRejected("saved", for: server))
    }

    @Test func changedCredentialsForgetEverything() {
        var memory = SudoPasswordMemory<String>()
        memory.accept("good", for: server, since: memory.moment(of: server))
        memory.reject("saved", for: server)
        memory.credentialsChanged(for: server)
        #expect(memory.acceptedPassword(for: server) == nil)
        #expect(!memory.wasRejected("saved", for: server))
    }

    /// Sudo's answer can come after the user cleared the password or disconnected.
    @Test func aLateAcceptanceIsNotKept() {
        var cleared = SudoPasswordMemory<String>()
        let beforeClear = cleared.moment(of: server)
        cleared.credentialsChanged(for: server)
        cleared.accept("old", for: server, since: beforeClear)
        #expect(cleared.acceptedPassword(for: server) == nil)

        var disconnected = SudoPasswordMemory<String>()
        let beforeDisconnect = disconnected.moment(of: server)
        disconnected.connectionEnded(for: server)
        disconnected.accept("old", for: server, since: beforeDisconnect)
        #expect(disconnected.acceptedPassword(for: server) == nil)
    }

    @Test func aRejectedPasswordLeavesTheSessionButAnotherOneDoesNot() {
        var memory = SudoPasswordMemory<String>()
        memory.accept("caf\u{e9}", for: server, since: memory.moment(of: server))
        // The same text in another spelling is another password.
        memory.reject("cafe\u{301}", for: server)
        #expect(memory.acceptedPassword(for: server) == "caf\u{e9}")
        #expect(!memory.wasRejected("caf\u{e9}", for: server))
        memory.reject("caf\u{e9}", for: server)
        #expect(memory.acceptedPassword(for: server) == nil)
    }

    @Test func anEmptyPasswordIsNeverRemembered() {
        var memory = SudoPasswordMemory<String>()
        memory.reject("", for: server)
        #expect(memory.maySend("", typed: false, to: server))
        memory.accept("", for: server, since: memory.moment(of: server))
        #expect(memory.acceptedPassword(for: server) == nil)
    }

    @Test func everyEventMovesTheMoment() {
        var memory = SudoPasswordMemory<String>()
        let start = memory.moment(of: server)
        memory.reject("wrong", for: server)
        #expect(memory.moment(of: server) == start, "a rejection unlocks no terminal")
        memory.accept("good", for: server, since: start)
        #expect(memory.moment(of: server).unlocks != start.unlocks)
        memory.connectionEnded(for: server)
        #expect(memory.moment(of: server).connection != start.connection)
        #expect(memory.moment(of: "ops@b.example") == start)
    }
}
