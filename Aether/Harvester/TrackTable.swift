import AetherCore
import AppKit
import Cosmos
import HiFiClient
import SwiftUI

struct TrackTable: View {
    let tracks: [TidalTrack]
    @Binding var selection: Set<Int>
    /// Optional per-track caption (track id → text), e.g. the source title of a weak playlist-import match.
    var notes: [Int: String] = [:]
    /// Set to true by a parent (e.g. ↓ in the search field) to move keyboard focus into the list.
    var focusRequest: Binding<Bool> = .constant(false)
    @Environment(HarvesterStore.self) private var store
    @Environment(AppModel.self) private var model
    @Environment(PlayerModel.self) private var player
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var tableFocused: Bool

    private struct AutoPreviewKey: Equatable { let selection: Set<Int>; let tableFocused: Bool }

    /// A List with fixed-width columns instead of SwiftUI's `Table`: on macOS 27 `Table`'s AppKit coordinator
    /// updates row views of a torn-down screen and traps in AttributeGraph ("no subgraph") after a download.
    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            List(tracks, selection: $selection) { track in
                row(track)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds()
            .environment(\.defaultMinListRowHeight, 44)
            .focused($tableFocused)
            .onChange(of: focusRequest.wrappedValue) { _, requested in
                guard requested else { return }
                tableFocused = true
                focusRequest.wrappedValue = false
            }
            .task(id: AutoPreviewKey(selection: selection, tableFocused: tableFocused)) {
                guard case .play(let id) = PreviewPolicy.decide(selection: selection, tableFocused: tableFocused),
                      id != player.previewingTrackID, let track = tracks.first(where: { $0.id == id }),
                      (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                store.rememberSearch()
                player.preview(track, client: store.currentClient)
            }
            .onChange(of: selection) { _, ids in prefetchNeighbours(of: ids) }
            .onKeyPress(.space) { player.toggle(); return .handled }
            .onKeyPress(.leftArrow) { player.skip(by: -15); return .handled }
            .onKeyPress(.rightArrow) { player.skip(by: 15); return .handled }
            .contextMenu(forSelectionType: Int.self) { ids in
                Button("Download \(ids.count == 1 ? "Track" : "\(ids.count) Tracks")") {
                    store.requestEnqueue(tracks.filter { ids.contains($0.id) })
                }
                .disabled(ids.isEmpty)
                if ids.count == 1, let track = tracks.first(where: { ids.contains($0.id) }) {
                    Divider()
                    Button("More by \(track.primaryArtistName)") { store.searchArtist(of: track) }
                    if let album = track.album {
                        Button("Go to Album") { Task { await store.openAlbum(id: album.id) } }
                    }
                    switch store.masterMatch(for: track) {
                    case .exact(let item): Button("Show in Master") { model.showInMaster(item) }
                    case .similar(let item): Button("Show Similar Version in Master") { model.showInMaster(item) }
                    case nil: EmptyView()
                    }
                }
                Divider()
                Button("Copy Tidal Link") {
                    let links = tracks.filter { ids.contains($0.id) }.map { "https://tidal.com/track/\($0.id)" }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(links.joined(separator: "\n"), forType: .string)
                }
            } primaryAction: { ids in
                store.requestEnqueue(tracks.filter { ids.contains($0.id) })
            }
        }
    }

    /// Warms the rows above and below the single selected one, so ↑/↓ lands on a track that is already resolved.
    private func prefetchNeighbours(of ids: Set<Int>) {
        guard ids.count == 1, let id = ids.first, let i = tracks.firstIndex(where: { $0.id == id }) else {
            player.prefetch([], client: store.currentClient)
            return
        }
        let near = [i - 1, i + 1].filter { tracks.indices.contains($0) }.map { tracks[$0] }
        player.prefetch(near, client: store.currentClient)
    }

    private var header: some View {
        HStack(spacing: Tokens.Space.m) {
            Color.clear.frame(width: 22, height: 1)
            Color.clear.frame(width: 36, height: 1)
            Color.clear.frame(width: 20, height: 1)
            Text("Title").frame(maxWidth: .infinity, alignment: .leading)
            Text("Artist").frame(width: 180, alignment: .leading)
            Text("Album").frame(width: 160, alignment: .leading)
            Text("Duration").frame(width: 64, alignment: .trailing)
            Text("Quality").frame(width: 78, alignment: .leading)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, Tokens.Space.l)
        .padding(.vertical, Tokens.Space.xs)
        .accessibilityHidden(true)
    }

    private func row(_ track: TidalTrack) -> some View {
        HStack(spacing: Tokens.Space.m) {
            Button {
                store.rememberSearch()
                player.preview(track, client: store.currentClient)
            } label: {
                previewGlyph(for: track)
            }
            .buttonStyle(.borderless)
            .frame(width: 22)
            .accessibilityLabel("Preview")
            .help(player.previewFailure?.trackID == track.id ? (player.previewFailure?.reason ?? "") : "Preview")

            cover(for: track)

            // ZStack keeps the 20 pt column even when there is no icon (a frame on EmptyView collapses).
            ZStack { matchIcon(for: track) }.frame(width: 20)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Tokens.Space.xs) {
                    Text(track.title).lineLimit(1)
                    if track.explicit == true {
                        Image(systemName: "e.square.fill").foregroundStyle(.secondary)
                            .help("Explicit").accessibilityLabel("Explicit")
                    }
                }
                if let version = track.version, !version.isEmpty {
                    Text(version).font(.callout.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                }
                if let note = notes[track.id] {
                    Text(note).font(.callout).foregroundStyle(.orange).lineLimit(1)
                }
                if player.previewingTrackID == track.id, player.current != nil {
                    previewProgress
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(track.allArtistNames).lineLimit(1).frame(width: 180, alignment: .leading)
            Text(track.album?.title ?? "").foregroundStyle(.secondary).lineLimit(1).frame(width: 160, alignment: .leading)
            Readout(Duration.seconds(track.duration).formatted(.time(pattern: .minuteSecond)))
                .frame(width: 64, alignment: .trailing)
            QualityBadge(hiRes: track.supportsHiRes).frame(width: 78, alignment: .leading)
        }
        .listRowInsets(EdgeInsets(top: 0, leading: Tokens.Space.l, bottom: 0, trailing: Tokens.Space.l))
        .tag(track.id)
    }

    @ViewBuilder private func previewGlyph(for track: TidalTrack) -> some View {
        if player.previewFailure?.trackID == track.id {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else if player.isPreparingPreview && player.previewingTrackID == track.id {
            ProgressView().controlSize(.mini)
        } else if player.previewingTrackID == track.id && player.state == .playing {
            Image(systemName: "waveform")
                .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                .foregroundStyle(Tokens.signal)
        } else {
            Image(systemName: player.previewingTrackID == track.id ? "pause.fill" : "play.fill")
        }
    }

    private func cover(for track: TidalTrack) -> some View {
        let url = track.album?.cover.map { store.currentClient.coverURL($0, size: 320) }
        return AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(.quaternary)
        }
        .frame(width: 36, height: 36)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }

    /// Thin position bar; the clock is read inside TimelineView only, so nothing else re-renders per tick.
    private var previewProgress: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            ProgressView(value: min(max(player.currentTime, 0), max(player.duration, 1)), total: max(player.duration, 1))
                .progressViewStyle(.linear)
                .controlSize(.mini)
                .tint(Tokens.signal)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder private func matchIcon(for track: TidalTrack) -> some View {
        switch store.masterMatch(for: track) {
        case .exact(let item):
            Image(systemName: "checkmark.circle.fill").foregroundStyle(Tokens.signal)
                .help("Already in Master: \(item.relativePath)")
                .accessibilityLabel("Already in Master")
        case .similar(let item):
            Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary)
                .help("Similar in Master: \(item.relativePath)")
                .accessibilityLabel("Similar version in Master")
        case nil:
            EmptyView()
        }
    }
}
