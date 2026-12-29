import Foundation
import Harvester

/// The last searches the user acted on, newest first.
nonisolated enum RecentSearches {
    static let limit = 10

    static func adding(_ query: String, to list: [String]) -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // Playlist links are left out: picking one again would re-run the import.
        guard query.count >= 2, SpotifyImport.playlistID(from: query) == nil else { return list }
        let others = list.filter { $0.localizedCaseInsensitiveCompare(query) != .orderedSame }
        return Array(([query] + others).prefix(limit))
    }
}
