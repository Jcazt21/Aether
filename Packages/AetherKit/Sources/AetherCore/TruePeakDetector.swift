import Foundation

/// 4× oversampled peak estimate (windowed-sinc polyphase interpolator, in the spirit of ITU-R BS.1770 Annex 2).
/// A DAC reconstructs the waveform between samples, so a signal whose samples peak at −3 dBFS can still
/// swing above 0 dBFS. Allocation-free after `init`; one instance per channel.
struct TruePeakDetector {
    private static let factor = 4
    private static let taps = 13   // per phase

    private let coefficients: [Float]   // phase-major: coefficients[phase * taps + k]
    private var history: [Float]        // newest first

    init() {
        let length = Self.factor * (Self.taps - 1) + 1   // 49, centered on a sample
        let center = Double(length - 1) / 2
        var table = [Float](repeating: 0, count: Self.factor * Self.taps)
        for m in 0..<length {
            let t = (Double(m) - center) / Double(Self.factor)
            let sinc = t == 0 ? 1 : sin(.pi * t) / (.pi * t)
            let window = 0.5 - 0.5 * cos(2 * .pi * Double(m) / Double(length - 1))
            table[(m % Self.factor) * Self.taps + m / Self.factor] = Float(sinc * window)
        }
        coefficients = table
        history = [Float](repeating: 0, count: Self.taps)
    }

    /// Largest magnitude among the four interpolated points ending at this sample.
    mutating func process(_ sample: Float) -> Float {
        var i = Self.taps - 1
        while i > 0 { history[i] = history[i - 1]; i -= 1 }
        history[0] = sample
        var peak = abs(sample)
        for phase in 0..<Self.factor {
            var acc: Float = 0
            let base = phase * Self.taps
            for k in 0..<Self.taps { acc += coefficients[base + k] * history[k] }
            peak = max(peak, abs(acc))
        }
        return peak
    }
}
