import AppKit
import CoveCore
import Darwin

enum CoveCommandLine {
    static func runIfRequested(arguments: [String]) -> Int32? {
        guard arguments.count > 1 else { return nil }
        switch arguments[1] {
        case "--core-smoke-test":
            return coreSmokeTest(arguments: arguments)
        case "--core-render-test":
            return coreRenderTest(arguments: arguments)
        case "--scheduler-smoke-test":
            return schedulerSmokeTest(arguments: arguments)
        case "--core-search-test":
            return coreSearchTest(arguments: arguments)
        case "--core-epub-audit":
            return epubAudit(arguments)
        case "--core-epub-anchor-test":
            return epubAnchorTest(arguments)
        case "--core-links-json":
            return linksJSON(arguments)
        case "--core-outline-json":
            return outlineJSON(arguments)
        case "--core-navigation-test":
            return coreNavigationTest(arguments: arguments)
        case "--core-selection-test":
            return coreSelectionTest(arguments: arguments)
        case "--search-smoke-test":
            return searchSmokeTest(arguments: arguments)
        case "--cache-smoke-test":
            return cacheSmokeTest(arguments: arguments)
        case "--benchmark-epub":
            return epubPerformance(arguments)
        case "--benchmark-core":
            return corePerformance(arguments)
        case "--benchmark":
            return benchmark(arguments: arguments)
        default:
            return nil
        }
    }

    private static func path(from arguments: [String], at index: Int) -> String? {
        guard arguments.indices.contains(index) else {
            FileHandle.standardError.write(Data("\(arguments[1]) requires a document path.\n".utf8))
            return nil
        }
        return arguments[index]
    }

    private static func coreSmokeTest(arguments: [String]) -> Int32 {
        guard let path = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        let url = URL(fileURLWithPath: path)
        do {
            let document = try CoveDocument(contentsOf: url)
            var sizeError: NSError?
            let size = document.pageSize(at: 0, rotation: 0, error: &sizeError)
            if let sizeError { throw sizeError }
            if let notice = document.epubReadingNotice { print("Static EPUB: " + notice) }
            print("CoveCore opened \(url.lastPathComponent): \(document.pageCount) page(s); first page \(size.width)×\(size.height) pt.")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("CoveCore failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    // Compare the cached chapter geometry with a loaded page before rendering.
    private static func verifyPageSize(_ document: CoveDocument, page: Int, size: CGSize) throws {
        var error: NSError?
        let bounds = document.pageBounds(at: page, error: &error)
        if let error { throw error }
        guard size == bounds.size else {
            throw NSError(domain: "CoveAudit", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Page \(page + 1) measured \(size), loaded \(bounds.size)."
            ])
        }
    }

    private static func coreRenderTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        guard arguments.indices.contains(3) else {
            FileHandle.standardError.write(Data("--core-render-test requires an output PNG path.\n".utf8))
            return EXIT_FAILURE
        }
        let scale = arguments.indices.contains(4) ? Double(arguments[4]) ?? 1 : 1
        let rotation = arguments.indices.contains(5) ? Int(arguments[5]) ?? 0 : 0

        do {
            var layout = CoveDefaultReflowLayout
            if arguments.count > 6 {
                guard (8...10).contains(arguments.count), let width = Double(arguments[6]), let height = Double(arguments[7]),
                      width.isFinite, height.isFinite, width > 0, height > 0 else {
                    return navigationTestFailure("Expected positive reflow width and height in points.")
                }
                layout.pageSize = CGSize(width: width, height: height)
                if arguments.count == 10 {
                    guard let size = Double(arguments[9]), size.isFinite, size > 0 else {
                        return navigationTestFailure("Expected a positive font size in points.")
                    }
                    layout.fontSize = size
                }
            }
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input), reflowLayout: layout)
            let page = arguments.count >= 9 ? (Int(arguments[8]) ?? 0) : 1
            guard page > 0, page <= document.pageCount else {
                return navigationTestFailure("Expected a page number within the document.")
            }
            if URL(fileURLWithPath: input).pathExtension.lowercased() == "epub" {
                var error: NSError?
                let size = document.pageSize(at: page - 1, rotation: 0, error: &error)
                if let error { throw error }
                try verifyPageSize(document, page: page - 1, size: size)
            }
            let image = try document.renderPage(at: page - 1, scale: scale, rotation: rotation)
            let output = URL(fileURLWithPath: arguments[3])
            try writePNG(image, to: output)
            print("CoveCore rendered \(image.width)×\(image.height) pixels to \(output.path) (pages=\(document.pageCount))")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("CoveCore render failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func schedulerSmokeTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        let url = URL(fileURLWithPath: input)
        do {
            let document = try CoveDocument(contentsOf: url)
            let pageCount = Int(document.pageCount)
            let expected = min(4, pageCount)
            document.close()
            guard expected > 0 else { return EXIT_FAILURE }

            let scheduler = CoveRenderScheduler(documentURL: url, workerCount: 2)
            let staleGeneration = scheduler.beginNewGeneration()
            var staleDelivered = false
            for page in 0..<min(20, pageCount) {
                scheduler.requestPage(
                    at: page,
                    scale: 1,
                    rotation: 0,
                    generation: staleGeneration,
                    visiblePriority: false,
                    distance: page
                ) { _, _, _, _ in
                    staleDelivered = true
                }
            }

            let generation = scheduler.beginNewGeneration()
            let start = Date()
            var completed = 0
            var failed = false

            for page in 0..<expected {
                scheduler.requestPage(
                    at: page,
                    scale: 1,
                    rotation: 0,
                    generation: generation,
                    visiblePriority: true,
                    distance: page
                ) { pageIndex, _, image, error in
                    if image == nil || error != nil {
                        failed = true
                        FileHandle.standardError.write(Data("Scheduler page \(pageIndex + 1) failed: \(error?.localizedDescription ?? "no image")\n".utf8))
                    }
                    completed += 1
                    if completed == expected {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            CFRunLoopStop(CFRunLoopGetMain())
                        }
                    }
                }
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                FileHandle.standardError.write(Data("Scheduler smoke test timed out.\n".utf8))
                failed = true
                CFRunLoopStop(CFRunLoopGetMain())
            }
            CFRunLoopRun()
            scheduler.invalidate()

            if staleDelivered {
                FileHandle.standardError.write(Data("A stale generation was delivered after cancellation.\n".utf8))
                return EXIT_FAILURE
            }
            if failed { return EXIT_FAILURE }
            let milliseconds = Date().timeIntervalSince(start) * 1000
            print("CoveRenderScheduler rendered \(expected) pages with 2 workers in \(String(format: "%.1f", milliseconds)) ms.")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("Scheduler setup failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func coreSearchTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        guard arguments.indices.contains(3), !arguments[3].isEmpty else {
            FileHandle.standardError.write(Data("--core-search-test requires a query.\n".utf8))
            return EXIT_FAILURE
        }
        let query = arguments[3]

        do {
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            let start = Date()
            var matches: [CoveSearchMatch] = []
            for page in 0..<Int(document.pageCount) {
                let pageMatches = try document.searchPage(at: page, query: query)
                matches.append(contentsOf: pageMatches)
            }
            guard !matches.isEmpty else {
                FileHandle.standardError.write(Data("Core search found no matches for \(query).\n".utf8))
                return EXIT_FAILURE
            }

            for match in matches {
                guard !match.quads.isEmpty, match.pageBounds.width > 0, match.pageBounds.height > 0 else {
                    FileHandle.standardError.write(Data("Core search returned invalid match geometry.\n".utf8))
                    return EXIT_FAILURE
                }
                for rotation in [0, 90, 180, 270] {
                    let pageBounds = CoveSearchGeometry.rotatedPageBounds(match.pageBounds, rotation: rotation)
                    let bounds = CoveSearchGeometry.displayBounds(for: match, rotation: rotation)
                    guard bounds.minX >= -1, bounds.minY >= -1,
                          bounds.maxX <= pageBounds.width + 1,
                          bounds.maxY <= pageBounds.height + 1 else {
                        FileHandle.standardError.write(Data("Search highlight escaped rotated page bounds at \(rotation)°: \(bounds) in \(pageBounds).\n".utf8))
                        return EXIT_FAILURE
                    }
                }
            }

            let missing = try document.searchPage(
                at: matches[0].pageIndex,
                query: "Cove-Definitely-Not-Present-7F3A"
            )
            guard missing.isEmpty else {
                FileHandle.standardError.write(Data("A missing query unexpectedly returned matches.\n".utf8))
                return EXIT_FAILURE
            }

            if document.pageCount == 1, query.range(of: "[A-Za-z]", options: .regularExpression) != nil {
                let lower = try document.searchPage(at: 0, query: query.lowercased())
                guard lower.count == matches.count else {
                    FileHandle.standardError.write(Data("Case-insensitive search counts differ.\n".utf8))
                    return EXIT_FAILURE
                }
            }

            if arguments.indices.contains(4) {
                let match = matches[0]
                let scale: CGFloat = 2
                let rotation = 90
                let image = try document.renderPage(at: match.pageIndex, scale: scale, rotation: rotation)
                let pageMatches = matches.filter { $0.pageIndex == match.pageIndex }
                let highlighted = try drawSearchHighlights(
                    image: image,
                    matches: pageMatches,
                    scale: scale,
                    rotation: rotation
                )
                let output = URL(fileURLWithPath: arguments[4])
                try writePNG(highlighted, to: output)
                print("CoveCore wrote search-highlight regression image to \(output.path)")
            }

            let milliseconds = Date().timeIntervalSince(start) * 1000
            let quadCount = matches.reduce(0) { $0 + $1.quads.count }
            print("CoveCore found \(matches.count) match(es), \(quadCount) quad(s) for '\(query)' in \(String(format: "%.1f", milliseconds)) ms; rotation geometry passed.")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("Core search failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func checkEPUBWorkers(pagination: CovePagination, query: String,
                                         page: Int, top: CGFloat, bottom: CGFloat) throws -> Bool {
        let book = pagination.document
        let sizes = pagination.sizes
        let thumbnails = CoveThumbnailRenderer(source: book.workerSource, sizes: sizes)
        let renderer = CoveRenderScheduler(source: book.workerSource, workerCount: 2)
        let search = CoveSearchSession(source: book.workerSource)
        defer {
            search.invalidate()
            renderer.invalidate()
        }

        func identical(_ image: CGImage?, _ reference: CGImage) -> Bool {
            guard let image, image.width == reference.width, image.height == reference.height,
                  let pixels = image.dataProvider?.data, let expected = reference.dataProvider?.data else {
                return false
            }
            return CFEqual(pixels, expected)
        }

        let scale = min(64, 288 / max(sizes[page].width, sizes[page].height))
        let preview = try book.renderPage(at: page, scale: scale, rotation: 0)
        thumbnails.request(page..<(page + 1), rotation: 0)
        var pending = Set(max(0, page - 1)...page)
        var failed = false
        for index in pending {
            let reference = try book.renderPage(at: index, scale: 1, rotation: 0)
            renderer.requestPage(at: index, scale: 1, rotation: 0, generation: renderer.currentGeneration,
                                 visiblePriority: true, distance: page - index) { delivered, _, image, error in
                if delivered != index || error != nil || !identical(image, reference) { failed = true }
                pending.remove(index)
            }
        }
        var found = false
        var finished = false
        search.search(for: query, pageProgress: { _, index, matches in
            if index == page, let quad = matches.first?.quads.first {
                found = quad.upperLeft.y == top && quad.lowerLeft.y == bottom
            }
        }, completion: { _, scanned, _, error in
            if error != nil || scanned != book.pageCount { failed = true }
            finished = true
        })
        let deadline = Date().addingTimeInterval(10)
        while !failed && (!pending.isEmpty || !finished || thumbnails.image(at: page) == nil) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        return !failed && pending.isEmpty && finished && found && identical(thumbnails.image(at: page), preview)
    }

    // Follow one internal link per source page, then exercise the same history
    // remapping used when the reader changes layout while viewing a note.
    private static func checkEPUBHistory(_ initial: CovePagination, _ narrow: CovePagination) throws -> Int {
        var checked = 0
        func position(_ page: Int, _ y: CGFloat) -> CoveReadingPosition {
            let size = initial.sizes[page]
            return CoveReadingPosition(page: page, zoom: 1, rotation: 0, frame: CGRect(origin: .zero, size: size),
                                       viewport: CGRect(x: 0, y: max(0, y - 36), width: size.width, height: 144))
        }
        func relocate(_ saved: CoveReadingPosition) -> CoveReadingPosition {
            saved.anchored(in: initial.document, pageHeight: initial.sizes[saved.page].height)
                .resolved(in: narrow.document) { narrow.sizes[$0].height }
        }
        for page in initial.sizes.indices {
            try autoreleasepool {
                for link in try initial.document.linksOnPage(at: page) where !link.isExternal {
                    let dest = try initial.document.resolveLinkDestination(link.uri)
                    guard dest.hasPosition, initial.sizes.indices.contains(dest.pageIndex) else { continue }
                    let source = position(page, link.bounds.midY)
                    let note = position(dest.pageIndex, dest.point.y)
                    guard source != note, let anchor = source.anchored(in: initial.document,
                            pageHeight: initial.sizes[page].height).epubAnchor else { continue }
                    let target = narrow.document.resolveEPUB(chapter: anchor.chapter, offset: anchor.offset)
                    var trail = CoveNavigationHistory()
                    trail.record(from: source, to: note)
                    trail = trail.remapped(relocate)
                    let current = relocate(note)
                    guard let back = trail.goBack(from: current), back.page == target.page,
                          back.epubAnchor?.offset == anchor.offset, back.epubAnchor?.chapter == anchor.chapter,
                          trail.goForward(from: back) == current else {
                        throw NSError(domain: "CoveAudit", code: 2, userInfo: [
                            NSLocalizedDescriptionKey: "Back or Forward failed after reflow on page \(page + 1)."
                        ])
                    }
                    checked += 1
                    break
                }
            }
        }
        return checked
    }

    // Compare complete text selections without writing book text to logs or disk.
    private static func epubAudit(_ arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        let url = URL(fileURLWithPath: input)
        var layout = CoveDefaultReflowLayout
        layout.pageSize = CGSize(width: 320, height: 480)
        layout.fontSize = 14
        do {
            let initial = try CovePagination(url: url)
            let narrow = try CovePagination(url: url, layout: layout)
            var checked = 0, skipped = 0, failed = 0, links = 0
            func checkOutline(_ items: [CoveOutlineItem], in book: CoveDocument) throws {
                for item in items {
                    if !item.uri.isEmpty {
                        let target = try book.resolveLinkDestination(item.uri)
                        guard (0..<book.pageCount).contains(target.pageIndex) else {
                            throw NSError(domain: "CoveAudit", code: 1, userInfo: [
                                NSLocalizedDescriptionKey: "Invalid outline destination at entry \(links + 1)."
                            ])
                        }
                        links += 1
                    }
                    try checkOutline(item.children, in: book)
                }
            }
            func text(_ pagination: CovePagination, ends: inout [Int]) throws -> [UInt32] {
                let book = pagination.document
                try checkOutline(book.outline(), in: book)
                var scalars = [UInt32]()
                for (page, size) in pagination.sizes.enumerated() {
                    try autoreleasepool {
                        try verifyPageSize(book, page: page, size: size)
                        let content = try book.selectText(at: page, from: .zero,
                            to: CGPoint(x: size.width, y: size.height))
                        // Whitespace and discretionary hyphens change with line wrapping.
                        for scalar in content.text.precomposedStringWithCompatibilityMapping.unicodeScalars
                            where CharacterSet.alphanumerics.contains(scalar) {
                            scalars.append(scalar.value)
                        }
                    }
                    ends.append(scalars.count)
                }
                return scalars
            }
            for (page, size) in initial.sizes.enumerated() {
                let anchor = initial.document.epubAnchor(page: page, y: size.height * 0.5)
                guard anchor.chapter >= 0 else {
                    skipped += 1
                    continue
                }
                let same = initial.document.resolveEPUB(chapter: anchor.chapter, offset: anchor.offset)
                let moved = narrow.document.resolveEPUB(chapter: anchor.chapter, offset: anchor.offset)
                checked += 1
                guard same.page == page, same.baseline == anchor.baseline,
                      moved.chapter == anchor.chapter, narrow.sizes.indices.contains(moved.page),
                      moved.baseline >= 0, moved.baseline <= narrow.sizes[moved.page].height,
                      narrow.document.epubAnchor(page: moved.page, y: moved.baseline).chapter == anchor.chapter else {
                    failed += 1
                    if failed <= 3 { print("Anchor mismatch on page \(page + 1), chapter \(anchor.chapter + 1)") }
                    continue
                }
            }
            let jumps = try checkEPUBHistory(initial, narrow)
            print("Back and Forward after reflow: \(jumps) linked pages")
            var initialEnds = [Int](), narrowEnds = [Int]()
            let before = try text(initial, ends: &initialEnds)
            let after = try text(narrow, ends: &narrowEnds)
            print("Pages \(initial.sizes.count) -> \(narrow.sizes.count), outline targets \(links), anchors \(checked), skipped \(skipped), failed \(failed), letters and digits \(before.count) -> \(after.count)")
            if before != after {
                let first = zip(before, after).prefix { $0 == $1 }.count
                let left = initialEnds.firstIndex { $0 > first } ?? initialEnds.count - 1
                let right = narrowEnds.firstIndex { $0 > first } ?? narrowEnds.count - 1
                var counts = [UInt32: Int]()
                for scalar in before { counts[scalar, default: 0] += 1 }
                for scalar in after { counts[scalar, default: 0] -= 1 }
                let reordered = counts.values.allSatisfy { $0 == 0 }
                print("First difference at pages \(left + 1) and \(right + 1), same character frequencies: \(reordered)")
                return navigationTestFailure("Reflow selection differs at normalized offset \(first).")
            }
            return checked > 0 && failed == 0 ? EXIT_SUCCESS : EXIT_FAILURE
        } catch {
            return navigationTestFailure(error.localizedDescription)
        }
    }

    private static func epubAnchorTest(_ arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2), arguments.count == 4 else { return EXIT_FAILURE }
        let url = URL(fileURLWithPath: input)
        func marker(_ document: CoveDocument) throws -> (Int, CGFloat, CGFloat)? {
            for page in 0..<document.pageCount {
                if let hit = try document.searchPage(at: page, query: arguments[3]).first,
                   let quad = hit.quads.first {
                    return (page, quad.upperLeft.y, quad.lowerLeft.y)
                }
            }
            return nil
        }
        do {
            let initial = try CovePagination(url: url)
            let original = initial.document
            guard let (page, top, bottom) = try marker(original) else {
                return navigationTestFailure("Missing anchor marker.")
            }
            let frame = CGRect(origin: .zero, size: initial.sizes[page])
            let old = CoveReadingPosition(page: page, zoom: 1, rotation: 0, frame: frame,
                                          viewport: CGRect(x: 0, y: (top + bottom) / 2, width: frame.width, height: 200))
            let data = try JSONEncoder().encode(old.anchored(in: original, pageHeight: frame.height))
            let saved = try JSONDecoder().decode(CoveReadingPosition.self, from: data)
            guard let anchor = saved.epubAnchor, anchor.chapter > 0, anchor.offset > 0,
                  original.resolveEPUB(chapter: anchor.chapter, offset: Int64.max).chapter < 0,
                  original.resolveEPUB(chapter: Int.max, offset: 0).chapter < 0 else {
                return navigationTestFailure("Invalid EPUB anchor or invalid-offset handling.")
            }
            var layouts = [CoveDefaultReflowLayout]
            for (_, styles) in CoveEPUBStyle.menus {
                for style in styles {
                    let layout = style.applied(to: CoveDefaultReflowLayout)
                    if !layout.matches(CoveDefaultReflowLayout) { layouts.append(layout) }
                }
            }
            layouts.append(CoveReflowLayout(pageSize: CGSize(width: 280, height: 360), fontSize: 18,
                                            lineHeightPercent: 150, pageMarginPoints: 16, firstLineIndentEm: 2))
            layouts.append(CoveReflowLayout(pageSize: CGSize(width: 660, height: 840), fontSize: 10,
                                            lineHeightPercent: 0, pageMarginPoints: 0, firstLineIndentEm: -1))
            for layout in layouts {
                let label = "\(layout.pageSize.width) pt wide, \(layout.fontSize) pt type, "
                    + "line height \(layout.lineHeightPercent)%, margin \(layout.pageMarginPoints) pt"
                    + ", indent \(layout.firstLineIndentEm) em"
                let pagination = try CovePagination(url: url, layout: layout)
                let book = pagination.document
                let restored = saved.resolved(in: book) { pagination.sizes[$0].height }
                guard let (expected, start, end) = try marker(book),
                      restored.page == expected, (start...end).contains(restored.topY * pagination.sizes[expected].height),
                      !layout.matches(CoveDefaultReflowLayout) || restored == saved,
                      layout.pageSize == original.reflowLayout.pageSize || expected != page else {
                    return navigationTestFailure("Anchor mismatch (\(label)), restored \(restored).")
                }
                guard try checkEPUBWorkers(pagination: pagination, query: arguments[3], page: expected,
                                           top: start, bottom: end) else {
                    return navigationTestFailure("EPUB render, thumbnail or search mismatch (\(label)).")
                }
                print("EPUB anchor and workers (\(label)): page \(restored.page + 1) of \(book.pageCount).")
            }
            return EXIT_SUCCESS
        } catch {
            return navigationTestFailure(error.localizedDescription)
        }
    }

    private static func linksJSON(_ arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        var layout = CoveDefaultReflowLayout
        if arguments.count > 3 {
            guard arguments.count == 4, arguments[3] == "narrow" else {
                return navigationTestFailure("Expected an EPUB path and optional narrow layout.")
            }
            layout.pageSize = CGSize(width: 320, height: 480)
            layout.fontSize = 14
        }
        do {
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input), reflowLayout: layout)
            var items: [[String: Any]] = []
            for page in 0..<document.pageCount {
                for link in try document.linksOnPage(at: page) where !link.isExternal {
                    let target = try document.resolveLinkDestination(link.uri)
                    // Unresolved destinations have no coordinates. JSON cannot represent NaN.
                    var item: [String: Any] = ["source": page, "uri": link.uri, "page": target.pageIndex,
                                               "positioned": target.hasPosition, "y": NSNull()]
                    if target.hasPosition { item["y"] = target.point.y }
                    if link.bounds.midX.isFinite { item["sourceX"] = link.bounds.midX }
                    if link.bounds.midY.isFinite { item["sourceY"] = link.bounds.midY }
                    items.append(item)
                }
            }
            let data = try JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            return EXIT_SUCCESS
        } catch {
            return navigationTestFailure(error.localizedDescription)
        }
    }

    private static func outlineJSON(_ arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        do {
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            func entry(_ item: CoveOutlineItem) throws -> [String: Any] {
                let page = item.uri.isEmpty ? -1 : try document.resolveLinkDestination(item.uri).pageIndex
                return ["title": item.title, "uri": item.uri, "page": page, "children": try item.children.map(entry)]
            }
            let items = try document.outline().map(entry)
            let data = try JSONSerialization.data(withJSONObject: items, options: [.sortedKeys])
            print(String(decoding: data, as: UTF8.self))
            return EXIT_SUCCESS
        } catch {
            return navigationTestFailure(error.localizedDescription)
        }
    }

    private static func coreNavigationTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        do {
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            let outline = try document.outline()
            guard outline.count == 2,
                  outline[0].title == "Chapter 1",
                  outline[0].children.count == 1,
                  outline[0].children[0].title == "Section 1.1",
                  outline[0].children[0].pageIndex == 1,
                  outline[1].pageIndex == 2 else {
                return navigationTestFailure("Outline hierarchy, titles, or flattened page indices are incorrect.")
            }

            let destination = try document.resolveLinkDestination(outline[0].children[0].uri)
            guard destination.pageIndex == 1, destination.hasPosition, !destination.isExternal else {
                return navigationTestFailure("The outline destination did not resolve to page 2 with a position.")
            }

            let links = try document.linksOnPage(at: 0)
            guard links.count == 2,
                  let internalLink = links.first(where: { !$0.isExternal }),
                  let externalLink = links.first(where: { $0.isExternal }),
                  externalLink.uri == "https://example.com" else {
                return navigationTestFailure("Internal/external page-link classification is incorrect.")
            }
            let linkDestination = try document.resolveLinkDestination(internalLink.uri)
            guard linkDestination.pageIndex == 2, linkDestination.hasPosition else {
                return navigationTestFailure("The internal page link did not resolve to page 3.")
            }

            let selection = try document.selectText(
                at: 0,
                from: CGPoint(x: 0, y: 0),
                to: CGPoint(x: 360, y: 220)
            )
            guard selection.text.contains("Cove + MuPDF"),
                  selection.text.contains("Go to page 3"),
                  selection.text.contains("Example website"),
                  !selection.quads.isEmpty else {
                return navigationTestFailure("Whole-page text selection or copied text is incomplete.")
            }

            var boundsError: NSError?
            let bounds = document.pageBounds(at: 0, error: &boundsError)
            if let boundsError { throw boundsError }
            let original = CGPoint(x: bounds.midX + 7, y: bounds.midY + 11)
            for rotation in [0, 90, 180, 270] {
                let display = CoveSearchGeometry.displayPoint(
                    forPagePoint: original,
                    pageBounds: bounds,
                    rotation: rotation,
                    scale: 2
                )
                let roundTrip = CoveSearchGeometry.pagePoint(
                    fromDisplayPoint: display,
                    pageBounds: bounds,
                    rotation: rotation,
                    scale: 2
                )
                guard hypot(roundTrip.x - original.x, roundTrip.y - original.y) < 0.001 else {
                    return navigationTestFailure("Point conversion did not round-trip at \(rotation) degrees.")
                }
            }

            print("CoveCore navigation passed: \(outline.count) top-level outline items, \(links.count) links, whole-page selection, and 4-way coordinate round-trips.")
            return EXIT_SUCCESS
        } catch {
            return navigationTestFailure(error.localizedDescription)
        }
    }

    private static func navigationTestFailure(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("Core navigation test failed: \(message)\n".utf8))
        return EXIT_FAILURE
    }

    private static func coreSelectionTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        guard arguments.indices.contains(3), !arguments[3].isEmpty else {
            FileHandle.standardError.write(Data("--core-selection-test requires a text query.\n".utf8))
            return EXIT_FAILURE
        }
        let query = arguments[3]
        do {
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            var found: CoveSearchMatch?
            for page in 0..<Int(document.pageCount) {
                let matches = try document.searchPage(at: page, query: query)
                if let match = matches.first {
                    found = match
                    break
                }
            }
            guard let match = found, let quad = match.quads.first, let last = match.quads.last else {
                return navigationTestFailure("No text match was available for selection.")
            }
            let start = CGPoint(
                x: (quad.upperLeft.x + quad.lowerLeft.x) / 2,
                y: (quad.upperLeft.y + quad.lowerLeft.y) / 2
            )
            let end = CGPoint(
                x: (last.upperRight.x + last.lowerRight.x) / 2,
                y: (last.upperRight.y + last.lowerRight.y) / 2
            )
            let selection = try document.selectText(
                at: match.pageIndex,
                from: start,
                to: end
            )
            let copied = selection.text.trimmingCharacters(in: .whitespacesAndNewlines)
            // Copy preserves visual line breaks. A soft-wrapped search can span several quads.
            let wrapped = match.quads.count > 1 && copied.replacingOccurrences(of: "\n", with: "") == query
            guard copied == query || wrapped, !selection.quads.isEmpty else {
                return navigationTestFailure("Copied selection was not exactly '\(query)': \(selection.text)")
            }

            for rotation in [0, 90, 180, 270] {
                let pageBounds = CoveSearchGeometry.rotatedPageBounds(selection.pageBounds, rotation: rotation)
                for selectionQuad in selection.quads {
                    let points = CoveSearchGeometry.displayPoints(
                        for: selectionQuad,
                        pageBounds: selection.pageBounds,
                        rotation: rotation
                    )
                    guard points.allSatisfy({
                        $0.x >= -1 && $0.y >= -1 && $0.x <= pageBounds.width + 1 && $0.y <= pageBounds.height + 1
                    }) else {
                        return navigationTestFailure("Selection quad escaped page bounds at \(rotation) degrees.")
                    }
                }
            }

            if arguments.indices.contains(4) {
                let scale: CGFloat = 2
                let rotation = 90
                let image = try document.renderPage(at: match.pageIndex, scale: scale, rotation: rotation)
                let visualMatch = CoveSearchMatch(
                    pageIndex: match.pageIndex,
                    pageBounds: selection.pageBounds,
                    quads: selection.quads
                )
                let highlighted = try drawSearchHighlights(
                    image: image,
                    matches: [visualMatch],
                    scale: scale,
                    rotation: rotation
                )
                let output = URL(fileURLWithPath: arguments[4])
                try writePNG(highlighted, to: output)
                print("CoveCore wrote text-selection regression image to \(output.path)")
            }

            print("CoveCore selection passed for '\(query)': \(selection.quads.count) quad(s), copied \(selection.text.utf8.count) UTF-8 bytes; rotation geometry passed.")
            return EXIT_SUCCESS
        } catch {
            return navigationTestFailure(error.localizedDescription)
        }
    }

    private static func drawSearchHighlights(
        image: CGImage,
        matches: [CoveSearchMatch],
        scale: CGFloat,
        rotation: Int
    ) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "com.ankopala.cove.command-line", code: 2)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        context.setFillColor(CGColor(red: 1, green: 0.35, blue: 0, alpha: 0.55))
        context.setStrokeColor(CGColor(red: 0.8, green: 0.2, blue: 0, alpha: 1))
        context.setLineWidth(2)

        for match in matches {
            for quad in match.quads {
                let points = CoveSearchGeometry.displayPoints(
                    for: quad,
                    pageBounds: match.pageBounds,
                    rotation: rotation,
                    scale: scale
                )
                guard let first = points.first else { continue }
                context.beginPath()
                context.move(to: CGPoint(x: first.x, y: CGFloat(image.height) - first.y))
                for point in points.dropFirst() {
                    context.addLine(to: CGPoint(x: point.x, y: CGFloat(image.height) - point.y))
                }
                context.closePath()
                context.drawPath(using: .fillStroke)
            }
        }
        guard let highlighted = context.makeImage() else {
            throw NSError(domain: "com.ankopala.cove.command-line", code: 3)
        }
        return highlighted
    }

    private static func searchSmokeTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        guard arguments.indices.contains(3), !arguments[3].isEmpty else {
            FileHandle.standardError.write(Data("--search-smoke-test requires a query.\n".utf8))
            return EXIT_FAILURE
        }
        let limit = arguments.indices.contains(4) ? Double(arguments[4]) ?? 1500 : 1500
        let url = URL(fileURLWithPath: input)

        do {
            let document = try CoveDocument(contentsOf: url)
            let pageCount = Int(document.pageCount)
            document.close()
            let session = CoveSearchSession(documentURL: url)
            var staleDelivered = false
            session.search(for: "stale-query", pageProgress: { _, _, _ in
                staleDelivered = true
            }, completion: { _, _, _, _ in
                staleDelivered = true
            })

            let query = arguments[3]
            let start = Date()
            var failed = false
            var finished = false
            var progressMatchCount = 0
            var finalMatchCount = 0
            var finalScannedPages = 0
            let generation = session.search(for: query, pageProgress: { _, _, matches in
                progressMatchCount += matches.count
            }, completion: { _, scannedPages, matchCount, error in
                finalScannedPages = scannedPages
                finalMatchCount = matchCount
                if let error {
                    FileHandle.standardError.write(Data("Search failed: \(error.localizedDescription)\n".utf8))
                    failed = true
                }
                finished = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    CFRunLoopStop(CFRunLoopGetMain())
                }
            })

            DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
                if !finished {
                    FileHandle.standardError.write(Data("Search smoke test timed out.\n".utf8))
                    failed = true
                    CFRunLoopStop(CFRunLoopGetMain())
                }
            }
            CFRunLoopRun()
            session.invalidate()

            let milliseconds = Date().timeIntervalSince(start) * 1000
            if staleDelivered {
                FileHandle.standardError.write(Data("A stale search generation was delivered.\n".utf8))
                return EXIT_FAILURE
            }
            if failed || generation == 0 || finalScannedPages != pageCount || finalMatchCount == 0 || progressMatchCount != finalMatchCount {
                FileHandle.standardError.write(Data("Search totals or completion state were incorrect (generation \(generation), scanned \(finalScannedPages)/\(pageCount), progress \(progressMatchCount), final \(finalMatchCount)).\n".utf8))
                return EXIT_FAILURE
            }
            if milliseconds > limit {
                FileHandle.standardError.write(Data("Search exceeded the \(limit) ms budget: \(milliseconds) ms.\n".utf8))
                return EXIT_FAILURE
            }
            print("CoveSearchSession scanned \(pageCount) pages in \(String(format: "%.1f", milliseconds)) ms; \(finalMatchCount) match(es); stale generation dropped.")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("Search setup failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func cacheSmokeTest(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        do {
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            let image = try document.renderPage(at: 0, scale: 0.25, rotation: 0)
            let cost = image.bytesPerRow * image.height
            let keys = (0..<3).map {
                CoveRenderKey(pageIndex: $0, zoom: 1, rotation: 0, contentsScale: 1)
            }
            let cache = CovePageCache(byteLimit: cost * 2)

            cache.insert(image, for: keys[0])
            cache.insert(image, for: keys[1])
            guard cache.image(for: keys[0]) != nil else { return cacheTestFailure("Initial cache lookup failed.") }
            cache.insert(image, for: keys[2])

            guard cache.image(for: keys[0]) != nil,
                  cache.image(for: keys[1]) == nil,
                  cache.image(for: keys[2]) != nil,
                  cache.count == 2,
                  cache.totalCost == cost * 2 else {
                return cacheTestFailure("LRU order or byte-budget eviction is incorrect.")
            }

            cache.insert(image, for: keys[0])
            guard cache.count == 2, cache.totalCost == cost * 2 else {
                return cacheTestFailure("Replacing an entry charged its bytes twice.")
            }

            let oversizedCache = CovePageCache(byteLimit: cost - 1)
            oversizedCache.insert(image, for: keys[0])
            guard oversizedCache.count == 0, oversizedCache.totalCost == 0 else {
                return cacheTestFailure("An oversized image was admitted to the cache.")
            }

            cache.removeAll()
            guard cache.count == 0, cache.totalCost == 0 else {
                return cacheTestFailure("removeAll did not release all entries.")
            }
            guard CoveZoom.quantized(1.13) == 1.25,
                  CoveZoom.quantized(0.1) == CoveZoom.minimum,
                  CoveZoom.quantized(20) == CoveZoom.maximum else {
                return cacheTestFailure("Zoom quantization is incorrect.")
            }

            print("CovePageCache passed LRU, replacement, byte-limit, and zoom-quantization checks (\(cost) bytes per test image).")
            return EXIT_SUCCESS
        } catch {
            FileHandle.standardError.write(Data("Cache smoke test failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func cacheTestFailure(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data("Cache smoke test failed: \(message)\n".utf8))
        return EXIT_FAILURE
    }

    private static func epubPerformance(_ arguments: [String]) -> Int32 {
        guard arguments.count == 4, let input = path(from: arguments, at: 2),
              !arguments[3].isEmpty else { return EXIT_FAILURE }
        let url = URL(fileURLWithPath: input)
        var layout = CoveDefaultReflowLayout
        layout.pageSize = CGSize(width: 320, height: 480)
        layout.fontSize = 14
        do {
            let start = DispatchTime.now()
            let document = try CoveDocument(contentsOf: url)
            let opened = DispatchTime.now()
            let initial = try CovePagination(document: document)
            let sized = DispatchTime.now()
            try autoreleasepool {
                _ = try initial.document.renderPage(at: 0, scale: 1, rotation: 0)
            }
            let first = DispatchTime.now()
            func measureWorker(_ source: CoveDocumentSource) throws -> Double {
                try autoreleasepool {
                    let begin = DispatchTime.now()
                    let worker = try CoveDocument(source: source, cancelled: nil)
                    let ready = DispatchTime.now()
                    guard worker.pageCount == document.pageCount else {
                        throw NSError(domain: "CoveBenchmark", code: 1, userInfo: [
                            NSLocalizedDescriptionKey: "Worker page count differs from the reader."
                        ])
                    }
                    return elapsed(begin, ready)
                }
            }
            let workerOpen = try measureWorker(document.workerSource)
            let uncached = try measureWorker(CoveDocumentSource(url: url, layout: document.reflowLayout))
            let reflowStart = DispatchTime.now()
            let narrowPages = try autoreleasepool {
                try CovePagination(url: url, layout: layout).sizes.count
            }
            let reflowed = DispatchTime.now()
            var hits = 0
            for index in initial.sizes.indices {
                hits += try autoreleasepool {
                    try initial.document.searchPage(at: index, query: arguments[3]).count
                }
            }
            let end = DispatchTime.now()
            var metrics = [
                "pages": Double(initial.sizes.count), "narrow_pages": Double(narrowPages),
                "open_ms": elapsed(start, opened), "sizes_ms": elapsed(opened, sized),
                "first_render_ms": elapsed(sized, first),
                "open_to_bitmap_ms": elapsed(start, first), "reflow_ms": elapsed(reflowStart, reflowed),
                "worker_open_ms": workerOpen, "unindexed_worker_open_ms": uncached,
                "search_ms": elapsed(reflowed, end), "hits": Double(hits)
            ]
            if let launch = benchmarkStart, launch <= start {
                metrics["process_to_bitmap_ms"] = elapsed(launch, first)
            }
            reportPerformance(metrics)
            return EXIT_SUCCESS
        } catch {
            fputs("EPUB benchmark failed: \(error.localizedDescription)\n", stderr)
            return EXIT_FAILURE
        }
    }

    private static func corePerformance(_ arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        do {
            let start = DispatchTime.now()
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            let opened = DispatchTime.now()
            let count = Int(document.pageCount)
            guard count > 0 else { return EXIT_FAILURE }
            for page in 0..<count {
                var error: NSError?
                _ = document.pageSize(at: page, rotation: 0, error: &error)
                if let error { throw error }
            }
            let sized = DispatchTime.now()
            let cache = CovePageCache()
            var first = sized
            for page in 0..<count {
                try autoreleasepool {
                    let image = try document.renderPage(at: page, scale: 1, rotation: 0)
                    if page == 0 { first = .now() }
                    let key = CoveRenderKey(pageIndex: page, zoom: 1, rotation: 0, contentsScale: 1)
                    cache.insert(image, for: key)
                }
            }
            let end = DispatchTime.now()
            var metrics = [
                "pages": Double(count), "open_ms": elapsed(start, opened),
                "sizes_ms": elapsed(opened, sized), "first_render_ms": elapsed(sized, first),
                "open_to_bitmap_ms": elapsed(start, first), "sweep_ms": elapsed(sized, end),
                "cache_bytes": Double(cache.totalCost), "cache_limit_bytes": Double(cache.byteLimit)
            ]
            if let launch = benchmarkStart, launch <= start {
                metrics["process_to_bitmap_ms"] = elapsed(launch, first)
            }
            reportPerformance(metrics)
            return EXIT_SUCCESS
        } catch {
            fputs("Benchmark failed: \(error.localizedDescription)\n", stderr)
            return EXIT_FAILURE
        }
    }

    static var benchmarkStart: DispatchTime? {
        guard let raw = ProcessInfo.processInfo.environment["COVE_START_NS"],
              let stamp = UInt64(raw) else { return nil }
        return DispatchTime(uptimeNanoseconds: stamp)
    }

    static func elapsed(_ start: DispatchTime, _ end: DispatchTime) -> Double {
        Double(end.uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    static func reportPerformance(_ metrics: [String: Double]) {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { exit(EXIT_FAILURE) }
        var values = metrics
        values["peak_rss_bytes"] = Double(usage.ru_maxrss)
        guard let data = try? JSONSerialization.data(withJSONObject: values, options: .sortedKeys) else {
            exit(EXIT_FAILURE)
        }
        print(String(decoding: data, as: UTF8.self))
    }

    private static func benchmark(arguments: [String]) -> Int32 {
        guard let input = path(from: arguments, at: 2) else { return EXIT_FAILURE }
        do {
            let openStart = Date()
            let document = try CoveDocument(contentsOf: URL(fileURLWithPath: input))
            let openMilliseconds = Date().timeIntervalSince(openStart) * 1000
            let renderStart = Date()
            let image = try document.renderPage(at: 0, scale: 1, rotation: 0)
            let renderMilliseconds = Date().timeIntervalSince(renderStart) * 1000
            print("Document: \(document.pageCount) pages; open \(String(format: "%.1f", openMilliseconds)) ms; first render \(String(format: "%.1f", renderMilliseconds)) ms; \(image.width)×\(image.height) px.")
            return renderMilliseconds < 500 ? EXIT_SUCCESS : EXIT_FAILURE
        } catch {
            FileHandle.standardError.write(Data("Benchmark failed: \(error.localizedDescription)\n".utf8))
            return EXIT_FAILURE
        }
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        let bitmap = NSBitmapImageRep(cgImage: image)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "com.ankopala.cove.command-line", code: 1)
        }
        try data.write(to: url)
    }
}
