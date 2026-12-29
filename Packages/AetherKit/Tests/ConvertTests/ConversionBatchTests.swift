import Foundation
import Testing
import TestSupport
@testable import Convert

@Suite struct ConversionBatchTests {
    private struct Stub: AudioConverting {
        var behavior: @Sendable (ConversionJob) throws -> Void
        func convert(_ job: ConversionJob, progress: @Sendable (Double) -> Void) async throws {
            progress(0.5)
            try behavior(job)
            progress(1)
        }
    }

    private struct Boom: Error {}

    private static func jobs(_ count: Int) -> [ConversionJob] {
        (0..<count).map { ConversionJob(source: URL(filePath: "/m/\($0).flac"), destination: URL(filePath: "/m/\($0).m4a")) }
    }

    @Test func aFailureInTheMiddleDoesNotStopTheRest() async {
        let jobs = Self.jobs(3)
        let converter = Stub { job in if job.source.lastPathComponent == "1.flac" { throw Boom() } }
        let result = await ConversionBatch.run(jobs, with: converter) { _, _ in }
        #expect(result.converted.map(\.source.lastPathComponent) == ["0.flac", "2.flac"])
        #expect(result.failures.map(\.job.source.lastPathComponent) == ["1.flac"])
        #expect(result.failures.first?.error is Boom)
        #expect(!result.wasCancelled)
    }

    @Test func progressIsOverallAcrossFiles() async {
        let box = ProgressBox()
        _ = await ConversionBatch.run(Self.jobs(2), with: Stub { _ in }) { index, fraction in
            box.values += [Double(index) + fraction]
        }
        #expect(box.values == [0.5, 1, 1.5, 2])
    }

    @Test func cancellationStopsBeforeTheNextFile() async {
        let converter = Stub { job in if job.source.lastPathComponent == "0.flac" { throw CancellationError() } }
        let result = await ConversionBatch.run(Self.jobs(3), with: converter) { _, _ in }
        #expect(result.wasCancelled)
        #expect(result.converted.isEmpty)
        #expect(result.failures.isEmpty)
    }

    @Test func emptyBatchIsANoOp() async {
        let result = await ConversionBatch.run([], with: Stub { _ in }) { _, _ in }
        #expect(result.converted.isEmpty && result.failures.isEmpty && !result.wasCancelled)
    }
}
