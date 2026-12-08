import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

@MainActor
final class ScoreWorkspaceModel: ObservableObject {
    @Published private(set) var files: [URL] = []
    @Published private(set) var displayNames: [URL: String] = [:]
    @Published private(set) var progressByFile: [URL: GuitarMaterialProgress] = [:]
    @Published private(set) var isWorking = false
    @Published var message: String?

    private let store: ScoreWorkspaceStore
    private let drafts = GuitarDraftStore()
    private var refreshNumber = 0

    init(store: ScoreWorkspaceStore = ScoreWorkspaceStore()) {
        self.store = store
    }

    func refresh() async {
        refreshNumber += 1
        let request = refreshNumber
        do {
            let current = try await store.files()
            var digests: [URL: String] = [:]
            let labels = await ScoreMaterialNames.shared.displayNames(for: current) { url in
                let hash = try await ScoreRegionsStore(source: url).materialDigest()
                digests[url] = hash
                return hash
            }
            guard request == refreshNumber, !Task.isCancelled else { return }
            displayNames = labels
            files = ScoreMaterialNames.sorted(current, by: labels)
            let groups = try await drafts.singleMaterialProgress()
            let names = Set(groups.keys.map(\.name))
            var progress: [URL: GuitarMaterialProgress] = [:]
            for url in current where names.contains(url.lastPathComponent) {
                guard request == refreshNumber, !Task.isCancelled else { return }
                let digest: String
                if let cached = digests[url] { digest = cached }
                else if let hash = try? await ScoreRegionsStore(source: url).materialDigest() { digest = hash }
                else { continue }
                let material = ScoreSequenceMaterial(name: url.lastPathComponent, sourceDigest: digest)
                if let versions = groups[material] {
                    progress[url] = GuitarMaterialProgress(material: material, versions: versions)
                }
            }
            guard request == refreshNumber, !Task.isCancelled else { return }
            progressByFile = progress
        } catch {
            guard request == refreshNumber, !Task.isCancelled else { return }
            message = "读取制谱素材失败：\(error.localizedDescription)"
        }
    }

    func removeProgress(_ removal: GuitarProgressRemoval) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do { try await removal.remove(from: drafts) }
        catch { message = "删除进度失败：\(error.localizedDescription)" }
        await refresh()
    }

    func beginRename(_ url: URL) async -> ScoreMaterialNames.Edit? {
        guard !isWorking else { return nil }
        isWorking = true
        defer { isWorking = false }
        do { return try await ScoreMaterialNames.shared.beginEdit(url) }
        catch { message = "读取素材失败：\(error.localizedDescription)"; return nil }
    }

    func importFiles(_ urls: [URL]) async {
        guard !isWorking, !urls.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        var failures: [String] = []
        for url in urls {
            do {
                _ = try await store.importCopy(from: url)
            } catch {
                failures.append("\(url.lastPathComponent)：\(error.localizedDescription)")
            }
        }
        await refresh()
        if !failures.isEmpty {
            message = "部分素材未能导入：\n" + failures.joined(separator: "\n")
        }
    }

    func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !isWorking, !items.isEmpty else { return }
        isWorking = true
        defer { isWorking = false }
        var failures: [String] = []
        // Process one photo at a time via files, without loading the batch into memory.
        for (index, item) in items.enumerated() {
            do {
                guard let photo = try await item.loadTransferable(type: ScorePhotoImport.self) else {
                    throw ScorePhotoImportError.unavailable
                }
                defer { try? FileManager.default.removeItem(at: photo.temporaryURL) }
                _ = try await store.importCopy(from: photo.temporaryURL)
            } catch {
                failures.append("第 \(index + 1) 张：\(error.localizedDescription)")
            }
        }
        await refresh()
        if !failures.isEmpty {
            message = "部分照片未能导入：\n" + failures.joined(separator: "\n")
        }
    }

    func removeCopy(_ url: URL) async {
        guard !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let regions = ScoreRegionsStore(source: url)
            let removal = try await regions.prepareRemoval()
            let result = try await store.removeCopy(url, removal: removal)
            if let error = result.cleanupError {
                message = "素材副本已删除，但区域记录清理失败：\(error)。重新导入同名素材时会先重试清理；清理成功前不会导入。"
            }
            await refresh()
        } catch {
            message = "删除素材副本失败：\(error.localizedDescription)"
        }
    }
}

/// A separate workspace; it never changes an imported source or a practice project.
struct ScoreWorkspaceView: View {
    @StateObject private var model = ScoreWorkspaceModel()
    @ObservedObject private var materialNames = ScoreMaterialNames.shared
    @State private var editingName: ScoreMaterialNames.Edit?
    @State private var nameInput = ""
    @State private var isImporterPresented = false
    @State private var selectedPhotos: [PhotosPickerItem] = []
    @State private var filePendingDeletion: URL?
    @State private var progressPendingDeletion: GuitarProgressRemoval?
    @State private var materialToOpen: URL?
    @State private var materialToFrame: URL?

    var body: some View {
        List {
            Section("素材") {
                if model.files.isEmpty {
                    Text("暂无素材")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.files, id: \.path) { url in
                    HStack(spacing: 8) {
                        Button {
                            materialToOpen = url
                        } label: {
                            HStack(spacing: 10) {
                                ScoreMaterialThumbnailView(url: url)
                                Text(model.displayNames[url] ?? url.lastPathComponent)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("workspace.open.\(url.lastPathComponent)")
                        Button {
                            Task {
                                guard let edit = await model.beginRename(url) else { return }
                                nameInput = edit.previousName ?? ""
                                editingName = edit
                            }
                        } label: {
                            Image(systemName: "pencil").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("修改素材名称")
                        .accessibilityIdentifier("workspace.rename.\(url.lastPathComponent)")
                        Button { materialToFrame = url } label: {
                            Image(systemName: "crop").frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel("调整识别框")
                        if let progress = model.progressByFile[url] {
                            Button(role: .destructive) { progressPendingDeletion = .material(progress) } label: {
                                Text("删除进度").fixedSize().frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("workspace.deleteProgress.\(url.lastPathComponent)")
                        }
                        Button(role: .destructive) { filePendingDeletion = url } label: {
                            Text("删除副本").fixedSize().frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("workspace.delete.\(url.lastPathComponent)")
                    }
                    .buttonStyle(.borderless)
                    .disabled(model.isWorking)
                }
            }
            Section("草稿与编排") {
                NavigationLink("电吉他草稿") { GuitarDraftLibraryView() }
                NavigationLink("区域顺序与间隔") { ScoreSequenceLibraryView() }
                NavigationLink("旧版节奏草稿") { ScoreDraftLibraryView() }
            }
        }
        .navigationTitle("识别与编辑")
        .navigationDestination(item: $materialToOpen) { ScoreMaterialEditorEntry(source: $0) }
        .navigationDestination(item: $materialToFrame) { ScoreRegionEditorView(source: $0) }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                PhotosPicker(selection: $selectedPhotos, maxSelectionCount: nil,
                             matching: .images, preferredItemEncoding: .current) {
                    Label("从照片导入", systemImage: "photo.on.rectangle")
                }
                .disabled(model.isWorking)
                Button("从文件导入", systemImage: "folder") { isImporterPresented = true }
                    .disabled(model.isWorking)
            }
        }
        .overlay {
            if model.isWorking { ProgressView("正在处理素材…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) }
        }
        .confirmGuitarProgressRemoval($progressPendingDeletion) { removal in
            Task { await model.removeProgress(removal) }
        }
        .task(id: materialNames.revision) { await model.refresh() }
        .onChange(of: selectedPhotos) { _, items in
            guard !items.isEmpty else { return }
            selectedPhotos = []
            Task { await model.importPhotos(items) }
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: ["pdf", "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff"]
                .compactMap { UTType(filenameExtension: $0) },
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case let .success(urls):
                Task { await model.importFiles(urls) }
            case let .failure(error):
                let nsError = error as NSError
                if nsError.domain != NSCocoaErrorDomain || nsError.code != NSUserCancelledError {
                    model.message = "选择素材失败：\(error.localizedDescription)"
                }
            }
        }
        .alert("修改素材名称", isPresented: Binding(
            get: { editingName != nil },
            set: { if !$0 { editingName = nil } }
        ), presenting: editingName) { edit in
            TextField(edit.material.name, text: $nameInput)
                .accessibilityIdentifier("workspace.renameInput")
            Button("保存") {
                do { try materialNames.save(nameInput, for: edit) }
                catch { model.message = error.localizedDescription }
            }
            .accessibilityIdentifier("workspace.confirmRename")
            Button("取消", role: .cancel) {}
        }
        .alert("删除素材副本？", isPresented: Binding(
            get: { filePendingDeletion != nil },
            set: { if !$0 { filePendingDeletion = nil } }
        ), presenting: filePendingDeletion) { url in
            Button("删除", role: .destructive) {
                Task { await model.removeCopy(url) }
            }
            .accessibilityIdentifier("workspace.confirmDelete")
            Button("取消", role: .cancel) {}
        } message: { url in
            Text("删除「\(model.displayNames[url] ?? url.lastPathComponent)」的素材副本及识别框？原文件、已保存草稿及导出的 GP 都会保留。")
        }
        .alert("识别与编辑", isPresented: Binding(
            get: { model.message != nil },
            set: { if !$0 { model.message = nil } }
        )) {
            Button("好") { model.message = nil }
        } message: {
            Text(model.message ?? "")
        }
    }
}
