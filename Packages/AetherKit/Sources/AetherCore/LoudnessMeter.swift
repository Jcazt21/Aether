import Foundation

public struct LoudnessReading: Equatable, Sendable {
    /// LUFS over the last 400 ms.
    public var momentary: Double?
    /// LUFS over the last 3 s.
    public var shortTerm: Double?
    /// Gated programme loudness since the meter started (ITU-R BS.1770 / EBU R128).
    public var integrated: Double?
    public static let empty = LoudnessReading()
}

/// ITU-R BS.1770 K-weighted loudness. Energy is gathered in 100 ms sub-blocks; a 400 ms block is the mean of
/// 4 of them (75 % overlap). Integrated loudness uses a fixed histogram, so nothing allocates while running.
struct LoudnessMeter {
    private struct Biquad {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var z1 = 0.0, z2 = 0.0
        mutating func run(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }
    }

    private static let binsPerLU = 10.0
    private static let floorLUFS = -70.0
    private static let binCount = 1000
    private static let offset = -0.691

    private var shelf: [Biquad]
    private var highPass: [Biquad]
    private let measured: Int
    private let subBlockFrames: Int
    private var framesInBlock = 0
    private var sumSquares = 0.0
    private var recent = [Double](repeating: 0, count: 30)
    private var recentCount = 0
    private var recentHead = 0
    private var histogramCount = [Int](repeating: 0, count: binCount)
    private var histogramEnergy = [Double](repeating: 0, count: binCount)
    private(set) var reading = LoudnessReading.empty

    init(sampleRate: Double, channels: Int) {
        measured = min(max(channels, 1), 2)
        subBlockFrames = max(Int((sampleRate / 10).rounded()), 1)

        let shelfK = tan(.pi * 1681.974450955533 / sampleRate)
        let vh = pow(10, 3.999843853973347 / 20), vb = pow(vh, 0.4996667741545416)
        let q1 = 0.7071752369554196
        let a0 = 1 + shelfK / q1 + shelfK * shelfK
        let shelfBiquad = Biquad(b0: (vh + vb * shelfK / q1 + shelfK * shelfK) / a0,
                                 b1: 2 * (shelfK * shelfK - vh) / a0,
                                 b2: (vh - vb * shelfK / q1 + shelfK * shelfK) / a0,
                                 a1: 2 * (shelfK * shelfK - 1) / a0,
                                 a2: (1 - shelfK / q1 + shelfK * shelfK) / a0)

        let hpK = tan(.pi * 38.13547087602444 / sampleRate)
        let q2 = 0.5003270373238773
        let h0 = 1 + hpK / q2 + hpK * hpK
        let hpBiquad = Biquad(b0: 1, b1: -2, b2: 1,
                              a1: 2 * (hpK * hpK - 1) / h0, a2: (1 - hpK / q2 + hpK * hpK) / h0)

        shelf = [Biquad](repeating: shelfBiquad, count: measured)
        highPass = [Biquad](repeating: hpBiquad, count: measured)
    }

    mutating func process(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
        for i in 0..<frames {
            for ch in 0..<measured {
                let y = highPass[ch].run(shelf[ch].run(Double(data[ch][i])))
                sumSquares += y * y
            }
            framesInBlock += 1
            if framesInBlock == subBlockFrames { finishSubBlock() }
        }
    }

    private static func lufs(_ energy: Double) -> Double { offset + 10 * log10(energy) }

    private mutating func finishSubBlock() {
        let energy = sumSquares / Double(subBlockFrames)
        sumSquares = 0
        framesInBlock = 0
        recent[recentHead] = energy
        recentHead = (recentHead + 1) % recent.count
        recentCount = min(recentCount + 1, recent.count)

        func mean(last n: Int, in meter: LoudnessMeter) -> Double {
            var total = 0.0
            for j in 1...n { total += meter.recent[(meter.recentHead - j + meter.recent.count) % meter.recent.count] }
            return total / Double(n)
        }

        if recentCount >= 4 {
            let block = mean(last: 4, in: self)
            if block > 0 {
                let loudness = Self.lufs(block)
                reading.momentary = loudness
                if loudness > Self.floorLUFS {
                    let bin = min(max(Int((loudness - Self.floorLUFS) * Self.binsPerLU), 0), Self.binCount - 1)
                    histogramCount[bin] += 1
                    histogramEnergy[bin] += block
                    reading.integrated = integrated()
                }
            } else {
                reading.momentary = nil
            }
        }
        if recentCount >= 30 {
            let short = mean(last: 30, in: self)
            reading.shortTerm = short > 0 ? Self.lufs(short) : nil
        }
    }

    private func integrated() -> Double? {
        var count = 0, energy = 0.0
        for i in 0..<Self.binCount { count += histogramCount[i]; energy += histogramEnergy[i] }
        guard count > 0 else { return nil }
        let relativeGate = Self.lufs(energy / Double(count)) - 10
        let start = min(max(Int(ceil((relativeGate - Self.floorLUFS) * Self.binsPerLU)), 0), Self.binCount)
        var gatedCount = 0, gatedEnergy = 0.0
        for i in start..<Self.binCount { gatedCount += histogramCount[i]; gatedEnergy += histogramEnergy[i] }
        return gatedCount > 0 ? Self.lufs(gatedEnergy / Double(gatedCount)) : nil
    }
}
