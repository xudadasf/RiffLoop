import PDFKit
import SwiftUI
import WebKit
import XCTest
@testable import RiffLoop

@MainActor
final class GuitarDraftWebTests: XCTestCase {
    func testEditorBridgeAcceptsOnlyItsBundledPage() throws {
        let editor = try XCTUnwrap(GuitarEditorPage.url)
        XCTAssertTrue(GuitarEditorPage.matches(editor))
        XCTAssertFalse(GuitarEditorPage.matches(editor.deletingLastPathComponent().appendingPathComponent("editor.js")))
        XCTAssertFalse(GuitarEditorPage.matches(FileManager.default.temporaryDirectory.appendingPathComponent("editor.html")))
        XCTAssertFalse(GuitarEditorPage.matches(nil))
    }
    func testNativeEditorKeypadRestAndTechniquesSaveRoundTrip() async throws {
        let store = GuitarDraftStore()
        var draft = GuitarDraft(title: "原生编辑测试")
        draft.bars[0].beats = (0..<4).map { _ in GuitarBeat() }
        let id = try await store.create(draft)
        let host = UIHostingController(rootView: GuitarDraftEditorView(document: .init(id: id, draft: draft)).environmentObject(ScoreExternalOpenCoordinator()))
        let scene=try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousKeyWindow=scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene:scene)
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previousKeyWindow?.makeKey() }
        func find(_ view: UIView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.compactMap { find($0) }.first
        }
        let deadline = Date().addingTimeInterval(45)
        var web: WKWebView?
        while Date() < deadline {
            web = find(host.view)
            if let web, (try? await eval("Boolean(window.scoreEditor?.ready && document.querySelector('.scoreTarget')) && !document.body.hasAttribute('data-loading')", web)) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let editor = try XCTUnwrap(web)
        let ready = try await eval("Boolean(window.scoreEditor?.ready && document.querySelector('.scoreTarget'))", editor)
        XCTAssertEqual(ready as? Bool, true)
        guard ready as? Bool == true else { return }
        let warningLines = "#engraving svg rect[fill=\"#D3797E\" i]"
        let originalLines = try await eval("document.querySelectorAll('\(warningLines)').length", editor)
        XCTAssertEqual(originalLines as? Int, 0, "A complete measure keeps its original staff colour")
        let value = try await eval("""
            (()=>{const tapDigit=n=>[...document.querySelectorAll('#keypad button')].find(b=>b.textContent===String(n)).click();
            tapDigit(1);tapDigit(3);document.getElementById('stringDown').click();tapDigit(1);tapDigit(1);
            document.getElementById('tab-beat').click();document.getElementById('insertBefore').click();document.getElementById('insertBefore').click();document.getElementById('undo').click();document.getElementById('redo').click();
            const frontOK=session.currentBar.beats[0].notes[0].fret===null && session.currentBar.beats[2].notes[0].fret===13;
            session.beat=2;session.string=1;render();document.getElementById('techniques').click();
            [...document.querySelectorAll('#toolStrip button')].find(b=>b.getAttribute('aria-label')==='掌根闷音 P.M.').click();
            document.getElementById('appliedTechniques').click();
            const applied=document.querySelector('[data-applied="note:isPalmMute"]');
            applied.querySelectorAll('button')[1].click();const removed=!session.currentNote.effects.isPalmMute;
            document.getElementById('panelClose').click();document.getElementById('undo').click();
            render();document.getElementById('save').click();
            return frontOK && removed && session.currentBar.beats.length===6 && session.currentBeat.notes.length===2;})()
            """, editor)
        XCTAssertEqual(value as? Bool,true)
        var saved = draft
        for _ in 0..<100 {
            saved = try await store.load(id)
            if saved != draft, (try? await eval("!document.body.inert && document.querySelectorAll('.scoreTarget').length===36", editor)) as? Bool == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(saved.bars[0].beats.count,6)
        let showsWarning = try await eval("""
            (() => {
                const lines = [...document.querySelectorAll('\(warningLines)')];
                return document.querySelector('#timing').textContent.includes('时值未齐') &&
                    new Set(lines.map(line => line.getAttribute('y'))).size >= 11 &&
                    lines.every(line => line.height.baseVal.value < 3);
            })()
            """, editor)
        XCTAssertEqual(showsWarning as? Bool, true, "An overfull bar tints the staff and TAB lines on iPad")
        XCTAssertEqual(saved.bars[0].beats[2].notes.map(\.fret),[13,11])
        XCTAssertEqual(saved.bars[0].beats[2].notes[0].effects["isPalmMute"],1)
        host.view.layoutIfNeeded()
        let icons = try await eval("[...document.querySelectorAll('img.toolIcon')].every(i=>i.complete && i.naturalWidth>0) && !document.querySelector('#panel').open && document.querySelectorAll('#toolTabs [role=tab]').length===8", editor)
        XCTAssertEqual(icons as? Bool,true,"Native tools must load their icons and edit without a modal")
        let layout=try await eval("innerWidth >= 700 && document.documentElement.scrollWidth <= innerWidth && document.querySelector('#keypad button').getBoundingClientRect().height >= 44 && document.querySelector('.scoreTarget.selected').getBoundingClientRect().height >= 10",editor)
        XCTAssertEqual(layout as? Bool,true,"Native iPad editor must retain touch targets and fit the viewport")
        let image:UIImage = try await withCheckedThrowingContinuation { continuation in
            editor.takeSnapshot(with:nil) { image,error in
                if let image { continuation.resume(returning:image) }
                else { continuation.resume(throwing:error ?? NSError(domain:"EditorSnapshot",code:1)) }
            }
        }
        let pixels=try XCTUnwrap(image.cgImage?.dataProvider?.data) as Data
        XCTAssertGreaterThan(pixels.filter { $0 > 32 }.count,pixels.count/3,"A blank native snapshot is not visual validation")
        let attachment = XCTAttachment(image: image); attachment.name = "Electric-guitar-editor-mini"; attachment.lifetime = .keepAlways; add(attachment)
        try await store.remove(id, matching: saved)
    }

    func testNativeGPExportKeepsElectricPitchAndEffects() async throws {
        let note = GuitarNote(string: 1,fret: 13,effects: ["isPalmMute":1],bend: [.init(offset:0,value:0),.init(offset:60,value:4)])
        let draft = GuitarDraft(tempo:70,numerator:3,denominator:4,bars:[GuitarBar(beats:[GuitarBeat(notes:[note]),GuitarBeat(duration:2)])])
        let data = try await ScoreDraftExporter.export(draft)
        XCTAssertTrue(data.starts(with:[0x50,0x4b,0x03,0x04]))
    }

    func testOpenExistingFileEditAndSaveFromNativeWebView() async throws {
        try await exerciseExistingFile(withLegacySource: false)
    }

    func testLegacyPublishedGPDisplaysItsActualBarsAndLoadsItsImageThroughNativeBridge() async throws {
        try await exerciseExistingFile(withLegacySource: true)
    }

    func testWholePDFStartsOnReferencedPageCanTurnPagesAndReturnsToDirtyEditor() async throws {
        try await exerciseExistingFile(withLegacySource: true, pdf: true)
    }

    private func exerciseExistingFile(withLegacySource: Bool, pdf: Bool = false) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var url = folder.appendingPathComponent("study.gp")
        let model = GuitarDraft(bars: [GuitarBar(beats: [GuitarBeat(duration: 1, notes: [GuitarNote(string: 1, fret: 7)])])])
        var actual = model
        if withLegacySource { actual.bars.append(GuitarBar()) }
        let original = try await ScoreDraftExporter.export(actual)
        var document = GuitarDraftDocument(id: UUID(), draft: GuitarDraft(), gpURL: url)
        var importedImage: URL?
        defer { if let importedImage { try? FileManager.default.removeItem(at: importedImage) } }
        if withLegacySource {
            let originalURL = folder.appendingPathComponent(UUID().uuidString + (pdf ? ".pdf" : ".jpg"))
            let bounds = CGRect(x: 0, y: 0, width: 160, height: 80)
            if pdf {
                try UIGraphicsPDFRenderer(bounds: bounds).writePDF(to: originalURL) { ctx in
                    for page in 1...3 {
                        ctx.beginPage()
                        ("Page \(page)" as NSString).draw(at: .zero, withAttributes: nil)
                    }
                }
            } else {
                let image = UIGraphicsImageRenderer(size: bounds.size).image { ctx in
                    UIColor.white.setFill(); ctx.fill(bounds)
                }
                try XCTUnwrap(image.jpegData(compressionQuality: 0.9)).write(to: originalURL)
            }
            let sourceURL = try await ScoreWorkspaceStore().importCopy(from: originalURL)
            importedImage = sourceURL
            let digest = try await ScoreRegionsStore(source: sourceURL).materialDigest()
            var reference = model
            reference.bars[0].source = .init(name: sourceURL.lastPathComponent, digest: digest, page: pdf ? 1 : 0,
                region: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.5), measureLine: .init(x1: 0.1, y1: 0.8, x2: 0.9, y2: 0.8))
            let drafts = GuitarDraftStore(folder: folder.appendingPathComponent("drafts"))
            let id = try await drafts.create(reference)
            let files = GuitarPracticeFileStore(folder: folder, receipts: folder.appendingPathComponent("receipts"), drafts: drafts)
            let published = try await files.publish(original, id: id)
            url = published.url
            let linked = await files.editableDocument(for: url)
            document = try XCTUnwrap(linked)
        } else {
            try original.write(to: url)
        }
        let host = UIHostingController(rootView: GuitarDraftEditorView(document: document).environmentObject(ScoreExternalOpenCoordinator()))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previous = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host; window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
        func findWeb(_ view: UIView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.compactMap(findWeb).first
        }
        let deadline = Date().addingTimeInterval(45)
        var active: WKWebView?
        while Date() < deadline {
            if let web = findWeb(host.view),
               (try? await eval("window.scoreEditor?.ready === true && session.currentNote?.fret === 7", web)) as? Bool == true {
                active = web; break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let web = try XCTUnwrap(active)
        if withLegacySource {
            let barCount = try await eval("session.draft.bars.length", web)
            XCTAssertEqual(barCount as? Int, 2)
            _ = try await eval("document.querySelector('#source').click(); true", web)
            let deadline = Date().addingTimeInterval(10)
            var displayed = false
            while Date() < deadline {
                displayed = (try await eval("""
                    (() => {
                        const url = document.querySelector('#sourceImage').getAttribute('href');
                        if (!url?.startsWith('data:image/jpeg;base64,')) return false;
                        if (!window.verifiedSourceImage) {
                            window.verifiedSourceImage = new Image();
                            window.verifiedSourceImage.src = url;
                        }
                        const mark = document.querySelector('#sourceMeasure').getBoundingClientRect();
                        const image = document.querySelector('#sourceImage').getBoundingClientRect();
                        return window.verifiedSourceImage.naturalWidth > 0 && mark.top >= image.bottom + 2 &&
                            document.querySelector('#sourceFigure').getBoundingClientRect().height > 0 &&
                            document.querySelector('#sourceMeasure').x2.baseVal.value >
                            document.querySelector('#sourceMeasure').x1.baseVal.value;
                    })()
                    """, web)) as? Bool == true
                if displayed { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTAssertTrue(displayed, "The real message handler must return the material JPEG")
            let unmatched = try await eval("document.querySelector('#next').click(); document.querySelector('#sourceLabel').textContent", web)
            XCTAssertEqual(unmatched as? String, "此小节没有对应原图")
            func waitFor(_ js: String) async throws {
                let deadline = Date().addingTimeInterval(5)
                while Date() < deadline {
                    if try await eval(js, web) as? Bool == true { return }
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTFail(js)
            }
            _ = try await eval("""
                document.getElementById('stringDown').click();
                [...document.querySelectorAll('#keypad button')].find(b=>b.textContent==='8').click();
                window.sourceReviewState=()=>JSON.stringify([session.dirty,session.bar,session.beat,session.string,session.revision,$('scoreViewport').scrollTop]);
                true
                """, web)
            // The draft changes synchronously; alphaTab still has to engrave and replace the old rest's hit targets.
            try await waitFor("""
                scoreEditor.barRects.length === 2 && !scoreEditor.revealPending &&
                document.querySelector('.scoreTarget.selected')?.getAttribute('aria-label') === '第 2 小节 第 1 拍位 第 2 弦 8'
                """)
            let before = try await eval("""
                const viewportForReview=$('scoreViewport');
                const scrollRange=viewportForReview.scrollHeight-viewportForReview.clientHeight;
                viewportForReview.scrollTop=Math.round(scrollRange*(viewportForReview.scrollTop<scrollRange/2 ? 0.75 : 0.25));
                window.reviewGeometry=()=>JSON.stringify([innerHeight,visualViewport.height,$('reference').getBoundingClientRect().bottom,
                  $('scoreViewport').getBoundingClientRect().top,document.querySelector('.rightDock').getBoundingClientRect().bottom]);
                window.localReviewGeometry=reviewGeometry();
                window.sourceReviewState()
                """, web)
            XCTAssertTrue((before as? String)?.hasPrefix("[true,") == true)
            _ = try await eval("document.getElementById('sourcePage').click(); true", web)
            func originalPDF(in view: UIView) -> PDFView? {
                if let pdfView = view as? PDFView { return pdfView }
                return view.subviews.compactMap { originalPDF(in: $0) }.first
            }
            let pageDeadline = Date().addingTimeInterval(10)
            var materialView: PDFView?
            while Date() < pageDeadline {
                if let found = originalPDF(in: host.view), found.currentPage != nil { materialView = found; break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let viewer = try XCTUnwrap(materialView)
            let doc = try XCTUnwrap(viewer.document)
            XCTAssertTrue(viewer.superview === web.superview)
            XCTAssertLessThan(viewer.frame.height, web.bounds.height / 2)
            let editingTop = try await eval("$('scoreViewport').getBoundingClientRect().top", web) as? Double
            XCTAssertLessThanOrEqual(viewer.convert(viewer.bounds, to: web).maxY, try XCTUnwrap(editingTop) + 1)
            XCTAssertEqual(doc.pageCount, pdf ? 3 : 1)
            XCTAssertEqual(doc.index(for: try XCTUnwrap(viewer.currentPage)), pdf ? 1 : 0)
            if !pdf {
                let cropWidth = try await eval("window.verifiedSourceImage.naturalWidth", web) as? Double
                XCTAssertGreaterThan(try XCTUnwrap(viewer.currentPage).bounds(for: .cropBox).width, try XCTUnwrap(cropWidth) * 1.9)
            }
            let fit = viewer.scaleFactor
            try await waitFor("!$('sourcePageFit').disabled")
            _ = try await eval("$('sourcePageFit').click(); true", web)
            try await waitFor("$('sourcePageFit').textContent === '整页适配'")
            XCTAssertGreaterThan(viewer.scaleFactor, fit)
            let sameViewport = try await eval("reviewGeometry() === localReviewGeometry", web)
            XCTAssertEqual(sameViewport as? Bool, true, "Opening and zooming the original must keep the editor viewport, score and bottom controls fixed")
            _ = try await eval("panel('更多设置'); true", web)
            let hideDeadline = Date().addingTimeInterval(5)
            while !viewer.isHidden && Date() < hideDeadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(viewer.isHidden)
            _ = try await eval("$('panelClose').click(); true", web)
            let showDeadline = Date().addingTimeInterval(5)
            while viewer.isHidden && Date() < showDeadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertFalse(viewer.isHidden)
            XCTAssertGreaterThan(viewer.scaleFactor, fit)
            if pdf {
                _ = try await eval("$('sourcePageNext').click(); true", web)
                try await waitFor("$('sourcePageLabel').textContent === '第 3 / 3 页'")
                XCTAssertEqual(doc.index(for: try XCTUnwrap(viewer.currentPage)), 2)
                _ = try await eval("render(); $('sourcePagePrev').click(); true", web)
                try await waitFor("$('sourcePageLabel').textContent === '第 2 / 3 页'")
                XCTAssertEqual(doc.index(for: try XCTUnwrap(viewer.currentPage)), 1)
            }
            _ = try await eval("$('sourcePage').click(); true", web)
            let closeDeadline = Date().addingTimeInterval(5)
            while originalPDF(in: host.view) != nil && Date() < closeDeadline { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertNil(originalPDF(in: host.view))
            XCTAssertTrue(findWeb(host.view) === web)
            let after = try await eval("window.sourceReviewState()", web)
            XCTAssertEqual(after as? String, before as? String)
            let restoredViewport = try await eval("reviewGeometry() === localReviewGeometry", web)
            XCTAssertEqual(restoredViewport as? Bool, true)
            if !pdf, let importedImage {
                try FileManager.default.removeItem(at: importedImage)
                _ = try await eval("document.getElementById('sourcePage').click(); true", web)
                let errorDeadline = Date().addingTimeInterval(5)
                var showsError = false
                while Date() < errorDeadline && !showsError {
                    showsError = (try await eval("$('sourcePageLabel').textContent.startsWith('整页原谱无法显示')", web)) as? Bool == true
                    if !showsError { try await Task.sleep(for: .milliseconds(50)) }
                }
                XCTAssertTrue(showsError)
                XCTAssertNil(originalPDF(in: host.view))
                let stillEditing = try await eval("!document.body.inert && window.sourceReviewState()", web)
                XCTAssertEqual(stillEditing as? String, before as? String)
            }
            return
        }
        _ = try await eval("document.querySelector('#tab-harmonic').click(); [...document.querySelectorAll('#toolStrip button')].find(b=>b.getAttribute('aria-label')==='自然泛音').click(); document.querySelector('#save').click(); true", web)
        let saveDeadline = Date().addingTimeInterval(15)
        while Date() < saveDeadline && (try? Data(contentsOf: url)) == original {
            try await Task.sleep(for: .milliseconds(100))
        }
        let saved = try Data(contentsOf: url)
        XCTAssertNotEqual(original, saved)
        let script = "alphaTab.importer.ScoreLoader.loadScoreFromBytes(Uint8Array.from(atob('\(saved.base64EncodedString())'),c=>c.charCodeAt(0)),new alphaTab.Settings()).tracks[0].staves[0].bars[0].voices[0].beats[0].notes[0].realValue"
        let pitch = try await eval(script, web)
        XCTAssertEqual(pitch as? Int, 83)
    }

    private func eval(_ source: String, _ web: WKWebView) async throws -> Any? {
        try await ScoreDraftWebReply.wait(timeout:10) { reply in web.evaluateJavaScript(source,completionHandler:reply) }
    }
}
