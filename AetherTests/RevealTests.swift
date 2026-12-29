import Cosmos
import Foundation
import Testing
@testable import Aether

@MainActor
@Suite struct RevealTests {
    @Test func revealedFileIsSelectedAndVisibleDespiteFilters() async throws {
        let env = try TestEnvironment()
        let folder = env.preferences.masterFolder.appending(path: "UK House")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.flac", "b.flac"] { try env.writeFLAC(at: folder.appending(path: name)) }
        let store = CosmosStore(preferences: env.preferences, paths: env.paths)
        await store.rescan()
        let item = try #require(store.items.first { $0.fileName.hasPrefix("b") })
        store.scope = .cosmosInbox
        store.searchText = "zzz"

        store.reveal(item)

        #expect(store.scope == .cosmosAll)
        #expect(store.searchText.isEmpty)
        #expect(store.selection == [item.id])
        #expect(store.visible.contains { $0.id == item.id })
        #expect(store.revealRequest == item.id)
    }
}
