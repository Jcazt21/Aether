import FlacKit
import Foundation
import os
import TagKit
import Testing
@testable import AetherCore
@testable import HiFiClient
import TestSupport

/// Four tiny segments (about 0.19 s each) cut from a real FLAC, served by a fake fetcher.
private struct FakeStream: Sendable {
    let manifest: DashManifest
    let initSegment: [UInt8]
    let segments: [[UInt8]]

    init() throws {
        let (url, _) = try AudioFixture.makeFLAC(seconds: 2)
        let bytes = [UInt8](try Data(contentsOf: url))
        let info = try FlacMetadataIO.read(url).streamInfo()
        let offsets = try FlacFrameScanner.scan(fileAt: url, collectOffsets: true).frameOffsets! + [bytes.count]
        let frames = (0..<8).map { Array(bytes[offsets[$0]..<offsets[$0 + 1]]) }
        initSegment = MP4Fixture.initSegment(streamInfo: info)
        segments = stride(from: 0, to: 8, by: 2).map {
            MP4Fixture.mediaSegment(frames: Array(frames[$0..<$0 + 2]), duration: UInt32(info.maxBlockSize))
        }
        manifest = DashManifest(representationID: "FLAC", codecs: "flac", sampleRate: 44_100, channels: 2, bandwidth: nil,
                                timescale: 44_100, initializationURL: URL(string: "https://fake/init")!,
                                mediaTemplate: "https://fake/$Number$", startNumber: 0,
                                segmentDurations: Array(repeating: 2 * Int(info.maxBlockSize), count: 4),
                                presentationDuration: nil)
    }

    /// `failures[n]` = how many times segment n fails before it is served.
    func fetcher(failures: [Int: Int] = [:]) -> @Sendable (URL) async throws -> [UInt8] {
        let pending = OSAllocatedUnfairLock(initialState: failures)
        let segments = segments
        return { url in
            let number = Int(url.lastPathComponent)!
            let fails = pending.withLock { state -> Bool in
                guard let left = state[number], left > 0 else { return false }
                state[number] = left - 1
                return true
            }
            if fails { throw URLError(.networkConnectionLost) }
            return segments[number]
        }
    }
}

@MainActor
@Suite(.enabled(if: OutputDevice.defaultOutput() != nil), .serialized, .timeLimit(.minutes(1)))
struct StreamPlaybackTests {
    private let stream: FakeStream
    private let engine = PlaybackEngine(retrySleep: { _ in })

    init() throws { stream = try FakeStream() }

    private func load(failures: [Int: Int] = [:]) async throws {
        _ = try await engine.loadStream(manifest: stream.manifest, initSegment: stream.initSegment, bitDepth: 16,
                                        fetch: stream.fetcher(failures: failures))
    }

    private enum Ending: Equatable { case finished, failed }

    private func ending(after start: () async throws -> Void) async throws -> [Ending] {
        var endings: [Ending] = []
        let (signal, continuation) = AsyncStream.makeStream(of: Void.self)
        engine.onFinish = { endings.append(.finished); continuation.yield() }
        engine.onStreamError = { _ in endings.append(.failed); continuation.yield() }
        try await start()
        for await _ in signal { break }
        try await Task.sleep(for: .milliseconds(200))   // catch a second, unwanted callback
        return endings
    }

    @Test func finishesOnceAfterTheLastSegment() async throws {
        #expect(try await ending { try await load() } == [.finished])
        #expect(engine.state == .idle)
    }

    @Test func oneFailedFetchIsRetried() async throws {
        #expect(try await ending { try await load(failures: [2: 1]) } == [.finished])
    }

    @Test func aSegmentThatAlwaysFailsStopsPlaybackWithAnError() async throws {
        #expect(try await ending { try await load(failures: [2: 100]) } == [.failed])
        #expect(engine.state == .paused)
    }

    @Test func playAfterAnErrorTriesAgain() async throws {
        // Fails exactly as many times as one attempt allows (4), so the second play succeeds.
        _ = try await ending { try await load(failures: [2: 4]) }
        #expect(try await ending { try engine.play() } == [.finished])
    }

    @Test func stoppingIsNotAnError() async throws {
        var failed = false
        engine.onStreamError = { _ in failed = true }
        try await load()
        engine.stop()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!failed)
        #expect(engine.state == .idle)
    }

    /// The seek queues audio again, so the following play must resume it rather than queue a second copy.
    @Test func seekingAFinishedStreamLeavesItPaused() async throws {
        _ = try await ending { try await load() }
        engine.seek(to: 0.4)
        #expect(engine.state == .paused)
        #expect(try await ending { try engine.play() } == [.finished])
    }

    @Test func survivesAnOutputDeviceChange() async throws {
        let endings = try await ending {
            try await load()
            engine.seek(to: 0.4)
            engine.handleConfigurationChange()
            #expect(engine.state == .playing)
            #expect(engine.currentTime >= 0.39)
        }
        #expect(endings == [.finished])
    }
}
