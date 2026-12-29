import Foundation

/// Where the app keeps its own state. Injected into the stores so tests can point them at a temporary folder.
nonisolated struct AppPaths: Sendable {
    let support: URL

    static var standard: AppPaths {
        AppPaths(support: URL.applicationSupportDirectory.appending(path: "Aether", directoryHint: .isDirectory))
    }

    init(support: URL) {
        self.support = support
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }

    var queue: URL { support.appending(path: "harvester-queue.json") }
    var history: URL { support.appending(path: "harvester-history.json") }
    var checkpoints: URL { support.appending(path: "harvester-checkpoints.json") }
    var index: URL { support.appending(path: "cosmos-index.plist") }
    var moveJournal: URL { support.appending(path: "cosmos-moves.jsonl") }
}
