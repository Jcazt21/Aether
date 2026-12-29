import AetherCore
import AppKit
import CoreGraphics
import Cosmos
import Foundation
import HiFiClient
import OSLog
import Observation
import TagKit

struct NowPlaying: Equatable {
    let url: URL
    let title: String
    let artist: String
    let album: String?
    let formatLabel: String
    let artwork: CGImage?
    /// nil when the codec is unknown, so nothing claims "lossless" without proof.
    var isLossless: Bool? = nil
    static func == (a: NowPlaying, b: NowPlaying) -> Bool { a.url == b.url && a.title == b.title && a.artist == b.artist }
}

struct SignalPath: Equatable {
    let sourceRate: Double
    let bitDepth: Int?
    let deviceRate: Double
    let deviceName: String
    let isBitPerfect: Bool
    var output = OutputInfo.unknown
    var verdict: OutputVerdict?

    static func khz(_ rate: Double) -> String {
        let k = rate / 1000
        return k.rounded() == k ? String(Int(k)) : String(format: "%.1f", k)
    }

    var summary: String {
        let source = bitDepth.map { "\($0)/\(Self.khz(sourceRate))" } ?? "\(Self.khz(sourceRate)) kHz"
        return "\(source) → \(deviceName) · \(Self.khz(deviceRate)) kHz · \(isBitPerfect ? "BIT-PERFECT" : "RESAMPLED")"
    }
}

struct PlayQueue: Equatable {
    var urls: [URL] = []
    var index = 0
    var current: URL? { urls.indices.contains(index) ? urls[index] : nil }
    mutating func next() -> URL? { guard index + 1 < urls.count else { return nil }; index += 1; return current }
    mutating func previous() -> URL? { guard index > 0 else { return nil }; index -= 1; return current }
}

private struct PreparedStream: Sendable {
    let info: PlaybackInfo
    let manifest: DashManifest
    let initSegment: [UInt8]
}

@MainActor
@Observable
final class PlayerModel {
    private(set) var current: NowPlaying?
    private(set) var state: PlaybackEngine.State = .idle
    private(set) var signal: SignalPath?
    private(set) var queue = PlayQueue()
    var meteringVisible = false { didSet { engine.setMetering(meteringVisible) } }
    private(set) var previewingTrack: TidalTrack?
    var previewingTrackID: Int? { previewingTrack?.id }
    private(set) var isPreparingPreview = false
    /// Set when neither the stream nor the cached-file fallback could play `trackID`.
    private(set) var previewFailure: (trackID: Int, reason: String)?
    @ObservationIgnored private let previewCache = PreviewCache()

    @ObservationIgnored let engine = PlaybackEngine()
    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private let previewSession = URLSession(configuration: .ephemeral)
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var prefetched = PrefetchCache<Int, PreparedStream>(capacity: 4)
    @ObservationIgnored private var prefetchTasks: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    // @Observable does not support `lazy`: assigned once at the end of init.
    @ObservationIgnored private(set) var nowPlaying: NowPlayingBridge!

    init(preferences: Preferences) {
        self.preferences = preferences
        engine.onStateChange = { [weak self] in self?.syncState() }
        engine.onFinish = { [weak self] in self?.playbackFinished() }
        engine.onStreamError = { [weak self] error in self?.streamFailed(error) }
        nowPlaying = NowPlayingBridge(player: self)
    }

    var duration: Double { engine.track?.duration ?? 0 }
    /// Read only from TimelineView bodies (no observation, no timers).
    var currentTime: Double { engine.currentTime }

    func play(urls: [URL], startAt index: Int) {
        queue = PlayQueue(urls: urls, index: index)
        load(queue.current, autoplay: true)
    }

    func preview(_ track: TidalTrack, client: HiFiClient, startFraction: Double = PreviewStart.defaultFraction) {
        if previewingTrackID == track.id, current != nil { toggle(); return }
        previewTask?.cancel()
        engine.meter.reset()
        previewingTrack = track
        isPreparingPreview = true
        previewFailure = nil
        previewTask = Task {
            defer { if previewingTrackID == track.id { isPreparingPreview = false } }
            let session = previewSession
            do {
                let prepared: PreparedStream
                if let hit = prefetched.get(track.id) { prepared = hit } else {
                    prepared = try await Self.prepare(trackID: track.id, client: client, session: session)
                }
                let (info, manifest, initData) = (prepared.info, prepared.manifest, prepared.initSegment)
                let startFrame = PreviewStart.frame(fraction: startFraction, totalFrames: Int64(manifest.totalSamples))
                _ = try await engine.loadStream(manifest: manifest, initSegment: initData, bitDepth: info.bitDepth,
                                                startFrame: startFrame) { url in
                    let (data, response) = try await session.data(from: url)
                    return try Self.segmentBytes(data, response)
                }
                current = NowPlaying(url: manifest.initializationURL, title: track.displayTitle, artist: track.allArtistNames,
                                     album: track.album?.title, formatLabel: "TIDAL · \(info.bitDepth ?? 16)/44.1 · STREAM", artwork: nil,
                                     isLossless: ["flac", "alac"].contains(manifest.codecs.lowercased()))
                if let cover = track.album?.cover, let (data, _) = try? await session.data(from: client.coverURL(cover, size: 320)),
                   previewingTrackID == track.id, let now = current,
                   let art = await Self.decodeThumbnail(data) {
                    current = NowPlaying(url: now.url, title: now.title, artist: now.artist, album: now.album,
                                         formatLabel: now.formatLabel, artwork: art, isLossless: now.isLossless)
                    nowPlaying.update()
                }
            } catch {
                guard !Task.isCancelled else { return }
                guard previewingTrackID == track.id else { return }
                let url: URL
                do { url = try await previewCache.file(for: track, client: client) } catch {
                    guard !Task.isCancelled else { return }
                    previewFailure = (track.id, error.localizedDescription)
                    return
                }
                guard previewingTrackID == track.id else { return }
                play(urls: [url], startAt: 0)
                engine.seek(to: startFraction * duration)
                previewingTrack = track
            }
        }
    }

    /// Warms the stream metadata (playback info, manifest, init segment) of `tracks` so a later `preview` skips the round trips.
    /// Anything prefetched earlier but absent from `tracks` is cancelled.
    func prefetch(_ tracks: [TidalTrack], client: HiFiClient) {
        let wanted = Set(tracks.map(\.id))
        for (id, task) in prefetchTasks where !wanted.contains(id) { task.cancel(); prefetchTasks[id] = nil }
        let session = previewSession
        for track in tracks where prefetchTasks[track.id] == nil && prefetched.get(track.id) == nil {
            let id = track.id
            prefetchTasks[id] = Task {
                defer { prefetchTasks[id] = nil }
                guard let prepared = try? await Self.prepare(trackID: id, client: client, session: session),
                      !Task.isCancelled else { return }
                prefetched.insert(prepared, for: id)
            }
        }
    }

    private nonisolated static func prepare(trackID: Int, client: HiFiClient, session: URLSession) async throws -> PreparedStream {
        let info = try await client.playbackInfo(trackID: trackID, quality: .lossless)
        let manifest = try info.dashManifest()
        let (data, _) = try await session.data(from: manifest.initializationURL)
        return PreparedStream(info: info, manifest: manifest, initSegment: [UInt8](data))
    }

    nonisolated static func segmentBytes(_ data: Data, _ response: URLResponse) throws -> [UInt8] {
        if let status = (response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(status) { throw HiFiError.http(status) }
        return [UInt8](data)
    }

    /// A preview ends where it is; only the local queue moves on to the next track.
    private func playbackFinished() {
        if !engine.isStreaming { next() }
    }

    private func streamFailed(_ error: any Error) {
        Log.player.error("preview interrupted: \(error, privacy: .private)")
        guard let id = previewingTrackID else { return }
        previewFailure = (id, "Preview interrupted. Press play to try again. (\(error.localizedDescription))")
    }

    func toggle() {
        previewFailure = nil
        if current == nil, let url = queue.current { load(url, autoplay: true); return }
        do { try engine.toggle() } catch { Log.player.error("play/pause failed: \(error, privacy: .private)") }
    }

    func next() {
        if let url = queue.next() { load(url, autoplay: true) } else { engine.stop() }
    }

    func previous() {
        if currentTime > 3 { engine.seek(to: 0); return }
        if let url = queue.previous() { load(url, autoplay: true) }
    }

    func seek(toFraction fraction: Double) {
        engine.seek(to: min(max(fraction, 0), 1) * duration)
        nowPlaying.update()
    }

    func skip(by seconds: Double) {
        engine.seek(to: min(max(currentTime + seconds, 0), duration))
        nowPlaying.update()
    }

    func shutdown() {
        loadTask?.cancel()
        previewTask?.cancel()
        engine.stop()
        engine.restoreDeviceRate()
    }

    private func load(_ url: URL?, autoplay: Bool) {
        guard let url else { return }
        loadTask?.cancel()
        previewTask?.cancel()
        previewingTrack = nil
        engine.meter.reset()
        isPreparingPreview = false
        engine.bitPerfect = preferences.bitPerfect
        let probe = try? AudioProbe.probe(url)
        do {
            _ = try engine.load(url, bitDepth: probe?.bitDepth)
            if autoplay { try engine.play() }
        } catch {
            Log.player.error("couldn't open track: \(error, privacy: .private)")
            current = nil
            return
        }
        refreshSignal()
        loadTask = Task {
            let (t, art) = await Self.readMetadata(at: url)
            guard !Task.isCancelled else { return }
            let stem = url.deletingPathExtension().lastPathComponent
            current = NowPlaying(url: url, title: t.title ?? stem, artist: t.artist ?? "", album: t.album,
                                 formatLabel: probe?.label ?? url.pathExtension.uppercased(), artwork: art, isLossless: probe?.isLossless)
            nowPlaying.update()
        }
    }

    @concurrent
    private nonisolated static func readMetadata(at url: URL) async -> (TrackTags, CGImage?) {
        let tags = (try? TagIO.read(url)) ?? TrackTags()
        guard !Task.isCancelled else { return (tags, nil) }
        return (tags, tags.artwork.flatMap { ArtworkProcessor.thumbnail($0.data, maxPixel: 128) })
    }

    @concurrent
    private nonisolated static func decodeThumbnail(_ data: Data) async -> CGImage? {
        ArtworkProcessor.thumbnail(data, maxPixel: 128)
    }

    private func syncState() {
        state = engine.state
        refreshSignal()
        nowPlaying.update()
    }

    /// Re-reads the output device (system volume, link type) so the panel follows changes made outside the app.
    func refreshSignal() {
        guard let track = engine.track else { if signal != nil { signal = nil }; return }
        let output = engine.outputInfo
        let rate = engine.deviceSampleRate
        let verdict = OutputVerdict.evaluate(rateMatches: track.sampleRate == rate, unityGain: engine.isUnityGain,
                                             volume: output.volume, transport: output.transport)
        let updated = SignalPath(sourceRate: track.sampleRate, bitDepth: track.bitDepth, deviceRate: rate,
                                 deviceName: engine.deviceName, isBitPerfect: verdict == .bitPerfect, output: output, verdict: verdict)
        if updated != signal { signal = updated }
    }
}
