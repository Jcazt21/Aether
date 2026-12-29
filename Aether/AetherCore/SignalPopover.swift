import AetherCore
import SwiftUI

struct SignalPopover: View {
    @Environment(PlayerModel.self) private var player
    @Environment(Preferences.self) private var preferences
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("signalPath.showDetails") private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.m) {
            SectionLabel("Signal path")
            if let signal = player.signal, let now = player.current {
                let story = SignalStory(signal: signal, isLossless: now.isLossless, isStream: !now.url.isFileURL,
                                        formatLabel: now.formatLabel, bitPerfectEnabled: preferences.bitPerfect)
                headline(story)
                journey(story, deviceName: signal.deviceName)
            }
            Divider()
            meters { MeterPanel(levels: $0) { player.engine.meter.resetHold() } }
            Divider()
            detailsToggle
            if showDetails { details }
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

    /// Re-renders its content with fresh meter readings while audio plays.
    private func meters(@ViewBuilder _ content: @escaping (MeterTap.Levels) -> some View) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: player.state != .playing)) { _ in
            content(player.engine.meter.current)
        }
    }

    // MARK: Story

    private func headline(_ story: SignalStory) -> some View {
        HStack(alignment: .top, spacing: Tokens.Space.m) {
            Image(systemName: story.symbol)
                .font(.title)
                .foregroundStyle(story.isPristine ? AnyShapeStyle(Tokens.signal) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
                Text(story.title).font(.title3.weight(.semibold))
                    .foregroundStyle(story.isPristine ? AnyShapeStyle(Tokens.signal) : AnyShapeStyle(.primary))
                Text(story.message).font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func journey(_ story: SignalStory, deviceName: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            step("music.note", "Your song", story.sourceDetail, story)
            connector(story)
            step("waveform", "Æther", story.appDetail, story, marked: story.culprit == .app)
            connector(story)
            step(story.deviceSymbol, deviceName, story.outputDetail, story, marked: story.culprit == .output)
        }
    }

    private static let badge: CGFloat = 30

    private func step(_ symbol: String, _ name: String, _ detail: String, _ story: SignalStory, marked: Bool = false) -> some View {
        HStack(spacing: Tokens.Space.m) {
            Image(systemName: symbol)
                .font(.callout)
                .foregroundStyle(story.isPristine ? AnyShapeStyle(Tokens.signal) : AnyShapeStyle(.primary))
                .frame(width: Self.badge, height: Self.badge)
                .background(Circle().fill(Tokens.hairline))
                .overlay { if marked { Circle().strokeBorder(.primary, lineWidth: 1.5) } }
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: detail).font(.caption)
                    .foregroundStyle(marked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The line between two steps, with a pulse flowing down it while music plays.
    private func connector(_ story: SignalStory) -> some View {
        let color = story.isPristine ? Tokens.signal : Color.secondary
        let height: CGFloat = 18, pulse: CGFloat = 8
        let flowing = player.state == .playing && !reduceMotion
        return TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !flowing)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2
            ZStack(alignment: .top) {
                Rectangle().fill(color.opacity(0.35))
                if flowing {
                    Capsule().fill(color).frame(height: pulse).offset(y: -pulse + (height + pulse) * phase)
                }
            }
            .frame(width: 2, height: height)
            .clipped()
        }
        .frame(width: Self.badge)
        .accessibilityHidden(true)
    }

    // MARK: Technical details

    private var detailsToggle: some View {
        Button { showDetails.toggle() } label: {
            HStack(spacing: Tokens.Space.s) {
                Image(systemName: showDetails ? "chevron.down" : "chevron.right").frame(width: 10)
                Text("Technical details")
                Spacer()
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(showDetails ? "Expanded" : "Collapsed")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            if let signal = player.signal, let now = player.current {
                row("Source", now.formatLabel, "Format of the track: codec, bit depth and sample rate in kHz.")
                row("Output", "\(signal.deviceName) · \(Int(signal.deviceRate)) Hz",
                    "The device you're listening on and how many samples per second it plays.")
                row("Link", linkSummary(signal.output), "How the device is connected, its bit depth and channels.")
                if let ms = signal.output.latencyMs, let frames = signal.output.bufferFrames {
                    row("Buffer", String(format: "%d fr · %.1f ms", frames, ms),
                        "Audio prepared ahead of time, and the delay it adds.")
                }
                row("Volume", volumeSummary(signal.output.volume), "System volume. 0 dB means nothing is turned down.")
            }
            meters { levels in
                let analysis = levels.analysis
                VStack(alignment: .leading, spacing: Tokens.Space.s) {
                    row("Peak", peak(analysis.samplePeakDB, "dBFS"),
                        "Loudest sample so far. 0 dBFS is the digital ceiling.")
                    row("True peak", peak(analysis.truePeakDB, "dBTP"),
                        "Loudest point of the rebuilt wave, which can sit between samples.")
                    row("LUFS", "M \(value(analysis.loudness.momentary))  S \(value(analysis.loudness.shortTerm))  I \(value(analysis.loudness.integrated))",
                        "Perceived loudness: momentary, short-term (3 s) and integrated since playback was measured.")
                }
            }
        }
    }

    private func peak(_ db: Double, _ unit: String) -> String { db <= -60 ? "-∞ \(unit)" : String(format: "%+.1f %@", db, unit) }

    private func value(_ lufs: Double?) -> String { lufs.map { String(format: "%.1f", $0) } ?? "—" }

    private func row(_ label: LocalizedStringKey, _ value: String, _ explanation: LocalizedStringKey) -> some View {
        LabeledContent { Readout(value, tone: .primary) } label: { Text(label).font(.caption).foregroundStyle(.secondary) }
            .help(explanation)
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
}


/// Level bars plus distortion and loudness in plain words, all driven by one meter snapshot per frame.
struct MeterPanel: View {
    let levels: MeterTap.Levels
    let resetHold: () -> Void

    var body: some View {
        let analysis = levels.analysis
        let hasClip = analysis.clipRuns > 0
        let hasOver = analysis.overEvents > 0
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            LevelMeter(levels: levels)
            HStack {
                Button(action: resetHold) {
                    Label(SignalStory.distortion(clips: analysis.clipRuns, overs: analysis.overEvents),
                          systemImage: hasClip || hasOver ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(hasClip || hasOver ? Tokens.fault : Tokens.signal)
                }
                .buttonStyle(.plain)
                .help("Click to reset the peak hold and counters")
                Spacer()
                Text(SignalStory.loudness(analysis.loudness.integrated))
                    .foregroundStyle(.secondary)
                    .help("Overall loudness of what you've heard so far")
            }
            .font(.caption)
            if hasOver {
                Text("The track itself goes over the limit. Æther adds no gain.")
                    .font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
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
