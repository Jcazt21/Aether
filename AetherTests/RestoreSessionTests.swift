import Foundation
import Testing
@testable import Aether

@MainActor
@Suite struct RestoreSessionTests {
    private func relaunch(_ env: TestEnvironment) -> AppModel {
        AppModel(preferences: Preferences(defaults: env.defaults), paths: env.paths)
    }

    @Test func comesBackToTheSameSectionAndSearch() throws {
        let env = try TestEnvironment()
        let first = relaunch(env)
        first.harvester.searchQuery = "notre dame"
        first.harvester.searchScope = .albums
        first.route = .cosmosReview(.lossy)

        let second = relaunch(env)

        #expect(second.route == .cosmosReview(.lossy))
        #expect(second.harvester.searchQuery == "notre dame")
        #expect(second.harvester.searchScope == .albums)
    }

    @Test func playlistLinksAreNotRestored() throws {
        let env = try TestEnvironment()
        relaunch(env).harvester.searchQuery = "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M"

        #expect(relaunch(env).harvester.searchQuery.isEmpty)
    }

    @Test func aFolderThatNoLongerExistsOpensMaster() throws {
        let env = try TestEnvironment()
        relaunch(env).route = .cosmosFolder("Gone")

        #expect(relaunch(env).route == .cosmosAll)
    }

    @Test func anExistingFolderIsKept() throws {
        let env = try TestEnvironment()
        try FileManager.default.createDirectory(at: env.preferences.masterFolder.appending(path: "Disco"), withIntermediateDirectories: true)
        relaunch(env).route = .cosmosFolder("Disco")

        #expect(relaunch(env).route == .cosmosFolder("Disco"))
    }
}
