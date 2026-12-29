import AppKit
import Cosmos
import Foundation
import Harvester
import HiFiClient
import Observation
import UserNotifications

enum ImportStatus: Equatable {
    case confident, uncertain, missing
}

/// One source track from the playlist, in playlist order, with what Tidal offered for it.
struct ImportRow: Equatable, Identifiable {
    let id: Int
    let source: SpotifyTrack
    var match: TidalTrack?
    var status: ImportStatus
    var sourceLabel: String { "\(source.artists) – \(source.title)" }
}

struct PlaylistImport: Equatable {
    var name: String
    var total: Int
    var rows: [ImportRow] = []
    var processed: Int { rows.count }
    var isDone: Bool { processed >= total }
    var confident: Int { rows.filter { $0.status == .confident }.count }
    var uncertain: Int { rows.filter { $0.status == .uncertain }.count }
    var missing: [ImportRow] { rows.filter { $0.status == .missing } }
    var found: Int { confident + uncertain }
    /// Spotify's embed page stops at 100 tracks.
    var mayBeTruncated: Bool { total >= 100 }
}

enum SearchScope: String, CaseIterable {
    case tracks, albums
    var title: String { self == .tracks ? "Tracks" : "Albums" }
}

@MainActor
@Observable
final class HarvesterStore {
    private(set) var jobs: [JobModel] = []
    private(set) var history: [HistoryEntry] = []
    var searchQuery = ""
    var searchScope: SearchScope = .tracks
    private(set) var trackResults: [TidalTrack] = []
    private(set) var albumResults: [TidalAlbum] = []
    private(set) var isSearching = false
    private(set) var searchError: String?
    private(set) var playlistImport: PlaylistImport?
    var selectedTrackIDs: Set<Int> = []
    var destination: URL
    private(set) var destinationFolders: [URL] = []
    var masterLookup: MasterLookup = .empty
    @ObservationIgnored var deferredLookup: MasterLookup?

    func applyDeferredLookup() {
        guard let lookup = deferredLookup else { return }
        deferredLookup = nil
        masterLookup = lookup
    }
    var pendingDuplicates: [TidalTrack]?
    var notice: Notice?
    @ObservationIgnored private var queueIssue: JSONFileIssue?
    private var queueFile: JSONFile { JSONFile(url: paths.queue) }

    private(set) var activeCount = 0
    private(set) var failedCount = 0
    private(set) var hasFinishedJobs = false

    private func refreshJobCounts() {
        var active = 0, failed = 0, finished = false
        for job in jobs {
            if job.phase.isTerminal {
                finished = true
                if case .failed = job.phase { failed += 1 }
            } else { active += 1 }
        }
        if activeCount != active { activeCount = active }
        if failedCount != failed { failedCount = failed }
        if hasFinishedJobs != finished { hasFinishedJobs = finished }
    }
    var currentClient: HiFiClient { client }

    @ObservationIgnored private let preferences: Preferences
    @ObservationIgnored private var client: HiFiClient
    @ObservationIgnored private let engine: HarvestEngine
    @ObservationIgnored private let paths: AppPaths
    @ObservationIgnored private let historyStore: HistoryStore
    @ObservationIgnored private var jobsByID: [UUID: JobModel] = [:]
    @ObservationIgnored private var activity: (any NSObjectProtocol)?
    @ObservationIgnored private var batchVerified = 0
    @ObservationIgnored private var batchFailed = 0

    init(preferences: Preferences, paths: AppPaths = .standard) {
        self.preferences = preferences
        self.paths = paths
        historyStore = HistoryStore(fileURL: paths.history)
        destination = preferences.inboxFolder
        client = HiFiClient(baseURL: preferences.hifiBaseURL)
        engine = HarvestEngine(pipeline: Self.pipeline(client: client),
                               checkpoints: CheckpointStore(fileURL: paths.checkpoints),
                               maxConcurrent: preferences.maxConcurrentDownloads)
    }

    private static func pipeline(client: HiFiClient) -> HarvestPipeline {
        let session = SegmentFetcher.makeAudioSession()
        let albums = AlbumCache(client: client)
        return HarvestPipeline(client: HiFiClient(baseURL: client.baseURL, session: session),
                               fetcher: SegmentFetcher(session: session),
                               albumLookup: { await albums.album($0) })
    }

    // MARK: Lifecycle

    func start() async {
        await restoreSavedState()
        for await event in engine.events { await handle(event) }
    }

    func restoreSavedState() async {
        history = await historyStore.all()
        if let issue = await historyStore.loadIssue { report(issue, what: "download history") }
        refreshDestinationFolders()
        let (pending, issue) = queueFile.loadArray(of: HarvestRequest.self)
        queueIssue = issue
        if let issue { report(issue, what: "download queue") }
        if !pending.isEmpty {
            register(pending)
            await engine.enqueue(pending)
        }
    }

    private func report(_ issue: JSONFileIssue, what: String) {
        let message = switch issue {
        case .damaged(let copy): "Part of your \(what) couldn't be read. The original was kept as “\(copy.lastPathComponent)” in Aether's Application Support folder."
        case .unreadable: "Your \(what) couldn't be read. It was left untouched and won't be updated."
        }
        notice = Notice(title: "Problem reading your \(what)", message: message)
    }

    func applyPreferences() {
        client = HiFiClient(baseURL: preferences.hifiBaseURL)
        let pipeline = Self.pipeline(client: client)
        let max = preferences.maxConcurrentDownloads
        Task { await engine.setPipeline(pipeline); await engine.setMaxConcurrent(max) }
    }

    // MARK: Search

    func search() async {
        let query = searchQuery.trimmingCharacters(in: .whitespaces)
        if let id = SpotifyImport.playlistID(from: query) { await importPlaylist(id: id); return }
        playlistImport = nil
        guard query.count >= 2 else { trackResults = []; albumResults = []; searchError = nil; return }
        isSearching = true
        defer { isSearching = false }
        do {
            switch searchScope {
            case .tracks:
                let items = try await withReconnect(onFailure: showReconnecting) {
                    let items = try await client.searchTracks(query).items
                    guard items.isEmpty, let loose = SearchQuery.simplified(query) else { return items }
                    return try await client.searchTracks(loose).items
                }
                try Task.checkCancellation()
                trackResults = SearchRanker.rank(items, for: query)
            case .albums:
                let items = try await withReconnect(onFailure: showReconnecting) { try await client.searchAlbums(query).items }
                try Task.checkCancellation()
                albumResults = items
            }
            searchError = nil
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {
        } catch {
            searchError = HarvestEngine.message(for: error)
        }
    }

    private func showReconnecting(_ error: any Error) {
        searchError = "\(HarvestEngine.message(for: error)) · Reconnecting…"
    }

    /// Spotify playlist link → the same results list as a search: every track found on Tidal, in playlist order, pre-selected.
    private func importPlaylist(id: String) async {
        searchScope = .tracks
        isSearching = true
        trackResults = []
        selectedTrackIDs = []
        defer { isSearching = false }
        do {
            let playlist = try await SpotifyImport.fetch(id: id)
            var state = PlaylistImport(name: playlist.name, total: playlist.tracks.count)
            playlistImport = state
            searchError = nil
            let client = client
            var rows: [Int: ImportRow] = [:]
            await withTaskGroup(of: (Int, MatchResult?).self) { group in
                var next = 0
                func addNext() {
                    guard next < playlist.tracks.count else { return }
                    let index = next, wanted = playlist.tracks[index]
                    next += 1
                    group.addTask {
                        let first = wanted.artists.split(separator: ",").first.map(String.init) ?? wanted.artists
                        // Bounded: one track that always errors must not stall the whole import.
                        let items = (try? await withReconnect(maxAttempts: 6) {
                            try await client.searchTracks("\(first) \(wanted.title)", limit: 10).items
                        }) ?? []
                        return (index, TrackMatcher.rank(for: wanted, in: items))
                    }
                }
                for _ in 0..<4 { addNext() }
                for await (index, result) in group {
                    if Task.isCancelled { group.cancelAll(); break }
                    let wanted = playlist.tracks[index]
                    let status: ImportStatus = result.map { $0.confidence == .confident ? .confident : .uncertain } ?? .missing
                    rows[index] = ImportRow(id: index, source: wanted, match: result?.track, status: status)
                    state.rows = rows.keys.sorted().compactMap { rows[$0] }
                    playlistImport = state
                    trackResults = state.rows.compactMap(\.match)
                    addNext()
                }
            }
            selectedTrackIDs = Set(state.rows.filter { $0.status == .confident }.compactMap { $0.match?.id })
        } catch is CancellationError {
            playlistImport = nil
        } catch SpotifyError.unreadable {
            playlistImport = nil
            searchError = "Couldn't read that playlist. Private playlists can't be imported; make it public and try again."
        } catch {
            playlistImport = nil
            searchError = "Couldn't connect to Spotify."
        }
    }

    // MARK: Import review

    func selectConfidentImports() {
        guard let rows = playlistImport?.rows else { return }
        selectedTrackIDs = Set(rows.filter { $0.status == .confident }.compactMap { $0.match?.id })
    }

    func deselectDownloadedImports() {
        selectedTrackIDs = selectedTrackIDs.filter { id in
            guard let track = trackResults.first(where: { $0.id == id }) else { return true }
            if case .exact = masterMatch(for: track) { return false }
            return true
        }
    }

    /// Leaves the import and runs a normal search for a track Tidal didn't return.
    func searchManually(_ row: ImportRow) {
        playlistImport = nil
        searchQuery = "\(row.source.artists.split(separator: ",").first.map(String.init) ?? row.source.artists) \(row.source.title)"
    }

    func loadAlbum(_ album: TidalAlbum) async -> [TidalTrack] {
        (try? await withReconnect { try await client.album(id: album.id).tracks }) ?? []
    }

    // MARK: Queue

    func masterMatch(for track: TidalTrack) -> MasterLookup.Match? {
        masterLookup.match(isrc: track.isrc, artist: track.allArtistNames, title: track.displayTitle)
    }

    /// Fresh tracks start immediately; exact matches wait for an explicit decision (no silent re-downloads).
    func requestEnqueue(_ tracks: [TidalTrack]) {
        var fresh: [TidalTrack] = []
        var duplicates: [TidalTrack] = []
        for track in tracks {
            if case .exact = masterMatch(for: track) { duplicates.append(track) } else { fresh.append(track) }
        }
        if !fresh.isEmpty { enqueue(fresh) }
        pendingDuplicates = duplicates.isEmpty ? nil : duplicates
    }

    func resolvePendingDuplicates(includeDuplicates: Bool) {
        if includeDuplicates, let pending = pendingDuplicates { enqueue(pending) }
        pendingDuplicates = nil
    }

    func relocate(_ moves: [FileMove]) async {
        for move in moves { await historyStore.relocate(from: move.from, to: move.to) }
        history = await historyStore.all()
        if preferences.rekordboxXMLEnabled {
            let entries = history
            let url = preferences.rekordboxXMLURL
            await Task.detached(priority: .utility) { try? RekordboxXML.write(entries: entries, to: url) }.value
        }
    }

    func enqueue(_ tracks: [TidalTrack]) {
        let genre = destination.standardizedFileURL == preferences.inboxFolder.standardizedFileURL ? nil : destination.lastPathComponent
        let policy = QualityPolicy(rawValue: preferences.qualityPolicyRaw) ?? .hiResCapped96
        let requests = tracks.map { HarvestRequest(track: $0, destinationFolder: destination, genre: genre, policy: policy,
                                                    filenameTemplate: preferences.filenameTemplate) }
        register(requests)
        Task { await engine.enqueue(requests) }
        requestNotificationPermissionOnce()
    }

    func enqueueSelection() {
        requestEnqueue(trackResults.filter { selectedTrackIDs.contains($0.id) })
    }

    func cancel(_ id: UUID) { Task { await engine.cancel(id) } }

    func retryFailed() {
        let failed = jobs.filter { if case .failed = $0.phase { true } else { false } }
        jobs.removeAll { job in failed.contains { $0.id == job.id } }
        failed.forEach { jobsByID[$0.id] = nil }
        refreshJobCounts()
        enqueue(failed.map(\.request.track))
    }

    func clearFinished() {
        jobs.removeAll { $0.phase.isTerminal }
        jobsByID = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        refreshJobCounts()
    }

    func refreshDestinationFolders() {
        let master = preferences.masterFolder
        let children = (try? FileManager.default.contentsOfDirectory(at: master, includingPropertiesForKeys: [.isDirectoryKey],
                                                                     options: [.skipsHiddenFiles])) ?? []
        destinationFolders = children
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    // MARK: Events

    func register(_ requests: [HarvestRequest]) {
        for request in requests where jobsByID[request.id] == nil {
            let job = JobModel(request: request)
            jobsByID[request.id] = job
            jobs.append(job)
        }
        refreshJobCounts()
    }

    func handle(_ event: HarvestEvent) async {
        guard let job = jobsByID[event.id] else { return }
        let wasTerminal = job.phase.isTerminal
        job.phase = event.phase
        if wasTerminal != event.phase.isTerminal || event.phase == .queued { refreshJobCounts() }
        if case .verified(let result) = event.phase {
            batchVerified += 1
            let entry = HistoryEntry(request: job.request, result: result)
            await historyStore.append(entry)
            history.insert(entry, at: 0)
            if preferences.rekordboxXMLEnabled {
                let entries = history
                let url = preferences.rekordboxXMLURL
                Task.detached(priority: .utility) { try? RekordboxXML.write(entries: entries, to: url) }
            }
        }
        if case .failed = event.phase { batchFailed += 1 }
        if event.phase.isTerminal || event.phase == .queued { await persistQueueAndActivity() }
    }

    private func persistQueueAndActivity() async {
        let pending = await engine.pendingRequests
        if queueIssue != .unreadable { queueFile.save(pending) }

        let active = activeCount
        NSApp.dockTile.badgeLabel = active > 0 ? "\(active)" : nil
        if active > 0, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                             reason: "Hermes downloads")
        } else if active == 0, let token = activity {
            ProcessInfo.processInfo.endActivity(token)
            activity = nil
            notifyBatchFinished()
        }
    }

    // MARK: Notifications (only when the app is in the background — HIG 7.1/7.3)

    @ObservationIgnored private var askedForNotifications = false

    private func requestNotificationPermissionOnce() {
        guard !askedForNotifications else { return }
        askedForNotifications = true
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    private func notifyBatchFinished() {
        defer { batchVerified = 0; batchFailed = 0 }
        guard !NSApp.isActive, batchVerified + batchFailed > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Hermes finished"
        content.body = batchFailed == 0
            ? "\(batchVerified) tracks verified"
            : "\(batchVerified) verified · \(batchFailed) failed"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}

/// Album metadata is shared by every track of an album: fetch once, even across concurrent downloads.
actor AlbumCache {
    private let fetch: @Sendable (Int) async -> TidalAlbum?
    private var cache: [Int: TidalAlbum] = [:]
    private var inFlight: [Int: Task<TidalAlbum?, Never>] = [:]

    init(client: HiFiClient) { fetch = { id in try? await client.album(id: id).album } }
    init(fetch: @escaping @Sendable (Int) async -> TidalAlbum?) { self.fetch = fetch }

    func album(_ id: Int) async -> TidalAlbum? {
        guard id != 0 else { return nil }
        if let hit = cache[id] { return hit }
        if let existing = inFlight[id] { return await existing.value }
        let fetch = fetch
        let task = Task { await fetch(id) }
        inFlight[id] = task
        let album = await task.value
        inFlight[id] = nil
        if let album { cache[id] = album }
        return album
    }
}
