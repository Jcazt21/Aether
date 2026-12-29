import Foundation

/// Runs `operation` again, with a growing delay, for as long as hifi-api fails in a way that can heal on its own.
/// Cancelling the surrounding task ends the loop. `onFailure` runs before each wait.
public nonisolated(nonsending) func withReconnect<T>(
    maxAttempts: Int? = nil,
    sleep: (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
    onFailure: (any Error) -> Void = { _ in },
    operation: () async throws -> T
) async throws -> T {
    var delay = Duration.seconds(1)
    var attempt = 1
    while true {
        do {
            return try await operation()
        } catch {
            try Task.checkCancellation()
            guard isTransient(error), maxAttempts.map({ attempt < $0 }) ?? true else { throw error }
            onFailure(error)
            try await sleep(delay)
            delay = min(delay * 2, .seconds(10))
            attempt += 1
        }
    }
}

/// hifi-api unreachable, overloaded or failing upstream. Bad requests and unreadable answers won't improve by waiting.
private func isTransient(_ error: any Error) -> Bool {
    switch error {
    case let error as URLError: error.code != .cancelled
    case HiFiError.http(let status): status == 429 || (500...599).contains(status)
    default: false
    }
}
