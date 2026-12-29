import AetherCore
import Harvester
import Testing
@testable import Aether

@MainActor
@Suite struct PlayerBarTests {
    private func chip(_ verdict: OutputVerdict, lossless: Bool? = true, muted: Bool = false) -> String {
        let signal = SignalPath(sourceRate: 44_100, bitDepth: 16, deviceRate: 44_100, deviceName: "Speakers",
                                isBitPerfect: verdict == .bitPerfect,
                                output: OutputInfo(volume: DeviceVolume(scalar: 1, isMuted: muted)), verdict: verdict)
        return SignalStory(signal: signal, isLossless: lossless, isStream: false, formatLabel: "FLAC 16/44.1",
                           bitPerfectEnabled: true).chip
    }

    @Test func chipSaysItInOneOrTwoWords() {
        #expect(chip(.bitPerfect) == "Untouched")
        #expect(chip(.bitPerfect, lossless: false) == "Unchanged")
        #expect(chip(.bitPerfect, lossless: nil) == "Unchanged")
        #expect(chip(.volumeAttenuated(percent: 60)) == "Volume lowered")
        #expect(chip(.volumeAttenuated(percent: 0), muted: true) == "Muted")
        #expect(chip(.lossyLink) == "Bluetooth")
        #expect(chip(.resampled) == "Converted")
    }

    @Test func downloadButtonFollowsTheJobAndTheLibrary() {
        #expect(PreviewDownload(inMaster: false, phase: nil) == .available)
        #expect(PreviewDownload(inMaster: false, phase: .cancelled) == .available)
        #expect(PreviewDownload(inMaster: false, phase: .queued) == .inProgress)
        #expect(PreviewDownload(inMaster: false, phase: .resolving) == .inProgress)
        #expect(PreviewDownload(inMaster: false, phase: .verifying(0.5)) == .inProgress)
        #expect(PreviewDownload(inMaster: false, phase: .failed("x")) == .failed)
        #expect(PreviewDownload(inMaster: true, phase: nil) == .inLibrary)
        #expect(PreviewDownload(inMaster: true, phase: .failed("x")) == .inLibrary)
    }
}
