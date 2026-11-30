public import AudioToolbox
public import Foundation

public enum AudioFixture {
    public struct Failure: Error { public let status: OSStatus }

    private static func check(_ s: OSStatus) throws { if s != noErr { throw Failure(status: s) } }

    /// Encodes a deterministic two-tone signal to FLAC and returns the exact PCM fed to the encoder
    /// (interleaved, signed, little-endian, `bits/8` bytes per sample) — the FLAC MD5 reference layout.
    public static func makeFLAC(seconds: Double = 2, sampleRate: Double = 44_100, bits: Int = 16, channels: Int = 2) throws -> (url: URL, pcm: [UInt8]) {
        try makeEncoded(fileType: kAudioFileFLACType, formatID: kAudioFormatFLAC, ext: "flac",
                        seconds: seconds, sampleRate: sampleRate, bits: bits, channels: channels)
    }

    /// Same signal as `makeFLAC`, encoded as Apple Lossless in an .m4a container.
    public static func makeALAC(seconds: Double = 2, sampleRate: Double = 44_100, bits: Int = 16, channels: Int = 2) throws -> (url: URL, pcm: [UInt8]) {
        try makeEncoded(fileType: kAudioFileM4AType, formatID: kAudioFormatAppleLossless, ext: "m4a",
                        seconds: seconds, sampleRate: sampleRate, bits: bits, channels: channels)
    }

    private static func makeEncoded(fileType: AudioFileTypeID, formatID: AudioFormatID, ext: String,
                                    seconds: Double, sampleRate: Double, bits: Int, channels: Int) throws -> (url: URL, pcm: [UInt8]) {
        let frames = Int(seconds * sampleRate)
        let bytesPerSample = bits / 8
        let amplitude = Double((1 << (bits - 1)) - 1) * 0.6
        var pcm = [UInt8]()
        pcm.reserveCapacity(frames * channels * bytesPerSample)
        for i in 0..<frames {
            for c in 0..<channels {
                let t = Double(i) / sampleRate
                let v = Int32(amplitude * sin(2 * .pi * (440 + Double(c) * 110) * t))
                for b in 0..<bytesPerSample { pcm.append(UInt8(truncatingIfNeeded: v >> (8 * b))) }
            }
        }

        let url = FileManager.default.temporaryDirectory.appending(path: "fixture-\(UUID().uuidString).\(ext)")
        var flac = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: formatID, mFormatFlags: bits == 16 ? 1 : 3,
            mBytesPerPacket: 0, mFramesPerPacket: 4096, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0)
        var ref: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(url as CFURL, fileType, &flac, nil,
                                            AudioFileFlags.eraseFile.rawValue, &ref))
        guard let file = ref else { throw Failure(status: -1) }
        defer { ExtAudioFileDispose(file) }

        var client = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(bytesPerSample * channels), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(bytesPerSample * channels), mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: UInt32(bits), mReserved: 0)
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client))

        let frameBytes = bytesPerSample * channels
        var written = 0
        try pcm.withUnsafeMutableBytes { raw in
            while written < frames {
                let count = min(4096, frames - written)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels), mDataByteSize: UInt32(count * frameBytes),
                    mData: raw.baseAddress! + written * frameBytes))
                try check(ExtAudioFileWrite(file, UInt32(count), &list))
                written += count
            }
        }
        return (url, pcm)
    }

    /// Decodes any file AudioToolbox can read to interleaved signed little-endian integer PCM at `bits` per sample
    /// (the layout `makeFLAC` returns), so a conversion can be compared byte for byte.
    public static func decodePCM(_ url: URL, bits: Int, channels: Int) throws -> [UInt8] {
        var ref: ExtAudioFileRef?
        try check(ExtAudioFileOpenURL(url as CFURL, &ref))
        guard let file = ref else { throw Failure(status: -1) }
        defer { ExtAudioFileDispose(file) }
        var fileFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &fileFormat))

        let frameBytes = bits / 8 * channels
        var client = AudioStreamBasicDescription(
            mSampleRate: fileFormat.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(frameBytes), mFramesPerPacket: 1, mBytesPerFrame: UInt32(frameBytes),
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0)
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client))

        let chunkFrames = 8192
        var buffer = [UInt8](repeating: 0, count: chunkFrames * frameBytes)
        var decoded: [UInt8] = []
        while true {
            let frames: UInt32 = try buffer.withUnsafeMutableBytes { raw in
                var count = UInt32(chunkFrames)
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                try check(ExtAudioFileRead(file, &count, &list))
                return count
            }
            if frames == 0 { break }
            decoded += buffer[0..<Int(frames) * frameBytes]
        }
        return decoded
    }

    /// Writes big/little-endian PCM in a WAV or AIFF container with AudioToolbox.
    public static func makePCMFile(type: AudioFileTypeID, ext: String, seconds: Double = 1, bits: Int = 16) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "pcm-\(UUID().uuidString).\(ext)")
        let rate = 44_100.0
        let bytes = bits / 8
        let bigEndian = type == kAudioFileAIFFType
        var format = AudioStreamBasicDescription(
            mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked | (bigEndian ? kAudioFormatFlagIsBigEndian : 0),
            mBytesPerPacket: UInt32(bytes * 2), mFramesPerPacket: 1, mBytesPerFrame: UInt32(bytes * 2),
            mChannelsPerFrame: 2, mBitsPerChannel: UInt32(bits), mReserved: 0)
        var ref: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(url as CFURL, type, &format, nil, AudioFileFlags.eraseFile.rawValue, &ref))
        guard let file = ref else { throw Failure(status: -1) }
        defer { ExtAudioFileDispose(file) }
        let frames = Int(seconds * rate)
        var pcm = [UInt8](repeating: 0, count: frames * bytes * 2)
        var client = format
        client.mFormatFlags &= ~kAudioFormatFlagIsBigEndian
        try check(ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat,
                                          UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client))
        try pcm.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            try check(ExtAudioFileWrite(file, UInt32(frames), &list))
        }
        return url
    }
}
