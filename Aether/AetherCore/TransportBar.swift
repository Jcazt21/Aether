import AetherCore
import Cosmos
import Harvester
import HiFiClient
import SwiftUI

struct TransportBar: View {
    @Environment(PlayerModel.self) private var player
    @Environment(Preferences.self) private var preferences
    @Environment(HarvesterStore.self) private var harvester
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale
    @State private var showSignal = false

    var body: some View {
        if let now = player.current {
            GlassEffectContainer(spacing: Tokens.Space.s) {
                HStack(spacing: Tokens.Space.l) {
                    HStack(spacing: Tokens.Space.xs) {
                        transportButton("backward.fill", "Previous") { player.previous() }
                        transportButton(player.state == .playing ? "pause.fill" : "play.fill",
                                        player.state == .playing ? "Pause" : "Play", large: true) { player.toggle() }
                        transportButton("forward.fill", "Next") { player.next() }
                    }

                    HStack(spacing: Tokens.Space.m) {
                        artwork(now)
                        VStack(alignment: .leading, spacing: 3) {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(now.title).font(.callout.weight(.semibold)).lineLimit(1)
                                Text(player.previewingTrack == nil ? now.artist : "\(now.artist) · TIDAL preview")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            ProgressLine()
                        }
                    }
                    .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)

                    HStack(spacing: Tokens.Space.s) {
                        // While the next preview loads, the bar still shows the old song: no button for the wrong one.
                        if let track = player.previewingTrack, !player.isPreparingPreview { downloadButton(track) }
                        qualityChip(now)
                    }
                }
                .padding(.horizontal, Tokens.Space.l)
                .padding(.vertical, Tokens.Space.s)
                .background {
                    if reduceTransparency { Capsule().fill(Tokens.surface).overlay(Capsule().strokeBorder(Tokens.hairline)) }
                }
                .glassEffect(reduceTransparency ? .identity : .regular, in: .capsule)
            }
            .frame(maxWidth: 720)
            .padding(.horizontal, Tokens.Space.l)
            .padding(.bottom, Tokens.Space.m)
            .frame(maxWidth: .infinity)
            // Follows volume and device changes made outside the app. No timer while paused.
            .task(id: player.state == .playing) {
                while player.state == .playing, !Task.isCancelled {
                    player.refreshSignal()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    private func qualityChip(_ now: NowPlaying) -> some View {
        let story = player.signal.map {
            SignalStory(signal: $0, isLossless: now.isLossless, isStream: !now.url.isFileURL,
                        formatLabel: now.formatLabel, bitPerfectEnabled: preferences.bitPerfect)
        }
        let pristine = story?.isPristine == true
        return Button { showSignal.toggle() } label: {
            HStack(spacing: Tokens.Space.xs) {
                if let story { Image(systemName: story.symbol) }
                Text(verbatim: story?.chip ?? now.formatLabel)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(pristine ? AnyShapeStyle(Tokens.signal) : AnyShapeStyle(.primary))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(pristine ? AnyShapeStyle(Tokens.signal.opacity(0.14)) : AnyShapeStyle(Tokens.hairline)))
            .contentShape(.capsule)
            .fixedSize()
        }
        .buttonStyle(.plain)
        .help("Signal path")
        .accessibilityLabel("Signal path: \(story?.chip ?? now.formatLabel)")
        .popover(isPresented: $showSignal, arrowEdge: .top) { SignalPopover() }
    }

    private func downloadButton(_ track: TidalTrack) -> some View {
        let inMaster = if case .exact = harvester.masterMatch(for: track) { true } else { false }
        let state = PreviewDownload(inMaster: inMaster, phase: harvester.jobs.last { $0.request.track.id == track.id }?.phase)
        let (symbol, label): (String, String) = switch state {
        case .available: ("arrow.down.circle", "Download to \(harvester.destination.lastPathComponent)")
        case .inProgress: ("arrow.down.circle.dotted", "Downloading")
        case .inLibrary: ("checkmark.circle.fill", "Already in your library")
        case .failed: ("exclamationmark.arrow.circlepath", "Download failed. Try again")
        }
        return Button { harvester.requestEnqueue([track]) } label: {
            Image(systemName: symbol).font(.title3).frame(width: 28, height: 28)
        }
        .buttonStyle(.borderless)
        .disabled(state == .inProgress || state == .inLibrary)
        .help(label)
        .accessibilityLabel(label)
    }

    private func artwork(_ now: NowPlaying) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Tokens.surface)
            if let cg = now.artwork {
                Image(decorative: cg, scale: displayScale).resizable().scaledToFill()
            } else {
                Image(systemName: "waveform").foregroundStyle(.tertiary)
            }
        }
        .frame(width: 36, height: 36)
        .clipShape(.rect(cornerRadius: 4))
    }

    private func transportButton(_ symbol: String, _ label: LocalizedStringKey, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(large ? .title2 : .body).frame(width: large ? 34 : 28, height: 28)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(label))
    }
}

/// Seekable progress line with elapsed and remaining time. A knob appears on hover.
private struct ProgressLine: View {
    @Environment(PlayerModel.self) private var player
    @State private var width: CGFloat = 1
    @State private var hovering = false

    var body: some View {
        // Accessibility sits outside the TimelineView: rebuilding the a11y tree at 15 fps while views
        // are being swapped trips SwiftUI's "no subgraph" precondition.
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: player.state != .playing)) { _ in
            let duration = player.duration
            let time = player.currentTime
            let progress = duration > 0 ? min(time / duration, 1) : 0
            HStack(spacing: Tokens.Space.s) {
                Readout(format(time)).frame(minWidth: 32, alignment: .trailing)
                ZStack(alignment: .leading) {
                    Capsule().fill(.secondary.opacity(0.3))
                    Capsule().fill(.primary).frame(width: width * progress)
                }
                .frame(height: hovering ? 6 : 4)
                .overlay(alignment: .leading) {
                    Circle().fill(.primary).frame(width: 10, height: 10)
                        .offset(x: width * progress - 5)
                        .opacity(hovering ? 1 : 0)
                }
                .frame(height: 14)
                .contentShape(.rect)
                .gesture(DragGesture(minimumDistance: 0).onChanged { player.seek(toFraction: Double($0.location.x / max(width, 1))) })
                .onHover { hovering = $0 }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
                Readout("-" + format(max(duration - time, 0))).frame(minWidth: 36, alignment: .leading)
            }
            .accessibilityHidden(true)
        }
        .accessibilityRepresentation {
            Slider(value: Binding(get: { player.duration > 0 ? player.currentTime / player.duration : 0 },
                                  set: { player.seek(toFraction: $0) }))
                .accessibilityLabel("Position")
        }
    }

    private func format(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }
}
