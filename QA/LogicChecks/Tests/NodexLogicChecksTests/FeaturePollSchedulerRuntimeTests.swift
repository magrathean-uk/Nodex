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
            }

            actor Gate {
                private var continuation: CheckedContinuation<Void, Never>?
                private var isReleased = false

                func wait() async {
                    if isReleased { return }
                    await withCheckedContinuation { continuation = $0 }
                }

                func release() {
                    isReleased = true
                    continuation?.resume()
                    continuation = nil
                }
            }

            Task { @MainActor in
                let coordinator = FeaturePollCoordinator()
                let gate = Gate()
                var runs = 0
                let poll: @MainActor () async -> Void = {
                    runs += 1
                    if runs == 1 { await gate.wait() }
                }

                coordinator.start(
                    feature: .services,
                    runImmediately: true,
                    interval: { 600 },
                    canContinue: { true },
                    poll: poll
                )
                while runs == 0 { await Task.yield() }

                let cancelled = coordinator.stop(feature: .services)
                coordinator.start(
                    feature: .services,
                    runImmediately: true,
                    interval: { 600 },
                    canContinue: { true },
                    poll: poll
                )
                while runs < 2 { await Task.yield() }

                await gate.release()
                // Its cleanup has run once the cancelled task itself has ended.
                await cancelled?.value
                print(cancelled != nil, coordinator.activeFeatures.contains(.services), runs, separator: "|")
                coordinator.cancelAll()
                exit(0)
            }
            dispatchMain()
            """
        )

        #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "true|true|2")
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
            }

            Task { @MainActor in
                let coordinator = FeaturePollCoordinator()
                var runs = 0
                coordinator.start(
                    feature: .services,
                    runImmediately: true,
                    interval: { 600 },
                    canContinue: { true },
                    poll: { runs += 1 }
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
