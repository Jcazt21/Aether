import Foundation
import HiFiClient
import Testing
@testable import Harvester

@Suite struct SpotifyImportTests {
    @Test func extractsPlaylistID() {
        #expect(SpotifyImport.playlistID(from: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=abc") == "37i9dQZF1DXcBWIGoYBM5M")
        #expect(SpotifyImport.playlistID(from: "https://open.spotify.com/intl-es/playlist/37i9dQZF1DXcBWIGoYBM5M") == "37i9dQZF1DXcBWIGoYBM5M")
        #expect(SpotifyImport.playlistID(from: "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M") == "37i9dQZF1DXcBWIGoYBM5M")
        #expect(SpotifyImport.playlistID(from: "https://open.spotify.com/album/37i9dQZF1DXcBWIGoYBM5M") == nil)
        #expect(SpotifyImport.playlistID(from: "prospa dreams") == nil)
    }

    @Test func parsesTrackListFromEmbedPage() throws {
        let html = """
        <html><script id="__NEXT_DATA__" type="application/json">{"props":{"pageProps":{"state":{"data":{"entity":
        {"name":"Deep Cuts","trackList":[{"title":"Dreams","subtitle":"Prospa, Rohan Pinnock-Hamilton"},{"title":"Tone","subtitle":"Fixture"},{"title":"","subtitle":"x"}]}}}}}}</script></html>
        """
        let playlist = try SpotifyImport.parse(html: html)
        #expect(playlist.name == "Deep Cuts")
        #expect(playlist.tracks == [SpotifyTrack(title: "Dreams", artists: "Prospa, Rohan Pinnock-Hamilton"),
                                    SpotifyTrack(title: "Tone", artists: "Fixture")])
        #expect(throws: SpotifyError.unreadable) { try SpotifyImport.parse(html: "<html></html>") }
    }

    @Test func matcherPrefersRightTrackAndRejectsUnrelated() throws {
        let dreams = try TagBuilderTests.track()
        let wanted = SpotifyTrack(title: "Dreams", artists: "Prospa")
        #expect(TrackMatcher.best(for: wanted, in: [dreams])?.id == dreams.id)
        #expect(TrackMatcher.best(for: SpotifyTrack(title: "Completely Different", artists: "Someone"), in: [dreams]) == nil)
    }

    private func tidal(_ title: String, artist: String, version: String? = nil, id: Int = 1) throws -> TidalTrack {
        let v = version.map { "\"\($0)\"" } ?? "null"
        return try JSONDecoder().decode(TidalTrack.self, from: Data("""
        {"id":\(id),"title":"\(title)","version":\(v),"duration":200,"artist":{"id":1,"name":"\(artist)","type":"MAIN"},
         "artists":[{"id":1,"name":"\(artist)","type":"MAIN"}]}
        """.utf8))
    }

    @Test func rankIsConfidentForExactMatch() throws {
        let hit = try tidal("Dreams", artist: "Prospa")
        let result = try #require(TrackMatcher.rank(for: SpotifyTrack(title: "Dreams", artists: "Prospa"), in: [hit]))
        #expect(result.confidence == .confident)
        #expect(result.track.id == hit.id)
    }

    @Test func rankIsUncertainForSameTitleDifferentArtist() throws {
        let other = try tidal("Dreams", artist: "Fleetwood Mac")
        let result = try #require(TrackMatcher.rank(for: SpotifyTrack(title: "Dreams", artists: "Prospa"), in: [other]))
        #expect(result.confidence == .uncertain)
    }

    @Test func rankIsUncertainWhenOnlyARemixExists() throws {
        let remix = try tidal("Dreams", artist: "Prospa", version: "Some Remix")
        let result = try #require(TrackMatcher.rank(for: SpotifyTrack(title: "Dreams", artists: "Prospa"), in: [remix]))
        #expect(result.confidence == .uncertain)
    }

    @Test func rankPrefersTheOriginalOverARemix() throws {
        let remix = try tidal("Dreams", artist: "Prospa", version: "Some Remix", id: 1)
        let original = try tidal("Dreams", artist: "Prospa", id: 2)
        let result = try #require(TrackMatcher.rank(for: SpotifyTrack(title: "Dreams", artists: "Prospa"), in: [remix, original]))
        #expect(result.track.id == 2)
        #expect(result.confidence == .confident)
    }

    @Test func rankIsNilWhenNothingMatches() throws {
        let other = try tidal("Tone", artist: "Fixture")
        #expect(TrackMatcher.rank(for: SpotifyTrack(title: "Dreams", artists: "Prospa"), in: [other]) == nil)
        #expect(TrackMatcher.rank(for: SpotifyTrack(title: "Dreams", artists: "Prospa"), in: []) == nil)
    }
}
