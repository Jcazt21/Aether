import CoreAudio
import Foundation
import Testing
@testable import AetherCore
import TestSupport

/// A stand-in output: records what would have been done to the real DAC.
private final class FakeDevice: SampleRateDevice, @unchecked Sendable {
    let id: AudioObjectID
    let name: String
    var nominalSampleRate: Double
    var info: OutputInfo { .unknown }

    init(id: AudioObjectID, name: String, rate: Double) { (self.id, self.name, nominalSampleRate) = (id, name, rate) }
    func bestRate(for source: Double) -> Double { source }
    func setNominalSampleRate(_ rate: Double) throws { nominalSampleRate = rate }
}

@MainActor
@Suite(.enabled(if: OutputDevice.defaultOutput() != nil), .serialized)
struct DeviceRateTests {
    @Test func restoresTheDeviceItChangedNotTheCurrentOne() throws {
        let dac = FakeDevice(id: 1, name: "DAC", rate: 96_000)
        let speakers = FakeDevice(id: 2, name: "Speakers", rate: 48_000)
        var current = dac
        let engine = PlaybackEngine(outputDevice: { current })

        _ = try engine.load(try AudioFixture.makeFLAC(seconds: 0.2).url, bitDepth: 16)
        #expect(dac.nominalSampleRate == 44_100)

        current = speakers
        engine.restoreDeviceRate()

        #expect(dac.nominalSampleRate == 96_000)
        #expect(speakers.nominalSampleRate == 48_000)
    }

    @Test func restoresEveryDeviceItTouched() throws {
        let dac = FakeDevice(id: 1, name: "DAC", rate: 96_000)
        let speakers = FakeDevice(id: 2, name: "Speakers", rate: 48_000)
        var current = dac
        let engine = PlaybackEngine(outputDevice: { current })
        let url = try AudioFixture.makeFLAC(seconds: 0.2).url

        _ = try engine.load(url, bitDepth: 16)
        current = speakers
        _ = try engine.load(url, bitDepth: 16)
        engine.restoreDeviceRate()

        #expect(dac.nominalSampleRate == 96_000)
        #expect(speakers.nominalSampleRate == 48_000)
    }
}
