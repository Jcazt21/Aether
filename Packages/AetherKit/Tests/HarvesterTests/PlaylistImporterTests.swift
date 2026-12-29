import Foundation
import HiFiClient
import Testing
@testable import Harvester

@MainActor
@Suite struct PlaylistImporterTests {
    nonisolated private static func track(_ id: Int, _ title: String, _ artist: String) -> TidalTrack {
        let json = #"{"id":\#(id),"title":"\#(title)","duration":200,"artist":{"id":1,"name":"\#(artist)"}}"#
        return try! JSONDecoder().decode(TidalTrack.self, from: Data(json.utf8))
    }

    private let playlist = SpotifyPlaylist(name: "Set", tracks: [
        SpotifyTrack(title: "Dreams", artists: "Prospa"),
        SpotifyTrack(title: "Nowhere", artists: "Nobody"),
        SpotifyTrack(title: "The Groovy Cat", artists: "PAWSA"),
    ])

    private let catalog: @Sendable (String) async throws -> [TidalTrack] = { query in
        if query.contains("Dreams") {
            try await Task.sleep(for: .milliseconds(30))   // answers last, must still be listed first
            return [track(1, "Dreams", "Prospa")]
        }
        if query.contains("Groovy") { return [track(3, "The Groovy Cat", "PAWSA")] }
        return []
    }

    @Test func keepsPlaylistOrderAndMarksWhatIsMissing() async throws {
        var updates: [Int] = []
        let result = try await PlaylistImporter.run(playlist, search: catalog) { updates.append($0.processed) }

        #expect(result.rows.map(\.source.title) == ["Dreams", "Nowhere", "The Groovy Cat"])
        #expect(result.matches.map(\.id) == [1, 3])
        #expect(result.missing.map(\.source.title) == ["Nowhere"])
        #expect(result.confidentTrackIDs == [1, 3])
        #expect(updates == [1, 2, 3])
    }

    @Test func aSearchThatFailsCountsAsMissingAndTheImportFinishes() async throws {
        let result = try await PlaylistImporter.run(playlist, search: { _ in throw HiFiError.http(400) }) { _ in }

        #expect(result.isDone)
        #expect(result.missing.count == 3)
    }

    @Test func cancellationStopsTheImport() async throws {
        let playlist = playlist
        let task = Task {
            try await PlaylistImporter.run(playlist, search: { _ in
                try await Task.sleep(for: .seconds(30))
                return []
            }) { _ in }
        }
        task.cancel()

        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
