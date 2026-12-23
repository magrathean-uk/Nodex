import Foundation
import Observation
#if canImport(NodexCore)
import NodexCore
#endif

/// What a screen polls on its own, beside the core readings.
enum ServerMonitorFeature: String, Hashable, Sendable {
    case services
    case alerts
    case docker

    /// The wait before the first poll of a feature whose screen reads once by itself when it opens.
    var initialDelay: TimeInterval {
        switch self {
        case .services, .docker: 10
        case .alerts: 25
        }
    }
}

@MainActor
@Observable
final class FeaturePollCoordinator {
    enum PollResult: Sendable {
        case success(Date = .now)
        case failure(String, Date = .now)
        case skipped
    }

    private var tasks: [ServerMonitorFeature: Task<Void, Never>] = [:]
    private var taskTokens: [ServerMonitorFeature: UUID] = [:]
    /// True while the scene is inactive: running polls keep their cadence and skip the fetches that
    /// fall due meanwhile (#16).
    var isPaused = false

    var activeFeatures: Set<ServerMonitorFeature> {
        Set(tasks.keys)
    }

    /// `interval` is asked again before each wait, so a changed setting or Low Power Mode counts from the next one.
    func start(
        feature: ServerMonitorFeature,
        runImmediately: Bool = false,
        interval: @escaping @MainActor () -> TimeInterval,
        canContinue: @escaping @MainActor () -> Bool,
        poll: @escaping @MainActor () async -> Void
    ) {
        guard tasks[feature] == nil else { return }
        let token = UUID()
        taskTokens[feature] = token
        tasks[feature] = Task { [weak self] in
            guard let self else { return }

            defer {
                // A cancelled task may finish after a replacement was started.
                // Only the task that still owns this feature may clear its state.
                if self.taskTokens[feature] == token {
                    self.tasks[feature] = nil
                    self.taskTokens[feature] = nil
                }
            }

            // After an immediate poll the next one waits its intended interval (#62), instead of
            // running again straight away.
            if runImmediately {
                // A start queued before its screen withdrew the request, or before a teardown
                // cancelled it, must not fetch (D34).
                guard !Task.isCancelled, canContinue() else { return }
                if !self.isPaused { await poll() }
                await Self.wait(interval())
            } else {
                try? await Task.sleep(nanoseconds: Self.nanoseconds(for: feature.initialDelay))
            }

            while !Task.isCancelled, canContinue() {
                if !self.isPaused { await poll() }
                await Self.wait(interval())
            }
        }
    }

    /// Returns the cancelled task, whose last poll may still be running.
    @discardableResult
    func stop(feature: ServerMonitorFeature) -> Task<Void, Never>? {
        let task = tasks[feature]
        task?.cancel()
        tasks[feature] = nil
        taskTokens[feature] = nil
        return task
    }

    func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        taskTokens.removeAll()
    }

    private static func wait(_ interval: TimeInterval) async {
        let jittered = PollingLifecyclePolicy.jitteredInterval(base: interval)
        try? await Task.sleep(nanoseconds: nanoseconds(for: jittered))
    }

    private static func nanoseconds(for seconds: TimeInterval) -> UInt64 {
        UInt64(max(0, seconds) * 1_000_000_000)
    }
}
