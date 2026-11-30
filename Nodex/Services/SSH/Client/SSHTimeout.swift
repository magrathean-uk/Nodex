import Foundation
import NIOConcurrencyHelpers
import NIOCore

private final class SSHTimeoutCompletion<Value: Sendable>: @unchecked Sendable {
    private let completed = NIOLockedValueBox(false)
    private let promise: EventLoopPromise<Value>

    init(promise: EventLoopPromise<Value>) {
        self.promise = promise
    }

    var isCompleted: Bool { completed.withLockedValue { $0 } }

    @discardableResult
    func complete(_ result: Result<Value, Error>) -> Bool {
        let shouldComplete = completed.withLockedValue { completed in
            guard !completed else { return false }
            completed = true
            return true
        }

        guard shouldComplete else { return false }
        switch result {
        case .success(let value):
            promise.succeed(value)
        case .failure(let error):
            promise.fail(error)
        }
        return true
    }
}

/// Stops the auth wait's clock while host keys are checked: a check can wait on the user's trust prompt,
/// which is neither network nor server time. When the last check ends the wait gets a fresh window, and
/// `finish()` (the connect is over) cancels checks still pending, so no prompt waits on a dead connection (D74).
/// A paused wait still ends at `ceiling` (OpenSSH's LoginGraceTime), and after `finish()` the pause is inert,
/// so a later check (rekey) runs as it did before D74 (D75).
final class SSHTimeoutPause: @unchecked Sendable {
    private struct State {
        var checks: Set<UUID> = []
        var tasks: [UUID: Task<Void, Never>] = [:]
        var finished = false
        var observer: (@Sendable (Bool) -> Void)?
    }
    private let state = NIOLockedValueBox(State())
    let ceiling: TimeInterval

    init(ceiling: TimeInterval = 120) {
        self.ceiling = ceiling
    }

    var isPaused: Bool { state.withLockedValue { !$0.checks.isEmpty } }

    /// A host-key check started: the clock stops until every check has ended. Nil once the connect is over.
    func begin() -> UUID? {
        state.withLockedValue { state in
            guard !state.finished else { return nil }
            let id = UUID()
            state.checks.insert(id)
            if state.checks.count == 1 { state.observer?(true) }
            return id
        }
    }

    /// The check's task, cancelled by `finish()`; at once if the connect is already over.
    func track(_ id: UUID, _ task: Task<Void, Never>) {
        let cancel = state.withLockedValue { state -> Bool in
            if state.checks.contains(id), !state.finished { state.tasks[id] = task }
            return state.finished
        }
        if cancel { task.cancel() }
    }

    func end(_ id: UUID) {
        state.withLockedValue { state in
            state.tasks.removeValue(forKey: id)
            guard state.checks.remove(id) != nil, state.checks.isEmpty else { return }
            state.observer?(false)
        }
    }

    func finish() {
        let tasks = state.withLockedValue { state -> [Task<Void, Never>] in
            state.finished = true
            state.observer = nil
            defer { state.tasks.removeAll() }
            return Array(state.tasks.values)
        }
        tasks.forEach { $0.cancel() }
    }

    /// Called with the current state at once, then on each change (under the lock, so in order).
    fileprivate func observe(_ observer: (@Sendable (Bool) -> Void)?) {
        state.withLockedValue { state in
            state.observer = state.finished ? nil : observer
            state.observer?(!state.checks.isEmpty)
        }
    }
}

func withSSHTimeout<T: Sendable>(
    seconds: TimeInterval,
    future: EventLoopFuture<T>,
    pause: SSHTimeoutPause? = nil,
    onCancel: @escaping @Sendable () -> Void
) async throws -> T {
    let eventLoop = future.eventLoop
    let resultPromise = eventLoop.makePromise(of: T.self)
    let completion = SSHTimeoutCompletion(promise: resultPromise)
    let window = TimeAmount.nanoseconds(Int64(max(seconds, 0) * 1_000_000_000))
    let ceiling = pause.map { TimeAmount.nanoseconds(Int64(max($0.ceiling, 0) * 1_000_000_000)) } ?? window
    let timer = NIOLockedValueBox<(scheduled: Scheduled<Void>?, generation: Int)>((nil, 0))

    future.whenComplete { completion.complete($0) }
    // Each arm is a fresh window, or the ceiling while paused; a pause change replaces the pending timer (D74, D75).
    let setPaused: @Sendable (Bool) -> Void = { paused in
        eventLoop.execute {
            timer.withLockedValue { armed in
                armed.scheduled?.cancel()
                armed.scheduled = nil
                armed.generation += 1
                let generation = armed.generation
                guard !completion.isCompleted else { return }
                armed.scheduled = eventLoop.scheduleTask(in: paused ? ceiling : window) {
                    // A timer replaced after the loop had already dequeued it does nothing (D75).
                    guard timer.withLockedValue({ $0.generation }) == generation,
                        (pause?.isPaused ?? false) == paused
                    else { return }
                    if completion.complete(.failure(SSHError.timeout)) {
                        onCancel()
                    }
                }
            }
        }
    }
    if let pause {
        pause.observe(setPaused)
    } else {
        setPaused(false)
    }

    return try await withTaskCancellationHandler {
        defer {
            pause?.observe(nil)
            timer.withLockedValue { $0.scheduled?.cancel() }
        }
        return try await resultPromise.futureResult.get()
    } onCancel: {
        eventLoop.execute {
            if completion.complete(.failure(CancellationError())) {
                onCancel()
            }
        }
    }
}

/// The callers waiting on one connect attempt. The attempt is cancelled once every waiter has been, so a
/// cancelled onboarding test withdraws its trust prompt at once and never sends its command (D75).
/// The last waiter marks the registry cancelled in the same critical section that takes the count to zero, and a
/// cancelled registry refuses every later join, so a caller can never inherit the cancelled attempt's failure.
final class SSHConnectWaiters: Sendable {
    private struct State { var waiting = 0; var cancelled = false }
    private let state = NIOLockedValueBox(State())

    /// Joins the attempt; false once every earlier waiter has cancelled it (the attempt is gone, start a new one).
    /// Call it synchronously with the lookup of the attempt, then pass the same registry to `value(of:)`.
    func join() -> Bool {
        state.withLockedValue { state in
            guard !state.cancelled else { return false }
            state.waiting += 1
            return true
        }
    }

    /// What a completed attempt may do with its channel: only the current attempt, with a live waiter, keeps it.
    /// One that was superseded or whose waiters all cancelled closes the channel and refuses, so a late success
    /// neither leaks its socket nor is published for reuse. A second live waiter of the attempt that did publish
    /// arrives with the channel already published (identity): it shares it and must not close it (D94).
    func channelToPublish(_ channel: Channel, isCurrent: Bool, published: Channel? = nil) async throws -> Channel {
        if let published, published === channel { return channel }
        guard isCurrent, !state.withLockedValue({ $0.cancelled }) else {
            try? await channel.close()
            throw CancellationError()
        }
        return channel
    }

    /// Waits as a waiter that already joined; cancelling the caller leaves the attempt.
    func value<T: Sendable>(of task: Task<T, Error>) async throws -> T {
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            let last = state.withLockedValue { state -> Bool in
                state.waiting -= 1
                if state.waiting == 0 { state.cancelled = true }
                return state.cancelled
            }
            if last { task.cancel() }
        }
    }
}
