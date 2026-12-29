import AetherCore
import Testing
@testable import Aether

@MainActor
@Suite struct SignalStoryTests {
    private func story(
        _ verdict: OutputVerdict, lossless: Bool? = true, stream: Bool = false, label: String = "ALAC 24/48",
        bitPerfectOn: Bool = true, sourceRate: Double = 48_000, deviceRate: Double = 48_000,
        transport: TransportType = .builtIn, volume: DeviceVolume? = DeviceVolume(scalar: 1)
    ) -> SignalStory {
        let signal = SignalPath(sourceRate: sourceRate, bitDepth: 24, deviceRate: deviceRate, deviceName: "Speakers",
                                isBitPerfect: verdict == .bitPerfect,
                                output: OutputInfo(transport: transport, volume: volume), verdict: verdict)
        return SignalStory(signal: signal, isLossless: lossless, isStream: stream, formatLabel: label,
                           bitPerfectEnabled: bitPerfectOn)
    }

    @Test func losslessBitPerfectIsUntouched() {
        let s = story(.bitPerfect)
        #expect(s.title == "Untouched sound")
        #expect(s.message == "You're hearing exactly what's in the file.")
        #expect(s.isPristine)
        #expect(s.culprit == nil)
        #expect(s.sourceDetail == "Lossless · 24-bit · 48 kHz")
        #expect(s.appDetail == "No changes")
        #expect(s.outputDetail == "Volume at maximum")
        #expect(story(.bitPerfect, stream: true).message == "You're hearing exactly what's in the stream.")
    }

    @Test func compressedOrUnknownSourceNeverClaimsLossless() {
        let lossy = story(.bitPerfect, lossless: false, label: "AAC 256")
        #expect(lossy.title == "No changes added")
        #expect(lossy.message == "This file is compressed; Æther plays it as it is.")
        #expect(lossy.sourceDetail == "Compressed · AAC 256")
        #expect(!lossy.isPristine)

        let unknown = story(.bitPerfect, lossless: nil, label: "M4A")
        #expect(unknown.title == "No changes added")
        #expect(unknown.message == "Æther plays it as it is.")
        #expect(unknown.sourceDetail == "M4A")
        #expect(!unknown.isPristine)
    }

    @Test func loweredVolumeBlamesTheOutput() {
        let s = story(.volumeAttenuated(percent: 60), volume: DeviceVolume(scalar: 0.6))
        #expect(s.title == "Almost untouched")
        #expect(s.message == "Turn system volume to 100 % to send every bit.")
        #expect(s.outputDetail == "Volume 60 %")
        #expect(s.culprit == .output)
    }

    @Test func mutedAndFixedVolume() {
        let muted = story(.volumeAttenuated(percent: 0), volume: DeviceVolume(scalar: 1, isMuted: true))
        #expect(muted.title == "Muted")
        #expect(muted.outputDetail == "Muted")
        #expect(story(.bitPerfect, volume: nil).outputDetail == "Volume set on the device")
    }

    @Test func bluetoothIsBlamedOnTheLink() {
        let s = story(.lossyLink, transport: .bluetooth)
        #expect(s.title == "Compressed by Bluetooth")
        #expect(s.message == "Use a cable or USB for the full quality.")
        #expect(s.culprit == .output)
    }

    @Test func resamplingExplainsHowToFixIt() {
        let off = story(.resampled, bitPerfectOn: false, sourceRate: 96_000)
        #expect(off.title == "Converted on the way")
        #expect(off.message == "96 → 48 kHz. Turn on Bit-perfect in Settings to match your output to each track.")
        #expect(off.culprit == .app)
        #expect(off.appDetail == "Converting")

        let on = story(.resampled, sourceRate: 88_200)
        #expect(on.message == "88.2 → 48 kHz. Your output doesn't run at this rate.")
    }

    @Test func distortionInPlainWords() {
        #expect(SignalStory.distortion(clips: 0, overs: 0) == "No distortion")
        #expect(SignalStory.distortion(clips: 1, overs: 0) == "Distorted once")
        #expect(SignalStory.distortion(clips: 3, overs: 2) == "Distorted 3 times")
        #expect(SignalStory.distortion(clips: 0, overs: 2) == "Peaks over the limit")
    }

    @Test(arguments: [(nil, "Measuring…"), (-8.0, "Very loud"), (-9.0, "Very loud"), (-11.5, "Loud"),
                      (-13.0, "Loud"), (-13.1, "Moderate")] as [(Double?, String)])
    func loudnessInPlainWords(lufs: Double?, expected: String) {
        #expect(SignalStory.loudness(lufs) == expected)
    }
}
