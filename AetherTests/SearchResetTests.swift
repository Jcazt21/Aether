import Testing
@testable import Aether

@MainActor
@Suite struct SearchResetTests {
    @Test func resetClearsTheSearchButNotTheScope() throws {
        let env = try TestEnvironment()
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)
        store.searchQuery = "notre dame"
        store.searchScope = .albums
        store.selectedTrackIDs = [1, 2]
        let resets = store.searchResets

        store.resetSearch()

        #expect(store.searchQuery.isEmpty)
        #expect(store.selectedTrackIDs.isEmpty)
        #expect(store.trackResults.isEmpty && store.albumResults.isEmpty)
        #expect(store.playlistImport == nil && store.searchError == nil)
        #expect(store.searchResets == resets + 1)
        #expect(store.searchScope == .albums)
    }
}
