import Foundation
import Testing

struct FeaturePollSchedulerRuntimeTests {
    @Test
    func cancelledFeatureTaskCannotClearItsReplacement() throws {
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/FeaturePollScheduler.swift"],
            program: """
            import Foundation
            import Observation
            import Dispatch

            enum PollingLifecyclePolicy {
                static func jitteredInterval(base: TimeInterval) -> TimeInterval { base }
                static func freshnessWindow(forPollInterval interval: TimeInterval) -> TimeInterval { interval * 3 }
            }

            actor Gate {
                private var continuation: CheckedContinuation<Void, Never>?

                func wait() async {
                    await withCheckedContinuation { continuation = $0 }
                }

                func release() {
                    continuation?.resume()
                    continuation = nil
                }
            }

            Task { @MainActor in
                let coordinator = FeaturePollCoordinator()
                let gate = Gate()
                var runs = 0
                let poll: @MainActor () async -> FeaturePollCoordinator.PollResult = {
                    runs += 1
                    if runs == 1 {
                        await gate.wait()
                        return .failure("cancelled poll failed")
                    }
                    return .success()
                }

                coordinator.start(
                    feature: .services,
                    runImmediately: true,
                    configuredPollInterval: { 600 },
                    serverPollInterval: { 600 },
                    canContinue: { true },
                    poll: poll
                )
                while runs == 0 { await Task.yield() }

                coordinator.stop(feature: .services)
                coordinator.start(
                    feature: .services,
                    runImmediately: true,
                    configuredPollInterval: { 600 },
                    serverPollInterval: { 600 },
                    canContinue: { true },
                    poll: poll
                )
                while runs < 2 { await Task.yield() }

                await gate.release()
                // Once resumed, the cancelled task reaches its defer without
                // another suspension. Yield a few turns so that cleanup has
                // run before asserting ownership of the replacement.
                for _ in 0..<3 { await Task.yield() }
                let snapshot = coordinator.snapshot(
                    for: .services,
                    configuredPollInterval: 600,
                    serverPollInterval: 600
                )
                print(
                    coordinator.activeFeatures.contains(.services),
                    snapshot.readiness,
                    snapshot.errorMessage ?? "nil",
                    separator: "|"
                )
                coordinator.cancelAll()
                exit(0)
            }
            dispatchMain()
            """
        )

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "true|ready|nil")
    }

    @Test
    func immediateStartWaitsItsIntervalBeforeTheNextPoll() throws {
        let output = try SourceHarness.run(
            sourceFiles: ["Nodex/App/FeaturePollScheduler.swift"],
            program: """
            import Foundation
            import Observation
            import Dispatch

            enum PollingLifecyclePolicy {
                static func jitteredInterval(base: TimeInterval) -> TimeInterval { base }
                static func freshnessWindow(forPollInterval interval: TimeInterval) -> TimeInterval { interval * 3 }
            }

            Task { @MainActor in
                let coordinator = FeaturePollCoordinator()
                var runs = 0
                coordinator.start(
                    feature: .services,
                    runImmediately: true,
                    configuredPollInterval: { 600 },
                    serverPollInterval: { 600 },
                    canContinue: { true },
                    poll: { runs += 1; return .success() }
                )
                try? await Task.sleep(nanoseconds: 300_000_000)
                print(runs)
                coordinator.cancelAll()
                exit(0)
            }
            dispatchMain()
            """
        )

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "1")
    }
}
