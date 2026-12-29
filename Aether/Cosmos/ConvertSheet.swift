import Convert
import Cosmos
import Observation
import SwiftUI
import TagKit

/// "Convert to ALAC…": lossless FLAC → Apple Lossless next to the original, with title and artist editable first.
struct ConvertSheet: View {
    let ids: [String]

    @Environment(CosmosStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismiss) private var dismiss
    @State private var model = ConvertModel()
    @State private var title = ""
    @State private var artist = ""
    @State private var original = (title: "", artist: "")

    private var flacs: [LibraryItem] { store.items.filter { ids.contains($0.id) && $0.format.codec == .flac } }
    private var skippedCount: Int { ids.count - flacs.count }
    private var single: LibraryItem? { flacs.count == 1 ? flacs.first : nil }

    /// Edits only count once the user changed something, so untouched fields never rewrite tags or rename the file.
    private var plan: ConversionPlanner.Plan {
        let edited = single != nil && (title != original.title || artist != original.artist)
        return ConversionPlanner.plan(sources: flacs.map(store.url(for:)), into: store.convertFolder,
                                      title: edited ? title : nil, artist: edited ? artist : nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                if let item = single { singleTrack(item) } else { selection }
            }
            .formStyle(.grouped)
            .disabled(model.isConverting)
            footer
        }
        .frame(width: 460, height: single == nil ? 300 : 400)
        .interactiveDismissDisabled(model.isConverting)
        .task(id: single?.id) { await loadTags() }
    }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.xs) {
            Text("Convert to Apple Lossless").font(.title3.weight(.semibold))
            Text("The audio stays identical to the original, bit for bit. The FLAC is kept.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding([.horizontal, .top], Tokens.Space.xl)
        .padding(.bottom, Tokens.Space.s)
    }

    @ViewBuilder
    private func singleTrack(_ item: LibraryItem) -> some View {
        Section {
            TextField("Title", text: $title)
            TextField("Artist", text: $artist)
        }
        Section {
            LabeledContent("From") { Readout(item.format.label, tone: .primary) }
            LabeledContent("To") { Readout(outputLabel(for: item.format), tone: .primary) }
            LabeledContent("Folder") { Readout(store.convertFolder.lastPathComponent) }
                .help(store.convertFolder.path(percentEncoded: false))
            LabeledContent("Saved as") { Readout(plan.jobs.first?.destination.lastPathComponent ?? "—") }
        }
    }

    @ViewBuilder
    private var selection: some View {
        Section {
            LabeledContent("Tracks") { Readout("\(flacs.count) FLAC", tone: .primary) }
            LabeledContent("Folder") { Readout(store.convertFolder.lastPathComponent) }
                .help(store.convertFolder.path(percentEncoded: false))
            if skippedCount > 0 {
                LabeledContent("Skipped") { Readout("\(skippedCount) not FLAC", tone: .secondary) }
            }
        } footer: {
            Text("Each track keeps its own tags, artwork and file name.")
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: Tokens.Space.s) {
            switch model.phase {
            case .idle:
                EmptyView()
            case .converting(let index, let fraction):
                ProgressView(value: (Double(index) + fraction) / Double(max(plan.jobs.count, 1))) {
                    Text(plan.jobs.count > 1 ? "Converting \(index + 1) of \(plan.jobs.count)…" : "Converting…")
                        .font(.callout).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(Tokens.fault)
            }
            HStack {
                Spacer()
                Button(model.phase.isFailed ? "Close" : "Cancel") {
                    model.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if !model.phase.isFailed {
                    Button("Convert") {
                        model.start(plan.jobs, store: store, undoManager: undoManager) { dismiss() }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan.jobs.isEmpty || model.isConverting)
                }
            }
        }
        .padding(Tokens.Space.xl)
    }

    // MARK: Helpers

    private func outputLabel(for format: AudioFormatInfo) -> String {
        var output = format
        output.codec = .alac
        return output.label
    }

    private func loadTags() async {
        guard let item = single else { return }
        let tags = await store.loadFullTags([item]).first ?? TrackTags()
        title = tags.title ?? item.displayTitle
        artist = tags.artist ?? item.displayArtist
        original = (title, artist)
    }
}

struct ConvertTarget: Identifiable {
    let ids: [String]
    var id: String { "convert" }
}

@MainActor
@Observable
final class ConvertModel {
    enum Phase: Equatable {
        case idle
        case converting(index: Int, fraction: Double)
        case failed(String)

        var isFailed: Bool { if case .failed = self { true } else { false } }
    }

    private(set) var phase = Phase.idle
    @ObservationIgnored private var task: Task<Void, Never>?

    var isConverting: Bool { if case .converting = phase { true } else { false } }

    func start(_ jobs: [ConversionJob], store: CosmosStore, undoManager: UndoManager?, onFinish: @escaping () -> Void) {
        guard !isConverting, !jobs.isEmpty else { return }
        phase = .converting(index: 0, fraction: 0)
        task = Task {
            let result = await store.convert(jobs, undoManager: undoManager) { [weak self] index, fraction in
                Task { @MainActor in self?.report(index, fraction) }
            }
            if let failure = result.failures.first {
                phase = .failed(Self.message(for: failure, converted: result.converted.count, of: jobs.count))
            } else {
                onFinish()
            }
        }
    }

    func cancel() { task?.cancel() }

    private func report(_ index: Int, _ fraction: Double) {
        if isConverting { phase = .converting(index: index, fraction: fraction) }
    }

    private static func message(for failure: ConversionBatch.Failure, converted: Int, of total: Int) -> String {
        let reason = switch failure.error as? ConversionError {
        case .sourceNotFound: "The original file is missing."
        case .unsupportedSource: "This isn't a valid FLAC file."
        case .destinationExists: "A file with that name already exists."
        case .decodeFailed(let status): "Couldn't read the audio (error \(status))."
        case .encodeFailed(let status): "Couldn't write the audio (error \(status))."
        case nil: failure.error.localizedDescription
        }
        let name = failure.job.source.lastPathComponent
        return total > 1 ? "\(converted) of \(total) converted. \(name): \(reason)" : reason
    }
}
