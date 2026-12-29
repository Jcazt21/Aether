import Foundation

enum ReviewFilter: String, Hashable, CaseIterable, Codable {
    case untagged, duplicates, lossy

    var title: String {
        switch self {
        case .untagged: "Untagged"
        case .duplicates: "Duplicates"
        case .lossy: "Lossy"
        }
    }

    var symbol: String {
        switch self {
        case .untagged: "tag.slash"
        case .duplicates: "square.on.square"
        case .lossy: "waveform.badge.minus"
        }
    }
}

enum Route: Hashable, Codable {
    case harvesterSearch
    case harvesterQueue
    case harvesterHistory
    case cosmosAll
    case cosmosFolder(String)
    case cosmosInbox
    case cosmosReview(ReviewFilter)

    /// Where to open on launch: the last route, unless its folder is gone.
    static func restored(_ last: Route?, masterFolder: URL) -> Route {
        guard let last else { return .harvesterSearch }
        if case .cosmosFolder(let name) = last,
           !FileManager.default.fileExists(atPath: masterFolder.appending(path: name).path) { return .cosmosAll }
        return last
    }
}
