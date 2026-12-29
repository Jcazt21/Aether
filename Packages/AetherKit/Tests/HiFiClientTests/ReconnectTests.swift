import Foundation
import Testing
@testable import HiFiClient

struct ReconnectTests {
    @Test func retriesUntilTheServerAnswersWithGrowingDelay() async throws {
        var calls = 0
        var delays: [Duration] = []
        let value = try await withReconnect(sleep: { delays.append($0) }) {
            calls += 1
            if calls <= 6 { throw URLError(.cannotConnectToHost) }
            return calls
        }
        #expect(value == 7)
        #expect(delays == [1, 2, 4, 8, 10, 10].map { Duration.seconds($0) })
    }

    @Test(arguments: [HiFiError.http(500), .http(502), .http(429)])
    func retriesServerErrors(_ error: HiFiError) async throws {
        var calls = 0
        try await withReconnect(sleep: { _ in }) {
            calls += 1
            if calls == 1 { throw error }
        }
        #expect(calls == 2)
    }

    @Test(arguments: [HiFiError.http(404), .decoding("bad")])
    func doesNotRetryPermanentErrors(_ error: HiFiError) async {
        var calls = 0
        await #expect(throws: error) {
            try await withReconnect(sleep: { _ in }) { calls += 1; throw error }
        }
        #expect(calls == 1)
    }

    @Test func givesUpAfterMaxAttempts() async {
        var calls = 0
        await #expect(throws: URLError.self) {
            try await withReconnect(maxAttempts: 3, sleep: { _ in }) { calls += 1; throw URLError(.timedOut) }
        }
        #expect(calls == 3)
    }

    @Test func cancellationStopsTheLoop() async {
        let task = Task {
            try await withReconnect { throw URLError(.cannotConnectToHost) }
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
