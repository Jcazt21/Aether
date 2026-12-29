import AetherCore
import SwiftUI

struct SignalPopover: View {
    @Environment(PlayerModel.self) private var player

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            SectionLabel("Signal path")
            if let signal = player.signal, let now = player.current {
                row("Source", now.formatLabel)
                row("Output", "\(signal.deviceName) · \(Int(signal.deviceRate)) Hz")
                row("Link", linkSummary(signal.output))
                if let ms = signal.output.latencyMs, let frames = signal.output.bufferFrames {
                    row("Buffer", String(format: "%d fr · %.1f ms", frames, ms))
                }
                row("Volume", volumeSummary(signal.output.volume))
                verdict(signal)
            }
            SectionLabel("Level")
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: player.state != .playing)) { _ in
                MeterPanel(levels: player.engine.meter.current) { player.engine.meter.resetHold() }
            }
        }
        .padding(Tokens.Space.l)
        .frame(width: 340)
        .onAppear { player.meteringVisible = true }
        .onDisappear { player.meteringVisible = false }
        .task {
            while !Task.isCancelled {
                player.refreshSignal()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    // MARK: Signal path

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent { Readout(value, tone: .primary) } label: { Text(label).foregroundStyle(.secondary) }
    }

    private func linkSummary(_ output: OutputInfo) -> String {
        var parts = [output.transport.label]
        if let bits = output.bitDepth { parts.append("\(bits)-bit") }
        if let channels = output.channels { parts.append("\(channels) ch") }
        return parts.joined(separator: " · ")
    }

    private func volumeSummary(_ volume: DeviceVolume?) -> String {
        guard let volume else { return "Fixed (set on the device)" }
        if volume.isMuted { return "Muted" }
        let percent = Int((volume.scalar * 100).rounded())
        return volume.decibels.map { String(format: "%d %% · %.1f dB", percent, $0) } ?? "\(percent) %"
    }

    @ViewBuilder private func verdict(_ signal: SignalPath) -> some View {
        switch signal.verdict ?? (signal.isBitPerfect ? .bitPerfect : .resampled) {
        case .bitPerfect:
            Readout("BIT-PERFECT", tone: .signal)
        case .resampled:
            Readout("RESAMPLED \(Int(signal.sourceRate)) → \(Int(signal.deviceRate)) Hz", tone: .fault)
        case .volumeAttenuated(let percent):
            Readout("RATE MATCHED · VOLUME \(percent) %", tone: .primary)
            note("System volume below 100 % attenuates the signal digitally on most devices.")
        case .lossyLink:
            Readout("RATE MATCHED · BLUETOOTH IS LOSSY", tone: .primary)
            note("Bluetooth re-encodes the audio (SBC/AAC), so this is not bit-perfect.")
        }
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Level bars, clip indicator and loudness readouts, all driven by one meter snapshot per frame.
struct MeterPanel: View {
    let levels: MeterTap.Levels
    let resetHold: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            LevelMeter(levels: levels)
            clipRow
            loudnessRow
        }
    }

    private var clipRow: some View {
        let analysis = levels.analysis
        let hasClip = analysis.clipRuns > 0
        let hasOver = analysis.overEvents > 0
        return VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            HStack(spacing: Tokens.Space.s) {
                Button(action: resetHold) {
                    Readout(hasClip ? "CLIP ×\(analysis.clipRuns)" : hasOver ? "OVER ×\(analysis.overEvents)" : "NO CLIP",
                            tone: hasClip || hasOver ? .fault : .signal)
                }
                .buttonStyle(.plain)
                .help("Tap to reset the peak hold and counters")
                .accessibilityLabel("Clip indicator")
                Spacer()
                Readout(String(format: "peak %+.1f dBFS · true %+.1f dBTP", analysis.samplePeakDB, analysis.truePeakDB), tone: .secondary)
            }
            if hasOver {
                Text("The track itself peaks above 0 dBFS. Æther adds no gain.")
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var loudnessRow: some View {
        let loudness = levels.analysis.loudness
        func value(_ lufs: Double?) -> String { lufs.map { String(format: "%.1f", $0) } ?? "—" }
        return HStack {
            Readout("LUFS", tone: .tertiary)
            Spacer()
            Readout("M \(value(loudness.momentary))  S \(value(loudness.shortTerm))  I \(value(loudness.integrated))", tone: .primary)
        }
    }
}

struct LevelMeter: View {
    let levels: MeterTap.Levels

    var body: some View {
        VStack(spacing: Tokens.Space.xs) {
            ForEach(levels.peak.indices, id: \.self) { ch in
                let db = Self.decibels(levels.peak[ch])
                let held = levels.analysis.samplePeak.indices.contains(ch) ? Self.decibels(levels.analysis.samplePeak[ch]) : nil
                HStack(spacing: Tokens.Space.s) {
                    Readout(ch == 0 ? "L" : "R", tone: .tertiary)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Tokens.hairline)
                        Capsule().fill(db > -0.1 ? AnyShapeStyle(Tokens.fault) : AnyShapeStyle(Tokens.signal))
                            .scaleEffect(x: Self.fraction(db), y: 1, anchor: .leading)
                        if let held, held > -60 {
                            GeometryReader { geometry in
                                Rectangle()
                                    .fill(held > -0.1 ? AnyShapeStyle(Tokens.fault) : AnyShapeStyle(.secondary))
                                    .frame(width: 2, height: 7)
                                    .offset(x: max(geometry.size.width * Self.fraction(held) - 2, 0), y: -2)
                            }
                        }
                    }
                    .frame(height: 3)
                    Readout(db <= -60 ? "-∞" : String(format: "%.1f", db)).frame(width: 40, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Level meter")
    }

    private static func decibels(_ linear: Float) -> Double { 20 * log10(max(Double(linear), 0.000_01)) }
    private static func fraction(_ db: Double) -> Double { min(max((db + 60) / 60, 0), 1) }
}
