import PDFKit
import SwiftUI

struct ScoreOriginalPageView: UIViewControllerRepresentable {
    let source: ScoreReferenceReader.OriginalPage
    let close: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: PageController(source: source, close: close))
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {}

    private final class PageController: UIViewController {
        let source: ScoreReferenceReader.OriginalPage
        let close: () -> Void
        let pdf = PDFView()
        let previous = UIBarButtonItem(), nextPage = UIBarButtonItem()

        init(source: ScoreReferenceReader.OriginalPage, close: @escaping () -> Void) {
            self.source = source
            self.close = close
            super.init(nibName: nil, bundle: nil)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func loadView() { view = pdf }

        override func viewDidLoad() {
            super.viewDidLoad()
            edgesForExtendedLayout = []
            pdf.displayMode = .singlePage
            pdf.displayBox = .cropBox
            navigationItem.leftBarButtonItem = UIBarButtonItem(title: "返回编辑", style: .done, target: self, action: #selector(finish))
            if source.document.pageCount > 1 {
                for (item, label, symbol) in [(previous, "上一页", "chevron.left"), (nextPage, "下一页", "chevron.right")] {
                    item.image = UIImage(systemName: symbol)
                    item.accessibilityLabel = label
                    item.target = self
                    item.action = #selector(turnPage(_:))
                }
                navigationItem.rightBarButtonItems = [nextPage, previous]
            }
            NotificationCenter.default.addObserver(self, selector: #selector(pageChanged(_:)),
                name: .PDFViewPageChanged, object: pdf)
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            guard pdf.document == nil, pdf.bounds.width > 0, pdf.bounds.height > 0 else { return }
            pdf.document = source.document
            if let page = source.document.page(at: source.index) { pdf.go(to: page) }
            fitPage()
            refreshPage()
        }

        @objc private func finish() { close() }

        @objc private func turnPage(_ item: UIBarButtonItem) {
            guard let current = pdf.currentPage else { return }
            let index = source.document.index(for: current) + (item === previous ? -1 : 1)
            if let page = source.document.page(at: index) {
                pdf.go(to: page)
                fitPage()
            }
        }

        private func fitPage() {
            pdf.autoScales = true
            pdf.maxScaleFactor = max(pdf.maxScaleFactor, 4 * pdf.scaleFactorForSizeToFit)
        }

        @objc private func pageChanged(_ notification: Notification) { refreshPage() }

        private func refreshPage() {
            guard let current = pdf.currentPage else { return }
            let page = source.document.index(for: current)
            navigationItem.title = "第 \(page + 1) / \(source.document.pageCount) 页"
            previous.isEnabled = page > 0
            nextPage.isEnabled = page + 1 < source.document.pageCount
        }
    }
}
