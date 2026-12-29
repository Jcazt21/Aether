import Foundation
public import HiFiClient

/// Builds a looser variant of a search query for when the literal one finds nothing.
public enum SearchQuery {
    /// Drops featuring credits, bracketed version text and punctuation. nil when nothing would change.
    public static func simplified(_ query: String) -> String? {
        var text = query.replacing(/[\(\[][^\)\]]*[\)\]]/, with: " ")
        text = text.replacing(/(?i)\b(?:feat|ft|featuring)\b\.?[^-–—,]*/, with: " ")
        let cleaned = String(text.map { $0.isLetter || $0.isNumber || $0 == "'" ? $0 : " " })
        let words = cleaned.split(separator: " ").joined(separator: " ")
        let original = query.split(separator: " ").joined(separator: " ")
        guard words.count >= 2, words != original else { return nil }
        return words
    }
}

/// Re-orders Tidal's results so exact matches rise and unrequested remixes/covers sink. Never drops a result.
public enum SearchRanker {
    private static let versionMarkers: Set<String> = ["remix", "cover", "karaoke", "tribute", "instrumental", "live"]

    public static func rank(_ tracks: [TidalTrack], for query: String) -> [TidalTrack] {
        let wanted = Set(tokens(query))
        guard !wanted.isEmpty else { return tracks }
        return tracks.enumerated()
            .map { (index: $0.offset, track: $0.element, score: score($0.element, wanted: wanted)) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.track)
    }

    private static func score(_ track: TidalTrack, wanted: Set<String>) -> Double {
        let titleTokens = Set(tokens(track.title))
        let artistNames = (track.artists ?? []).map(\.name) + [track.primaryArtistName]
        let artistTokens = Set(artistNames.flatMap(tokens))
        let versionTokens = Set(tokens(track.version ?? ""))
        let haystack = titleTokens.union(artistTokens).union(versionTokens)

        var score = 10 * Double(wanted.intersection(haystack).count) / Double(wanted.count)
        if !titleTokens.isEmpty, titleTokens.isSubset(of: wanted) { score += 3 }
        if artistNames.contains(where: { let t = Set(tokens($0)); return !t.isEmpty && t.isSubset(of: wanted) }) { score += 2 }
        if !haystack.intersection(versionMarkers).subtracting(wanted).isEmpty { score -= 1.5 }
        return score
    }

    private static func tokens(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}
