import AppKit
import Convert
import Cosmos
import FlacKit
import Foundation
import OSLog
import TagKit

extension CosmosStore {
    func move(_ items: [LibraryItem], toFolder folder: String, undoManager: UndoManager?) async {
        await moveURLs(items.map(url(for:)), toFolder: folder, undoManager: undoManager)
    }

    func moveURLs(_ urls: [URL], toFolder folder: String, undoManager: UndoManager?) async {
        let target = root.appending(path: folder, directoryHint: .isDirectory)
        do {
            let moves = try await Task.detached { try Organizer.move(urls, to: target) }.value
            guard !moves.isEmpty else { return }
            await record(moves, reason: "move", actionName: "Move to \(folder)", undoManager: undoManager)
        } catch {
            await report(error, title: "Couldn't move to \(folder)", reason: "move")
        }
    }

    func plannedRenames(for items: [LibraryItem]) async -> [FileMove] {
        let urls = items.map(url(for:))
        let tags = await loadFullTags(items)
        return Organizer.plannedRenames(Array(zip(urls, tags.map(\.withoutArtwork))))
    }

    func applyRenames(_ moves: [FileMove], undoManager: UndoManager?) async {
        do {
            let applied = try await Task.detached { try Organizer.apply(moves) }.value
            await record(applied, reason: "rename", actionName: "Rename from Tags", undoManager: undoManager)
        } catch {
            await report(error, title: "Couldn't rename", reason: "rename")
        }
    }

    func trash(_ items: [LibraryItem], undoManager: UndoManager?) async {
        var moves: [FileMove] = []
        var failed: [URL] = []
        for url in items.map(url(for:)) {
            do {
                var resulting: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
                if let trashed = resulting as URL? { moves.append(FileMove(from: url, to: trashed)) }
            } catch {
                failed.append(url)
            }
        }
        if !failed.isEmpty { notice = Notice(title: "Couldn't move to Trash", message: Self.fileList(failed)) }
        guard !moves.isEmpty else { return }
        await record(moves, reason: "trash", actionName: "Move to Trash", undoManager: undoManager)
    }

    /// Re-verifies FLACs against their STREAMINFO MD5; stamps AETHER_VERIFIED when the file proves bit-perfect.
    func verify(_ items: [LibraryItem]) async -> [String: IntegrityReport] {
        let flacs = items.filter { $0.format.codec == .flac }
        verifying.formUnion(flacs.map(\.id))
        defer { verifying.subtract(flacs.map(\.id)) }
        var reports: [String: IntegrityReport] = [:]
        var unstamped: [URL] = []
        for item in flacs {
            let url = url(for: item)
            let (report, stamped) = await Task.detached(priority: .userInitiated) { () -> (IntegrityReport?, Bool) in
                guard let report = try? IntegrityVerifier.verify(flacAt: url) else { return (nil, true) }
                guard report.verdict == .verified else { return (report, true) }
                do {
                    try FlacTags.write(try FlacTags.read(url).tags, to: url, extraFields: [
                        IntegrityVerifier.verifiedFieldKey: IntegrityVerifier.verifiedFieldValue(report, at: .now)])
                    return (report, true)
                } catch {
                    return (report, false)
                }
            }.value
            reports[item.id] = report
            if !stamped { unstamped.append(url) }
        }
        if !unstamped.isEmpty { notice = Notice(title: "Verified, but the stamp couldn't be saved", message: Self.fileList(unstamped)) }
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
        let failed = urls.filter { url in
            do { try FileManager.default.trashItem(at: url, resultingItemURL: nil); return false } catch { return true }
        }
        if !failed.isEmpty { notice = Notice(title: "Couldn't move to Trash", message: Self.fileList(failed)) }
        await rescan()
    }

    private func record(_ moves: [FileMove], reason: String, actionName: String, undoManager: UndoManager?) async {
        await journal.record(moves, reason: reason)
        onRelocated?(moves)
        undoManager?.registerUndo(withTarget: self) { store in
            Task { @MainActor in
                let inverse = moves.map(\.inverse).reversed()
                do {
                    let undone = try Organizer.apply(Array(inverse))
                    await store.record(undone, reason: "undo-\(reason)", actionName: actionName, undoManager: undoManager)
                } catch {
                    await store.report(error, title: "Couldn't undo \(actionName)", reason: "undo-\(reason)")
                }
            }
        }
        undoManager?.setActionName(actionName)
        await rescan()
    }

    /// Says what failed. Files a failed batch couldn't put back are still journaled and followed.
    private func report(_ error: any Error, title: String, reason: String) async {
        Log.cosmos.error("\(reason, privacy: .public) failed: \(error, privacy: .private)")
        if let partial = error as? PartialMoveError {
            await journal.record(partial.stranded, reason: "partial-\(reason)")
            onRelocated?(partial.stranded)
            notice = Notice(title: title, message: "These files stayed in their new place:\n" + Self.fileList(partial.stranded.map(\.to)))
        } else {
            notice = Notice(title: title, message: error.localizedDescription)
        }
        await rescan()
    }
}
