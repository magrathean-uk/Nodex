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
final class SSHTimeoutPause: @unchecked Sendable {
    private struct State {
        var checks: Set<UUID> = []
        var tasks: [UUID: Task<Void, Never>] = [:]
        var finished = false
        var observer: (@Sendable (Bool) -> Void)?
    }
    private let state = NIOLockedValueBox(State())

    /// A host-key check started: the clock stops until every check has ended.
    func begin() -> UUID {
        let id = UUID()
        state.withLockedValue { state in
            state.checks.insert(id)
            if state.checks.count == 1 { state.observer?(true) }
        }
        return id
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
    let timer = NIOLockedValueBox<Scheduled<Void>?>(nil)

    future.whenComplete { completion.complete($0) }
    // Each arm is a fresh window; a pause cancels the pending one (D74).
    let setPaused: @Sendable (Bool) -> Void = { paused in
        eventLoop.execute {
            timer.withLockedValue { scheduled in
                scheduled?.cancel()
                scheduled = nil
                guard !paused, !completion.isCompleted else { return }
                scheduled = eventLoop.scheduleTask(in: window) {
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
            timer.withLockedValue { $0?.cancel() }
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
