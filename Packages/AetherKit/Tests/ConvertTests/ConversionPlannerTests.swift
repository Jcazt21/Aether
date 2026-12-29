import Foundation
import Testing
@testable import Convert

@Suite struct ConversionPlannerTests {
    private static func folder(files: [String] = []) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "planner-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for name in files { try Data().write(to: dir.appending(path: name)) }
        return dir
    }

    @Test func outputsGoToTheOutputFolderNotNextToTheSource() throws {
        let inbox = try Self.folder(files: ["Kettama - Comes and Goes.flac"])
        let out = try Self.folder()
        let source = inbox.appending(path: "Kettama - Comes and Goes.flac")
        let plan = ConversionPlanner.plan(sources: [source], into: out)
        #expect(plan.jobs.map(\.destination) == [out.appending(path: "Kettama - Comes and Goes.m4a")])
        #expect(plan.skipped.isEmpty)
    }

    @Test func sourcesFromDifferentFoldersShareTheOutputFolder() throws {
        let a = try Self.folder(files: ["a.flac"])
        let b = try Self.folder(files: ["b.flac"])
        let out = try Self.folder()
        let plan = ConversionPlanner.plan(sources: [a.appending(path: "a.flac"), b.appending(path: "b.flac")], into: out)
        #expect(plan.jobs.map(\.destination) == [out.appending(path: "a.m4a"), out.appending(path: "b.m4a")])
    }

    @Test func collisionsAreResolvedAgainstTheOutputFolder() throws {
        let inbox = try Self.folder(files: ["Track.flac", "Track.m4a"])
        let out = try Self.folder(files: ["Track.m4a", "Track (2).m4a"])
        let plan = ConversionPlanner.plan(sources: [inbox.appending(path: "Track.flac")], into: out)
        #expect(plan.jobs.first?.destination == out.appending(path: "Track (3).m4a"))
    }

    @Test func aSameNamedFileNextToTheSourceDoesNotForceASuffix() throws {
        let inbox = try Self.folder(files: ["Track.flac", "Track.m4a"])
        let out = try Self.folder()
        let plan = ConversionPlanner.plan(sources: [inbox.appending(path: "Track.flac")], into: out)
        #expect(plan.jobs.first?.destination == out.appending(path: "Track.m4a"))
    }

    @Test func editedTitleAndArtistRenameTheOutput() throws {
        let inbox = try Self.folder(files: ["01.flac"])
        let out = try Self.folder()
        let plan = ConversionPlanner.plan(sources: [inbox.appending(path: "01.flac")], into: out, title: "Dreams", artist: "Bicep")
        #expect(plan.jobs.first?.destination == out.appending(path: "Bicep - Dreams.m4a"))
        #expect(plan.jobs.first?.title == "Dreams")
        #expect(plan.jobs.first?.artist == "Bicep")
    }

    @Test func invalidFileNameCharactersAreSanitized() throws {
        let inbox = try Self.folder(files: ["01.flac"])
        let plan = ConversionPlanner.plan(sources: [inbox.appending(path: "01.flac")], into: try Self.folder(),
                                          title: "Live: Part 1/2", artist: "AC/DC")
        #expect(plan.jobs.first?.destination.lastPathComponent == "AC-DC - Live- Part 1-2.m4a")
    }

    @Test func blankEditsKeepTheSourceName() throws {
        let inbox = try Self.folder(files: ["01.flac"])
        let out = try Self.folder()
        let plan = ConversionPlanner.plan(sources: [inbox.appending(path: "01.flac")], into: out, title: "Dreams", artist: "  ")
        #expect(plan.jobs.first?.destination == out.appending(path: "01.m4a"))
    }

    @Test func onlyFlacFilesAreConvertibleRegardlessOfCase() throws {
        let dir = try Self.folder(files: ["a.FLAC", "b.mp3", "c.m4a"])
        let sources = ["a.FLAC", "b.mp3", "c.m4a"].map { dir.appending(path: $0) }
        let plan = ConversionPlanner.plan(sources: sources, into: try Self.folder())
        #expect(plan.jobs.map(\.source.lastPathComponent) == ["a.FLAC"])
        #expect(plan.skipped.map(\.lastPathComponent) == ["b.mp3", "c.m4a"])
    }

    @Test func editsAreIgnoredWhenConvertingSeveralFiles() throws {
        let dir = try Self.folder(files: ["a.flac", "b.flac"])
        let plan = ConversionPlanner.plan(sources: ["a.flac", "b.flac"].map { dir.appending(path: $0) }, into: try Self.folder(),
                                          title: "Same", artist: "Same")
        #expect(plan.jobs.map(\.destination.lastPathComponent) == ["a.m4a", "b.m4a"])
        #expect(plan.jobs.allSatisfy { $0.title == nil && $0.artist == nil })
    }

    @Test func aFolderThatDoesNotExistYetStillPlans() throws {
        let inbox = try Self.folder(files: ["a.flac"])
        let missing = FileManager.default.temporaryDirectory.appending(path: "nope-\(UUID().uuidString)/AMs")
        let plan = ConversionPlanner.plan(sources: [inbox.appending(path: "a.flac")], into: missing)
        #expect(plan.jobs.first?.destination == missing.appending(path: "a.m4a"))
    }

    @Test func sameNamedSourcesInOneBatchGetDistinctDestinations() throws {
        let a = try Self.folder(files: ["Track.flac"])
        let b = try Self.folder(files: ["Track.flac"])
        let out = try Self.folder(files: ["Track.m4a"])
        let plan = ConversionPlanner.plan(sources: [a.appending(path: "Track.flac"), b.appending(path: "Track.flac")], into: out)
        #expect(plan.jobs.map(\.destination.lastPathComponent) == ["Track (2).m4a", "Track (3).m4a"])
    }
}
