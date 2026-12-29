public import Foundation

/// One file to convert. `title` / `artist` replace the source's tags; `nil` keeps what the source has.
public struct ConversionJob: Equatable, Sendable {
    public var source: URL
    public var destination: URL
    public var title: String?
    public var artist: String?

    public init(source: URL, destination: URL, title: String? = nil, artist: String? = nil) {
        self.source = source
        self.destination = destination
        self.title = title
        self.artist = artist
    }
}

public enum ConversionError: Error, Equatable, Sendable {
    case sourceNotFound
    case unsupportedSource
    case destinationExists
    case decodeFailed(OSStatus)
    case encodeFailed(OSStatus)
}

public protocol AudioConverting: Sendable {
    /// Converts `job.source` into `job.destination`, reporting progress as a fraction in `0...1`.
    /// The destination appears only when the conversion succeeded, and nothing is left behind on failure or cancellation.
    func convert(_ job: ConversionJob, progress: @Sendable (Double) -> Void) async throws
}
