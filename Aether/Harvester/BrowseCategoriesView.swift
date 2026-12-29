import Harvester
import HiFiClient
import OSLog
import SwiftUI

/// Genre tiles shown on the search tab before anything is typed. Genres from the user's own downloads come first,
/// ranked by use; curated ones follow so there is always something to discover.
enum BrowseCategories {
    static let curated = [
        "House", "Techno", "Deep House", "Afro House", "Hip-Hop", "R&B", "Pop", "Rock", "Jazz", "Soul",
        "Disco", "Drum & Bass", "Ambient", "Reggaeton", "Latin", "Salsa", "Bachata", "Classical",
    ]

    static func genres(from history: [HistoryEntry]) -> [(name: String, isMine: Bool)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for genre in history.compactMap(\.genre) {
            let name = genre.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let key = name.lowercased()
            counts[key] = (counts[key]?.name ?? name, (counts[key]?.count ?? 0) + 1)
        }
        let mine = counts.values.sorted { $0.count > $1.count }.prefix(10).map { (name: $0.name, isMine: true) }
        let taken = Set(mine.map { $0.name.lowercased() })
        let rest = curated.filter { !taken.contains($0.lowercased()) }.map { (name: $0, isMine: false) }
        return mine + rest
    }

    /// Stable colour per genre name (String.hashValue is seeded per launch).
    static func tint(for name: String) -> Color {
        let palette: [Color] = [
            Color(red: 0.24, green: 0.72, blue: 0.50), Color(red: 0.40, green: 0.50, blue: 0.93),
            Color(red: 0.93, green: 0.27, blue: 0.52), Color(red: 0.93, green: 0.40, blue: 0.27),
            Color(red: 0.90, green: 0.70, blue: 0.05), Color(red: 0.20, green: 0.60, blue: 0.70),
            Color(red: 0.65, green: 0.22, blue: 0.62), Color(red: 0.45, green: 0.72, blue: 0.10),
        ]
        let sum = name.lowercased().unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[sum % palette.count]
    }
}

struct GenreRoute: Hashable { let name: String }

/// Editorial playlists per genre, fetched once per launch. The first one doubles as the tile artwork.
@MainActor private enum GenreCatalog {
    private static var cache: [String: [TidalPlaylist]] = [:]

    static func playlists(for genre: String, store: HarvesterStore) async -> [TidalPlaylist] {
        if let hit = cache[genre] { return hit }
        let found: [TidalPlaylist]
        do {
            found = try await withReconnect { try await store.currentClient.searchPlaylists(genre) }
        } catch {
            if !(error is CancellationError) { Log.harvester.error("genre playlists failed: \(error, privacy: .private)") }
            return []
        }
        let sorted = found.filter(\.isEditorial) + found.filter { !$0.isEditorial }
        cache[genre] = sorted
        return sorted
    }
}

struct BrowseCategoriesView: View {
    @Environment(HarvesterStore.self) private var store

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 260), spacing: Tokens.Space.m)]

    var body: some View {
        let genres = BrowseCategories.genres(from: store.history)
        ScrollView {
            LazyVGrid(columns: columns, spacing: Tokens.Space.m) {
                ForEach(genres, id: \.name) { genre in
                    NavigationLink(value: GenreRoute(name: genre.name)) { GenreTile(name: genre.name) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(genre.name)
                }
            }
            .padding(Tokens.Space.l)
        }
    }
}

private struct GenreTile: View {
    @Environment(HarvesterStore.self) private var store
    let name: String
    @State private var cover: URL?

    var body: some View {
        let tint = BrowseCategories.tint(for: name)
        ZStack(alignment: .bottomLeading) {
            tint
            if let cover {
                AsyncImage(url: cover) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill().saturation(0).contrast(1.1)
                    }
                }
                .blendMode(.multiply)
                tint.opacity(0.35).blendMode(.plusLighter)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.45)], startPoint: .center, endPoint: .bottom)
            Text(name)
                .font(.headline)
                .foregroundStyle(.white)
                .padding(Tokens.Space.m)
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .clipShape(.rect(cornerRadius: 10))
        .contentShape(.rect(cornerRadius: 10))
        .task(id: name) {
            let first = await GenreCatalog.playlists(for: name, store: store).first
            cover = first?.cover.map { store.currentClient.coverURL($0, size: 320) }
        }
    }
}

/// Tidal's own playlists for one genre.
struct GenrePlaylistsView: View {
    @Environment(HarvesterStore.self) private var store
    let genre: String
    @State private var playlists: [TidalPlaylist] = []
    @State private var loaded = false

    private let columns = [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: Tokens.Space.l, alignment: .top)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: Tokens.Space.l) {
                ForEach(playlists) { playlist in
                    NavigationLink(value: playlist) { PlaylistCard(playlist: playlist) }
                        .buttonStyle(.plain)
                }
            }
            .padding(Tokens.Space.l)
        }
        .navigationTitle(genre)
        .overlay {
            if !loaded { ProgressView().controlSize(.small) }
            else if playlists.isEmpty {
                ContentUnavailableView("No Playlists", systemImage: "music.note.list",
                                       description: Text("Tidal has no playlists for \(genre)."))
            }
        }
        .task {
            let found = await GenreCatalog.playlists(for: genre, store: store)
            guard !Task.isCancelled else { return }
            playlists = found
            loaded = true
        }
    }
}

private struct PlaylistCard: View {
    @Environment(HarvesterStore.self) private var store
    let playlist: TidalPlaylist

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            AsyncImage(url: playlist.cover.map { store.currentClient.coverURL($0, size: 320) }) { phase in
                if let image = phase.image { image.resizable().scaledToFill() } else { Color.secondary.opacity(0.15) }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 8))
            Text(playlist.title).lineLimit(1)
            if let count = playlist.numberOfTracks {
                Text("\(count) tracks").font(.callout).foregroundStyle(.secondary)
            }
        }
        .contentShape(.rect)
    }
}

struct PlaylistTracksView: View {
    let playlist: TidalPlaylist
    @Environment(HarvesterStore.self) private var store
    @State private var tracks: [TidalTrack] = []
    @State private var selection: Set<Int> = []

    var body: some View {
        TrackTable(tracks: tracks, selection: $selection)
            .navigationTitle(playlist.title)
            .navigationSubtitle(playlist.numberOfTracks.map { "\($0) tracks" } ?? "")
            .task {
                do {
                    tracks = try await withReconnect { try await store.currentClient.playlistTracks(uuid: playlist.uuid) }
                } catch {
                    if !(error is CancellationError) { Log.harvester.error("playlist load failed: \(error, privacy: .private)") }
                }
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        store.requestEnqueue(selection.isEmpty ? tracks : tracks.filter { selection.contains($0.id) })
                    } label: {
                        Label(selection.isEmpty ? "Download Playlist" : "Download Selection", systemImage: "arrow.down.circle")
                    }
                    .disabled(tracks.isEmpty)
                }
            }
    }
}
