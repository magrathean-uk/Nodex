import Foundation
import Observation
#if canImport(NodexCore)
import NodexCore
#endif

enum ServerMonitorFeature: String, CaseIterable, Hashable, Sendable {
    case overview
    case services
    case alerts
    case docker
    case network
    case logs
}

enum FeaturePollReadiness: Equatable, Sendable {
    case idle
    case scheduled
    case refreshing
    case ready
    case stale
    case failed
}

struct FeaturePollSnapshot: Equatable, Sendable {
    let feature: ServerMonitorFeature
    let readiness: FeaturePollReadiness
    let lastStartedAt: Date?
    let lastCompletedAt: Date?
    let lastErrorAt: Date?
    let errorMessage: String?

    var isReady: Bool {
        readiness == .ready || readiness == .stale
    }

    var hasError: Bool {
        errorMessage != nil || readiness == .failed
    }

    static func idle(_ feature: ServerMonitorFeature) -> FeaturePollSnapshot {
        FeaturePollSnapshot(
            feature: feature,
            readiness: .idle,
            lastStartedAt: nil,
            lastCompletedAt: nil,
            lastErrorAt: nil,
            errorMessage: nil
        )
    }
}

struct FeaturePollScheduler: Sendable {
    func initialDelay(for feature: ServerMonitorFeature) -> TimeInterval {
        switch feature {
        case .overview, .network, .logs:
            return 0
        case .services, .docker:
            return 10
        case .alerts:
            return 25
        }
    }

    func interval(
        for feature: ServerMonitorFeature,
        configuredPollInterval: TimeInterval,
        serverPollInterval: Int
    ) -> TimeInterval {
        let base = baseInterval(
            for: feature,
            configuredPollInterval: configuredPollInterval,
            serverPollInterval: serverPollInterval
        )
        return PollingLifecyclePolicy.jitteredInterval(base: base)
    }

    func baseInterval(
        for feature: ServerMonitorFeature,
        configuredPollInterval: TimeInterval,
        serverPollInterval: Int
    ) -> TimeInterval {
        switch feature {
        case .overview, .network, .logs:
            return max(2, configuredPollInterval)
        case .services:
            return TimeInterval(max(30, serverPollInterval))
        case .alerts:
            return TimeInterval(max(60, serverPollInterval * 2))
        case .docker:
            return max(10, configuredPollInterval * 2)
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

    private let scheduler: FeaturePollScheduler
    private var tasks: [ServerMonitorFeature: Task<Void, Never>] = [:]
    private var taskTokens: [ServerMonitorFeature: UUID] = [:]
    private(set) var snapshots: [ServerMonitorFeature: FeaturePollSnapshot] = [:]
    /// True while the scene is inactive: running polls keep their cadence and skip the fetches that
    /// fall due meanwhile (#16).
    var isPaused = false

    init(scheduler: FeaturePollScheduler = FeaturePollScheduler()) {
        self.scheduler = scheduler
    }

    var activeFeatures: Set<ServerMonitorFeature> {
        Set(tasks.keys)
    }

    func start(
        feature: ServerMonitorFeature,
        runImmediately: Bool = false,
        configuredPollInterval: @escaping @MainActor () -> TimeInterval,
        serverPollInterval: @escaping @MainActor () -> Int,
        canContinue: @escaping @MainActor () -> Bool,
        poll: @escaping @MainActor () async -> PollResult
    ) {
        guard tasks[feature] == nil else { return }
        setReadiness(.scheduled, for: feature)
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
                    self.setReadiness(.idle, for: feature)
                }
            }

            // After an immediate poll the next one waits its intended interval (#62), instead of
            // running again straight away.
            if runImmediately {
                // A start queued before its screen withdrew the request, or before a teardown
                // cancelled it, must not fetch (D34).
                guard !Task.isCancelled, canContinue() else { return }
                await self.runPoll(feature: feature, poll: poll)
                let interval = self.scheduler.interval(
                    for: feature,
                    configuredPollInterval: configuredPollInterval(),
                    serverPollInterval: serverPollInterval()
                )
                try? await Task.sleep(nanoseconds: Self.nanoseconds(for: interval))
            } else {
                let delay = self.scheduler.initialDelay(for: feature)
                try? await Task.sleep(nanoseconds: Self.nanoseconds(for: delay))
            }

            while !Task.isCancelled, canContinue() {
                await self.runPoll(feature: feature, poll: poll)
                let interval = self.scheduler.interval(
                    for: feature,
                    configuredPollInterval: configuredPollInterval(),
                    serverPollInterval: serverPollInterval()
                )
                try? await Task.sleep(nanoseconds: Self.nanoseconds(for: interval))
            }

        }
    }

    func stop(feature: ServerMonitorFeature) {
        tasks[feature]?.cancel()
        tasks[feature] = nil
        taskTokens[feature] = nil
        setReadiness(.idle, for: feature)
    }

    func cancelAll() {
        for task in tasks.values {
            task.cancel()
        }
        tasks.removeAll()
        taskTokens.removeAll()
        for feature in ServerMonitorFeature.allCases {
            setReadiness(.idle, for: feature)
        }
    }

    func recordSuccess(_ feature: ServerMonitorFeature, at date: Date = .now) {
        var snapshot = snapshots[feature] ?? .idle(feature)
        snapshot = FeaturePollSnapshot(
            feature: feature,
            readiness: .ready,
            lastStartedAt: snapshot.lastStartedAt,
            lastCompletedAt: date,
            lastErrorAt: snapshot.lastErrorAt,
            errorMessage: nil
        )
        snapshots[feature] = snapshot
    }

    func recordError(_ feature: ServerMonitorFeature, message: String, at date: Date = .now) {
        var snapshot = snapshots[feature] ?? .idle(feature)
        snapshot = FeaturePollSnapshot(
            feature: feature,
            readiness: .failed,
            lastStartedAt: snapshot.lastStartedAt,
            lastCompletedAt: snapshot.lastCompletedAt,
            lastErrorAt: date,
            errorMessage: message
        )
        snapshots[feature] = snapshot
    }

    func snapshot(
        for feature: ServerMonitorFeature,
        now: Date = .now,
        configuredPollInterval: TimeInterval,
        serverPollInterval: Int
    ) -> FeaturePollSnapshot {
        let snapshot = snapshots[feature] ?? .idle(feature)
        guard snapshot.readiness == .ready, let lastCompletedAt = snapshot.lastCompletedAt else {
            return snapshot
        }

        let interval = scheduler.baseInterval(
            for: feature,
            configuredPollInterval: configuredPollInterval,
            serverPollInterval: serverPollInterval
        )
        let freshnessWindow = PollingLifecyclePolicy.freshnessWindow(forPollInterval: interval)
        guard now.timeIntervalSince(lastCompletedAt) >= freshnessWindow else { return snapshot }
        return FeaturePollSnapshot(
            feature: feature,
            readiness: .stale,
            lastStartedAt: snapshot.lastStartedAt,
            lastCompletedAt: snapshot.lastCompletedAt,
            lastErrorAt: snapshot.lastErrorAt,
            errorMessage: snapshot.errorMessage
        )
    }

    private func runPoll(
        feature: ServerMonitorFeature,
        poll: @escaping @MainActor () async -> PollResult
    ) async {
        guard !isPaused else { return }
        let startedAt = Date()
        setReadiness(.refreshing, for: feature, startedAt: startedAt)
        let result = await poll()
        guard !Task.isCancelled else { return }
        switch result {
        case .success(let date):
            recordSuccess(feature, at: date)
        case .failure(let message, let date):
            recordError(feature, message: message, at: date)
        case .skipped:
            setReadiness(.scheduled, for: feature)
        }
    }

    private func setReadiness(
        _ readiness: FeaturePollReadiness,
        for feature: ServerMonitorFeature,
        startedAt: Date? = nil
    ) {
        let snapshot = snapshots[feature] ?? .idle(feature)
        snapshots[feature] = FeaturePollSnapshot(
            feature: feature,
            readiness: readiness,
            lastStartedAt: startedAt ?? snapshot.lastStartedAt,
            lastCompletedAt: snapshot.lastCompletedAt,
            lastErrorAt: snapshot.lastErrorAt,
            errorMessage: readiness == .failed ? snapshot.errorMessage : nil
        )
    }

    private static func nanoseconds(for seconds: TimeInterval) -> UInt64 {
        UInt64(max(0, seconds) * 1_000_000_000)
    }
}
