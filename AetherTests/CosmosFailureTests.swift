import Cosmos
import Foundation
import SwiftUI
import TagKit
import Testing
@testable import Aether

@MainActor
@Suite struct TagSaveFailureTests {
    private let env: TestEnvironment
    private let store: CosmosStore

    init() throws {
        env = try TestEnvironment()
        try FileManager.default.createDirectory(at: env.preferences.masterFolder, withIntermediateDirectories: true)
        store = CosmosStore(preferences: env.preferences, paths: env.paths)
    }

    private func flac(_ name: String) throws -> Cosmos.LibraryItem {
        try env.writeFLAC(at: store.root.appending(path: name))
        return item(name)
    }

    private func damaged(_ name: String) throws -> Cosmos.LibraryItem {
        try Data("not audio".utf8).write(to: store.root.appending(path: name))
        return item(name)
    }

    private func item(_ name: String) -> Cosmos.LibraryItem {
        Cosmos.LibraryItem(relativePath: name, fileSize: 1, modified: .distantPast,
                    format: AudioFormatInfo(codec: .flac, sampleRate: 44_100, bitDepth: 16, channels: 2, duration: 1, bitRate: nil),
                    tags: TrackTags(), hasArtwork: false, verifiedStamp: nil)
    }

    private func genreDraft() -> TagDraft {
        let draft = TagDraft(tags: [TrackTags()])
        draft.binding(.genre).wrappedValue = "UK House"
        return draft
    }

    @Test func failedSaveIsReportedAndOffersNoUndo() async throws {
        let bad = try damaged("bad.flac")
        let undo = UndoManager()

        await store.saveTags(genreDraft(), for: [bad], undoManager: undo)

        #expect(store.notice?.message.contains("bad.flac") == true)
        #expect(!undo.canUndo)
        #expect(try Data(contentsOf: store.url(for: bad)) == Data("not audio".utf8))
    }

    @Test func goodFilesAreSavedWhenOneFails() async throws {
        let items = [try flac("one.flac"), try damaged("bad.flac"), try flac("two.flac")]
        let undo = UndoManager()

        await store.saveTags(genreDraft(), for: items, undoManager: undo)

        #expect(try TagIO.read(store.url(for: items[0])).genre == "UK House")
        #expect(try TagIO.read(store.url(for: items[2])).genre == "UK House")
        #expect(store.notice?.message.contains("bad.flac") == true)
        #expect(store.notice?.message.contains("one.flac") == false)
        #expect(undo.canUndo)
    }
}

@MainActor
@Suite struct FileActionFailureTests {
    @Test func failedRenameIsReportedAndLeavesFilesInPlace() async throws {
        let env = try TestEnvironment()
        let root = env.preferences.masterFolder
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["a.flac", "b.flac", "taken.flac"] { try Data(name.utf8).write(to: root.appending(path: name)) }
        let store = CosmosStore(preferences: env.preferences, paths: env.paths)
        let undo = UndoManager()

        await store.applyRenames([FileMove(from: root.appending(path: "a.flac"), to: root.appending(path: "a2.flac")),
                                  FileMove(from: root.appending(path: "b.flac"), to: root.appending(path: "taken.flac"))],
                                 undoManager: undo)

        #expect(store.notice != nil)
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "a.flac").path))
        #expect(!undo.canUndo)
    }
}
