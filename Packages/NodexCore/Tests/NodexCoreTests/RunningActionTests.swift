import Foundation
import Testing

@testable import NodexCore

struct RunningActionTests {
    private func restart(on server: UUID, _ unit: String = "postgresql.service") -> RunningAction {
        RunningAction(
            serverID: server, action: "restart", target: unit, title: "Restart \(unit)")
    }

    /// The first action can take minutes. A second one is refused, whatever its kind, and the text names the first.
    @Test func aSecondActionOnTheServerIsRefused() {
        var running = RunningActions()
        let server = UUID()
        let first = restart(on: server)
        #expect(running.begin(first) == nil)
        let reboot = RunningAction(serverID: server, action: "reboot", target: "db", title: "Reboot")
        let blocking = running.begin(reboot)
        #expect(blocking == first)
        #expect(
            blocking?.refusal
                == "Nothing was sent: Restart postgresql.service is still running on this server. Try again when it has ended."
        )
        #expect(running.action(on: server) == first)
    }

    @Test func anotherServerIsNotAffected() {
        var running = RunningActions()
        #expect(running.begin(restart(on: UUID())) == nil)
        #expect(running.begin(restart(on: UUID())) == nil)
    }

    @Test func theNextActionStartsOnceTheOutcomeIsKnown() {
        var running = RunningActions()
        let server = UUID()
        let first = restart(on: server)
        #expect(running.begin(first) == nil)
        running.end(first)
        #expect(running.action(on: server) == nil)
        #expect(running.begin(restart(on: server)) == nil)
    }

    /// The first action's answer is lost with the connection. When it reports that at last, a newer one runs.
    @Test func aLateEndLeavesTheNewerActionAlone() {
        var running = RunningActions()
        let server = UUID()
        let first = restart(on: server)
        let second = restart(on: server, "nginx.service")
        #expect(running.begin(first) == nil)
        running.connectionEnded(on: server)
        #expect(running.action(on: server) == nil)
        #expect(running.begin(second) == nil)
        running.end(first)
        #expect(running.action(on: server) == second)
    }

    /// The user repeats the same action on a new connection. Server, action and target are equal then, so only the
    /// ID tells the late end of the first from the end of the second.
    @Test func aLateEndLeavesARepeatOfTheSameActionAlone() {
        var running = RunningActions()
        let server = UUID()
        let first = restart(on: server)
        let second = restart(on: server)
        #expect(running.begin(first) == nil)
        running.connectionEnded(on: server)
        #expect(running.begin(second) == nil)
        running.end(first)
        #expect(running.action(on: server)?.id == second.id)
        #expect(running.begin(restart(on: server))?.id == second.id)
        running.end(second)
        #expect(running.action(on: server) == nil)
        #expect(running.begin(restart(on: server)) == nil)
    }

    @Test func theScreenSaysWhatRunsAndSinceWhen() {
        let action = restart(on: UUID())
        #expect(action.statusTitle == "Restart postgresql.service is running")
        #expect(action.statusText(startTime: "14:05").hasPrefix("Started at 14:05."))
    }

    @Test func onlyAFailedSudoWriteLeavesTheSignInComplete() {
        #expect(ServerCredentialProblem.allCases.filter { !$0.keepsEarlierSignIn } == [.sudoWriteFailed])
    }
}
