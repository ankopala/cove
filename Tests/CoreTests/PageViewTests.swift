import AppKit

@main
enum PageViewTests {
    @MainActor static func main() {
        let reader = CoveDocumentView(frame: .zero)
        let count = 1000
        let size = CGSize(width: 612, height: 792)
        reader.configure(basePageSizes: Array(repeating: size, count: count))
        reader.configurePage = { $0.nightReading = true }
        func layout(_ mode: CovePageLayout, at page: Int) {
            reader.updateLayout(viewport: size, zoom: 1, rotation: 0, contentsScale: 2,
                                mode: mode, page: page)
        }
        func visit(_ page: Int, expecting pages: Range<Int>) {
            let visible = reader.visiblePageIndices(in: reader.pageFrame(at: page))
            precondition(visible == [page])
            reader.mount(CovePageIndex.prefetch(visible, count: count), contentsScale: 2)
            precondition(reader.subviews.count == pages.count)
            precondition(Set(reader.pageViews.map(\.pageIndex)) == Set(pages))
            for view in reader.pageViews {
                precondition(view.nightReading && !view.isHidden)
                precondition(view.frame == reader.pageFrame(at: view.pageIndex))
            }
        }
        layout(.continuous, at: 0)
        precondition(reader.subviews.isEmpty)
        visit(0, expecting: 0..<3)
        let first = reader.pageViews.first { $0.pageIndex == 0 }
        visit(1, expecting: 0..<4)
        precondition(first != nil && first === reader.pageViews.first { $0.pageIndex == 0 })
        for page in 2...997 {
            autoreleasepool { visit(page, expecting: (page - 2)..<(page + 3)) }
        }
        precondition(first?.superview == nil)
        visit(999, expecting: 997..<1000)
        layout(.facing, at: 501)
        visit(501, expecting: 500..<502)
        layout(.single, at: 501)
        visit(501, expecting: 501..<502)
        layout(.continuous, at: 501)
        visit(0, expecting: 0..<3)
        print("Page views passed: 1000-page layout, bounded mounting, reuse, jumps and layout changes.")
    }
}
