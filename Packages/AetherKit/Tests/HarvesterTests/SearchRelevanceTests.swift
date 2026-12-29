import Foundation
import HiFiClient
import Testing
@testable import Harvester

@Suite struct SearchRelevanceTests {
    private func track(_ id: Int, _ title: String, version: String? = nil, artist: String) throws -> TidalTrack {
        let versionJSON = version.map { #""\#($0)""# } ?? "null"
        let json = #"{"id":\#(id),"title":"\#(title)","version":\#(versionJSON),"duration":200,"artist":{"id":1,"name":"\#(artist)"},"artists":[{"id":1,"name":"\#(artist)","type":"MAIN"}]}"#
        return try JSONDecoder().decode(TidalTrack.self, from: Data(json.utf8))
    }

    @Test func exactMatchOutranksRemixAndCover() throws {
        let cover = try track(1, "Dreams", version: "Karaoke Version", artist: "Tribute Band")
        let remix = try track(2, "Dreams", version: "Someone Remix", artist: "Prospa")
        let exact = try track(3, "Dreams", artist: "Prospa")
        let ranked = SearchRanker.rank([cover, remix, exact], for: "prospa dreams")
        #expect(ranked.map(\.id) == [3, 2, 1])
    }

    @Test func ignoresAccentsAndCase() throws {
        let other = try track(1, "No Hesitating", artist: "Someone Else")
        let wanted = try track(2, "No Hesitating", artist: "Joe Rolét")
        #expect(SearchRanker.rank([other, wanted], for: "ROLET hesitating").first?.id == 2)
    }

    @Test func doesNotPenalizeWhatTheQueryAskedFor() throws {
        let original = try track(1, "Dreams", artist: "Prospa")
        let remix = try track(2, "Dreams", version: "Club Remix", artist: "Prospa")
        #expect(SearchRanker.rank([original, remix], for: "prospa dreams remix").first?.id == 2)
    }

    @Test func tiesKeepTidalOrderAndNothingIsDropped() throws {
        let a = try track(1, "Alpha", artist: "X")
        let b = try track(2, "Beta", artist: "Y")
        let c = try track(3, "Gamma", artist: "Z")
        #expect(SearchRanker.rank([a, b, c], for: "unrelated words").map(\.id) == [1, 2, 3])
        #expect(SearchRanker.rank([], for: "x").isEmpty)
    }

    @Test func simplifiedQueryDropsFeaturingBracketsAndSymbols() {
        #expect(SearchQuery.simplified("Prospa feat. Someone (Extended Mix)") == "Prospa")
        #expect(SearchQuery.simplified("Prospa ft Someone - Dreams [Remix]") == "Prospa Dreams")
        #expect(SearchQuery.simplified("Joe Rolét & Friends — Dreams!") == "Joe Rolét Friends Dreams")
    }

    @Test func simplifiedQueryIsNilWhenNothingChangesOrTooShort() {
        #expect(SearchQuery.simplified("prospa dreams") == nil)
        #expect(SearchQuery.simplified("(a)") == nil)
    }
}
