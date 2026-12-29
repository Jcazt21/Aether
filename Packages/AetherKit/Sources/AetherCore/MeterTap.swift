import Accelerate
public import AVFAudio
import Synchronization

/// Written on the audio render thread, read by the UI at ≤ 30 Hz. One small lock, no allocation per read.
public final class MeterTap: Sendable {
    public struct Levels: Equatable, Sendable {
        public var peak: [Float]
        public var rms: [Float]
        /// Held peaks, clip/over counters and loudness since the last `resetHold()`/`reset()`.
        public var analysis = LevelAnalyzer.Snapshot.empty
        public static let silent = Levels(peak: [0, 0], rms: [0, 0])
    }

    private struct State {
        var levels = Levels.silent
        var analyzer: LevelAnalyzer?
    }

    private struct Samples: @unchecked Sendable { let pointer: UnsafePointer<UnsafeMutablePointer<Float>> }

    private let state = Mutex(State())

    public init() {}

    public var current: Levels {
        state.withLock { state in
            var levels = state.levels
            if let analyzer = state.analyzer { levels.analysis = analyzer.snapshot }
            return levels
        }
    }

    public func process(_ buffer: AVAudioPCMBuffer) {
        guard let samples = buffer.floatChannelData else { return }
        // The render thread owns this buffer for the duration of the call; it never escapes the lock.
        let data = Samples(pointer: samples)
        let channels = Int(buffer.format.channelCount)
        let frameCount = Int(buffer.frameLength)
        let frames = vDSP_Length(frameCount)
        let rate = buffer.format.sampleRate
        state.withLock { state in
            // Allocates only when the stream format changes (new track / device), never per buffer.
            if state.levels.peak.count != channels {
                state.levels = Levels(peak: [Float](repeating: 0, count: channels), rms: [Float](repeating: 0, count: channels))
            }
            if state.analyzer?.channels != channels || state.analyzer?.sampleRate != rate {
                state.analyzer = LevelAnalyzer(sampleRate: rate, channels: channels)
            }
            for ch in 0..<channels {
                var peak: Float = 0
                var rms: Float = 0
                vDSP_maxmgv(data.pointer[ch], 1, &peak, frames)
                vDSP_rmsqv(data.pointer[ch], 1, &rms, frames)
                state.levels.peak[ch] = max(peak, state.levels.peak[ch] * 0.85)
                state.levels.rms[ch] = rms
            }
            state.analyzer?.process(data.pointer, frames: frameCount)
        }
    }

    /// Clears held peaks and the clip/over counters (tap on the CLIP indicator, new track).
    public func resetHold() { state.withLock { $0.analyzer?.resetHold() } }

    public func reset() {
        state.withLock {
            $0.levels = Levels(peak: [0, 0], rms: [0, 0])
            $0.analyzer = nil
        }
    }
}
