import AppKit

@main
enum PageViewTests {
    @MainActor static func main() {
        testThumbnailRendering()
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
        let context = CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8, bytesPerRow: 40,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        reader.setImage(context.makeImage(), at: 501, contentsScale: 2)
        let bounds = CGRect(x: 7, y: -12, width: size.width, height: size.height)
        for crop in CovePageCrop.allCases + [.off] {
            reader.crop = crop
            for rotation in [0, 90, 180, 270] {
                reader.updateLayout(viewport: size, zoom: 1.25, rotation: rotation,
                                    contentsScale: 2, mode: .facingRTL, page: 501)
                visit(501, expecting: 500..<502)
                precondition(reader.pageFrame(at: 501).maxX < reader.pageFrame(at: 500).minX)
                let view = reader.pageViews.first { $0.pageIndex == 501 }!
                precondition(view.layer?.sublayers?.first?.contentsRect == crop.contentsRect)
                precondition(view.layer?.masksToBounds == true)
                let source = CGPoint(x: bounds.midX - 30, y: bounds.midY + 50)
                let full = CoveSearchGeometry.displayPoint(forPagePoint: source, pageBounds: bounds,
                                                          rotation: rotation, scale: 1.25)
                let local = view.layerPoint(full)
                precondition(view.bounds.contains(local))
                let result = CoveSearchGeometry.pagePoint(fromDisplayPoint: view.fullPagePoint(local),
                                                          pageBounds: bounds, rotation: rotation, scale: 1.25)
                precondition(hypot(result.x - source.x, result.y - source.y) < 1e-8)
                let corner = view.fullPagePoint(CGPoint(x: 0, y: view.bounds.height))
                let rotated = CoveSearchGeometry.rotatedPageBounds(bounds, rotation: rotation)
                precondition(abs(corner.x - rotated.width * 1.25 * CGFloat(crop.rawValue) / 100) < 1e-8)
            }
        }
        layout(.single, at: 501)
        visit(501, expecting: 501..<502)
        layout(.continuous, at: 501)
        visit(0, expecting: 0..<3)
        print("Page views passed: 1000-page layout, bounded mounting, reuse, jumps and layout changes.")
    }

    @MainActor static func testThumbnailRendering() {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let sizes = Array(repeating: CGSize(width: 360, height: 220), count: 1000)
        weak var released: CoveThumbnailRenderer?
        autoreleasepool {
            let renderer = CoveThumbnailRenderer(url: url, sizes: sizes)
            released = renderer
            var delivered = [Int]()
            renderer.onImage = { page, _ in delivered.append(page) }
            func waitFor(_ pages: Set<Int>) {
                let deadline = Date().addingTimeInterval(5)
                while delivered.count < pages.count && Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                }
                precondition(Set(delivered) == pages && delivered.count == pages.count)
                delivered.removeAll()
            }
            renderer.request(0..<4, rotation: 0)
            renderer.request(500..<504, rotation: 0)
            renderer.request(997..<1000, rotation: 90)
            waitFor(Set(996..<1000))
            let rotated = renderer.image(at: 999)!
            precondition(rotated.height == 288 && rotated.width == 176)
            precondition(renderer.image(at: 500) == nil)
            renderer.request(996..<999, rotation: 90)
            waitFor([995]) // overlapping rows must come from the cache
            renderer.request(0..<2, rotation: 0)
            waitFor([0, 1, 2])
            precondition(renderer.image(at: 0)?.width == 288 && renderer.image(at: 999) == nil)
            renderer.request(400..<404, rotation: 0)
        }
        precondition(released == nil)
        print("Thumbnail worker passed: stale requests, neighbors, reuse, rotation and release.")
    }
}
