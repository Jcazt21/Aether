import Foundation
import Testing
@testable import Cosmos

@Suite struct OrganizerRollbackTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "rollback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Two moves where the second destination is already taken.
    private func collision() throws -> [FileMove] {
        let dir = try folder()
        for name in ["a", "b", "taken"] { try Data(name.utf8).write(to: dir.appending(path: name)) }
        return [FileMove(from: dir.appending(path: "a"), to: dir.appending(path: "a2")),
                FileMove(from: dir.appending(path: "b"), to: dir.appending(path: "taken"))]
    }

    @Test func failedBatchPutsEverythingBack() throws {
        let moves = try collision()

        #expect(throws: (any Error).self) { try Organizer.apply(moves) }

        #expect(exists(moves[0].from))
        #expect(!exists(moves[0].to))
        #expect(exists(moves[1].from))
    }

    @Test func whatCannotBePutBackIsReported() throws {
        let moves = try collision()

        let error = #expect(throws: PartialMoveError.self) {
            try Organizer.apply(moves) { from, to in
                if from == moves[0].to { throw CocoaError(.fileWriteNoPermission) }
                try FileManager.default.moveItem(at: from, to: to)
            }
        }

        #expect(error?.stranded == [moves[0]])
    }
}
