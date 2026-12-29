import Foundation

/// Everything the Signal Path panel and the offline track analysis need from the sample stream:
/// held sample/true peaks, digital clip runs, inter-sample overs and K-weighted loudness.
/// Pure and allocation-free while processing, so it can run on the audio render thread.
public struct LevelAnalyzer {
    public struct Snapshot: Equatable, Sendable {
        /// Largest |sample| per channel since the last reset (linear).
        public var samplePeak: [Float] = []
        /// Largest interpolated peak per channel since the last reset (linear).
        public var truePeak: [Float] = []
        /// Runs of ≥ 3 consecutive full-scale samples: hard digital clipping already in the signal.
        public var clipRuns = 0
        /// Times the reconstructed waveform crossed 0 dBFS: what a DAC or codec may distort.
        public var overEvents = 0
        public var loudness = LoudnessReading.empty
        public static let empty = Snapshot()

        public static func decibels(_ linear: Float) -> Double { 20 * log10(max(Double(linear), 0.000_001)) }
        public var truePeakDB: Double { Self.decibels(truePeak.max() ?? 0) }
        public var samplePeakDB: Double { Self.decibels(samplePeak.max() ?? 0) }
    }

    private static let fullScale: Float = 0.9999
    private static let overThreshold: Float = 1.000_1

    public let sampleRate: Double
    public let channels: Int
    private var detectors: [TruePeakDetector]
    private var loudness: LoudnessMeter
    private var samplePeak: [Float]
    private var truePeak: [Float]
    private var runLength: [Int]
    private var isOver: [Bool]
    private var clipRuns = 0
    private var overEvents = 0

    public init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
        detectors = [TruePeakDetector](repeating: TruePeakDetector(), count: channels)
        loudness = LoudnessMeter(sampleRate: sampleRate, channels: channels)
        samplePeak = [Float](repeating: 0, count: channels)
        truePeak = [Float](repeating: 0, count: channels)
        runLength = [Int](repeating: 0, count: channels)
        isOver = [Bool](repeating: false, count: channels)
    }

    public mutating func process(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
        for ch in 0..<channels {
            let samples = data[ch]
            for i in 0..<frames {
                let x = samples[i]
                let magnitude = abs(x)
                if magnitude > samplePeak[ch] { samplePeak[ch] = magnitude }

                if magnitude >= Self.fullScale {
                    runLength[ch] += 1
                    if runLength[ch] == 3 { clipRuns += 1 }
                } else {
                    runLength[ch] = 0
                }

                let peak = detectors[ch].process(x)
                if peak > truePeak[ch] { truePeak[ch] = peak }
                let over = peak > Self.overThreshold
                if over && !isOver[ch] { overEvents += 1 }
                isOver[ch] = over
            }
        }
        loudness.process(data, frames: frames)
    }

    public var snapshot: Snapshot {
        Snapshot(samplePeak: samplePeak, truePeak: truePeak, clipRuns: clipRuns, overEvents: overEvents,
                 loudness: loudness.reading)
    }

    /// Clears held peaks and the clip/over counters; loudness keeps integrating.
    public mutating func resetHold() {
        for ch in 0..<channels { samplePeak[ch] = 0; truePeak[ch] = 0; runLength[ch] = 0; isOver[ch] = false }
        clipRuns = 0
        overEvents = 0
    }
}
