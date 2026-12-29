public import FlacKit
public import Foundation

/// Persists download checkpoints so an interrupted `.aether-part` resumes instead of restarting.
public actor CheckpointStore {
    private let file: JSONFile
    private let loadIssue: JSONFileIssue?
    private var checkpoints: [UUID: AssemblerCheckpoint]
    private var unsaved = 0

    public init(fileURL: URL) {
        file = JSONFile(url: fileURL)
        let loaded = file.load([UUID: AssemblerCheckpoint].self)
        checkpoints = loaded.value ?? [:]
        loadIssue = loaded.issue
    }

    public func checkpoint(for id: UUID) -> AssemblerCheckpoint? { checkpoints[id] }

    public func save(_ checkpoint: AssemblerCheckpoint, for id: UUID) {
        checkpoints[id] = checkpoint
        unsaved += 1
        if unsaved >= 5 { persist() }
    }

    public func remove(_ id: UUID) {
        guard checkpoints.removeValue(forKey: id) != nil else { return }
        persist()
    }

    private func persist() {
        unsaved = 0
        guard loadIssue != .unreadable else { return }
        file.save(checkpoints)
    }
}
