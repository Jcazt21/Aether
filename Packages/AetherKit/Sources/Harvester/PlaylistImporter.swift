public import HiFiClient

public enum ImportStatus: Equatable, Sendable {
    case confident, uncertain, missing
}

/// One source track from the playlist, in playlist order, with what Tidal offered for it.
public struct ImportRow: Equatable, Identifiable, Sendable {
    public let id: Int
    public let source: SpotifyTrack
    public var match: TidalTrack?
    public var status: ImportStatus
    public var sourceLabel: String { "\(source.artists) – \(source.title)" }
}

public struct PlaylistImport: Equatable, Sendable {
    public var name: String
    public var total: Int
    public var rows: [ImportRow] = []

    public init(name: String, total: Int) {
        self.name = name
        self.total = total
    }

    public var processed: Int { rows.count }
    public var isDone: Bool { processed >= total }
    public var confident: Int { rows.filter { $0.status == .confident }.count }
    public var uncertain: Int { rows.filter { $0.status == .uncertain }.count }
    public var missing: [ImportRow] { rows.filter { $0.status == .missing } }
    public var found: Int { confident + uncertain }
    public var matches: [TidalTrack] { rows.compactMap(\.match) }
    public var confidentTrackIDs: Set<Int> { Set(rows.filter { $0.status == .confident }.compactMap { $0.match?.id }) }
    /// Spotify's embed page stops at 100 tracks.
    public var mayBeTruncated: Bool { total >= 100 }
}

/// Looks every track of a Spotify playlist up on Tidal, a few at a time.
public enum PlaylistImporter {
    /// `onProgress` runs on the caller's actor each time a track is resolved. Throws `CancellationError`.
    public nonisolated(nonsending) static func run(
        _ playlist: SpotifyPlaylist, concurrency: Int = 4,
        search: @escaping @Sendable (String) async throws -> [TidalTrack],
        onProgress: (PlaylistImport) -> Void
    ) async throws -> PlaylistImport {
        var state = PlaylistImport(name: playlist.name, total: playlist.tracks.count)
        var rows: [Int: ImportRow] = [:]
        await withTaskGroup(of: (Int, MatchResult?).self) { group in
            var next = 0
            func addNext() {
                guard next < playlist.tracks.count else { return }
                let index = next, wanted = playlist.tracks[index]
                next += 1
                group.addTask {
                    let first = wanted.artists.split(separator: ",").first.map(String.init) ?? wanted.artists
                    let items = (try? await search("\(first) \(wanted.title)")) ?? []
                    return (index, TrackMatcher.rank(for: wanted, in: items))
                }
            }
            for _ in 0..<max(concurrency, 1) { addNext() }
            for await (index, result) in group {
                if Task.isCancelled { group.cancelAll(); break }
                let status: ImportStatus = result.map { $0.confidence == .confident ? .confident : .uncertain } ?? .missing
                rows[index] = ImportRow(id: index, source: playlist.tracks[index], match: result?.track, status: status)
                state.rows = rows.keys.sorted().compactMap { rows[$0] }
                onProgress(state)
                addNext()
            }
        }
        try Task.checkCancellation()
        return state
    }
}
