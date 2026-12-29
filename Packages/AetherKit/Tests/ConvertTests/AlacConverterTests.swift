import AudioToolbox
import Foundation
import Testing
import TagKit
import TestSupport
@testable import Convert
import Cosmos

@Suite struct AlacConverterTests {
    private static let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])

    /// A scratch folder per test so leftovers (partial or temporary files) are detectable.
    private static func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "convert-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func job(_ source: URL, in dir: URL, title: String? = nil, artist: String? = nil) -> ConversionJob {
        ConversionJob(source: source, destination: dir.appending(path: "out.m4a"), title: title, artist: artist)
    }

    // MARK: Format

    @Test func producesAlacWithTheSameFormat() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 1, sampleRate: 48_000, bits: 24)
        let dir = try Self.folder()
        let job = Self.job(flac, in: dir)
        try await AlacConverter().convert(job) { _ in }

        let source = try AudioProbe.probe(flac)
        let output = try AudioProbe.probe(job.destination)
        #expect(output.codec == .alac)
        #expect(output.sampleRate == source.sampleRate)
        #expect(output.channels == source.channels)
        #expect(output.bitDepth == source.bitDepth)
        #expect(output.isLossless)
    }

    // MARK: Lossless

    @Test(arguments: [(16, 44_100.0, 2), (16, 48_000.0, 1), (24, 96_000.0, 2), (24, 192_000.0, 2), (24, 44_100.0, 1)])
    func pcmIsBitExact(bits: Int, rate: Double, channels: Int) async throws {
        let (flac, pcm) = try AudioFixture.makeFLAC(seconds: 1, sampleRate: rate, bits: bits, channels: channels)
        let dir = try Self.folder()
        let job = Self.job(flac, in: dir)
        try await AlacConverter().convert(job) { _ in }

        let fromFlac = try AudioFixture.decodePCM(flac, bits: bits, channels: channels)
        let fromAlac = try AudioFixture.decodePCM(job.destination, bits: bits, channels: channels)
        #expect(fromFlac == pcm)
        #expect(fromAlac == pcm)
    }

    // MARK: Progress

    @Test func progressIsMonotonicAndEndsAtOne() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 3)
        let dir = try Self.folder()
        let box = ProgressBox()
        try await AlacConverter().convert(Self.job(flac, in: dir)) { fraction in box.values += [fraction] }
        let values = box.values
        #expect(values.count > 1)
        #expect(zip(values, values.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(values.allSatisfy { (0...1).contains($0) })
        #expect(values.last == 1)
    }

    // MARK: Tags

    @Test func tagsAndArtworkCarryOver() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 1)
        let tags = TrackTags(title: "Dreams (Extended Mix)", artist: "Bicep", album: "Isles", genre: "Techno",
                             label: "CircoLoco Records", key: "8A", year: "2026", trackNumber: 3,
                             artwork: .init(data: Self.jpeg, mimeType: "image/jpeg"))
        try FlacTags.write(tags, to: flac)
        let dir = try Self.folder()
        let job = Self.job(flac, in: dir)
        try await AlacConverter().convert(job) { _ in }

        let result = try TagIO.read(job.destination)
        #expect(result.title == tags.title)
        #expect(result.artist == tags.artist)
        #expect(result.album == tags.album)
        #expect(result.genre == tags.genre)
        #expect(result.label == tags.label)
        #expect(result.key == tags.key)
        #expect(result.year == tags.year)
        #expect(result.trackNumber == 3)
        #expect(result.artwork == tags.artwork)
    }

    @Test func titleAndArtistOverridesReplaceOnlyThoseFields() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 1)
        try FlacTags.write(TrackTags(title: "Old", artist: "Old Artist", album: "Keep Me"), to: flac)
        let dir = try Self.folder()
        let job = Self.job(flac, in: dir, title: "New", artist: "New Artist")
        try await AlacConverter().convert(job) { _ in }

        let result = try TagIO.read(job.destination)
        #expect(result.title == "New")
        #expect(result.artist == "New Artist")
        #expect(result.album == "Keep Me")
        #expect(try TagIO.read(flac).title == "Old")
    }

    @Test func sourceFileIsLeftUntouched() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 1)
        let before = try Data(contentsOf: flac)
        let dir = try Self.folder()
        try await AlacConverter().convert(Self.job(flac, in: dir, title: "Changed")) { _ in }
        #expect(try Data(contentsOf: flac) == before)
    }

    // MARK: Failure and cancellation

    @Test func cancellationLeavesNoFiles() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 20)
        let dir = try Self.folder()
        let job = Self.job(flac, in: dir)
        let task = Task {
            try await AlacConverter().convert(job) { _ in withUnsafeCurrentTask { $0?.cancel() } }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func missingSourceThrows() async throws {
        let dir = try Self.folder()
        let missing = dir.appending(path: "nope.flac")
        await #expect(throws: ConversionError.sourceNotFound) {
            try await AlacConverter().convert(Self.job(missing, in: dir)) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }

    @Test func corruptSourceThrowsAndLeavesNothing() async throws {
        let dir = try Self.folder()
        let bogus = dir.appending(path: "bogus.flac")
        try Data(repeating: 0x42, count: 2048).write(to: bogus)
        await #expect(throws: (any Error).self) {
            try await AlacConverter().convert(Self.job(bogus, in: dir)) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["bogus.flac"])
    }

    @Test func nonFlacSourceIsRejected() async throws {
        let wav = try AudioFixture.makePCMFile(type: kAudioFileWAVEType, ext: "wav", seconds: 1)
        let dir = try Self.folder()
        await #expect(throws: ConversionError.unsupportedSource) {
            try await AlacConverter().convert(Self.job(wav, in: dir)) { _ in }
        }
    }

    @Test func existingDestinationIsNeverOverwritten() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 1)
        let dir = try Self.folder()
        let job = Self.job(flac, in: dir)
        try Data("precious".utf8).write(to: job.destination)
        await #expect(throws: ConversionError.destinationExists) {
            try await AlacConverter().convert(job) { _ in }
        }
        #expect(try Data(contentsOf: job.destination) == Data("precious".utf8))
    }

    @Test func missingDestinationFolderIsCreated() async throws {
        let (flac, _) = try AudioFixture.makeFLAC(seconds: 1)
        let dir = try Self.folder().appending(path: "Master/AMs")
        let job = ConversionJob(source: flac, destination: dir.appending(path: "out.m4a"))
        try await AlacConverter().convert(job) { _ in }
        #expect(try AudioProbe.probe(job.destination).codec == .alac)
    }

    @Test func failureLeavesNoFilesInACreatedFolder() async throws {
        let dir = try Self.folder()
        let bogus = dir.appending(path: "bogus.flac")
        try Data(repeating: 0x42, count: 2048).write(to: bogus)
        let out = dir.appending(path: "New/AMs")
        let job = ConversionJob(source: bogus, destination: out.appending(path: "out.m4a"))
        await #expect(throws: (any Error).self) { try await AlacConverter().convert(job) { _ in } }
        let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: out.path)) ?? []
        #expect(leftovers.isEmpty)
    }
}
