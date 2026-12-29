import Foundation
import HiFiClient
import Testing
@testable import Aether

@MainActor
@Suite struct ArtistSearchTests {
    @Test func searchesTheArtistInTracksAndClosesWhatIsOpen() throws {
        let env = try TestEnvironment()
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)
        store.searchQuery = "notre dame"
        store.searchScope = .albums
        store.selectedTrackIDs = [1]
        let resets = store.searchResets
        let track = try JSONDecoder().decode(TidalTrack.self, from: Data(#"{"id":1,"title":"Me Veo","duration":1,"artist":{"id":1,"name":"Notre Dame"},"artists":[{"id":1,"name":"Notre Dame"},{"id":2,"name":"Guest"}]}"#.utf8))

        store.searchArtist(of: track)

        #expect(store.searchQuery == "Notre Dame")
        #expect(store.searchScope == .tracks)
        #expect(store.selectedTrackIDs.isEmpty)
        #expect(store.searchResets == resets + 1)
    }
}
