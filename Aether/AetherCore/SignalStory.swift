import AetherCore
import Harvester

/// The Signal Path facts told in plain words, for listeners who don't read sample rates. All copy and thresholds live here.
struct SignalStory: Equatable {
    /// The step of the journey that changes the sound.
    enum Stage { case app, output }

    let title: String
    /// The verdict in a word or two, for the player bar.
    let chip: String
    let message: String
    let symbol: String
    /// Lossless and bit-perfect: the only case that earns the brand green.
    let isPristine: Bool
    let culprit: Stage?
    let sourceDetail: String
    let appDetail: String
    let outputDetail: String
    let deviceSymbol: String

    init(signal: SignalPath, isLossless: Bool?, isStream: Bool, formatLabel: String, bitPerfectEnabled: Bool) {
        let verdict = signal.verdict ?? (signal.isBitPerfect ? .bitPerfect : .resampled)
        isPristine = verdict == .bitPerfect && isLossless == true

        switch verdict {
        case .bitPerfect:
            symbol = "checkmark.seal.fill"
            culprit = nil
            if isLossless == true {
                title = "Untouched sound"
                chip = "Untouched"
                message = "You're hearing exactly what's in the \(isStream ? "stream" : "file")."
            } else {
                title = "No changes added"
                chip = "Unchanged"
                message = isLossless == false ? "This file is compressed; Æther plays it as it is." : "Æther plays it as it is."
            }
        case .volumeAttenuated(let percent):
            culprit = .output
            if signal.output.volume?.isMuted == true || percent == 0 {
                symbol = "speaker.slash.fill"
                title = "Muted"
                chip = "Muted"
                message = "Unmute to hear the music."
            } else {
                symbol = "speaker.wave.1.fill"
                title = "Almost untouched"
                chip = "Volume lowered"
                message = "Turn system volume to 100 % to send every bit."
            }
        case .lossyLink:
            symbol = "wave.3.right.circle.fill"
            culprit = .output
            title = "Compressed by Bluetooth"
            chip = "Bluetooth"
            message = "Use a cable or USB for the full quality."
        case .resampled:
            symbol = "arrow.triangle.2.circlepath.circle.fill"
            culprit = .app
            title = "Converted on the way"
            chip = "Converted"
            if signal.sourceRate == signal.deviceRate {
                message = "The level is being adjusted before it reaches your output."
            } else {
                let hint = bitPerfectEnabled
                    ? "Your output doesn't run at this rate."
                    : "Turn on Bit-perfect in Settings to match your output to each track."
                message = "\(SignalPath.khz(signal.sourceRate)) → \(SignalPath.khz(signal.deviceRate)) kHz. \(hint)"
            }
        }

        sourceDetail = switch isLossless {
        case true?: (["Lossless"] + [signal.bitDepth.map { "\($0)-bit" }, "\(SignalPath.khz(signal.sourceRate)) kHz"].compactMap { $0 })
            .joined(separator: " · ")
        case false?: "Compressed · \(formatLabel)"
        case nil: formatLabel
        }
        appDetail = culprit == .app ? "Converting" : "No changes"
        outputDetail = if let volume = signal.output.volume {
            volume.isMuted ? "Muted" : volume.isFullScale ? "Volume at maximum" : "Volume \(Int((volume.scalar * 100).rounded())) %"
        } else {
            "Volume set on the device"
        }
        deviceSymbol = switch signal.output.transport {
        case .builtIn: "laptopcomputer"
        case .bluetooth: "headphones"
        case .airPlay: "airplayaudio"
        case .hdmi, .displayPort: "tv"
        default: "hifispeaker.fill"
        }
    }

    static func distortion(clips: Int, overs: Int) -> String {
        if clips > 0 { return clips == 1 ? "Distorted once" : "Distorted \(clips) times" }
        return overs > 0 ? "Peaks over the limit" : "No distortion"
    }

    /// Integrated LUFS in everyday words.
    static func loudness(_ lufs: Double?) -> String {
        guard let lufs else { return "Measuring…" }
        return lufs >= -9 ? "Very loud" : lufs >= -13 ? "Loud" : "Moderate"
    }
}

/// What the player bar's download button offers for the previewed track.
enum PreviewDownload: Equatable {
    case available, inProgress, inLibrary, failed

    init(inMaster: Bool, phase: HarvestPhase?) {
        switch phase {
        case .queued, .resolving, .downloading, .verifying: self = .inProgress
        case .verified: self = .inLibrary
        case .failed: self = inMaster ? .inLibrary : .failed
        case .cancelled, nil: self = inMaster ? .inLibrary : .available
        }
    }
}
