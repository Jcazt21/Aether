import AppKit
import Convert
import Cosmos
import FlacKit
import Foundation
import TagKit

extension CosmosStore {
    func move(_ items: [LibraryItem], toFolder folder: String, undoManager: UndoManager?) async {
        await moveURLs(items.map(url(for:)), toFolder: folder, undoManager: undoManager)
    }

    func moveURLs(_ urls: [URL], toFolder folder: String, undoManager: UndoManager?) async {
        let target = root.appending(path: folder, directoryHint: .isDirectory)
        guard let moves = try? await Task.detached(operation: { try Organizer.move(urls, to: target) }).value, !moves.isEmpty else { return }
        await record(moves, reason: "move", actionName: "Move to \(folder)", undoManager: undoManager)
    }

    func plannedRenames(for items: [LibraryItem]) async -> [FileMove] {
        let urls = items.map(url(for:))
        let tags = await loadFullTags(items)
        return Organizer.plannedRenames(Array(zip(urls, tags.map(\.withoutArtwork))))
    }

    func applyRenames(_ moves: [FileMove], undoManager: UndoManager?) async {
        guard let applied = try? await Task.detached(operation: { try Organizer.apply(moves) }).value else { return }
        await record(applied, reason: "rename", actionName: "Rename from Tags", undoManager: undoManager)
    }

    func trash(_ items: [LibraryItem], undoManager: UndoManager?) async {
        var moves: [FileMove] = []
        for url in items.map(url(for:)) {
            var resulting: NSURL?
            if (try? FileManager.default.trashItem(at: url, resultingItemURL: &resulting)) != nil, let trashed = resulting as URL? {
                moves.append(FileMove(from: url, to: trashed))
            }
        }
        guard !moves.isEmpty else { return }
        await record(moves, reason: "trash", actionName: "Move to Trash", undoManager: undoManager)
    }

    /// Re-verifies FLACs against their STREAMINFO MD5; stamps AETHER_VERIFIED when the file proves bit-perfect.
    func verify(_ items: [LibraryItem]) async -> [String: IntegrityReport] {
        let flacs = items.filter { $0.format.codec == .flac }
        verifying.formUnion(flacs.map(\.id))
        defer { verifying.subtract(flacs.map(\.id)) }
        var reports: [String: IntegrityReport] = [:]
        for item in flacs {
            let url = url(for: item)
            let report = await Task.detached(priority: .userInitiated) { () -> IntegrityReport? in
                guard let report = try? IntegrityVerifier.verify(flacAt: url) else { return nil }
                if report.verdict == .verified, let tags = try? FlacTags.read(url).tags {
                    try? FlacTags.write(tags, to: url, extraFields: [
                        IntegrityVerifier.verifiedFieldKey: IntegrityVerifier.verifiedFieldValue(report, at: .now)])
                }
                return report
            }.value
            reports[item.id] = report
        }
        await rescan()
        return reports
    }

    /// Converts FLACs to ALAC into the ALAC folder; the originals stay put. Undo sends the new files to the Trash.
    func convert(_ jobs: [ConversionJob], undoManager: UndoManager?,
                 progress: @escaping @Sendable (_ index: Int, _ fraction: Double) -> Void) async -> ConversionBatch.Result {
        let result = await ConversionBatch.run(jobs, with: AlacConverter(), progress: progress)
        let created = result.converted.map(\.destination)
        if !created.isEmpty {
            undoManager?.registerUndo(withTarget: self) { store in Task { @MainActor in await store.trashConverted(created) } }
            undoManager?.setActionName(created.count == 1 ? "Convert to ALAC" : "Convert \(created.count) Tracks to ALAC")
        }
        await rescan()
        return result
    }

    private func trashConverted(_ urls: [URL]) async {
        for url in urls { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        await rescan()
    }

    private func record(_ moves: [FileMove], reason: String, actionName: String, undoManager: UndoManager?) async {
        await journal.record(moves, reason: reason)
        onRelocated?(moves)
        undoManager?.registerUndo(withTarget: self) { store in
            Task { @MainActor in
                let inverse = moves.map(\.inverse).reversed()
                guard let undone = try? Organizer.apply(Array(inverse)) else { return }
                await store.record(undone, reason: "undo-\(reason)", actionName: actionName, undoManager: undoManager)
            }
        }
        undoManager?.setActionName(actionName)
        await rescan()
    }
}
