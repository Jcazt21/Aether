import Foundation
import Testing
@testable import Harvester

@Suite struct HistoryRecoveryTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func copies(in folder: URL) throws -> [Data] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".damaged-") }
            .map { try Data(contentsOf: $0) }
    }

    @Test func damagedHistoryIsKeptBeforeAnythingIsWrittenOverIt() async throws {
        let dir = try folder(), file = dir.appending(path: "history.json")
        let damaged = Data("{ not json".utf8)
        try damaged.write(to: file)

        let store = HistoryStore(fileURL: file)
        await store.append(HistoryAndRekordboxTests.entry("New", path: "/M/new.flac", day: 0))

        #expect(try copies(in: dir) == [damaged])
        #expect(await HistoryStore(fileURL: file).all().map(\.title) == ["New"])
        #expect(await store.loadIssue != nil)
    }

    @Test func reopeningADamagedFileDoesNotPileUpCopies() async throws {
        let dir = try folder(), file = dir.appending(path: "history.json")
        try Data("{ not json".utf8).write(to: file)

        _ = HistoryStore(fileURL: file)
        _ = HistoryStore(fileURL: file)

        #expect(try copies(in: dir).count == 1)
    }

    @Test func oneBadEntryDoesNotTakeTheOthersWithIt() async throws {
        let dir = try folder(), file = dir.appending(path: "history.json")
        let seed = HistoryStore(fileURL: file)
        await seed.append(HistoryAndRekordboxTests.entry("A", path: "/M/a.flac", day: 0))
        await seed.append(HistoryAndRekordboxTests.entry("B", path: "/M/b.flac", day: 1))
        var text = try String(contentsOf: file, encoding: .utf8)
        text.insert(contentsOf: #"{"id":"broken"},"#, at: text.index(after: text.startIndex))
        try Data(text.utf8).write(to: file)

        let store = HistoryStore(fileURL: file)

        #expect(await store.all().map(\.title) == ["B", "A"])
        #expect(try copies(in: dir) == [Data(text.utf8)])
    }

    @Test func missingHistoryStartsEmptyWithoutAWarning() async throws {
        let store = HistoryStore(fileURL: try folder().appending(path: "history.json"))
        #expect(await store.all().isEmpty)
        #expect(await store.loadIssue == nil)
    }

    /// Something that exists but can't be read must never be replaced.
    @Test func unreadableHistoryIsNotOverwritten() async throws {
        let dir = try folder(), file = dir.appending(path: "history.json")
        try FileManager.default.createDirectory(at: file.appending(path: "inside"), withIntermediateDirectories: true)

        let store = HistoryStore(fileURL: file)
        await store.append(HistoryAndRekordboxTests.entry("New", path: "/M/new.flac", day: 0))

        #expect(await store.loadIssue == .unreadable)
        #expect(FileManager.default.fileExists(atPath: file.appending(path: "inside").path))
    }
}
