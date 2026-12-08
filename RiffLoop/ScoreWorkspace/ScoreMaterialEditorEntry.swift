import SwiftUI

/// Resume the latest progress for this exact workspace copy.
struct ScoreMaterialEditorEntry: View {
    let source: URL
    private let store = GuitarDraftStore()
    private enum Destination {
        case loading
        case regions
        case editor(GuitarDraftDocument)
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
            case let .failed(reason):
                ContentUnavailableView("无法打开进度", systemImage: "exclamationmark.triangle", description: Text(reason))
            }
        }
        .task(id: source) {
            do {
                let digest = try await ScoreRegionsStore(source: source).materialDigest()
                let material = ScoreSequenceMaterial(name: source.lastPathComponent, sourceDigest: digest)
                if let active = try await store.matches(for: material).first {
                    let draft = try await store.load(active.id)
                    try Task.checkCancellation()
                    destination = .editor(.init(id: active.id, draft: draft))
                } else {
                    try Task.checkCancellation()
                    destination = .regions
                }
            } catch { if !Task.isCancelled { destination = .failed(error.localizedDescription) } }
        }
    }
}

/// The entries are ordered by last modification. The first is the current progress.
struct GuitarMaterialProgress: Identifiable {
    let material: ScoreSequenceMaterial
    let versions: [GuitarDraftStore.MaterialMatch]
    var id: ScoreSequenceMaterial { material }
}

enum GuitarProgressRemoval {
    case material(GuitarMaterialProgress)
    case history(ScoreSequenceMaterial, GuitarDraftStore.MaterialMatch)
    case draft(GuitarDraftDocument)

    var title: String {
        switch self {
        case .material: "删除编辑进度？"
        case .history: "删除历史版本？"
        case .draft: "删除草稿？"
        }
    }

    @MainActor var message: String {
        switch self {
        case let .material(progress):
            let count = progress.versions.count
            let what = count > 1 ? "当前进度和 \(count - 1) 份历史版本" : "当前编辑进度"
            return "将删除「\(ScoreMaterialNames.shared.displayName(for: progress.material))」的\(what)。素材、识别框及已导出的 GP 都会保留。"
        case let .history(material, version):
            return "将删除「\(ScoreMaterialNames.shared.displayName(for: material))」在 \(version.modified.formatted(date: .abbreviated, time: .shortened)) 保存的历史版本。当前进度会保留。"
        case let .draft(document):
            return "将删除「\(document.draft.title)」的编辑草稿。已导出的 GP 会保留。"
        }
    }

    func remove(from store: GuitarDraftStore) async throws {
        switch self {
        case let .material(progress):
            try await store.removeRecognition(for: progress.material, matching: progress.versions)
        case let .history(material, version):
            try await store.removeHistoricalProgress(for: material, matching: version)
        case let .draft(document):
            try await store.remove(document.id, matching: document.draft)
        }
    }
}

extension View {
    @MainActor func confirmGuitarProgressRemoval(_ pending: Binding<GuitarProgressRemoval?>,
                                      onConfirm: @escaping (GuitarProgressRemoval) -> Void) -> some View {
        alert(pending.wrappedValue?.title ?? "", isPresented: Binding(
            get: { pending.wrappedValue != nil }, set: { if !$0 { pending.wrappedValue = nil } }
        ), presenting: pending.wrappedValue) { item in
            Button("删除", role: .destructive) { onConfirm(item) }
                .accessibilityIdentifier("progress.confirmDelete")
            Button("取消", role: .cancel) {}
        } message: { item in
            Text(item.message)
        }
    }
}
