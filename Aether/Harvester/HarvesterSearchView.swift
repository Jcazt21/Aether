import AppKit
import Harvester
import HiFiClient
import SwiftUI

struct HarvesterSearchView: View {
    @Environment(HarvesterStore.self) private var store
    @Environment(Preferences.self) private var preferences
    @FocusState private var searchFocused: Bool
    @State private var focusTable = false
    @State private var path = NavigationPath()

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $path) {
            content
                .navigationDestination(for: TidalAlbum.self) { AlbumTracksView(album: $0) }
                .navigationDestination(for: GenreRoute.self) { GenrePlaylistsView(genre: $0.name) }
                .navigationDestination(for: TidalPlaylist.self) { PlaylistTracksView(playlist: $0) }
        }
        .confirmationDialog(
            "\(store.pendingDuplicates?.count ?? 0) already in Master",
            isPresented: Binding(get: { store.pendingDuplicates != nil }, set: { if !$0 { store.resolvePendingDuplicates(includeDuplicates: false) } }),
            titleVisibility: .visible
        ) {
            Button("Skip Them") { store.resolvePendingDuplicates(includeDuplicates: false) }
                .keyboardShortcut(.defaultAction)
            Button("Download Anyway") { store.resolvePendingDuplicates(includeDuplicates: true) }
        } message: {
            Text("Matched by ISRC or by artist and title.")
        }
        .onAppear {
            searchFocused = true
            store.albumToOpen = nil   // asked for on a screen the user has since left
        }
        .onChange(of: store.albumToOpen) { _, album in
            guard let album else { return }
            path.append(album)
            store.albumToOpen = nil
        }
        .onChange(of: store.focusRequests) { searchFocused = true }
        .onChange(of: store.searchResets) {
            path = NavigationPath()
            focusTable = false
            searchFocused = true
        }
        .task(id: "\(store.searchScope.rawValue)|\(store.searchQuery)") {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            await store.search()
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                ScopeSwitcher(selection: $store.searchScope)
            }
            .sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.fixed)
            ToolbarItem(placement: .automatic) {
                HStack(spacing: Tokens.Space.xs) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Tidal", text: $store.searchQuery)
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .textInputSuggestions {
                            if store.searchQuery.isEmpty {
                                ForEach(preferences.recentSearches, id: \.self) { Text($0).textInputCompletion($0) }
                            }
                        }
                        .onSubmit { store.rememberSearch() }
                        .onExitCommand { store.searchQuery = "" }
                        .onKeyPress(.downArrow) { moveFocusToTable() ? .handled : .ignored }
                        .frame(width: 200)
                        .background(SearchFieldFocus(request: store.focusRequests + store.searchResets))
                    if !store.searchQuery.isEmpty {
                        Button { store.searchQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).foregroundStyle(.secondary)
                            .accessibilityLabel("Clear Search")
                    }
                }
                .padding(.horizontal, Tokens.Space.m)
                .accessibilityElement(children: .contain)
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button { importFromClipboard() } label: { Label("Import Playlist", systemImage: "square.and.arrow.down.on.square") }
                    .help("Import a Spotify playlist from the link on the clipboard")
            }
            ToolbarItem { DestinationMenu() }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    store.enqueueSelection()
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .disabled(store.selectedTrackIDs.isEmpty || store.searchScope != .tracks)
                .help("Download Selection (⌘D)")
            }
        }
    }

    /// Puts a copied Spotify playlist link into the search field, which starts the import.
    private func importFromClipboard() {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        if SpotifyImport.playlistID(from: text) != nil { store.searchQuery = text } else { searchFocused = true }
    }

    /// ↓ in the search field hands focus to the results and highlights the first row, which starts its preview.
    private func moveFocusToTable() -> Bool {
        guard store.searchScope == .tracks, let first = store.trackResults.first else { return false }
        if store.selectedTrackIDs.isEmpty { store.selectedTrackIDs = [first.id] }
        focusTable = true
        return true
    }

    /// Weak matches show the playlist's own title so the user can compare before downloading.
    private var importNotes: [Int: String] {
        var notes: [Int: String] = [:]
        for row in store.playlistImport?.rows ?? [] where row.status == .uncertain {
            if let id = row.match?.id { notes[id] = "Playlist: \(row.sourceLabel)" }
        }
        return notes
    }

    @ViewBuilder private var content: some View {
        @Bindable var store = store
        if let error = store.searchError {
            ContentUnavailableView("Search Failed", systemImage: "bolt.horizontal.circle",
                                   description: Text(error))
        } else if store.searchQuery.count < 2 {
            BrowseCategoriesView()
        } else {
            switch store.searchScope {
            case .tracks:
                TrackTable(tracks: store.trackResults, selection: $store.selectedTrackIDs, notes: importNotes, focusRequest: $focusTable)
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let playlist = store.playlistImport { PlaylistBanner(playlist: playlist) }
                    }
                    .overlay { if store.isSearching && store.trackResults.isEmpty { ProgressView().controlSize(.small) } }
            case .albums:
                List(store.albumResults) { album in
                    NavigationLink(value: album) { AlbumRow(album: album) }
                }
                .overlay { if store.isSearching && store.albumResults.isEmpty { ProgressView().controlSize(.small) } }
            }
        }
    }
}

private struct PlaylistBanner: View {
    let playlist: PlaylistImport
    @Environment(HarvesterStore.self) private var store
    @State private var showMissing = false

    private var summary: String {
        guard playlist.isDone else { return "Searching Tidal… \(playlist.processed) of \(playlist.total)" }
        var parts = ["\(playlist.found) of \(playlist.total) found"]
        if playlist.uncertain > 0 { parts.append("\(playlist.uncertain) uncertain") }
        if !playlist.missing.isEmpty { parts.append("\(playlist.missing.count) not found") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Tokens.Space.m) {
                Image(systemName: "music.note.list").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playlist.name).lineLimit(1)
                    Text(summary).font(.callout).foregroundStyle(.secondary)
                    if playlist.mayBeTruncated {
                        Text("Spotify shows the first 100 tracks").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !playlist.missing.isEmpty {
                    Button(showMissing ? "Hide Not Found" : "Show Not Found") { showMissing.toggle() }
                }
                Button("Select Confident") { store.selectConfidentImports() }
                    .disabled(playlist.confident == 0)
                Button("Deselect Downloaded") { store.deselectDownloadedImports() }
                Button("Download \(store.selectedTrackIDs.count)") { store.enqueueSelection() }
                    .disabled(store.selectedTrackIDs.isEmpty)
            }
            .padding(.horizontal, Tokens.Space.m)
            .padding(.vertical, Tokens.Space.s)
            if showMissing {
                Divider()
                ForEach(playlist.missing) { row in
                    HStack {
                        Text(row.sourceLabel).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Search Manually") { store.searchManually(row) }
                    }
                    .padding(.horizontal, Tokens.Space.m)
                    .padding(.vertical, 2)
                }
                .padding(.bottom, Tokens.Space.xs)
            }
        }
        .background(.bar)
    }
}

private struct AlbumRow: View {
    let album: TidalAlbum

    var body: some View {
        HStack(spacing: Tokens.Space.m) {
            VStack(alignment: .leading, spacing: 1) {
                Text(album.title).lineLimit(1)
                Text(album.primaryArtistName).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Readout([album.year, album.numberOfTracks.map { "\($0) tracks" }].compactMap { $0 }.joined(separator: " · "))
            QualityBadge(hiRes: album.supportsHiRes)
        }
        .padding(.vertical, 2)
    }
}

/// Two-segment control whose selection fills the whole segment. The system segmented picker draws a small inset
/// pill inside the toolbar's glass capsule, which reads as a second layer.
private struct ScopeSwitcher: View {
    @Binding var selection: SearchScope
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(SearchScope.allCases, id: \.self) { scope in
                Button {
                    selection = scope
                } label: {
                    Text(scope.title)
                        .font(.body.weight(selection == scope ? .semibold : .regular))
                        .foregroundStyle(selection == scope ? .primary : .secondary)
                        .padding(.horizontal, Tokens.Space.l)
                        .frame(height: 30)
                        .background {
                            if selection == scope {
                                Capsule().fill(.white.opacity(0.14)).matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == scope ? .isSelected : [])
            }
        }
        .padding(2)
        .glassEffect(.regular, in: .capsule)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Scope")
    }
}
