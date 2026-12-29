import Foundation
import Testing
@testable import NodexCore

struct FleetCheckPolicyTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Takes every turn that is free now and returns the servers.
    private func take(
        _ tracker: inout FleetCheckTracker, at seconds: TimeInterval = 0,
        mayRead: (UUID, Bool) -> Bool = { _, _ in true }
    ) -> [FleetCheckTracker.Turn] {
        var turns: [FleetCheckTracker.Turn] = []
        while let turn = tracker.nextTurn(at: t0.addingTimeInterval(seconds), mayRead: mayRead) { turns.append(turn) }
        return turns
    }

    // `#expect` cannot call a mutating member itself.
    private func request(
        _ servers: [UUID], at seconds: TimeInterval, userAsked: Bool = false, in tracker: inout FleetCheckTracker
    ) -> Bool {
        tracker.request(servers, at: t0.addingTimeInterval(seconds), userAsked: userAsked)
    }

    /// Ends the turns and says for each whether its result still counts.
    private func end(_ turns: [FleetCheckTracker.Turn], in tracker: inout FleetCheckTracker) -> [Bool] {
        turns.map { tracker.finish($0) }
    }

    @Test func returningSoonDoesNotSignInAgainButARefreshDoes() {
        var tracker = FleetCheckTracker()
        let server = UUID()
        func requests(_ seconds: TimeInterval, userAsked: Bool) -> Bool {
            tracker.request([server], at: t0.addingTimeInterval(seconds), userAsked: userAsked)
        }
        func reads(at seconds: TimeInterval) {
            _ = end(take(&tracker, at: seconds), in: &tracker)
            tracker.stop()
        }
        #expect(requests(0, userAsked: false))
        #expect(tracker.isRunning && !requests(0, userAsked: true), "one run at a time")
        reads(at: 0)
        #expect(!requests(60, userAsked: false) && !tracker.isRunning)
        #expect(requests(60, userAsked: true))
        reads(at: 60)
        #expect(!requests(170, userAsked: false))
        #expect(requests(180, userAsked: false))
        reads(at: 180)
        // A clock that was set back holds nothing off.
        #expect(requests(-3600, userAsked: false))
    }

    /// A look may read the Keychain, so a server that waits, is being read or is not due costs none.
    @Test func onlyAServerThatWouldJoinTheQueueIsLookedAt() {
        let servers = (0..<5).map { _ in UUID() }
        var tracker = FleetCheckTracker()
        func looks(at seconds: TimeInterval, userAsked: Bool = false, readable: Bool = true) -> [UUID] {
            var looked: [UUID] = []
            _ = tracker.request(servers, at: t0.addingTimeInterval(seconds), userAsked: userAsked) {
                looked.append($0)
                return readable
            }
            return looked
        }
        #expect(looks(at: 0, readable: false) == servers)
        #expect(!tracker.isRunning, "none of them can be read")
        #expect(looks(at: 1) == servers, "a server that could not be read is still due")
        let first = take(&tracker, at: 1)
        #expect(first.count == 3)
        #expect(looks(at: 2, userAsked: true).isEmpty, "three are being read and two wait")
        #expect(end(first, in: &tracker) == [true, true, true])
        #expect(end(take(&tracker, at: 3), in: &tracker) == [true, true])
        tracker.stop()
        #expect(looks(at: 60).isEmpty, "all were read a moment ago")
        #expect(looks(at: 61, userAsked: true) == servers)
    }

    /// A run that was cut short leaves nothing to repeat at the servers it reached; the others are still due.
    @Test func aRunThatWasCutShortCountsForTheServersItContacted() {
        var tracker = FleetCheckTracker()
        let servers = (0..<5).map { _ in UUID() }
        #expect(request(servers, at: 0, in: &tracker))
        let begun = take(&tracker)
        #expect(begun.map(\.serverID) == Array(servers.prefix(FleetCheckTracker.parallelLimit)))
        tracker.stop()
        #expect(take(&tracker).isEmpty, "nobody is contacted after the run was stopped")
        // The turns that had begun still bring their result, also a refused credential.
        #expect(end(begun, in: &tracker) == [true, true, true])
        #expect(request(servers, at: 5, in: &tracker))
        #expect(take(&tracker, at: 5).map(\.serverID) == Array(servers.suffix(2)))
    }

    @Test func aServerIsLookedAtAgainRightBeforeItsTurn() {
        var tracker = FleetCheckTracker()
        let gone = UUID(), kept = UUID()
        #expect(request([gone, kept], at: 0, in: &tracker))
        #expect(take(&tracker, mayRead: { id, userAsked in id == kept && !userAsked }).map(\.serverID) == [kept])
        tracker.stop()
        // It was not contacted, so it does not count as checked.
        #expect(request([gone, kept], at: 1, in: &tracker))
        #expect(take(&tracker, at: 1).map(\.serverID) == [gone])
    }

    /// A refresh during a run adds what that run would leave out, and asks nobody twice.
    @Test func aRefreshJoinsTheRunThatGoesOn() {
        var tracker = FleetCheckTracker()
        let recent = UUID(), due = UUID()
        #expect(request([recent], at: 0, in: &tracker))
        let done = take(&tracker)
        #expect(end(done, in: &tracker) == [true])
        tracker.stop()
        #expect(request([recent, due], at: 10, in: &tracker))
        let first = take(&tracker, at: 10)
        #expect(first.map(\.serverID) == [due])
        #expect(!request([recent, due], at: 11, userAsked: true, in: &tracker))
        var asked: [Bool] = []
        let joined = take(&tracker, at: 11) { _, userAsked in
            asked.append(userAsked)
            return true
        }
        #expect(joined.map(\.serverID) == [recent] && asked == [true])
        #expect(end(first, in: &tracker) == [true])
        #expect(!request([due], at: 12, userAsked: true, in: &tracker))
        #expect(take(&tracker, at: 12).isEmpty)
    }

    /// The old credential was refused after the user had saved a new one: that says nothing about the new one.
    @Test func aForgottenServerIsAskedAfreshAndItsLateResultIsDropped() {
        var tracker = FleetCheckTracker()
        let server = UUID()
        #expect(request([server], at: 0, in: &tracker))
        let old = take(&tracker)
        tracker.recordFailure(.signInRejected, from: server, at: t0, lastSampleAt: nil)
        tracker.forget(server)
        #expect(tracker.failure(of: server, lastSampleAt: nil, now: t0) == nil)
        #expect(!request([server], at: 1, in: &tracker), "the run goes on")
        let new = take(&tracker, at: 1)
        #expect(end(old, in: &tracker) == [false])
        #expect(end(new, in: &tracker) == [true])
    }

    @Test func serversWithAFailureComeFirst() {
        var tracker = FleetCheckTracker()
        let servers = (0..<7).map { FleetUnpolledServer(id: UUID(), name: "s\($0)", lastSampleAt: t0, worst: nil) }
        #expect(tracker.failuresFirst(servers, now: t0) == servers)
        tracker.recordFailure(.signInRejected, from: servers[6].id, at: t0.addingTimeInterval(1), lastSampleAt: nil)
        tracker.recordFailure(.noAnswer, from: servers[3].id, at: t0.addingTimeInterval(1), lastSampleAt: nil)
        // A reading that is newer than the failure ends it.
        tracker.recordFailure(.noAnswer, from: servers[5].id, at: t0.addingTimeInterval(-1), lastSampleAt: nil)
        #expect(tracker.failuresFirst(servers, now: t0).map(\.name) == ["s3", "s6", "s0", "s1", "s2", "s4", "s5"])
    }

    @Test func everyOutcomeOfASignInHasItsReason() {
        let reasons: [(BackgroundSignInOutcome, String)] = [
            (.notKnown, "No answer"), (.signInCutOff, "No answer"), (.accepted, "No answer"),
            (.credentialRejected, "Sign-in rejected"), (.signInNotAnswered, "Sign-in not answered"),
            (.hostKeyChanged, "Host key changed"), (.hostKeyNotTrusted, "Host key not trusted yet"),
        ]
        for (outcome, message) in reasons {
            #expect(FleetCheckFailure(outcome).message == message)
        }
    }

    @Test func aFailureStandsUntilANewerReading() {
        var tracker = FleetCheckTracker()
        let server = UUID()
        #expect(tracker.failure(of: server, lastSampleAt: nil, now: t0) == nil)
        tracker.recordFailure(.signInRejected, from: server, at: t0, lastSampleAt: nil)
        #expect(tracker.failure(of: server, lastSampleAt: nil, now: t0) == .signInRejected)
        #expect(tracker.failure(of: server, lastSampleAt: t0.addingTimeInterval(-60), now: t0) == .signInRejected)
        #expect(tracker.failure(of: server, lastSampleAt: t0.addingTimeInterval(5), now: t0) == nil)
        tracker.recordAnswer(from: server)
        #expect(tracker.failure(of: server, lastSampleAt: nil, now: t0) == nil)
    }

    /// The board needs CPU, memory and disk, read with the user's own rights by one read-only command.
    @Test func oneReadOnlyCommandGathersTheThreeReadings() throws {
        let plan = try #require(try BackgroundHostFactsPolicy.plan(for: FleetCheckTracker.readings, containerRuntime: nil))
        #expect(plan.isReadOnly && plan.privilege == .user && !plan.rawCommand.contains("sudo"))
        for section in ["[CPU1]", "[CPU2]", "[MEM]", "[DISK]"] {
            #expect(plan.rawCommand.contains(section), "\(section)")
        }
    }
}

struct SudoSuggestionPolicyTests {
    private func shows(_ id: UUID, declined: String, username: String = "ops", access: Bool = false) -> Bool {
        SudoSuggestionPolicy.shouldShow(
            isConnected: true, hasSudoAccess: access, username: username, serverID: id, declined: declined)
    }

    @Test func decliningIsKeptForThatServerOnly() {
        let first = UUID(), second = UUID()
        #expect(shows(first, declined: ""))
        #expect(!shows(first, declined: "", username: "Root") && !shows(first, declined: "", access: true))
        let once = SudoSuggestionPolicy.declining(first, in: "")
        #expect(!shows(first, declined: once) && shows(second, declined: once))
        #expect(SudoSuggestionPolicy.declining(first, in: once) == once)
        let both = SudoSuggestionPolicy.declining(second, in: once)
        #expect(!shows(first, declined: both) && !shows(second, declined: both))
    }

    @Test func aDeletedServerTakesItsAnswerWithIt() throws {
        let suite = "nodex.tests.sudoSuggestion"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let deleted = UUID(), kept = UUID()
        let declined = SudoSuggestionPolicy.declining(kept, in: SudoSuggestionPolicy.declining(deleted, in: ""))
        defaults.set(declined, forKey: SudoSuggestionPolicy.declinedKey)
        SudoSuggestionPolicy.remove(deleted, defaults: defaults)
        let rest = try #require(defaults.string(forKey: SudoSuggestionPolicy.declinedKey))
        #expect(shows(deleted, declined: rest) && !shows(kept, declined: rest))
    }
}
