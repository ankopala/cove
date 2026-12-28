import AppKit
import CoveCore

@main
enum PageViewTests {
    @MainActor static func main() throws {
        testThumbnailRendering()
        testPinchContinuity()
        try testSelectionZoom()
        try testCrossPageSelection()
        try testPageProgression()
        try testVerticalText()
        try testBackgroundOpen()
        try testReflow()
        try testEPUBStyles()
        try testChineseTypography()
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
        let stale = reader.pageViews.first { $0.pageIndex == 0 }!
        stale.selectionHandler = { _, _, _, _ in fatalError("Stale selection callback") }
        reader.configure(basePageSizes: [size, size])
        precondition(reader.pageViews.isEmpty && reader.displayedPages.isEmpty)
        precondition(stale.selectionHandler == nil && stale.superview == nil)
        layout(.continuous, at: 0)
        visit(0, expecting: 0..<2)
        precondition(!reader.pageViews.contains { $0 === stale })
        print("Page views passed: 1000-page layout, bounded mounting, reuse, jumps and layout changes.")
    }

    @MainActor static func testPinchContinuity() {
        let reader = CoveDocumentView(frame: .zero)
        let size = CGSize(width: 612, height: 792)
        reader.configure(basePageSizes: Array(repeating: size, count: 1000))
        let page = 500
        var zoom: CGFloat = 1
        func layout() -> CGRect {
            reader.updateLayout(viewport: size, zoom: zoom, rotation: 0, contentsScale: 2,
                                mode: .continuous, page: page)
            return reader.pageFrame(at: page)
        }
        let initial = layout()
        reader.mount([page], contentsScale: 2)
        let layer = reader.pageViews.first!
        let offset = CGPoint(x: 205, y: 270)
        let anchor = CoveZoomAnchor(pageIndex: page, frame: initial,
                                    point: CGPoint(x: initial.midX, y: initial.midY), viewportOffset: offset)
        for i in 1...60 {
            let factor = 1 + CGFloat(i) / 100
            zoom = CoveZoom.pinched(zoom, delta: factor / (factor - 0.01) - 1)
            let frame = layout()
            let origin = anchor.origin(in: frame)
            precondition(abs(frame.width - size.width * factor) < 0.0001)
            precondition(abs(frame.midX - origin.x - offset.x) < 0.0001)
            precondition(abs(frame.midY - origin.y - offset.y) < 0.0001)
            precondition(reader.pageViews.first === layer && layer.frame == frame)
        }
        // Two tiny gestures within a render bucket, then cross its boundary.
        zoom = CoveZoom.pinched(zoom, delta: -0.375)
        zoom = CoveZoom.pinched(zoom, delta: 0.02)
        let end = layout()
        precondition(CoveZoom.quantized(zoom) == 1 && abs(end.width - 612 * 1.02) < 0.0001)
        zoom = CoveZoom.pinched(zoom, delta: 0)
        precondition(layout() == end)
        zoom = CoveZoom.pinched(zoom, delta: 0.003)
        precondition(abs(layout().width - end.width * 1.003) < 0.0001)
        zoom = CoveZoom.pinched(zoom, delta: 0.1)
        precondition(CoveZoom.quantized(zoom) == 1.25)
        precondition(abs(layout().width - end.width * 1.003 * 1.1) < 0.0001)
        let gutter = CGPoint(x: end.maxX + 6, y: end.maxY + 4)
        let outside = CoveZoomAnchor(pageIndex: page, frame: end, point: gutter, viewportOffset: .zero)
        let restored = outside.origin(in: end)
        precondition(abs(restored.x - gutter.x) < 0.0001 && abs(restored.y - gutter.y) < 0.0001)
        precondition(CoveZoom.pinched(zoom, delta: .nan) == zoom)
        precondition(CoveZoom.pinched(zoom, delta: -2) == CoveZoom.minimum)
        precondition(CoveZoom.pinched(zoom, delta: 10) == CoveZoom.maximum)
        print("Pinch continuity passed: 60 frames, consecutive gestures, anchor, bucket crossing and limits.")
    }

    @MainActor static func testSelectionZoom() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[3])
        let book = try CoveDocument(contentsOf: url)
        let selection = try book.selectText(at: 0, from: .zero, to: CGPoint(x: 420, y: 595))
        precondition(selection.quads.count > 1)
        let reader = CoveDocumentView(frame: .zero)
        let size = selection.pageBounds.size
        reader.configure(basePageSizes: [size])
        let image = try book.renderPage(at: 0, scale: 1, rotation: 0)
        for rotation in [0, 90, 180, 270] {
            func zoom(_ scale: CGFloat) {
                reader.updateLayout(viewport: size, zoom: scale, rotation: rotation, contentsScale: 2,
                                    mode: .continuous, page: 0)
            }
            zoom(1)
            reader.mount([0], contentsScale: 2)
            let page = reader.pageViews.first!
            page.setImage(image, contentsScale: 2)
            page.setTextSelection(selection, rotation: rotation)
            let overlay = page.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }.first!
            let path = overlay.path!
            let local = path.boundingBoxOfPath
            for step in 0..<60 {
                let scale = 1 + CGFloat(step < 30 ? step : 60 - step) / 40
                reader.crop = step < 30 ? .off : .medium
                zoom(scale)
                page.setTextSelection(selection, rotation: rotation)
                if step == 30 { page.setImage(image, contentsScale: 2) }
                page.layoutSubtreeIfNeeded()
                let shapes = page.layer!.sublayers!.compactMap { $0 as? CAShapeLayer }
                precondition(shapes.count == 1 && shapes.first === overlay && overlay.path === path)
                precondition(overlay.animationKeys()?.isEmpty != false && page.hasImage)
                let full = reader.crop.fullFrame(in: page.bounds)
                let mapped = overlay.convert(local, to: page.layer!)
                precondition(abs(mapped.minX - (full.minX + local.minX * scale)) < 0.001)
                precondition(abs(mapped.maxY - (full.minY + local.maxY * scale)) < 0.001)
                precondition(page.layer!.sublayers!.first!.frame == page.bounds)
            }
            page.setTextSelection(nil, rotation: rotation)
            precondition(overlay.superlayer == nil)
        }
        print("Selection stayed aligned through 240 zoom steps, rotation, crop and bitmap replacement.")
    }

    @MainActor static func testCrossPageSelection() throws {
        let reader = CoveDocumentView(frame: .zero)
        let size = CGSize(width: 360, height: 220)
        reader.configure(basePageSizes: Array(repeating: size, count: 1000))
        for mode in [CovePageLayout.continuous, .facing, .facingRTL] {
            reader.crop = .medium
            reader.updateLayout(viewport: size, zoom: 1.5, rotation: 90, contentsScale: 2,
                                mode: mode, page: 8)
            for page in [8, 9] {
                let frame = reader.pageFrame(at: page)
                let hit = reader.selectionEndpoint(at: CGPoint(x: frame.midX, y: frame.midY))!
                precondition(hit.page == page)
                precondition(abs(hit.point.x - 165) < 0.001 && abs(hit.point.y - 270) < 0.001)
            }
        }
        let book = try CoveDocument(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let start = CoveSelectionEndpoint(page: 1, point: CGPoint(x: 35, y: 101))
        let end = CoveSelectionEndpoint(page: 4, point: CGPoint(x: 352, y: 70))
        var range = CoveTextRange()
        try range.select(in: book, from: start, to: end)
        let forward = range.text
        precondition(range.parts.count == 4 && range.parts.values.allSatisfy { !$0.quads.isEmpty })
        precondition(forward.hasPrefix("P1") && forward.hasSuffix("MuPDF"))
        precondition(forward.contains("page 2") && forward.contains("page 3") &&
                     forward.contains("page 4") && !forward.contains("page 5"))
        reader.updateLayout(viewport: size, zoom: 1, rotation: 0, contentsScale: 2,
                            mode: .continuous, page: 1)
        func checkHighlights(_ expected: Set<Int>) {
            reader.setTextSelection(range)
            let highlighted = reader.pageViews.filter { view in
                view.layer?.sublayers?.contains { $0 is CAShapeLayer } == true
            }
            precondition(Set(highlighted.map(\.pageIndex)) == expected)
        }
        reader.mount([3, 4, 5], contentsScale: 2)
        checkHighlights([3, 4])
        reader.mount([0, 1, 2, 3], contentsScale: 2)
        checkHighlights([1, 2, 3])
        let middle = range.parts[2]!
        try range.select(in: book, from: end, to: start)
        precondition(range.text == forward && range.parts[2] === middle)
        try range.select(in: book, from: start, to: CoveSelectionEndpoint(page: 2, point: end.point))
        precondition(range.parts.count == 2 && !range.text.contains("page 3"))
        checkHighlights([1, 2])
        try range.select(in: book, from: start, to: start)
        precondition(range.text.isEmpty)
        checkHighlights([])
        print("Cross-page selection passed: partial endpoints, reverse drag, shrink, crop and RTL spreads.")
    }

    static func testVerticalText() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[2]).deletingLastPathComponent()
        for mode in ["vertical-rl", "vertical-lr"] {
            let url = root.appendingPathComponent(mode + ".epub")
            let original = try CoveDocument(contentsOf: url)
            let marker = try original.searchPage(at: 0, query: "标记")[0].quads[0]
            let anchor = original.epubAnchor(page: 0, y: marker.upperLeft.y - 1)
            precondition(anchor.chapter == 0 && anchor.offset > 0)
            var narrow = CoveDefaultReflowLayout
            narrow.pageSize = CGSize(width: 290, height: 355)
            narrow.fontSize = 16
            for book in [original, try CoveDocument(contentsOf: url, reflowLayout: narrow)] {
                func quad(_ query: String, _ page: Int = 0) throws -> CoveSearchQuad {
                    try book.searchPage(at: page, query: query)[0].quads[0]
                }
                let first = try quad("开篇")
                let second = try quad("另一列")
                precondition(first.upperRight.y > first.upperLeft.y)
                precondition((first.upperLeft.x > second.upperLeft.x) == (mode == "vertical-rl"))
                let links = try book.linksOnPage(at: 0)
                let label = try quad("EPUB")
                let center = CGPoint(x: (label.upperLeft.x + label.lowerLeft.x) / 2,
                                     y: (label.upperLeft.y + label.upperRight.y) / 2)
                precondition(links.contains { $0.bounds.contains(center) && $0.bounds.width > 2 * $0.bounds.height })
                let opening = CGPoint(x: (first.upperLeft.x + first.lowerLeft.x) / 2,
                                      y: (first.upperLeft.y + first.upperRight.y) / 2)
                guard let link = links.first(where: { $0.bounds.contains(opening) }) else {
                    preconditionFailure("Missing opening link in \(mode)")
                }
                let dest = try book.resolveLinkDestination(link.uri)
                var count = 0
                for page in 0..<Int(book.pageCount) {
                    let matches = try book.searchPage(at: page, query: "WiMi")
                    count += matches.count
                    precondition(matches.allSatisfy { $0.quads.count == 1 })
                }
                precondition(count == 45 && dest.pageIndex > 0)
                let note = try quad("注释", dest.pageIndex)
                var passage = CoveTextRange()
                let from = CoveSelectionEndpoint(page: 0, point: second.upperLeft)
                let to = CoveSelectionEndpoint(page: dest.pageIndex, point: note.lowerRight)
                try passage.select(in: book, from: to, to: from)
                let copied = passage.text
                precondition(!copied.contains("开篇") && copied.contains("另一列") && copied.contains("注释"))
                precondition(copied.components(separatedBy: "WiMi").count == 46)
                precondition(abs(dest.point.y - note.upperLeft.y) < 2)
                precondition(abs(dest.point.x - note.upperLeft.x) < 10)
                let restored = book.resolveEPUB(chapter: anchor.chapter, offset: anchor.offset)
                let mark = try quad("标记", restored.page)
                precondition(abs(restored.baseline - mark.upperLeft.y) < 2)
            }
            for fixture in ["wrapped", "columns"] {
                let wrapped = root.appendingPathComponent("\(fixture)-\(mode).epub")
                for book in [try CoveDocument(contentsOf: wrapped), try CoveDocument(contentsOf: wrapped, reflowLayout: narrow)] {
                    var openingRows = 0, closingRows = 0, pages = 0
                    for page in 0..<Int(book.pageCount) {
                        let openings = try book.searchPage(at: page, query: "天地")
                        let closings = try book.searchPage(at: page, query: "玄黃")
                        let matches = openings + closings
                        if matches.isEmpty { continue }
                        pages += 1
                        openingRows += openings.count
                        closingRows += closings.count
                        let links = try book.linksOnPage(at: page)
                        for match in matches {
                            let quad = match.quads[0]
                            let point = CGPoint(x: (quad.upperLeft.x + quad.lowerRight.x) / 2,
                                                y: (quad.upperLeft.y + quad.lowerRight.y) / 2)
                            precondition(links.contains { $0.bounds.contains(point) })
                        }
                        if fixture == "columns", let first = openings.first?.quads.first,
                           let second = closings.first?.quads.first, page == 0 {
                            precondition((first.upperLeft.x > second.upperLeft.x) == (mode == "vertical-rl"))
                            func middle(_ q: CoveSearchQuad) -> CGPoint {
                                CGPoint(x: (q.upperLeft.x + q.lowerRight.x) / 2,
                                        y: (q.upperLeft.y + q.lowerRight.y) / 2)
                            }
                            let selected = try book.selectText(at: page, from: middle(second), to: middle(first))
                            precondition(selected.text == "地玄" && selected.quads.count == 2)
                        }
                        let destination = try book.resolveLinkDestination(links[0].uri)
                        let last = try book.searchPage(at: destination.pageIndex, query: "末尾")
                        precondition(last.count == 1)
                    }
                    precondition(openingRows == 700 && closingRows == 700 && pages > 1)
                }
            }
            let mixed = root.appendingPathComponent("inline-\(mode).epub")
            for book in [try CoveDocument(contentsOf: mixed), try CoveDocument(contentsOf: mixed, reflowLayout: narrow)] {
                let columns = try book.searchPage(at: 0, query: "甲乙丙丁")[0].quads
                precondition(columns.count == 2)
                precondition((columns[0].upperLeft.x > columns[1].upperLeft.x) == (mode == "vertical-rl"))
                let links = try book.linksOnPage(at: 0)
                precondition(links.count == 2 && links.allSatisfy { !$0.bounds.isEmpty })
                let link = links.first { $0.bounds.contains(midpoint(columns[0].upperLeft, columns[0].lowerRight)) }!
                for column in columns {
                    precondition(column.upperRight.y > column.upperLeft.y)
                    precondition(link.bounds.insetBy(dx: -0.5, dy: -0.5).contains(column.upperLeft))
                    precondition(link.bounds.insetBy(dx: -0.5, dy: -0.5).contains(column.lowerRight))
                }
                func midpoint(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
                    CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                }
                let start = midpoint(columns[0].upperLeft, columns[0].lowerRight)
                let end = midpoint(columns[1].upperLeft, columns[1].lowerRight)
                let selection = try book.selectText(at: 0, from: end, to: start)
                precondition(selection.text == "乙丙" && selection.quads.count == 2)
                let kana = try book.searchPage(at: 0, query: "がパ")[0].quads
                precondition(kana.count == 2)
                // Drag partway inside the first and last cells, in reverse.
                func point(_ cell: CoveSearchQuad, _ fraction: CGFloat) -> CGPoint {
                    let top = midpoint(cell.upperLeft, cell.lowerLeft)
                    return CGPoint(x: top.x, y: top.y + (cell.upperRight.y - top.y) * fraction)
                }
                let voiced = try book.selectText(at: 0, from: point(kana[1], 0.65), to: point(kana[0], 0.35))
                precondition(voiced.text.utf8.elementsEqual("か\u{3099}ハ\u{309a}".utf8))
                precondition(voiced.quads.count == 2)
                let runs = try book.searchPage(at: 0, query: "天地玄黃宇宙洪荒日月盈昃")[0].quads
                precondition(runs.count == 6)
                let runLink = links.first { $0.bounds.contains(midpoint(runs[0].upperLeft, runs[0].lowerRight)) }!
                for column in runs {
                    precondition(runLink.bounds.contains(midpoint(column.upperLeft, column.lowerRight)))
                }
                let across = try book.selectText(at: 0, from: point(runs[5], 0.5), to: point(runs[0], 0.5))
                precondition(across.text == "地玄黃宇宙洪荒日月盈" && across.quads.count == 6)
            }
        }
        print("Vertical column order, multi-style labels, wrapped passages, link hit areas, targets and reflow anchors passed.")
    }

    static func testPageProgression() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[2])
        let rtl = try CoveDocument(contentsOf: url).epubProgressionRTL
        precondition(rtl)
        for path in ["ltr.epub", "default.epub", "invalid.epub"] {
            let book = try CoveDocument(contentsOf: url.deletingLastPathComponent().appendingPathComponent(path))
            precondition(!book.epubProgressionRTL)
        }
        for path in [CommandLine.arguments[1], CommandLine.arguments[3]] {
            let book = try CoveDocument(contentsOf: URL(fileURLWithPath: path))
            precondition(!book.epubProgressionRTL)
        }
        let spread = CovePageLayout.facing.menuLayout(bookRTL: rtl)
        let reverse = CovePageLayout.facingRTL.menuLayout(bookRTL: rtl)
        precondition(spread == .facingRTL && reverse == .facing)
        precondition(spread.progressionRTL(bookRTL: rtl) && !reverse.progressionRTL(bookRTL: rtl))
        for mode in [CovePageLayout.single, .continuous] {
            precondition(mode.menuLayout(bookRTL: rtl) == mode && mode.progressionRTL(bookRTL: rtl))
        }
        for mode in CovePageLayout.allCases {
            precondition(mode.menuLayout(bookRTL: false) == mode)
        }
        let size = CGSize(width: 240, height: 400)
        let frames = spread.place([size, size], viewport: .zero, margin: 10, gap: 8).frames
        precondition(frames[0].minX > frames[1].maxX)
        precondition(spread.destination(from: 0, by: 1, count: 5) == 2)
        print("EPUB page progression, menu direction and spread order passed.")
    }

    @MainActor static func testBackgroundOpen() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[2])
        let other = URL(fileURLWithPath: CommandLine.arguments[3])
        let missing = url.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".epub")
        let queue = OperationQueue()
        let opener = CoveEPUBOpener(queue: queue)
        func stale(_: Result<CovePagination, Error>) { fatalError("Cancelled book delivered") }

        queue.isSuspended = true
        opener.open(url, completion: stale)
        opener.cancel(url)
        queue.isSuspended = false
        opener.open(url, completion: stale)
        // The old callback is now on the main queue, but has not run yet.
        queue.waitUntilAllOperationsAreFinished()
        opener.cancel(url)
        var results = [URL: Result<CovePagination, Error>]()
        for book in [url, other, missing] {
            opener.open(book) { result in
                precondition(Thread.isMainThread && results[book] == nil)
                results[book] = result
            }
        }
        let deadline = Date().addingTimeInterval(10)
        while results.count < 3 && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        guard case .failure? = results[missing] else { fatalError("Missing EPUB did not fail") }
        for book in [url, other] {
            let opened = try results[book]!.get()
            let direct = try CovePagination(url: book)
            precondition(opened.sizes == direct.sizes)
            let image = try opened.document.renderPage(at: 0, scale: 1, rotation: 0)
            let reference = try direct.document.renderPage(at: 0, scale: 1, rotation: 0)
            precondition(CFEqual(image.dataProvider!.data!, reference.dataProvider!.data!))
        }
        print("Background EPUB open passed: cancellation, reopen, concurrent books, failure and first bitmap.")
    }

    @MainActor static func testReflow() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[2])
        let initial = CoveDefaultReflowLayout
        func fit(_ width: CGFloat, spread: Bool = false, crop: CovePageCrop = .off) -> CoveReflowLayout {
            initial.sized(.adaptiveWidth, viewport: CGSize(width: width, height: 760), zoom: 2,
                          margin: 16, gap: 12, spread: spread, crop: crop, rotation: 0)
        }
        precondition(fit(872).matches(initial))
        precondition(fit(960).pageSize == CGSize(width: 464, height: 595))
        precondition(fit(960, spread: true).pageSize.width == 229)
        precondition(fit(832, crop: .medium).pageSize.width == 500)
        precondition(fit(0).matches(initial) && fit(120).pageSize.width == 120)
        func sized(_ rule: CoveEPUBPageSize, from source: CoveReflowLayout = CoveDefaultReflowLayout,
                   in bounds: CGSize = CGSize(width: 960, height: 760), spread: Bool = false,
                   crop: CovePageCrop = .off, rotation: Int = 0) -> CoveReflowLayout {
            source.sized(rule, viewport: bounds, zoom: 2, margin: 16, gap: 12,
                         spread: spread, crop: crop, rotation: rotation)
        }
        let custom = sized(.custom(width: 360, height: 520))
        precondition(sized(.adaptiveWidth, from: custom).matches(fit(960)))
        precondition(sized(.adaptivePage).pageSize == CGSize(width: 464, height: 364))
        precondition(sized(.adaptivePage, spread: true).pageSize == CGSize(width: 229, height: 364))
        precondition(sized(.adaptivePage, in: CGSize(width: 832, height: 672), crop: .medium)
            .pageSize == CGSize(width: 500, height: 400))
        precondition(sized(.adaptivePage, from: custom, rotation: 90).matches(custom))
        var styled = initial
        styled.fontSize = 16
        for rule in CoveEPUBPageSize.presets + [.custom(width: 360, height: 520)] {
            let target = sized(rule, from: styled)
            precondition(target.matchesStyle(styled))
            if let fixed = rule.fixedSize {
                let resized = styled.sized(rule, viewport: .zero, zoom: 3, margin: 20, gap: 8,
                                           spread: true, crop: .medium, rotation: 270)
                precondition(target.pageSize == fixed && resized.matches(target))
            }
            let book = try CovePagination(url: url, layout: target)
            precondition(book.sizes.first == target.pageSize)
            let worker = try CoveDocument(source: book.document.workerSource, cancelled: nil)
            let copy = try CovePagination(document: worker)
            precondition(copy.sizes == book.sizes && worker.reflowLayout.matches(target))
        }

        // A worker may start after another file has replaced the open book.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        try FileManager.default.copyItem(at: url, to: temp)
        defer { try? FileManager.default.removeItem(at: temp) }
        let originalBook = try CoveDocument(contentsOf: temp)
        let replacement = URL(fileURLWithPath: CommandLine.arguments[3])
        try Data(contentsOf: replacement).write(to: temp, options: .atomic)
        let fresh = try CoveDocument(contentsOf: temp)
        let reopened = try CoveDocument(source: originalBook.workerSource, cancelled: nil)
        precondition(originalBook.pageCount != fresh.pageCount && reopened.pageCount == fresh.pageCount)

        let queue = OperationQueue()
        let coordinator = CoveEPUBReflow(queue: queue)
        func obsolete(_: Result<CovePagination, Error>) { fatalError("Stale pagination delivered") }
        let narrow = fit(480)
        var final = fit(768)
        final.fontSize = 18
        var checks = 0
        do {
            _ = try CoveDocument(contentsOf: url, reflowLayout: narrow, cancelled: {
                checks += 1
                return checks == 2
            })
            fatalError("Chapter cancellation was ignored")
        } catch CocoaError.userCancelled { precondition(checks == 2) }

        let normal = try CovePagination(url: url, layout: narrow)
        let monitored = try CovePagination(url: url, layout: narrow) { false }
        precondition(normal.sizes == monitored.sizes)
        queue.isSuspended = true
        var activity: [Bool] = []
        coordinator.activityChanged = { [weak coordinator] in
            if let coordinator { activity.append(coordinator.isReflowing) }
        }
        coordinator.request(url: url, current: initial, target: narrow, delay: 0, completion: obsolete)
        precondition(activity.isEmpty)
        let activityDeadline = Date().addingTimeInterval(2)
        while activity.isEmpty && Date() < activityDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(activity == [true])
        coordinator.request(url: url, current: initial, target: initial, delay: 0, completion: obsolete)
        precondition(activity == [true, false])
        queue.isSuspended = false
        var invalid = narrow
        invalid.fontSize = 0
        var rejected = false
        coordinator.request(url: url, current: initial, target: invalid, delay: 0) { result in
            guard case .failure = result else { fatalError("Accepted an invalid layout") }
            rejected = true
        }
        let failureDeadline = Date().addingTimeInterval(5)
        while !rejected && Date() < failureDeadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        precondition(rejected && coordinator.requested == nil)

        // Finish the first request while the main thread is busy. Its completion
        // must be ignored even though no more worker cancellation checks can run.
        coordinator.request(url: url, current: initial, target: narrow, delay: 0, completion: obsolete)
        queue.waitUntilAllOperationsAreFinished()
        coordinator.request(url: url, current: initial, target: initial, delay: 0, completion: obsolete)
        precondition(coordinator.requested == nil)
        coordinator.request(url: url, current: initial, target: narrow, delay: 0, completion: obsolete)
        queue.waitUntilAllOperationsAreFinished()
        coordinator.cancel()
        for width in 500...600 {
            coordinator.request(url: url, current: initial, target: fit(CGFloat(width)),
                                delay: 0.02, completion: obsolete)
        }
        var received: Result<CovePagination, Error>?
        coordinator.request(url: url, current: initial, target: final, delay: 0.02) { result in
            precondition(Thread.isMainThread && received == nil)
            received = result
        }
        coordinator.request(url: url, current: initial, target: final, delay: 0.02, completion: obsolete)
        let deadline = Date().addingTimeInterval(10)
        while received == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        guard let received else { fatalError("Reflow timed out") }
        let ready = try received.get()
        precondition(!coordinator.isReflowing)
        precondition(ready.document.epubProgressionRTL)
        precondition(ready.document.reflowLayout.matches(final) && coordinator.requested == nil)
        precondition(ready.sizes.count == ready.document.pageCount && ready.sizes.allSatisfy { $0 == final.pageSize })
        let original = try CovePagination(url: url)
        precondition(ready.sizes.count > original.sizes.count)
        let anchor = original.document.epubAnchor(page: original.sizes.count - 1, y: 0)
        let target = ready.document.resolveEPUB(chapter: anchor.chapter, offset: anchor.offset)
        precondition(target.chapter >= 0 && target.page >= original.sizes.count && target.page < ready.sizes.count)
        print("EPUB reflow passed: adaptive and fixed page sizes, failure recovery, debounce, queued cancellation, font size and relocation.")
    }

    static func testEPUBStyles() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[2])
        // The first chapter sets 12 pt type, 140% leading and 19 pt page margins.
        func measure(_ layout: CoveReflowLayout) throws -> (origin: CGPoint, spacing: CGFloat, linkY: CGFloat) {
            let book = try CoveDocument(contentsOf: url, reflowLayout: layout)
            func origin(_ query: String) throws -> CGPoint {
                guard let point = try book.searchPage(at: 0, query: query).first?.quads.first?.upperLeft else {
                    fatalError("Missing sample text: \(query)")
                }
                return point
            }
            let first = try origin("Start")
            let second = try origin("Second")
            let link = try book.linksOnPage(at: 0).first { $0.uri.hasSuffix("#local") }!
            let target = try book.resolveLinkDestination(link.uri)
            let local = try origin("Local note")
            precondition(target.pageIndex == 0 && abs(target.point.y - local.y) < 5,
                         "Footnote target \(target.point.y) vs text \(local.y)")
            return (first, second.y - first.y, target.point.y)
        }
        let original = CoveDefaultReflowLayout
        let baseline = try measure(original)
        precondition(abs(baseline.spacing - 16.8) < 0.1, "Publisher spacing: \(baseline)")
        for percent in [120, 150, 180, 200] {
            let spaced = CoveEPUBStyle.lineSpacing(percent).applied(to: original)
            let sample = try measure(spaced)
            precondition(abs(sample.spacing - 12 * CGFloat(percent) / 100) < 0.1,
                         "Spacing \(percent)%: \(sample)")
            precondition(abs(sample.origin.x - baseline.origin.x) < 0.1)
            precondition(!spaced.matches(original))
            precondition(CoveEPUBStyle.lineSpacing(0).applied(to: spaced).matches(original))
        }
        for points in [8, 16, 24, 32] {
            let inset = CoveEPUBStyle.pageMargins(points).applied(to: original)
            let sample = try measure(inset)
            let delta = CGFloat(points - 19)
            precondition(abs(sample.origin.x - baseline.origin.x - delta) < 0.1 &&
                         abs(sample.origin.y - baseline.origin.y - delta) < 0.1 &&
                         abs(sample.linkY - baseline.linkY - delta) < 0.1, "Margin \(points): \(sample)")
            precondition(abs(sample.spacing - baseline.spacing) < 0.1 && !inset.matches(original))
            precondition(CoveEPUBStyle.pageMargins(0).applied(to: inset).matches(original))
        }
        let spaced = CoveEPUBStyle.lineSpacing(180).applied(to: original)
        let combined = CoveEPUBStyle.pageMargins(24).applied(to: spaced)
        let custom = CoveEPUBStyle.textSize(18).applied(to: CoveEPUBStyle.firstLineIndent(2).applied(to: combined))
        var newPage = original
        newPage.pageSize = CGSize(width: 373, height: 641)
        let encoded = try JSONEncoder().encode(custom.savedTypography)
        let decoded = try JSONDecoder().decode(CoveReadingPosition.EPUBTypography.self, from: encoded)
        let restored = newPage.restoringTypography(decoded)
        precondition(restored.matchesStyle(custom) && restored.pageSize == newPage.pageSize)
        let reset = restored.restoringTypography(nil)
        precondition(reset.matches(newPage) && reset.savedTypography == nil)
        let partial = newPage.restoringTypography(.init(fontSize: -1, lineHeightPercent: 180,
                                                        pageMarginPoints: 999, firstLineIndentEm: -40))
        precondition(partial.matchesStyle(spaced))
        for (_, styles) in CoveEPUBStyle.menus {
            for style in styles {
                let choice = style.applied(to: newPage)
                precondition(newPage.restoringTypography(choice.savedTypography).matches(choice))
            }
        }
        let resized = combined.sized(.adaptiveWidth, viewport: CGSize(width: 780, height: 640), zoom: 2,
                                     margin: 16, gap: 12, spread: false, crop: .off, rotation: 0)
        precondition(resized.matchesStyle(combined) && !resized.matches(combined))
        let sample = try measure(resized)
        precondition(abs(sample.origin.x - baseline.origin.x - 5) < 0.1 && abs(sample.spacing - 21.6) < 0.1)
        precondition(CoveEPUBStyle.pageMargins(0).applied(to: combined).matches(spaced))
        for invalid in [CoveEPUBStyle.lineSpacing(-1), .lineSpacing(300), .pageMargins(-1), .pageMargins(100)] {
            do {
                _ = try CoveDocument(contentsOf: url, reflowLayout: invalid.applied(to: original))
                fatalError("Invalid EPUB style was accepted")
            } catch {}
        }
        print("EPUB line spacing, page margins, publisher defaults and footnote coordinates passed.")
    }

    static func testChineseTypography() throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[3])
        var layout = CoveDefaultReflowLayout
        layout.pageSize = CGSize(width: 121, height: 595)
        layout.fontSize = 12
        let book = try CoveDocument(contentsOf: url, reflowLayout: layout)
        let selection = try book.selectText(at: 0, from: .zero, to: CGPoint(x: 121, y: 595))
        let lines = selection.text.split(whereSeparator: \.isNewline).map(String.init)
        let nine = String(repeating: "甲", count: 9)
        var expected: [String] = []
        for mark in "，。！？、》」】·・" { expected += [nine, "甲\(mark)乙乙"] }
        for mark in ["《", "（", "「", "“", "——"] { expected += [nine, "\(mark)乙乙"] }
        expected += [String(nine.dropLast()), "甲……乙乙", nine + "甲", "·乙乙"]
        guard lines == expected else { fatalError("Unexpected Chinese breaks: \(lines)") }

        for size: CGFloat in [12, 18] {
            layout.fontSize = size
            layout.pageSize.width = size * 10 + 1
            for indent in [-1, 0, 1, 2] {
                let style = CoveEPUBStyle.firstLineIndent(indent).applied(to: layout)
                let doc = try CoveDocument(contentsOf: url, reflowLayout: style)
                // The previous chapter grows to two pages at 18 pt. The first
                // character on the next line also changes with the indent.
                let page = doc.pageCount - 1
                let em = indent < 0 ? 1.5 : CGFloat(indent)
                let nextCharacter = Array("一二三四五六七八九十天")[10 - Int(ceil(em))]
                guard let first = try doc.searchPage(at: page, query: "一").first?.quads.first?.upperLeft,
                      let next = try doc.searchPage(at: page, query: String(nextCharacter)).first?.quads.first?.upperLeft
                else { fatalError("Missing paragraph in typography fixture") }
                precondition(first.y < next.y && abs(first.x - next.x - size * em) < 0.1,
                             "Indent \(em) em at \(size) pt: \(first), \(next)")
            }
        }
        print("Chinese punctuation, language boundaries, publisher and custom first-line indents passed.")
    }

    @MainActor static func testThumbnailRendering() {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let sizes = Array(repeating: CGSize(width: 360, height: 220), count: 1000)
        weak var released: CoveThumbnailRenderer?
        autoreleasepool {
            let renderer = CoveThumbnailRenderer(source: CoveDocumentSource(url: url, layout: CoveDefaultReflowLayout), sizes: sizes)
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
