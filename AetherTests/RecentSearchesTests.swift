import Foundation
import Testing
@testable import Aether

@MainActor
@Suite struct RecentSearchesTests {
    @Test func newestFirstWithoutRepeats() {
        var list = RecentSearches.adding("notre dame", to: [])
        list = RecentSearches.adding("prospa", to: list)
        list = RecentSearches.adding("  Notre Dame ", to: list)
        #expect(list == ["Notre Dame", "prospa"])
    }

    @Test func keepsOnlyTen() {
        let list = (1...12).reduce([String]()) { RecentSearches.adding("track \($1)", to: $0) }
        #expect(list.count == 10)
        #expect(list.first == "track 12")
        #expect(list.last == "track 3")
    }

    @Test func ignoresLinksAndScraps() {
        #expect(RecentSearches.adding("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M", to: []).isEmpty)
        #expect(RecentSearches.adding(" a ", to: []).isEmpty)
    }

    @Test func storeRemembersAcrossLaunches() throws {
        let env = try TestEnvironment()
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)
        store.searchQuery = "notre dame"

        store.rememberSearch()

        #expect(Preferences(defaults: env.defaults).recentSearches == ["notre dame"])
    }
}
