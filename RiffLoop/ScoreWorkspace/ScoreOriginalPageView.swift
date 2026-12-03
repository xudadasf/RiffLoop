import PDFKit
import UIKit

/// An interactive PDFKit surface limited to the original-page slot in the web editor.
final class ScoreOriginalPageView: PDFView {
    private let original: ScoreReferenceReader.OriginalPage
    private var anchor: Int
    private var lastSize = CGSize.zero
    private var reported: (page: Int, enlarged: Bool)?
    private var positioningPage = false
    var onState: ((Int, Int, Bool) -> Void)?

    init(source: ScoreReferenceReader.OriginalPage) {
        original = source
        anchor = source.index
        super.init(frame: .zero)
        clipsToBounds = true
        accessibilityIdentifier = "score.original.page"
        displayMode = .singlePage
        displayBox = .cropBox
        displaysPageBreaks = false
        backgroundColor = .secondarySystemBackground
        for name in [Notification.Name.PDFViewPageChanged, .PDFViewScaleChanged] {
            NotificationCenter.default.addObserver(self, selector: #selector(viewChanged(_:)), name: name, object: self)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0, bounds.size != lastSize else { return }
        lastSize = bounds.size
        if document == nil {
            goToPage(anchor)
        } else if reported?.enlarged != true {
            fitFullPage()
        }
    }

    func follow(page: Int) {
        anchor = page
        reported = nil
        if let document, let currentPage {
            if document.index(for: currentPage) == page { reportState() }
            else { goToPage(page) }
        }
    }

    func control(_ command: String) {
        guard let document, let currentPage else { return }
        let index = document.index(for: currentPage)
        switch command {
        case "prev" where index > 0: goToPage(index - 1)
        case "next" where index + 1 < document.pageCount: goToPage(index + 1)
        case "fit":
            if isEnlarged { fitFullPage() }
            else {
                let pageWidth = convert(currentPage.bounds(for: displayBox), from: currentPage).width
                guard pageWidth > 0 else { return }
                let scale = max(2 * scaleFactorForSizeToFit, scaleFactor * bounds.width / pageWidth)
                autoScales = false
                maxScaleFactor = max(maxScaleFactor, 2 * scale)
                scaleFactor = scale
                // Begin at the top of the page; pan and pinch remain native PDFKit gestures.
                if let scroll = pageScrollView {
                    scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: false)
                }
                reportState()
            }
        default: break
        }
    }

    private var pageScrollView: UIScrollView? { subviews.compactMap { $0 as? UIScrollView }.first }
    private var isEnlarged: Bool { scaleFactor > scaleFactorForSizeToFit * 1.04 }

    private func goToPage(_ index: Int) {
        guard let page = original.document.page(at: index) else { return }
        positioningPage = true
        if document == nil { document = original.document }
        go(to: page)
        fitFullPage()
        positioningPage = false
        reportState()
    }

    private func fitFullPage() {
        autoScales = true
        guard scaleFactorForSizeToFit > 0 else { return }
        // A long portrait sheet can need more than 8x in a wide, shallow viewport.
        maxScaleFactor = max(maxScaleFactor, 16 * scaleFactorForSizeToFit)
        scaleFactor = scaleFactorForSizeToFit
        reportState()
    }

    @objc private func viewChanged(_ notification: Notification) { reportState() }
    private func reportState() {
        guard !positioningPage, let document, let currentPage else { return }
        let page = document.index(for: currentPage), enlarged = isEnlarged
        if reported?.page == page && reported?.enlarged == enlarged { return }
        reported = (page, enlarged)
        onState?(page, document.pageCount, enlarged)
    }
}
