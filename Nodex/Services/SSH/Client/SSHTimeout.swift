import Foundation
import NIOConcurrencyHelpers
import NIOCore

private final class SSHTimeoutCompletion<Value: Sendable>: @unchecked Sendable {
    private let completed = NIOLockedValueBox(false)
    private let promise: EventLoopPromise<Value>

    init(promise: EventLoopPromise<Value>) {
        self.promise = promise
    }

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

func withSSHTimeout<T: Sendable>(
    seconds: TimeInterval,
    future: EventLoopFuture<T>,
    onCancel: @escaping @Sendable () -> Void
) async throws -> T {
    let eventLoop = future.eventLoop
    let resultPromise = eventLoop.makePromise(of: T.self)
    let completion = SSHTimeoutCompletion(promise: resultPromise)

    future.whenComplete { completion.complete($0) }
    let timeoutTask = eventLoop.scheduleTask(
        in: .nanoseconds(Int64(max(seconds, 0) * 1_000_000_000))
    ) {
        if completion.complete(.failure(SSHError.timeout)) {
            onCancel()
        }
    }

    return try await withTaskCancellationHandler {
        defer { timeoutTask.cancel() }
        return try await resultPromise.futureResult.get()
    } onCancel: {
        eventLoop.execute {
            if completion.complete(.failure(CancellationError())) {
                onCancel()
            }
        }
    }
}
