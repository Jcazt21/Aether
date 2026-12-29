import SwiftUI

struct SidebarView: View {
    @Binding var route: Route
    @Environment(HarvesterStore.self) private var harvester
    @Environment(CosmosStore.self) private var cosmos
    @Environment(Preferences.self) private var preferences
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        List(selection: Binding<Route?>(get: { route }, set: { if let new = $0 { route = new } })) {
            Section("Hermes") {
                Label("Search", systemImage: "magnifyingglass")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    // Simultaneous, so the list still selects the row on the first click.
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        route = .harvesterSearch
                        harvester.resetSearch()
                    })
                    .help("Double-click to clear the search")
                    .accessibilityAction(named: "Clear Search") { harvester.resetSearch() }
                    .tag(Route.harvesterSearch)
                Label("Queue", systemImage: "arrow.down.circle")
                    .badge(harvester.activeCount)
                    .tag(Route.harvesterQueue)
                Label("History", systemImage: "clock").tag(Route.harvesterHistory)
            }
            Section("Cosmos") {
                Label("Master", systemImage: "folder").tag(Route.cosmosAll)
                Label("Inbox", systemImage: "tray")
                    .badge(cosmos.inboxCount)
                    .tag(Route.cosmosInbox)
                    .dropDestination(for: URL.self) { urls, _ in
                        Task { await cosmos.moveURLs(urls, toFolder: preferences.inboxFolderName, undoManager: undoManager) }
                        return true
                    }
                ForEach(cosmos.folders.filter { $0.name != preferences.inboxFolderName }) { folder in
                    Label(folder.name, systemImage: "folder")
                        .tag(Route.cosmosFolder(folder.name))
                        .dropDestination(for: URL.self) { urls, _ in
                            Task { await cosmos.moveURLs(urls, toFolder: folder.name, undoManager: undoManager) }
                            return true
                        }
                }
            }
            Section("Review") {
                ForEach(ReviewFilter.allCases, id: \.self) { filter in
                    Label(filter.title, systemImage: filter.symbol)
                        .badge(count(for: filter))
                        .tag(Route.cosmosReview(filter))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            Text("Pre-alpha v1.2")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Tokens.Space.m)
                .padding(.vertical, Tokens.Space.s)
        }
    }

    private func count(for filter: ReviewFilter) -> Int {
        switch filter {
        case .untagged: cosmos.untaggedCount
        case .duplicates: cosmos.duplicateCount
        case .lossy: cosmos.lossyCount
        }
    }
}
