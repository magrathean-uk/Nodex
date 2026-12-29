import Foundation
import Testing
@testable import NodexCore

/// The wait before the first-connection screen offers Retry, on a clock that only the test moves.
struct InitialSyncStallTests {
    private final class ManualClock: Clock, @unchecked Sendable {
        struct Instant: InstantProtocol {
            var offset: Duration
            func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
            func duration(to other: Instant) -> Duration { other.offset - offset }
            static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
        }

        private struct Sleeper {
            var deadline: Instant
            var wake: CheckedContinuation<Void, any Error>
        }

        private let lock = NSLock()
        private var time = Instant(offset: .zero)
        private var sleepers: [Int: Sleeper] = [:]
        private var started = 0

        private func locked<T>(_ body: () -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body()
        }

        var now: Instant { locked { time } }
        var minimumResolution: Duration { .zero }
        /// How many sleeps began so far: each one is a wake-up.
        var sleeps: Int { locked { started } }

        func sleep(until deadline: Instant, tolerance: Duration?) async throws {
            let number = locked { started += 1; return started }
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { wake in
                    let ended: Result<Void, any Error>? = locked {
                        if Task.isCancelled { return .failure(CancellationError()) }
                        if deadline <= time { return .success(()) }
                        sleepers[number] = Sleeper(deadline: deadline, wake: wake)
                        return nil
                    }
                    if let ended { wake.resume(with: ended) }
                }
            } onCancel: {
                locked { sleepers.removeValue(forKey: number) }?.wake.resume(throwing: CancellationError())
            }
        }

        func advance(by duration: Duration) {
            let due = locked {
                time = time.advanced(by: duration)
                let due = sleepers.filter { $0.value.deadline <= time }
                for number in due.keys { sleepers[number] = nil }
                return due.values.map(\.wake)
            }
            for wake in due { wake.resume() }
        }

        /// Waits until `count` sleeps began, so that `advance` finds them.
        func waitForSleeps(_ count: Int) async {
            while sleeps < count || (locked { sleepers.isEmpty }) { await Task.yield() }
        }

        var isWaiting: Bool { locked { !sleepers.isEmpty } }
    }

    private let start = Date(timeIntervalSince1970: 1_000)

    @Test(.timeLimit(.minutes(1)))
    func theStallComesOnceAtTenSeconds() async {
        let clock = ManualClock()
        let stall = Task { [start] in await InitialSyncPolicy.waitForStall(attemptStart: start, now: start, clock: clock) }
        await clock.waitForSleeps(1)
        clock.advance(by: .milliseconds(9_999))
        #expect(clock.isWaiting, "nothing wakes before ten seconds")
        clock.advance(by: .milliseconds(1))
        #expect(await stall.value)
        clock.advance(by: .seconds(600))
        #expect(clock.sleeps == 1 && !clock.isWaiting, "one wake-up for the whole attempt")
    }

    @Test(.timeLimit(.minutes(1)))
    func aRetryWaitsForAWholeStallOfItsOwn() async {
        let clock = ManualClock()
        let first = Task { [start] in await InitialSyncPolicy.waitForStall(attemptStart: start, now: start, clock: clock) }
        await clock.waitForSleeps(1)
        clock.advance(by: .seconds(6))
        first.cancel()
        #expect(await first.value == false, "an attempt that ended does not stall")

        let retry = start.addingTimeInterval(6)
        let second = Task { await InitialSyncPolicy.waitForStall(attemptStart: retry, now: retry, clock: clock) }
        await clock.waitForSleeps(2)
        clock.advance(by: .seconds(9))
        #expect(clock.isWaiting)
        clock.advance(by: .seconds(1))
        #expect(await second.value)
    }

    /// The screen can come back into an attempt that goes on, and the wall clock can be set back.
    @Test(.timeLimit(.minutes(1)))
    func theWaitCountsFromTheStartOfTheAttempt() async {
        let clock = ManualClock()
        #expect(await InitialSyncPolicy.waitForStall(attemptStart: start, now: start.addingTimeInterval(10), clock: clock))
        #expect(clock.sleeps == 0)
        for (age, left) in [(7.0, 3), (-3_600.0, 10)] {
            let before = clock.sleeps
            let stall = Task { [now = start.addingTimeInterval(age), start] in
                await InitialSyncPolicy.waitForStall(attemptStart: start, now: now, clock: clock)
            }
            await clock.waitForSleeps(before + 1)
            clock.advance(by: .seconds(left) - .milliseconds(1))
            #expect(clock.isWaiting)
            clock.advance(by: .milliseconds(1))
            #expect(await stall.value)
        }
    }
}
