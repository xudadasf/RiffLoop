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
                        let source = root.appendingPathComponent("UI删除\(letter)-\(id.uuidString.prefix(8)).png")
                        try image.pngData()!.write(to: source)
                        let copy = try await ScoreWorkspaceStore().importCopy(from: source)
                        if letter == "A" {
                            try await ScoreRegionsStore(source: copy).savePage(index: 0, rotation: 0,
                                regions: [ScoreRegion(x: 0.05, y: 0.2, width: 0.9, height: 0.6)])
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
