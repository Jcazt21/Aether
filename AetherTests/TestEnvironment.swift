import AudioToolbox
import Foundation
import Testing
@testable import Aether

/// Everything a store under test reads or writes lives in one throwaway folder: never the real library or Application Support.
@MainActor
struct TestEnvironment {
    let root: URL
    let paths: AppPaths
    let preferences: Preferences
    let defaults: UserDefaults

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "aether-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = AppPaths(support: root.appending(path: "support", directoryHint: .isDirectory))
        defaults = UserDefaults(suiteName: "aether-tests-\(UUID().uuidString)")!
        preferences = Preferences(defaults: defaults)
        preferences.masterFolder = root.appending(path: "Master", directoryHint: .isDirectory)
        preferences.hifiBaseURL = URL(string: "http://127.0.0.1:9")!   // closed port: no real downloads
        preferences.rekordboxXMLURL = root.appending(path: "rekordbox.xml")
    }

    /// A short native FLAC file (AVAudioFile would wrap the audio in a different container).
    func writeFLAC(at url: URL) throws {
        var format = AudioStreamBasicDescription(
            mSampleRate: 44_100, mFormatID: kAudioFormatFLAC, mFormatFlags: 1, mBytesPerPacket: 0,
            mFramesPerPacket: 4096, mBytesPerFrame: 0, mChannelsPerFrame: 2, mBitsPerChannel: 0, mReserved: 0)
        var ref: ExtAudioFileRef?
        try #require(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileFLACType, &format, nil,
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
    }
}
