import SwiftUI

/// Select an existing working copy by its material's name and content, regardless
/// of later changes to region order, tempo, or time signature.
struct ScoreMaterialEditorEntry: View {
    let source: URL
    private let store = GuitarDraftStore()
    private enum Destination {
        case loading
        case regions
        case editor(GuitarDraftDocument)
        case choices([GuitarDraftStore.MaterialMatch])
        case failed(String)
    }
    @State private var destination = Destination.loading

    var body: some View {
        ZStack {
            switch destination {
            case .loading:
                ProgressView("正在打开素材…")
            case .regions:
                ScoreRegionEditorView(source: source)
            case let .editor(document):
                GuitarDraftEditorView(document: document)
            case let .choices(matches):
                List(matches) { match in
                    Button {
                        Task { await open(match.id) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(match.title)
                            Text("\(match.barCount) 小节 · \(match.modified.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }.navigationTitle("选择已存进度")
            case let .failed(reason):
                ContentUnavailableView("无法打开进度", systemImage: "exclamationmark.triangle", description: Text(reason))
            }
        }
        .task(id: source) {
            do {
                let digest = try await ScoreRegionsStore(source: source).materialDigest()
                let matches = try await store.matches(for: .init(name: source.lastPathComponent,
                                                                  sourceDigest: digest))
                try Task.checkCancellation()
                if matches.count == 1, let first = matches.first { await open(first.id) }
                else { destination = matches.isEmpty ? .regions : .choices(matches) }
            } catch { if !Task.isCancelled { destination = .failed(error.localizedDescription) } }
        }
    }

    private func open(_ id: UUID) async {
        do {
            let draft = try await store.load(id)
            try Task.checkCancellation()
            destination = .editor(.init(id: id, draft: draft))
        } catch { if !Task.isCancelled { destination = .failed(error.localizedDescription) } }
    }
}
