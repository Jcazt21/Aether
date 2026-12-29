import Foundation
@testable import Harvester
import HiFiClient
import Testing
@testable import Aether

@MainActor
@Suite struct StoreIsolationTests {
    @Test func harvesterPersistsOnlyInsideItsOwnFolder() async throws {
        let env = try TestEnvironment()
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)
        let track = try JSONDecoder().decode(TidalTrack.self, from: Data(#"{"id":1,"title":"Dreams","duration":1,"artist":{"id":1,"name":"Prospa"}}"#.utf8))
        let request = HarvestRequest(track: track, destinationFolder: env.root, genre: nil, policy: .hiRes)
        store.register([request])
        await store.handle(HarvestEvent(id: request.id, phase: .failed("boom")))
        #expect(FileManager.default.fileExists(atPath: env.paths.queue.path))
        #expect(env.paths.queue.path.hasPrefix(env.root.path))
    }
}

@MainActor
@Suite struct QueueRecoveryTests {
    @Test func damagedQueueIsKeptAndReported() async throws {
        let env = try TestEnvironment()
        try Data("garbage".utf8).write(to: env.paths.queue)
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)

        await store.restoreSavedState()

        #expect(store.notice != nil)
        let saved = try FileManager.default.contentsOfDirectory(atPath: env.paths.support.path)
        #expect(saved.contains { $0.hasPrefix("harvester-queue.damaged-") })
    }

    @Test func nothingSavedMeansNoWarning() async throws {
        let env = try TestEnvironment()
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)

        await store.restoreSavedState()

        #expect(store.notice == nil)
    }
}

@MainActor
@Suite struct RekordboxExportTests {
    @Test func failedExportIsReported() async throws {
        let env = try TestEnvironment()
        // A folder with something in it where the XML file should go: the write has to fail.
        let blocked = env.root.appending(path: "rekordbox.xml")
        try FileManager.default.createDirectory(at: blocked.appending(path: "inside"), withIntermediateDirectories: true)
        env.preferences.rekordboxXMLEnabled = true
        let store = HarvesterStore(preferences: env.preferences, paths: env.paths)

        await store.relocate([])

        #expect(store.notice != nil)
    }
}
