import Foundation

func withSSHTimeout<T: Sendable>(
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            let delay = UInt64(max(seconds, 0) * 1_000_000_000)
            try await Task.sleep(nanoseconds: delay)
            throw SSHError.timeout
        }
        guard let result = try await group.next() else { throw SSHError.timeout }
        group.cancelAll()
        return result
    }
}
