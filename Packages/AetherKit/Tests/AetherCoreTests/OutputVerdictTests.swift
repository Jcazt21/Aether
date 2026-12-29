import CoreAudio
import Testing
@testable import AetherCore

@Suite struct OutputVerdictTests {
    private let full = DeviceVolume(scalar: 1)

    @Test func rateMismatchIsResampled() {
        #expect(OutputVerdict.evaluate(rateMatches: false, unityGain: true, volume: full, transport: .usb) == .resampled)
        #expect(OutputVerdict.evaluate(rateMatches: true, unityGain: false, volume: full, transport: .usb) == .resampled)
    }

    @Test func fullVolumeOnWiredDeviceIsBitPerfect() {
        #expect(OutputVerdict.evaluate(rateMatches: true, unityGain: true, volume: full, transport: .usb) == .bitPerfect)
        #expect(OutputVerdict.evaluate(rateMatches: true, unityGain: true, volume: nil, transport: .builtIn) == .bitPerfect)
    }

    @Test func attenuatedVolumeIsFlagged() {
        let half = DeviceVolume(scalar: 0.62, decibels: -8.4)
        #expect(OutputVerdict.evaluate(rateMatches: true, unityGain: true, volume: half, transport: .usb) == .volumeAttenuated(percent: 62))
        let muted = DeviceVolume(scalar: 1, isMuted: true)
        #expect(OutputVerdict.evaluate(rateMatches: true, unityGain: true, volume: muted, transport: .usb) == .volumeAttenuated(percent: 0))
    }

    @Test func bluetoothIsNeverBitPerfect() {
        #expect(OutputVerdict.evaluate(rateMatches: true, unityGain: true, volume: full, transport: .bluetooth) == .lossyLink)
    }

    @Test func transportCodesMapToTypes() {
        #expect(TransportType(code: kAudioDeviceTransportTypeUSB) == .usb)
        #expect(TransportType(code: kAudioDeviceTransportTypeBluetoothLE) == .bluetooth)
        #expect(TransportType(code: kAudioDeviceTransportTypeBuiltIn) == .builtIn)
        #expect(TransportType(code: 0) == .other)
    }

    @Test func defaultOutputInfoIsReadableWithoutCrashing() {
        // Hardware-dependent values stay optional; this only guards the CoreAudio calls.
        _ = OutputDevice.defaultOutput()?.info
    }
}
