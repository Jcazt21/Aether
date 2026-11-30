public import Foundation
import TagKit

/// Turns a selection into conversion jobs: which files qualify, and where each output goes.
public enum ConversionPlanner {
    public struct Plan: Equatable, Sendable {
        public var jobs: [ConversionJob]
        /// Selected files that cannot be converted (not FLAC).
        public var skipped: [URL]
    }

    public static let outputExtension = "m4a"

    public static func isConvertible(_ url: URL) -> Bool { url.pathExtension.lowercased() == "flac" }

    /// `title` / `artist` are the user's edits and only apply to a single file; with several files each keeps its own tags.
    /// Every output goes into `outputFolder`, never reuses an existing name there, and follows the edits when both are given.
    public static func plan(sources: [URL], into outputFolder: URL, title: String? = nil, artist: String? = nil,
                            fileManager: FileManager = .default) -> Plan {
        let convertible = sources.filter(isConvertible)
        let edits = convertible.count == 1
        var reserved: Set<URL> = []
        let jobs = convertible.map { source in
            let destination = destination(for: source, into: outputFolder, title: edits ? title : nil, artist: edits ? artist : nil,
                                          avoiding: reserved, fileManager: fileManager)
            reserved.insert(destination)
            return ConversionJob(source: source, destination: destination, title: edits ? title : nil, artist: edits ? artist : nil)
        }
        return Plan(jobs: jobs, skipped: sources.filter { !isConvertible($0) })
    }

    /// `reserved` holds destinations already planned in the same batch, which are not on disk yet.
    public static func destination(for source: URL, into outputFolder: URL, title: String?, artist: String?,
                                   avoiding reserved: Set<URL> = [], fileManager: FileManager = .default) -> URL {
        let original = source.deletingPathExtension().lastPathComponent
        let edited = [title, artist].allSatisfy { !FileNaming.sanitize($0 ?? "").isEmpty }
        let base = edited ? FileNaming.baseName(artist: artist, title: title, fallback: original) : original
        var candidate = FileNaming.uniqueURL(in: outputFolder, baseName: base, extension: outputExtension, fileManager: fileManager)
        var counter = 2
        while reserved.contains(candidate) {
            candidate = FileNaming.uniqueURL(in: outputFolder, baseName: "\(base) (\(counter))", extension: outputExtension,
                                             fileManager: fileManager)
            counter += 1
        }
        return candidate
    }
}
