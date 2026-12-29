public import CoreAudio
import Foundation

public enum OutputDeviceError: Error, Equatable, Sendable { case coreAudio(Int32) }

/// What the player needs from an output device. `OutputDevice` is the real one; tests supply their own.
public protocol SampleRateDevice: Sendable {
    var id: AudioObjectID { get }
    var name: String { get }
    var nominalSampleRate: Double { get }
    var info: OutputInfo { get }
    func bestRate(for source: Double) -> Double
    func setNominalSampleRate(_ rate: Double) throws
}

/// Thin CoreAudio HAL wrapper for the system default output device.
public struct OutputDevice: SampleRateDevice, Equatable {
    public let id: AudioObjectID

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    public static func defaultOutput() -> OutputDevice? {
        var id = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return status == noErr && id != 0 ? OutputDevice(id: id) : nil
    }

    public var name: String {
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var addr = Self.address(kAudioObjectPropertyName)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr, let value = name?.takeRetainedValue() else { return "" }
        return value as String
    }

    public var nominalSampleRate: Double {
        var rate = Float64(0)
        var size = UInt32(MemoryLayout<Float64>.size)
        var addr = Self.address(kAudioDevicePropertyNominalSampleRate)
        AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate)
        return rate
    }

    public var availableSampleRates: [Double] {
        var addr = Self.address(kAudioDevicePropertyAvailableNominalSampleRates)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ranges = [AudioValueRange](repeating: AudioValueRange(), count: Int(size) / MemoryLayout<AudioValueRange>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &ranges) == noErr else { return [] }
        return Array(Set(ranges.flatMap { [$0.mMinimum, $0.mMaximum] })).sorted()
    }

    public func setNominalSampleRate(_ rate: Double) throws {
        var value = Float64(rate)
        var addr = Self.address(kAudioDevicePropertyNominalSampleRate)
        let status = AudioObjectSetPropertyData(id, &addr, 0, nil, UInt32(MemoryLayout<Float64>.size), &value)
        guard status == noErr else { throw OutputDeviceError.coreAudio(status) }
    }

    public func bestRate(for source: Double) -> Double { Self.bestRate(for: source, among: availableSampleRates) }

    /// Exact match → bit-perfect. Otherwise the highest rate that divides the source evenly (cleanest
    /// resample, e.g. 176.4 → 88.2), otherwise the highest rate available.
    public static func bestRate(for source: Double, among rates: [Double]) -> Double {
        guard !rates.isEmpty else { return source }
        if rates.contains(source) { return source }
        if let divisor = rates.filter({ source.truncatingRemainder(dividingBy: $0) == 0 }).max() { return divisor }
        if let multiple = rates.filter({ $0.truncatingRemainder(dividingBy: source) == 0 }).min() { return multiple }
        return rates.max()!
    }
}

// MARK: Output details (transport, physical format, buffer/latency, system volume)

extension OutputDevice {
    private func value<T: BitwiseCopyable>(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput,
                          element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain, on object: AudioObjectID? = nil,
                          as type: T.Type, default zero: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        let target = object ?? id
        guard AudioObjectHasProperty(target, &address) else { return nil }
        var result = zero
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(target, &address, 0, nil, &size, &result) == noErr ? result : nil
    }

    private var firstOutputStream: AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(0)
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioObjectID>.size) else { return nil }
        var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &streams) == noErr else { return nil }
        return streams.first
    }

    public var transportType: TransportType {
        value(kAudioDevicePropertyTransportType, scope: kAudioObjectPropertyScopeGlobal, as: UInt32.self, default: 0).map(TransportType.init(code:)) ?? .other
    }

    /// Current system volume. nil when the device offers no software volume control.
    public var volume: DeviceVolume? {
        let muted = (value(kAudioDevicePropertyMute, as: UInt32.self, default: 0) ?? 0) != 0
        // 'vmvc': the virtual main volume, which also covers devices that only expose per-channel controls.
        let virtualMain: AudioObjectPropertySelector = 0x766D_7663
        if let scalar = value(virtualMain, as: Float32.self, default: 0) ?? value(kAudioDevicePropertyVolumeScalar, as: Float32.self, default: 0) {
            let dB = value(kAudioDevicePropertyVolumeDecibels, as: Float32.self, default: 0).map(Double.init)
            return DeviceVolume(scalar: Double(scalar), decibels: dB, isMuted: muted)
        }
        let channels = (1...2).compactMap { value(kAudioDevicePropertyVolumeScalar, element: AudioObjectPropertyElement($0), as: Float32.self, default: 0) }
        guard !channels.isEmpty else { return nil }
        return DeviceVolume(scalar: Double(channels.reduce(0, +)) / Double(channels.count), decibels: nil, isMuted: muted)
    }

    public var info: OutputInfo {
        var info = OutputInfo(transport: transportType, volume: volume)
        let buffer = value(kAudioDevicePropertyBufferFrameSize, as: UInt32.self, default: 0)
        info.bufferFrames = buffer.map(Int.init)
        if let stream = firstOutputStream,
           let format = value(kAudioStreamPropertyPhysicalFormat, scope: kAudioObjectPropertyScopeGlobal, on: stream,
                              as: AudioStreamBasicDescription.self, default: AudioStreamBasicDescription()) {
            info.bitDepth = format.mBitsPerChannel > 0 ? Int(format.mBitsPerChannel) : nil
            info.channels = format.mChannelsPerFrame > 0 ? Int(format.mChannelsPerFrame) : nil
        }
        let rate = nominalSampleRate
        if rate > 0, let buffer {
            let device = value(kAudioDevicePropertyLatency, as: UInt32.self, default: 0) ?? 0
            let safety = value(kAudioDevicePropertySafetyOffset, as: UInt32.self, default: 0) ?? 0
            let stream = firstOutputStream.flatMap { value(kAudioStreamPropertyLatency, scope: kAudioObjectPropertyScopeGlobal, on: $0, as: UInt32.self, default: 0) } ?? 0
            info.latencyMs = Double(device + safety + stream + buffer) / rate * 1000
        }
        return info
    }
}
