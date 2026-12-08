import SwiftUI
import WebKit
import AVFAudio
import Combine
import CryptoKit

struct GuitarDraftDocument: Identifiable, Sendable {
    let id: UUID
    let draft: GuitarDraft
    var gpURL: URL? = nil
    var publishedHash: String? = nil
    var referenceGPHash: String? = nil
    var didSaveGP: (@MainActor @Sendable () -> Void)? = nil
}

enum GuitarEditorPage {
    static let url = Bundle.main.url(forResource: "editor", withExtension: "html", subdirectory: "ScoreEditor")
    static func matches(_ candidate: URL?) -> Bool {
        guard let candidate, candidate.isFileURL, let url else { return false }
        return candidate.standardizedFileURL.resolvingSymlinksInPath().path == url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}

struct GuitarDraftEditorView: View {
    let document: GuitarDraftDocument
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var externalOpen: ScoreExternalOpenCoordinator
    @State private var confirmDiscard = false

    var body: some View {
        GuitarDraftWebEditor(document: document, close: { dismiss() }, closeDirty: { confirmDiscard = true })
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .interactiveDismissDisabled()
            .onAppear { externalOpen.beginRegionEditing() }
            .onDisappear { externalOpen.endRegionEditing() }
            .scoreEditorExitAlert(isPresented: $confirmDiscard) { dismiss() }
    }
}

private struct GuitarDraftWebEditor: UIViewRepresentable {
    let document: GuitarDraftDocument
    let close: () -> Void
    let closeDirty: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(document: document, close: close, closeDirty: closeDirty) }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(context.coordinator, name: "guitarEditor")
        let web = WKWebView(frame: .zero, configuration: config)
        // Both modes use the same safe viewport. A PDFKit scroll view must not
        // change WebKit's automatic content insets when it becomes interactive.
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(web)
        let safe = container.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            web.leadingAnchor.constraint(equalTo: safe.leadingAnchor), web.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            web.topAnchor.constraint(equalTo: safe.topAnchor), web.bottomAnchor.constraint(equalTo: safe.bottomAnchor)
        ])
        web.isOpaque = false
        web.backgroundColor = .systemBackground
        web.navigationDelegate = context.coordinator
        context.coordinator.web = web
        if let page = GuitarEditorPage.url, let root = Bundle.main.resourceURL {
            web.loadFileURL(page, allowingReadAccessTo: root)
        }
        return container
    }
    func updateUIView(_ container: UIView, context: Context) { }
    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.cancelSource()
        coordinator.closePage()
        guard let web = coordinator.web else { return }
        web.configuration.userContentController.removeScriptMessageHandler(forName: "guitarEditor")
        web.evaluateJavaScript("window.disposeGuitarEditor?.()", completionHandler: nil)
        web.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        weak var web: WKWebView?
        let document: GuitarDraftDocument
        var saved: GuitarDraft
        let close: () -> Void
        let closeDirty: () -> Void
        private var originalGP: Data?
        private var publishedHash: String?
        private var referenceGPHash: String?
        private var working = false
        private let sourceReader = ScoreReferenceReader()
        private var sourceTask: Task<Void, Never>?
        private var pageTask: Task<Void, Never>?
        private var pageToken: Int?
        private var pageSource: GuitarSource?
        private var pageView: ScoreOriginalPageView?
        private var pageFrame: CGRect?
        private let interruption = AudioInterruptionRecovery()
        private var observers = Set<AnyCancellable>()

        init(document: GuitarDraftDocument, close: @escaping () -> Void, closeDirty: @escaping () -> Void) {
            self.document = document
            self.saved = document.draft
            self.publishedHash = document.publishedHash
            self.referenceGPHash = document.referenceGPHash
            self.close = close
            self.closeDirty = closeDirty
            super.init()
            interruption.onBegan = { [weak self] in self?.pause(); return nil }
            interruption.onDisconnect = { [weak self] in self?.pause() }
            NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.pause() }.store(in: &observers)
            NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)
                .receive(on: RunLoop.main).sink { [weak self] _ in self?.pause() }.store(in: &observers)
        }

        private func pause() { web?.evaluateJavaScript("window.pauseGuitarEditor?.()", completionHandler: nil) }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let web, message.webView === web, message.frameInfo.isMainFrame,
                  GuitarEditorPage.matches(message.frameInfo.request.url),
                  let body = message.body as? [String: Any], let action = body["action"] as? String else { return }
            if action == "ready" {
                do {
                    guard let root = Bundle.main.resourceURL else { return }
                    let draft = try JSONEncoder().encode(document.draft).base64EncodedString()
                    let schema = try Data(contentsOf: root.appendingPathComponent("ScoreEditor/techniques.json")).base64EncodedString()
                    let load: String
                    if let url = document.gpURL {
                        let data = try GuitarExistingFile.read(url)
                        originalGP = data
                        var reference = "null"
                        if let referenceGPHash {
                            guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == referenceGPHash
                            else { throw GuitarDraftStoreError.conflict }
                            reference = "JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(draft)'),c=>c.charCodeAt(0))))"
                        }
                        load = "loadExistingGuitarGP('\(data.base64EncodedString())',JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(schema)'),c=>c.charCodeAt(0)))),\(reference))"
                    } else {
                        load = "loadGuitarDraft(JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(draft)'),c=>c.charCodeAt(0)))),JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(schema)'),c=>c.charCodeAt(0)))),\(document.publishedHash != nil))"
                    }
                    web.evaluateJavaScript(load) { [weak self] _, error in
                        if let error { self?.reply(["message": "编辑页加载失败：\(error.localizedDescription)"]); return }
                        do {
                            let audio = AVAudioSession.sharedInstance()
                            try audio.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                            try audio.setActive(true)
                            let soundFont = try Data(contentsOf: root.appendingPathComponent("GpWeb/soundfont/sonivox.sf3")).base64EncodedString()
                            self?.web?.evaluateJavaScript("loadEditorSoundFont('\(soundFont)')", completionHandler: nil)
                        } catch { self?.reply(["message": "曲谱已打开，音色加载失败：\(error.localizedDescription)"]) }
                    }
                } catch { reply(["message": error.localizedDescription]) }
                return
            }
            if action == "activateAudio" {
                do { try AVAudioSession.sharedInstance().setActive(true) }
                catch { pause(); reply(["message": "暂时无法播放：\(error.localizedDescription)"]) }
                return
            }
            if action == "cancelSource" { cancelSource(); return }
            if action == "closeSourcePage" { closePage(); return }
            if action == "sourcePageSlot", let token = body["token"] as? Int, token == pageToken {
                updatePageFrame(body["slot"], web: web)
                return
            }
            if action == "sourcePageControl", let token = body["token"] as? Int, token == pageToken,
               let command = body["command"] as? String {
                pageView?.control(command)
                return
            }
            if action == "sourcePage", let token = body["token"] as? Int {
                pageTask?.cancel()
                pageToken = token
                do {
                    let source = try checkedSource(body["source"])
                    if let previous = pageSource, previous.name == source.name && previous.digest == source.digest,
                       let view = pageView {
                        updatePageFrame(body["slot"], web: web)
                        view.follow(page: source.page)
                        return
                    }
                    pageView?.onState = nil
                    pageView?.removeFromSuperview(); pageView = nil
                    pageSource = source
                } catch {
                    closePage()
                    sendPage(["token": token, "error": "整页原谱无法显示：\(error.localizedDescription)"])
                    return
                }
                updatePageFrame(body["slot"], web: web)
                guard let source = pageSource else { return }
                pageTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let page = try await sourceReader.originalPage(for: source)
                        try Task.checkCancellation()
                        guard pageToken == token, let container = web.superview else { return }
                        let viewer = ScoreOriginalPageView(source: page)
                        viewer.onState = { [weak self] page, count, enlarged in
                            guard let self, let token = self.pageToken else { return }
                            self.sendPage(["token": token, "page": page, "count": count, "enlarged": enlarged])
                        }
                        viewer.isHidden = pageFrame == nil
                        viewer.frame = pageFrame.map { web.convert($0, to: container) } ?? .zero
                        pageView = viewer
                        container.addSubview(viewer)
                    } catch {
                        if !Task.isCancelled && pageToken == token {
                            sendPage(["token": token, "error": "整页原谱无法显示：\(error.localizedDescription)"])
                        }
                    }
                }
                return
            }
            if action == "source", let token = body["token"] as? Int {
                cancelSource()
                sourceTask = Task { [weak self] in
                    guard let self else { return }
                    do {
                        let source = try checkedSource(body["source"])
                        try await Task.sleep(for: .milliseconds(65))
                        let result = try await sourceReader.image(for: source)
                        try Task.checkCancellation()
                        sendSource(["token": token, "image": result.image, "label": result.label,
                                    "width": result.width, "height": result.height, "tabTop": result.tabTop,
                                    "tabHeight": result.tabHeight, "legacyLines": result.legacyLines])
                    } catch {
                        if !Task.isCancelled { sendSource(["token": token, "label": "原图无法显示：\(error.localizedDescription)"]) }
                    }
                }
                return
            }
            guard !working else { return }
            if action == "close" { close(); return }
            if action == "closeDirty" { closeDirty(); return }
            working = true
            Task {
                defer { working = false }
                do {
                    if action == "saveGP", let url = document.gpURL, let originalGP,
                       let encoded = body["file"] as? String, encoded.utf8.count <= 90 * 1024 * 1024,
                       let data = Data(base64Encoded: encoded) {
                        if let referenceGPHash {
                            self.referenceGPHash = try await GuitarPracticeFileStore(folder: url.deletingLastPathComponent())
                                .replaceReferencedGP(data, id: document.id, original: originalGP, expectedHash: referenceGPHash)
                        } else {
                            try await GuitarExistingFile.shared.replace(url, original: originalGP, edited: data)
                        }
                        self.originalGP = data
                        document.didSaveGP?()
                        reply(["saved": true, "message": "整份 GP 已保存。"])
                        return
                    }
                    let exportGP = action == "exportGP" || document.publishedHash != nil
                    guard ["save", "exportGP"].contains(action), document.gpURL == nil, let value = body["draft"] else { throw GuitarDraftStoreError.invalidDraft }
                    let data = try JSONSerialization.data(withJSONObject: value)
                    guard data.count <= 8 * 1024 * 1024 else { throw GuitarDraftStoreError.tooLarge }
                    let draft = try JSONDecoder().decode(GuitarDraft.self, from: data)
                    guard draft.isValidForStorage else { throw GuitarDraftStoreError.invalidDraft }
                    let result = try await GuitarResultSaver.shared.save(draft, id: document.id, replacing: saved,
                                                                         exportGP: exportGP, publishedHash: publishedHash)
                    saved = result.draft
                    if let hash = result.hash {
                        publishedHash = hash
                        document.didSaveGP?()
                    }
                    reply(["saved": !exportGP || result.hash != nil || document.publishedHash == nil,
                           "exported": result.hash != nil, "message": result.exportError ?? ""])
                } catch { reply(["message": "操作未完成：\(error.localizedDescription)"]) }
            }
        }
        private func checkedSource(_ value: Any?) throws -> GuitarSource {
            guard let value else { throw ScoreRegionsError.invalidPage }
            let data = try JSONSerialization.data(withJSONObject: value)
            let source = try JSONDecoder().decode(GuitarSource.self, from: data)
            guard source.isValid else { throw ScoreRegionsError.invalidPage }
            guard document.gpURL == nil || referenceGPHash != nil,
                  let known = document.draft.bars.lazy.compactMap(\.source).first(where: {
                      $0.name == source.name && $0.digest == source.digest && $0.page == source.page &&
                      $0.region == source.region && $0.referenceTop == source.referenceTop && $0.measureLine == source.measureLine
                  }) else { throw ScoreRegionsError.sourceChanged }
            return known
        }

        func cancelSource() {
            sourceTask?.cancel(); sourceTask = nil
        }

        func closePage() {
            pageTask?.cancel(); pageTask = nil
            pageView?.onState = nil
            pageView?.removeFromSuperview(); pageView = nil
            pageToken = nil; pageSource = nil; pageFrame = nil
        }

        private func updatePageFrame(_ slot: Any?, web: WKWebView) {
            pageFrame = nil
            if let slot = slot as? [String: Double], let x = slot["x"], let y = slot["y"],
               let width = slot["width"], let height = slot["height"], let viewportWidth = slot["viewportWidth"],
               [x, y, width, height, viewportWidth].allSatisfy(\.isFinite), min(width, height, viewportWidth) > 0 {
                let scale = web.bounds.width / viewportWidth
                let frame = CGRect(x: x * scale, y: y * scale, width: width * scale, height: height * scale).intersection(web.bounds)
                if !frame.isEmpty { pageFrame = frame }
            }
            if let frame = pageFrame, let container = web.superview { pageView?.frame = web.convert(frame, to: container) }
            pageView?.isHidden = pageFrame == nil
        }

        private func sendPage(_ values: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: values) else { return }
            web?.evaluateJavaScript("window.guitarWholePageReply(\(String(decoding: data, as: UTF8.self)))", completionHandler: nil)
        }

        private func sendSource(_ values: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: values, options: .withoutEscapingSlashes) else { return }
            let json = String(decoding: data, as: UTF8.self)
            web?.evaluateJavaScript("window.guitarSourceReply(\(json))", completionHandler: nil)
        }

        private func reply(_ values: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: values) else { return }
            web?.evaluateJavaScript("guitarReply(JSON.parse(new TextDecoder().decode(Uint8Array.from(atob('\(data.base64EncodedString())'),c=>c.charCodeAt(0)))))", completionHandler: nil)
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            cancelSource()
            closePage()
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // The editor has no remote pages or script sources.
            decisionHandler(navigationAction.targetFrame?.isMainFrame == true && GuitarEditorPage.matches(navigationAction.request.url) ? .allow : .cancel)
        }
    }
}

struct GuitarDraftLibraryView: View {
    @ObservedObject private var materialNames = ScoreMaterialNames.shared
    @State private var documents: [GuitarDraftDocument] = []
    @State private var progress: [GuitarMaterialProgress] = []
    @State private var expandedHistory: Set<ScoreSequenceMaterial> = []
    @State private var selected: GuitarDraftDocument?
    @State private var deleting: GuitarProgressRemoval?
    @State private var busy = false
    @State private var message: String?
    private let store = GuitarDraftStore()

    var body: some View {
        List {
            Section {
                Button("新建电吉他曲谱") {
                    Task {
                        guard !busy else { return }
                        busy = true
                        defer { busy = false }
                        do { let draft = GuitarDraft(); let id = try await store.create(draft); selected = .init(id: id, draft: draft) }
                        catch { message = error.localizedDescription }
                    }
                }
            }
            if !progress.isEmpty {
                Section("素材编辑进度") {
                    ForEach(sortedProgress) { item in
                        if let active = item.versions.first {
                            VStack(alignment: .leading, spacing: 4) {
                                progressRow(active, in: item, isCurrent: true)
                                if item.versions.count > 1 {
                                    let expanded = expandedHistory.contains(item.material)
                                    Button {
                                        if expanded { expandedHistory.remove(item.material) }
                                        else { expandedHistory.insert(item.material) }
                                    } label: {
                                        Label("历史版本（\(item.versions.count - 1)）",
                                              systemImage: expanded ? "chevron.down" : "chevron.right")
                                            .font(.subheadline).frame(minHeight: 44)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityValue(expanded ? "已展开" : "已收起")
                                    if expanded {
                                        ForEach(item.versions.dropFirst()) { version in
                                            progressRow(version, in: item, isCurrent: false)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            ForEach(documents) { document in
                HStack {
                    Button { selected = document } label: {
                        VStack(alignment: .leading) {
                            Text(document.draft.title)
                            Text("\(document.draft.bars.count) 小节 · \(document.draft.tempo) BPM · \(document.draft.numerator)/\(document.draft.denominator)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    Button(role: .destructive) { deleting = .draft(document) } label: {
                        Text("删除草稿").fixedSize().frame(minHeight: 44).contentShape(Rectangle())
                    }
                }
                .buttonStyle(.borderless)
            }
            if let message { Text(message).foregroundStyle(.orange) }
        }
        .disabled(busy)
        .navigationTitle("电吉他曲谱")
        .task { await refresh() }
        .fullScreenCover(item: $selected, onDismiss: { Task { await refresh() } }) { GuitarDraftEditorView(document: $0) }
        .confirmGuitarProgressRemoval($deleting) { removal in
            Task {
                guard !busy else { return }
                busy = true
                defer { busy = false }
                do { try await removal.remove(from: store) }
                catch { message = error.localizedDescription }
                await refresh()
            }
        }
    }

    private func progressRow(_ version: GuitarDraftStore.MaterialMatch, in item: GuitarMaterialProgress,
                             isCurrent: Bool) -> some View {
        HStack {
            Button {
                Task {
                    guard !busy else { return }
                    busy = true
                    defer { busy = false }
                    do { selected = .init(id: version.id, draft: try await store.load(version.id)) }
                    catch { message = error.localizedDescription; await refresh() }
                }
            } label: {
                VStack(alignment: .leading) {
                    Text(isCurrent ? materialNames.displayName(for: item.material) : version.title)
                        .lineLimit(2).truncationMode(.middle)
                    Text("\(version.barCount) 小节 · \(version.modified.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier("progress.open.\(version.id.uuidString)")
            Button(role: .destructive) {
                deleting = isCurrent ? .material(item) : .history(item.material, version)
            } label: {
                Text(isCurrent ? "删除进度" : "删除版本").fixedSize().frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("progress.delete.\(version.id.uuidString)")
        }
        .buttonStyle(.borderless)
    }

    private var sortedProgress: [GuitarMaterialProgress] {
        progress.sorted { lhs, rhs in
            let order = materialNames.displayName(for: lhs.material)
                .localizedStandardCompare(materialNames.displayName(for: rhs.material))
            if order != .orderedSame { return order == .orderedAscending }
            return (lhs.material.name, lhs.material.sourceDigest) < (rhs.material.name, rhs.material.sourceDigest)
        }
    }

    private func refresh() async {
        do {
            let groups = try await store.singleMaterialProgress()
            let groupedIDs = Set(groups.values.flatMap { $0.map(\.id) })
            var others: [GuitarDraftDocument] = []
            for id in try await store.listIDs() where !groupedIDs.contains(id) {
                do { others.append(.init(id: id, draft: try await store.load(id))) }
                catch { message = "部分草稿暂时无法读取：\(error.localizedDescription)" }
            }
            guard !Task.isCancelled else { return }
            progress = groups.map { GuitarMaterialProgress(material: $0.key, versions: $0.value) }
            documents = others
        } catch { message = error.localizedDescription }
    }
}
