public import Foundation
import OSLog

/// What went wrong while reading a saved file. Missing is not an issue: that is a first launch.
public enum JSONFileIssue: Equatable, Sendable {
    /// Part or all of it couldn't be decoded. The original bytes are preserved at `copy`.
    case damaged(copy: URL)
    /// It exists but couldn't be read or set aside, so it must not be written over.
    case unreadable
}

/// A JSON file the app owns. Never silently discards what it can't understand.
public struct JSONFile: Sendable {
    private static let log = Logger(subsystem: "com.jazar.Aether", category: "storage")

    public let url: URL
    private let iso8601Dates: Bool

    public init(url: URL, iso8601Dates: Bool = false) {
        self.url = url
        self.iso8601Dates = iso8601Dates
    }

    /// Reads an array, skipping elements that don't decode.
    public func loadArray<Element: Decodable>(of _: Element.Type) -> (value: [Element], issue: JSONFileIssue?) {
        let loaded = load([Lenient<Element>].self)
        guard let items = loaded.value else { return ([], loaded.issue) }
        let good = items.compactMap(\.value)
        return (good, good.count == items.count ? nil : preserve())
    }

    public func load<Value: Decodable>(_: Value.Type) -> (value: Value?, issue: JSONFileIssue?) {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return (nil, nil)
        } catch {
            Self.log.error("read failed: \(error, privacy: .private)")
            return (nil, .unreadable)
        }
        let decoder = JSONDecoder()
        if iso8601Dates { decoder.dateDecodingStrategy = .iso8601 }
        do {
            return (try decoder.decode(Value.self, from: data), nil)
        } catch {
            Self.log.error("decode failed: \(error, privacy: .private)")
            return (nil, preserve())
        }
    }

    public func save(_ value: some Encodable) {
        let encoder = JSONEncoder()
        if iso8601Dates { encoder.dateEncodingStrategy = .iso8601 }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try encoder.encode(value).write(to: url, options: .atomic)
        } catch {
            Self.log.error("save failed: \(error, privacy: .private)")
        }
    }

    private func preserve() -> JSONFileIssue {
        if let earlier = existingCopy() { return .damaged(copy: earlier) }
        let copy = url.deletingPathExtension()
            .appendingPathExtension("damaged-\(UUID().uuidString.prefix(8)).\(url.pathExtension)")
        do {
            try FileManager.default.copyItem(at: url, to: copy)
            return .damaged(copy: copy)
        } catch {
            Self.log.error("could not set aside damaged file: \(error, privacy: .private)")
            return .unreadable
        }
    }

    /// A copy made on an earlier launch of these same bytes.
    private func existingCopy() -> URL? {
        let folder = url.deletingLastPathComponent()
        let prefix = url.deletingPathExtension().lastPathComponent + ".damaged-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) }
            .map { folder.appending(path: $0) }
            .first { FileManager.default.contentsEqual(atPath: $0.path, andPath: url.path) }
    }

    private struct Lenient<Element: Decodable>: Decodable {
        let value: Element?
        init(from decoder: any Decoder) throws { value = try? Element(from: decoder) }
    }
}
