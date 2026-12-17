import Foundation

/// Thrown by `withTimeout` when the operation runs past its deadline. Plays the part of the
/// .NET `OperationCanceledException` an `HttpClient.Timeout` raises when the caller did not cancel.
public struct TimeoutError: Error, Sendable {
    public init() {}
}

/// Runs `operation` with a total deadline, like .NET `HttpClient.Timeout` or
/// `CancellationTokenSource.CancelAfter`. Caller cancellation still throws `CancellationError`.
public func withTimeout<T: Sendable>(
    seconds: Double,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw TimeoutError()
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw CancellationError() }
        return result
    }
}
