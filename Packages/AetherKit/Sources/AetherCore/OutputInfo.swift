import CoreAudio
import Foundation

public enum TransportType: Equatable, Sendable {
    case builtIn, usb, bluetooth, airPlay, hdmi, displayPort, thunderbolt, virtual, aggregate, other

    public init(code: UInt32) {
        switch code {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: self = .bluetooth
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        case kAudioDeviceTransportTypeAggregate: self = .aggregate
        default: self = .other
        }
    }

    public var label: String {
        switch self {
        case .builtIn: "Built-in"
        case .usb: "USB"
        case .bluetooth: "Bluetooth"
        case .airPlay: "AirPlay"
        case .hdmi: "HDMI"
        case .displayPort: "DisplayPort"
        case .thunderbolt: "Thunderbolt"
        case .virtual: "Virtual"
        case .aggregate: "Aggregate"
        case .other: "Other"
        }
    }

    /// Bluetooth always re-encodes the audio with a lossy codec (SBC/AAC/…), whatever the sample rate says.
    public var isLossyLink: Bool { self == .bluetooth }
}

public struct DeviceVolume: Equatable, Sendable {
    /// 0…1, as the system volume slider.
    public var scalar: Double
    public var decibels: Double?
    public var isMuted: Bool

    public init(scalar: Double, decibels: Double? = nil, isMuted: Bool = false) {
        self.scalar = scalar
        self.decibels = decibels
        self.isMuted = isMuted
    }

    public var isFullScale: Bool { !isMuted && scalar >= 0.999 }
}

/// Everything CoreAudio can tell us about the default output beyond its name and sample rate.
public struct OutputInfo: Equatable, Sendable {
    public var transport: TransportType = .other
    public var bitDepth: Int?
    public var channels: Int?
    public var bufferFrames: Int?
    public var latencyMs: Double?
    /// nil when the device exposes no software volume (fixed-level or controlled on the hardware itself).
    public var volume: DeviceVolume?
    public static let unknown = OutputInfo()

    public init(transport: TransportType = .other, bitDepth: Int? = nil, channels: Int? = nil, bufferFrames: Int? = nil,
                latencyMs: Double? = nil, volume: DeviceVolume? = nil) {
        self.transport = transport
        self.bitDepth = bitDepth
        self.channels = channels
        self.bufferFrames = bufferFrames
        self.latencyMs = latencyMs
        self.volume = volume
    }
}

/// What the Signal Path panel concludes about the chain, decided from facts only.
public enum OutputVerdict: Equatable, Sendable {
    case bitPerfect
    case resampled
    /// Rate matches but the system volume is below 100 %: macOS attenuates digitally on most devices.
    case volumeAttenuated(percent: Int)
    /// Rate matches but the link re-encodes the audio (Bluetooth).
    case lossyLink

    public static func evaluate(rateMatches: Bool, unityGain: Bool, volume: DeviceVolume?, transport: TransportType) -> OutputVerdict {
        guard rateMatches, unityGain else { return .resampled }
        if transport.isLossyLink { return .lossyLink }
        if let volume, !volume.isFullScale { return .volumeAttenuated(percent: volume.isMuted ? 0 : Int((volume.scalar * 100).rounded())) }
        return .bitPerfect
    }
}
