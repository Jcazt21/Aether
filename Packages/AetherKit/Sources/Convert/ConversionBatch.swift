public import Foundation

public enum ConversionBatch {
    public struct Failure: Sendable {
        public var job: ConversionJob
        public var error: any Error
    }

    public struct Result: Sendable {
        public var converted: [ConversionJob] = []
        public var failures: [Failure] = []
        public var wasCancelled = false
    }

    /// Converts one file at a time. A failing file is recorded and the rest carry on; cancellation stops the batch.
    /// `progress` receives the index of the file in flight and its own fraction.
    public static func run(_ jobs: [ConversionJob], with converter: some AudioConverting,
                           progress: @Sendable (_ index: Int, _ fraction: Double) -> Void) async -> Result {
        var result = Result()
        for (index, job) in jobs.enumerated() {
            if Task.isCancelled { result.wasCancelled = true; break }
            do {
                try await converter.convert(job) { progress(index, $0) }
                result.converted.append(job)
            } catch is CancellationError {
                result.wasCancelled = true
                break
            } catch {
                result.failures.append(Failure(job: job, error: error))
            }
        }
        return result
    }
}
