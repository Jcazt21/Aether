import Cosmos
import SwiftUI

/// Right-click "Get Info": a focused editor for the tags rekordbox reads on import.
struct GetInfoSheet: View {
    let ids: [String]

    @Environment(CosmosStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismiss) private var dismiss
    @State private var currentID: String
    @State private var tab: Tab = .details
    @State private var draft: TagDraft?
    @State private var isSaving = false

    private enum Tab: String, CaseIterable, Identifiable {
        case details = "Details", artwork = "Artwork", file = "File"
        var id: String { rawValue }
    }

    init(ids: [String]) {
        self.ids = ids
        _currentID = State(initialValue: ids.first ?? "")
    }

    private var item: LibraryItem? { store.items.first { $0.id == currentID } }
    private var writable: Bool { item.map { TagIO.isWritable(store.url(for: $0)) } ?? false }
    private var index: Int? { store.visible.firstIndex { $0.id == currentID } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Picker("", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            .padding(.horizontal, Tokens.Space.xl).padding(.bottom, Tokens.Space.s)
            Group {
                if let item, let draft {
                    switch tab {
                    case .details: details(draft)
                    case .artwork: artwork(draft)
                    case .file: file(item)
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxHeight: .infinity)
                }
            }
            footer
        }
        .frame(width: 520, height: 560)
        .task(id: currentID) { await load() }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
            Text(item?.displayTitle ?? "").font(.title3.weight(.semibold)).lineLimit(1)
            Text(item?.displayArtist ?? "").foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Tokens.Space.xl)
    }

    private func details(_ draft: TagDraft) -> some View {
        Form {
            if !writable {
                Label("Read-only file (M4A). Tags can't be edited.", systemImage: "lock")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                ForEach([TagField.title, .artist, .album, .albumArtist, .genre, .year, .bpm, .key, .label, .comment]) { field in
                    TextField(field.label, text: draft.binding(field))
                        .font(field.isNumeric || field == .key || field == .year ? .readout : .body)
                }
            }
        }
        .formStyle(.grouped)
        .disabled(!writable)
    }

    private func artwork(_ draft: TagDraft) -> some View {
        VStack {
            ArtworkWell(draft: draft)
            Spacer()
        }
        .padding(Tokens.Space.xl)
        .frame(maxWidth: .infinity)
        .disabled(!writable)
    }

    private func file(_ item: LibraryItem) -> some View {
        Form {
            LabeledContent("Format") { Readout(item.format.label, tone: .primary) }
            LabeledContent("Channels") { Readout("\(item.format.channels)") }
            LabeledContent("Size") { Readout(item.fileSize.formatted(.byteCount(style: .file))) }
            LabeledContent("Path") { Readout(item.relativePath) }
        }
        .formStyle(.grouped)
    }

    private var footer: some View {
        HStack {
            Button { Task { await step(-1) } } label: { Image(systemName: "chevron.left") }
                .disabled(index.map { $0 == 0 } ?? true || isSaving)
            Button { Task { await step(1) } } label: { Image(systemName: "chevron.right") }
                .disabled(index.map { $0 >= store.visible.count - 1 } ?? true || isSaving)
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("OK") { Task { await save(); dismiss() } }
                .keyboardShortcut(.defaultAction)
                .disabled(isSaving)
        }
        .padding(Tokens.Space.xl)
    }

    // MARK: Actions

    private func load() async {
        draft = nil
        guard let item else { return }
        draft = TagDraft(tags: await store.loadFullTags([item]))
    }

    private func save() async {
        guard let item, let draft, draft.hasChanges, writable else { return }
        isSaving = true
        await store.saveTags(draft, for: [item], undoManager: undoManager)
        isSaving = false
    }

    /// Pending edits are saved before moving to the neighbouring track, as in Apple Music.
    private func step(_ delta: Int) async {
        guard let index, store.visible.indices.contains(index + delta) else { return }
        await save()
        currentID = store.visible[index + delta].id
    }
}

struct InfoTarget: Identifiable {
    let ids: [String]
    var id: String { "info" }
}
