#if DEBUG
import SwiftUI
import UIKit

/// Synthetic files in the UI-test installation, exercised by the ordinary workspace view.
struct ScoreWorkspaceUITestFixture: View {
    let id: UUID
    @StateObject private var externalOpen = ScoreExternalOpenCoordinator()
    @State private var ready = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            if ready { ScoreWorkspaceView() }
            else if let error { Text(error) }
            else { ProgressView("Preparing synthetic materials") }
        }
        .environmentObject(externalOpen)
        .task {
            do {
                let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                    .appendingPathComponent("WorkspaceUITests/\(id.uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                let marker = root.appendingPathComponent("prepared")
                if !FileManager.default.fileExists(atPath: marker.path) {
                    let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 240)).image { context in
                        UIColor.white.setFill(); context.fill(CGRect(x: 0, y: 0, width: 400, height: 240))
                        UIColor.black.setStroke()
                        for line in 0..<6 {
                            context.cgContext.move(to: CGPoint(x: 30, y: 80 + line * 12))
                            context.cgContext.addLine(to: CGPoint(x: 370, y: 80 + line * 12))
                        }
                        context.cgContext.strokePath()
                    }
                    for letter in ["A", "B"] {
                        let source = root.appendingPathComponent("UI删除\(letter)-照片-\(id.uuidString).png")
                        try image.pngData()!.write(to: source)
                        let copy = try await ScoreWorkspaceStore().importCopy(from: source)
                        if letter == "A" {
                            let region = ScoreRegion(x: 0.05, y: 0.2, width: 0.9, height: 0.6)
                            let regions = ScoreRegionsStore(source: copy)
                            try await regions.savePage(index: 0, rotation: 0, regions: [region])
                            let legacyProgress = ProcessInfo.processInfo.environment["RIFFLOOP_PROGRESS_DELETE_TEST"] == "1"
                            if legacyProgress || ProcessInfo.processInfo.environment["RIFFLOOP_SOURCE_GESTURE_TEST"] == "1" {
                                let reference = GuitarSource(name: copy.lastPathComponent, digest: try await regions.materialDigest(),
                                    page: 0, region: region, measureLine: .init(x1: 0.1, y1: 0.85, x2: 0.9, y2: 0.85))
                                let drafts = GuitarDraftStore()
                                if legacyProgress {
                                    let older = GuitarDraft(title: "旧版手工修改", bars: [GuitarBar(source: reference)])
                                    _ = try await drafts.create(older)
                                    _ = try await drafts.create(GuitarDraft(title: "第二份历史", bars: older.bars))
                                }
                                let beats = [16, 17, 18, 19].map { GuitarBeat(notes: [GuitarNote(string: 2, fret: $0)]) }
                                _ = try await drafts.create(GuitarDraft(bars: [GuitarBar(beats: beats, source: reference)]), id: id)
                            }
                        }
                    }
                    try Data().write(to: marker)
                }
                ready = true
            } catch { self.error = error.localizedDescription }
        }
    }
}
#endif
