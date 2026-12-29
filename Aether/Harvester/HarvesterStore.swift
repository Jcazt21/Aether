import AppKit
import Cosmos
import Foundation
import Harvester
import HiFiClient
import OSLog
import Observation
import UserNotifications

enum SearchScope: String, CaseIterable {
    case tracks, albums
    var title: String { self == .tracks ? "Tracks" : "Albums" }
}

@MainActor
@Observable
final class HarvesterStore {
    private(set) var jobs: [JobModel] = []
    private(set) var history: [HistoryEntry] = []
    var searchQuery = "" {
        // A playlist link isn't saved: restoring it would run the import again.
        didSet { preferences.lastSearch = SpotifyImport.playlistID(from: searchQuery) == nil ? searchQuery : "" }
    }
    var searchScope: SearchScope = .tracks { didSet { preferences.lastSearchScope = searchScope.rawValue } }
    private(set) var trackResults: [TidalTrack] = []
    private(set) var albumResults: [TidalAlbum] = []
    private(set) var isSearching = false
    private(set) var searchError: String?
    private(set) var playlistImport: PlaylistImport?
    var selectedTrackIDs: Set<Int> = []
    /// Bumped by `resetSearch()` so the search screen can also close whatever it has open.
    private(set) var searchResets = 0
    /// Bumped when something asks for the cursor in the search field (⌘F).
    private(set) var focusRequests = 0
    var albumToOpen: TidalAlbum?

    func requestSearchFocus() { focusRequests += 1 }

    /// Called when the user acts on a search (Return, preview, download), not on every keystroke.
    func rememberSearch() {
        let updated = RecentSearches.adding(searchQuery, to: preferences.recentSearches)
        if updated != preferences.recentSearches { preferences.recentSearches = updated }
    }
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
        searchQuery = preferences.lastSearch
        searchScope = SearchScope(rawValue: preferences.lastSearchScope) ?? .tracks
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

    /// Back to a blank search. Playback, downloads and the Tracks/Albums choice stay as they are.
    func resetSearch() {
        searchQuery = ""
        trackResults = []
        albumResults = []
        selectedTrackIDs = []
        playlistImport = nil
        searchError = nil
        searchResets += 1
    }

    /// A search by name: there is no artist catalogue to browse, so namesakes can show up.
    func searchArtist(of track: TidalTrack) {
        resetSearch()
        searchScope = .tracks
        searchQuery = track.primaryArtistName
        rememberSearch()
    }

    /// Fetches the album so the search screen can push it.
    func openAlbum(id: Int) async {
        do {
            albumToOpen = try await client.album(id: id).album
        } catch {
            Log.harvester.error("album open failed: \(error, privacy: .private)")
            notice = Notice(title: "Couldn't open the album", message: HarvestEngine.message(for: error))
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
            playlistImport = PlaylistImport(name: playlist.name, total: playlist.tracks.count)
            searchError = nil
            let client = client
            let result = try await PlaylistImporter.run(playlist, search: { query in
                // Bounded: one track that always errors must not stall the whole import.
                try await withReconnect(maxAttempts: 6) { try await client.searchTracks(query, limit: 10).items }
            }) { progress in
                playlistImport = progress
                trackResults = progress.matches
            }
            selectedTrackIDs = result.confidentTrackIDs
        } catch is CancellationError {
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
        guard let playlistImport else { return }
        selectedTrackIDs = playlistImport.confidentTrackIDs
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
        do {
            return try await withReconnect { try await client.album(id: album.id).tracks }
        } catch {
            Log.harvester.error("album load failed: \(error, privacy: .private)")
            return []
        }
    }

    // MARK: Queue

    func masterMatch(for track: TidalTrack) -> MasterLookup.Match? {
        masterLookup.match(isrc: track.isrc, artist: track.allArtistNames, title: track.displayTitle)
    }

    /// Fresh tracks start immediately; exact matches wait for an explicit decision (no silent re-downloads).
    func requestEnqueue(_ tracks: [TidalTrack]) {
        rememberSearch()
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
        await exportRekordbox()
    }

    private func exportRekordbox() async {
        guard preferences.rekordboxXMLEnabled else { return }
        let entries = history
        let url = preferences.rekordboxXMLURL
        do {
            try await Task.detached(priority: .utility) { try RekordboxXML.write(entries: entries, to: url) }.value
        } catch {
            Log.harvester.error("rekordbox export failed: \(error, privacy: .private)")
            notice = Notice(title: "Couldn't update the rekordbox XML", message: error.localizedDescription)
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
            await exportRekordbox()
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
