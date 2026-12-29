import AudioToolbox
public import Foundation
import Cosmos
import TagKit

/// FLAC → Apple Lossless (`.m4a`). Decodes to integer PCM at the source's bit depth and re-encodes it as ALAC,
/// so the samples are identical. Tags and cover art are copied across with `title` / `artist` optionally replaced.
public struct AlacConverter: AudioConverting {
    public init() {}

    private static let chunkFrames = 16_384

    public func convert(_ job: ConversionJob, progress: @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: job.source.path) else { throw ConversionError.sourceNotFound }
        guard !fm.fileExists(atPath: job.destination.path) else { throw ConversionError.destinationExists }
        guard let info = try? FlacMetadataIO.read(job.source).streamInfo() else { throw ConversionError.unsupportedSource }

        let folder = job.destination.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appending(path: ".\(UUID().uuidString).aether-convert.m4a")
        do {
            try Self.transcode(from: job.source, to: temp, info: info, progress: progress)
            var tags = (try? TagIO.read(job.source)) ?? TrackTags()
            if let title = job.title { tags.title = title }
            if let artist = job.artist { tags.artist = artist }
            try TagIO.write(tags, to: temp)
            try fm.moveItem(at: temp, to: job.destination)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
    }

    // MARK: Audio

    private static func transcode(from source: URL, to destination: URL, info: StreamInfo,
                                  progress: @Sendable (Double) -> Void) throws {
        var inRef: ExtAudioFileRef?
        try check(ExtAudioFileOpenURL(source as CFURL, &inRef), ConversionError.decodeFailed)
        guard let input = inRef else { throw ConversionError.decodeFailed(-1) }
        defer { ExtAudioFileDispose(input) }

        let bits = Int(info.bitsPerSample)
        let clientBits = bits <= 16 ? 16 : bits <= 24 ? 24 : 32
        let channels = UInt32(info.channels)
        let rate = Double(info.sampleRate)
        let frameBytes = clientBits / 8 * Int(channels)

        var pcm = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(frameBytes), mFramesPerPacket: 1, mBytesPerFrame: UInt32(frameBytes),
            mChannelsPerFrame: channels, mBitsPerChannel: UInt32(clientBits), mReserved: 0)
        var alac = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatAppleLossless,
            mFormatFlags: bits <= 16 ? 1 : bits <= 24 ? 3 : 4,
            mBytesPerPacket: 0, mFramesPerPacket: 4096, mBytesPerFrame: 0,
            mChannelsPerFrame: channels, mBitsPerChannel: 0, mReserved: 0)

        var outRef: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(destination as CFURL, kAudioFileM4AType, &alac, nil,
                                            AudioFileFlags.eraseFile.rawValue, &outRef), ConversionError.encodeFailed)
        guard let output = outRef else { throw ConversionError.encodeFailed(-1) }
        defer { ExtAudioFileDispose(output) }

        let size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileSetProperty(input, kExtAudioFileProperty_ClientDataFormat, size, &pcm), ConversionError.decodeFailed)
        try check(ExtAudioFileSetProperty(output, kExtAudioFileProperty_ClientDataFormat, size, &pcm), ConversionError.encodeFailed)

        var total: Int64 = 0
        var totalSize = UInt32(MemoryLayout<Int64>.size)
        try check(ExtAudioFileGetProperty(input, kExtAudioFileProperty_FileLengthFrames, &totalSize, &total), ConversionError.decodeFailed)

        var buffer = [UInt8](repeating: 0, count: chunkFrames * frameBytes)
        var done: Int64 = 0
        progress(0)
        while true {
            try Task.checkCancellation()
            var frames = UInt32(chunkFrames)
            try buffer.withUnsafeMutableBytes { raw in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: channels, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                try check(ExtAudioFileRead(input, &frames, &list), ConversionError.decodeFailed)
                if frames > 0 { try check(ExtAudioFileWrite(output, frames, &list), ConversionError.encodeFailed) }
            }
            if frames == 0 { break }
            done += Int64(frames)
            if total > 0 { progress(min(Double(done) / Double(total), 1)) }
        }
        progress(1)
    }

    private static func check(_ status: OSStatus, _ failure: (OSStatus) -> ConversionError) throws {
        if status != noErr { throw failure(status) }
    }
}
