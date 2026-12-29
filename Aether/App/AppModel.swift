import Cosmos
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    let preferences: Preferences
    let harvester: HarvesterStore
    let cosmos: CosmosStore
    let player: PlayerModel
    var route: Route = .harvesterSearch { didSet { preferences.lastRoute = route } }
    var isInspectorPresented = false

    init(preferences: Preferences = Preferences(), paths: AppPaths = .standard) {
        self.preferences = preferences
        harvester = HarvesterStore(preferences: preferences, paths: paths)
        cosmos = CosmosStore(preferences: preferences, paths: paths)
        player = PlayerModel(preferences: preferences)
        route = Route.restored(preferences.lastRoute, masterFolder: preferences.masterFolder)
        // Owned by the model, not a view: downloads and the folder watcher keep running with the window closed.
        // Under unit tests the app is only a host: it must not touch the user's library or saved state.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            Task { [harvester] in await harvester.start() }
            Task { [cosmos] in await cosmos.start() }
        }
        // Rescans land ~1 s after a download. Applying the new lookup while the search Table is being torn down
        // (user switches screen) updates a dead row view and traps in AttributeGraph, so defer it while hidden.
        cosmos.onLookupChanged = { [harvester, weak self] lookup in
            if self?.route == .harvesterSearch { harvester.masterLookup = lookup } else { harvester.deferredLookup = lookup }
        }
        cosmos.onRelocated = { [harvester] moves in Task { await harvester.relocate(moves) } }
    }

    func showInMaster(_ item: LibraryItem) {
        cosmos.reveal(item)
        route = .cosmosAll
    }
}
