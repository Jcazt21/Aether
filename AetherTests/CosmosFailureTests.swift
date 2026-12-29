import AudioToolbox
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

    /// A native FLAC file (AVAudioFile would wrap the audio in a different container).
    private func flac(_ name: String) throws -> Cosmos.LibraryItem {
        var format = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatFLAC, mFormatFlags: 1, mBytesPerPacket: 0,
            mFramesPerPacket: 4096, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        var ref: ExtAudioFileRef?
        try #require(ExtAudioFileCreateWithURL(store.root.appending(path: name) as CFURL, kAudioFileFLACType, &format, nil,
                                               AudioFileFlags.eraseFile.rawValue, &ref) == noErr)
        let file = try #require(ref)
        defer { ExtAudioFileDispose(file) }
        var client = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, mBytesPerPacket: 4,
            mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
        try #require(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                             UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client) == noErr)
        var samples = [Int16](repeating: 0, count: 4096 * 2)
        let status = samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            return ExtAudioFileWrite(file, 4096, &list)
        }
        try #require(status == noErr)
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
