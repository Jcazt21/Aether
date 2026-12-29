import Foundation
import Testing
@testable import AetherCore

@Suite struct LevelAnalyzerTests {
    /// Feeds `seconds` of a generated stereo signal through the analyzer in 2048-frame chunks.
    private func run(sampleRate: Double = 44_100, seconds: Double, channels: Int = 2,
                     _ signal: (Int) -> Float) -> LevelAnalyzer.Snapshot {
        var analyzer = LevelAnalyzer(sampleRate: sampleRate, channels: channels)
        let total = Int(seconds * sampleRate)
        let chunk = 2048
        let storage = (0..<channels).map { _ in UnsafeMutablePointer<Float>.allocate(capacity: chunk) }
        defer { storage.forEach { $0.deallocate() } }
        var pointers = storage
        var position = 0
        while position < total {
            let n = min(chunk, total - position)
            for ch in 0..<channels { for i in 0..<n { storage[ch][i] = signal(position + i) } }
            pointers.withUnsafeMutableBufferPointer { analyzer.process($0.baseAddress!, frames: n) }
            position += n
        }
        return analyzer.snapshot
    }

    @Test func interSamplePeakIsFoundAboveSamplePeak() {
        // fs/4 sine with a 45° phase: every sample is ±0.707 (−3 dBFS) but the waveform reaches 1.0.
        let s = run(seconds: 0.2) { Float(sin(.pi / 2 * Double($0) + .pi / 4)) }
        #expect(abs(s.samplePeakDB - -3.01) < 0.05)
        #expect(s.truePeakDB > -0.5 && s.truePeakDB < 0.3)
    }

    @Test func fullScaleRunsCountAsDigitalClipping() {
        // Mono, 0.5 sine with 5 consecutive full-scale samples every 1000 samples: 22 runs in 22 050 samples.
        let s = run(seconds: 0.5, channels: 1) { i in
            let phase = i % 1000
            return phase >= 500 && phase < 505 ? 1.0 : 0.5 * Float(sin(Double(i) * 0.05))
        }
        #expect(s.clipRuns == 22)
        #expect(s.overEvents >= 1)
    }

    @Test func quietSignalHasNoOversAndNoClips() {
        let s = run(seconds: 0.3) { 0.25 * Float(sin(Double($0) * 0.1)) }
        #expect(s.clipRuns == 0)
        #expect(s.overEvents == 0)
        #expect(s.truePeakDB < -11.5)
    }

    @Test func loudnessMatchesBS1770Calibration() {
        // Stereo 997 Hz sine at −6.02 dBFS reads ≈ −6.02 LUFS (a stereo sine's LUFS equals its dBFS level).
        for rate in [44_100.0, 48_000.0] {
            let s = run(sampleRate: rate, seconds: 5) { Float(0.5 * sin(2 * .pi * 997 * Double($0) / rate)) }
            let integrated = try? #require(s.loudness.integrated)
            #expect(abs((integrated ?? 0) - -6.02) < 0.15)
            #expect(abs((s.loudness.momentary ?? 0) - -6.02) < 0.15)
            #expect(abs((s.loudness.shortTerm ?? 0) - -6.02) < 0.15)
        }
    }

    @Test func silenceIsBelowTheAbsoluteGate() {
        let s = run(seconds: 2) { _ in 0 }
        #expect(s.loudness.integrated == nil)
        #expect(s.loudness.momentary == nil)
    }

    @Test func resetHoldClearsPeaksAndCounters() {
        var analyzer = LevelAnalyzer(sampleRate: 44_100, channels: 1)
        let p = UnsafeMutablePointer<Float>.allocate(capacity: 16)
        defer { p.deallocate() }
        for i in 0..<16 { p[i] = 1 }
        var channelPointers = [p]
        channelPointers.withUnsafeMutableBufferPointer { analyzer.process($0.baseAddress!, frames: 16) }
        #expect(analyzer.snapshot.clipRuns == 1)
        analyzer.resetHold()
        #expect(analyzer.snapshot.clipRuns == 0)
        #expect(analyzer.snapshot.samplePeak == [0])
    }
}
