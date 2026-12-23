import Foundation
import Testing
@testable import NodexCore

struct FleetCheckPolicyTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func returningSoonDoesNotSignInAgainButARefreshDoes() {
        var tracker = FleetCheckTracker()
        // `#expect` cannot call a mutating member itself.
        func begins(_ seconds: TimeInterval, userAsked: Bool) -> Bool {
            tracker.begin(at: t0.addingTimeInterval(seconds), userAsked: userAsked)
        }
        #expect(begins(0, userAsked: false))
        #expect(!begins(0, userAsked: true), "one check at a time")
        tracker.finish(at: t0, completed: true)
        #expect(!begins(60, userAsked: false))
        #expect(begins(60, userAsked: true))
        tracker.finish(at: t0.addingTimeInterval(60), completed: true)
        #expect(begins(180, userAsked: false))
        // Leaving the screen ends a check early; the next visit starts over.
        tracker.finish(at: t0.addingTimeInterval(181), completed: false)
        #expect(begins(190, userAsked: false))
    }

    @Test func aFailureStandsUntilANewerReading() {
        var tracker = FleetCheckTracker()
        let server = UUID()
        #expect(tracker.failure(of: server, lastSampleAt: nil) == nil)
        tracker.recordFailure(.signInRejected, from: server, at: t0)
        #expect(tracker.failure(of: server, lastSampleAt: nil) == .signInRejected)
        #expect(tracker.failure(of: server, lastSampleAt: t0.addingTimeInterval(-60)) == .signInRejected)
        #expect(tracker.failure(of: server, lastSampleAt: t0.addingTimeInterval(5)) == nil)
        tracker.recordAnswer(from: server)
        #expect(tracker.failure(of: server, lastSampleAt: nil) == nil)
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
