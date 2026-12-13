import AppKit
import CoveCore

final class CoveWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate {
    let coreDocument: CoveDocument

    private let documentURL: URL
    private let scheduler: CoveRenderScheduler
    private let searchSession: CoveSearchSession
    private let pageCache = CovePageCache()
    private let scrollView = CoveScrollView(frame: .zero)
    private let dropView = CoveDropView(frame: .zero)
    private let searchBar = CoveSearchBar(frame: .zero)
    private let outlineView = CoveOutlineView(frame: .zero)
    private let splitView = NSSplitView(frame: .zero)
    private var outlineItems: [CoveOutlineItem]?
    private var linksByPage: [Int: [CovePageLink]] = [:]
    private var pageBoundsByPage: [Int: CGRect] = [:]
    private var textSelection: CoveTextSelection?
    private var searchBarHeightConstraint: NSLayoutConstraint!
    private var searchDebounceWorkItem: DispatchWorkItem?
    private var searchResults: [CoveSearchMatch] = []
    private var searchMatchesByPage: [Int: [CoveSearchMatch]] = [:]
    private var selectedSearchIndex: Int?
    private var activeSearchGeneration: UInt = 0
    private var searchScannedPages = 0
    private var searchFinished = false
    private var lastSearchQuery = ""
    private var lastResultPopupUpdate = Date.distantPast
    private var isPinchPreviewing = false
    private var isApplyingZoom = false
    private var renderGeneration: UInt = 0
    private var zoom: CGFloat = 1
    private var rotation: Int = 0
    private var lastRequest: RequestSignature?

    var onOpenFile: ((URL) -> Void)?
    var onClose: ((CoveWindowController) -> Void)?

    private struct RequestSignature: Equatable {
        let pages: [Int]
        let zoom: CGFloat
        let rotation: Int
        let contentsScale: CGFloat
    }

    private struct ZoomAnchor {
        let pageIndex: Int
        let unitX: CGFloat
        let unitY: CGFloat
        let viewportOffset: CGPoint
    }

    init(documentURL: URL) throws {
        self.documentURL = documentURL
        let openedDocument = try CoveDocument(contentsOf: documentURL)
        coreDocument = openedDocument
        guard openedDocument.pageCount > 0 else {
            throw NSError(
                domain: "com.ankopala.cove.reader",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The document has no pages."]
            )
        }
        let sizes = try (0..<Int(openedDocument.pageCount)).map { index in
            var error: NSError?
            let size = openedDocument.pageSize(at: index, rotation: 0, error: &error)
            if let error { throw error }
            return size
        }
        scheduler = CoveRenderScheduler(documentURL: documentURL, workerCount: 2)
        searchSession = CoveSearchSession(documentURL: documentURL)

        let window = CoveWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 480, height: 360)
        window.center()
        super.init(window: window)
        window.delegate = self
        window.keyHandlerOwner = self

        dropView.openFile = { [weak self] url in
            self?.onOpenFile?(url)
        }
        scrollView.magnificationBeganHandler = { [weak self] in
            self?.beginPinchPreview()
        }
        scrollView.magnificationEndedHandler = { [weak self] event in
            guard let self else { return }
            let clipPoint = self.scrollView.contentView.convert(event.locationInWindow, from: nil)
            self.finishPinchPreview(at: clipPoint)
        }
        scrollView.copyHandler = { [weak self] in self?.copy(nil) }
        scrollView.selectAllHandler = { [weak self] in self?.selectAll(nil) }
        searchBar.isHidden = true
        searchBarHeightConstraint = searchBar.heightAnchor.constraint(equalToConstant: 0)
        searchBarHeightConstraint.isActive = true
        searchBar.searchField.delegate = self
        searchBar.searchField.target = self
        searchBar.searchField.action = #selector(searchFieldSubmitted(_:))
        searchBar.searchField.sendsWholeSearchString = true
        searchBar.searchField.sendsSearchStringImmediately = false
        searchBar.previousButton.target = self
        searchBar.previousButton.action = #selector(findPrevious(_:))
        searchBar.nextButton.target = self
        searchBar.nextButton.action = #selector(findNext(_:))
        searchBar.resultPopup.target = self
        searchBar.resultPopup.action = #selector(searchResultSelected(_:))

        dropView.addSubview(searchBar)
        dropView.addSubview(scrollView)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchBar.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            searchBar.topAnchor.constraint(equalTo: dropView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: dropView.bottomAnchor)
        ])
        outlineView.onSelect = { [weak self] item in
            self?.openOutlineItem(item)
        }
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.addSubview(outlineView)
        splitView.addSubview(dropView)
        outlineView.isHidden = true
        let contentBounds = window.contentLayoutRect
        window.contentView = splitView
        splitView.frame = contentBounds
        splitView.autoresizingMask = [.width, .height]

        scrollView.readingView.configure(basePageSizes: sizes)
        for pageView in scrollView.readingView.pageViews {
            pageView.linkProvider = { [weak self] pageIndex, point in
                self?.link(at: pageIndex, displayPoint: point)
            }
            pageView.linkHandler = { [weak self] link in
                self?.open(link: link)
            }
            pageView.selectionHandler = { [weak self] pageIndex, start, end, finished in
                self?.selectText(on: pageIndex, displayStart: start, displayEnd: end, finished: finished)
            }
            pageView.copyHandler = { [weak self] in self?.copy(nil) }
            pageView.selectAllHandler = { [weak self] in self?.selectAll(nil) }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(visibleRectChanged(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        updateWindowTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveWindowController is created programmatically")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        searchDebounceWorkItem?.cancel()
        searchSession.invalidate()
        scheduler.invalidate()
        coreDocument.close()
    }

    func start() {
        window?.layoutIfNeeded()
        fitWidth(nil)
    }

    private var contentsScale: CGFloat {
        window?.backingScaleFactor ?? 1
    }

    private func updateWindowTitle() {
        let page = currentPageIndex() + 1
        let total = Int(coreDocument.pageCount)
        window?.title = "\(documentURL.lastPathComponent) — \(page)/\(total) — \(Int(zoom * 100))%"
    }

    private func layoutDocument(scheduleRender: Bool = true) {
        guard let window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        scrollView.readingView.updateLayout(
            viewport: scrollView.contentView.bounds.size,
            zoom: zoom,
            rotation: rotation,
            contentsScale: contentsScale
        )
        updateHighlightOverlays()
        if scheduleRender, !isApplyingZoom {
            scheduleVisiblePages(force: false)
        }
    }

    @objc private func visibleRectChanged(_ notification: Notification) {
        guard !isApplyingZoom else { return }
        updateHighlightOverlays()
        scheduleVisiblePages(force: false)
    }

    private func scheduleVisiblePages(force: Bool) {
        guard !isPinchPreviewing else { return }
        guard scrollView.contentView.bounds.width > 0,
              scrollView.contentView.bounds.height > 0 else {
            return
        }

        let visibleRect = scrollView.readingView.visibleRect
        let visiblePages = scrollView.readingView.visiblePageIndices(in: visibleRect)
        guard !visiblePages.isEmpty else { return }

        let signature = RequestSignature(
            pages: visiblePages,
            zoom: zoom,
            rotation: rotation,
            contentsScale: contentsScale
        )
        guard force || signature != lastRequest else {
            updateWindowTitle()
            return
        }
        lastRequest = signature
        renderGeneration = scheduler.beginNewGeneration()
        let generation = renderGeneration
        let scale = contentsScale
        let visibleSet = Set(visiblePages)
        let pageCount = Int(coreDocument.pageCount)

        var retainedPages = Set<Int>()
        for page in visiblePages {
            let lower = max(0, page - 2)
            let upper = min(pageCount - 1, page + 2)
            retainedPages.formUnion(lower...upper)
        }

        // CALayer.contents also retains its CGImage. Drop images well outside
        // the prefetch window so layer ownership cannot grow without bound.
        for view in scrollView.readingView.pageViews {
            let retained = retainedPages.contains(view.pageIndex)
            view.setPlaceholderVisible(retained)
            if !retained, view.hasImage {
                view.setImage(nil, contentsScale: scale)
            }
        }

        let candidates = retainedPages.sorted { left, right in
            let leftVisible = visibleSet.contains(left)
            let rightVisible = visibleSet.contains(right)
            if leftVisible != rightVisible { return leftVisible }
            let leftFrame = scrollView.readingView.pageFrame(at: left)
            let rightFrame = scrollView.readingView.pageFrame(at: right)
            let leftDistance = abs(leftFrame.midY - visibleRect.midY)
            let rightDistance = abs(rightFrame.midY - visibleRect.midY)
            if leftDistance != rightDistance { return leftDistance < rightDistance }
            return left < right
        }

        for page in candidates {
            let key = CoveRenderKey(
                pageIndex: page,
                zoom: zoom,
                rotation: rotation,
                contentsScale: scale
            )
            if let cached = pageCache.image(for: key) {
                scrollView.readingView.setImage(cached, at: page, contentsScale: scale)
                continue
            }

            let frame = scrollView.readingView.pageFrame(at: page)
            let distance = Int(abs(frame.midY - visibleRect.midY))
            scheduler.requestPage(
                at: page,
                scale: zoom * scale,
                rotation: rotation,
                generation: generation,
                visiblePriority: visibleSet.contains(page),
                distance: distance
            ) { [weak self] pageIndex, completedGeneration, image, error in
                guard let self, completedGeneration == self.renderGeneration else {
                    return
                }
                if let image {
                    self.pageCache.insert(image, for: key)
                    let currentPages = self.scrollView.readingView.visiblePageIndices(
                        in: self.scrollView.readingView.visibleRect
                    )
                    if currentPages.contains(pageIndex) {
                        self.scrollView.readingView.setImage(
                            image,
                            at: pageIndex,
                            contentsScale: scale
                        )
                    }
                } else if let error {
                    NSLog("Cove failed to render page %ld: %@", pageIndex + 1, error.localizedDescription)
                }
            }
        }
        updateWindowTitle()
    }

    private func reloadImages() {
        // Keep old bitmaps on their layers until sharper replacements arrive.
        lastRequest = nil
        layoutDocument()
    }

    private func setZoom(_ newZoom: CGFloat) {
        let clip = scrollView.contentView
        applyZoom(newZoom, at: CGPoint(x: clip.bounds.midX, y: clip.bounds.midY))
    }

    private func beginPinchPreview() {
        isPinchPreviewing = true
    }

    private func finishPinchPreview(at clipPoint: CGPoint) {
        let target = zoom * scrollView.magnification
        applyZoom(target, at: clipPoint)
    }

    private func applyZoom(_ newZoom: CGFloat, at clipPoint: CGPoint) {
        let quantized = CoveZoom.quantized(newZoom)
        let zoomChanged = abs(quantized - zoom) > 0.0001
        let nativeMagnificationChanged = abs(scrollView.magnification - 1) > 0.0001
        isPinchPreviewing = false
        guard zoomChanged || nativeMagnificationChanged else { return }

        let anchor = makeZoomAnchor(at: clipPoint)
        isApplyingZoom = true
        scrollView.magnification = 1
        zoom = quantized
        if zoomChanged {
            lastRequest = nil
        }
        layoutDocument(scheduleRender: false)
        restoreZoomAnchor(anchor)
        isApplyingZoom = false
        scheduleVisiblePages(force: zoomChanged)
    }

    private func makeZoomAnchor(at clipPoint: CGPoint) -> ZoomAnchor {
        let clip = scrollView.contentView
        let documentPoint = scrollView.readingView.convert(clipPoint, from: clip)
        let pageViews = scrollView.readingView.pageViews
        let pageIndex = pageViews.first(where: { $0.frame.contains(documentPoint) })?.pageIndex
            ?? currentPageIndex()
        let pageFrame = scrollView.readingView.pageFrame(at: pageIndex)
        let unitX = pageFrame.width > 0
            ? min(1, max(0, (documentPoint.x - pageFrame.minX) / pageFrame.width))
            : 0.5
        let unitY = pageFrame.height > 0
            ? min(1, max(0, (documentPoint.y - pageFrame.minY) / pageFrame.height))
            : 0.5
        return ZoomAnchor(
            pageIndex: pageIndex,
            unitX: unitX,
            unitY: unitY,
            viewportOffset: CGPoint(
                x: (clipPoint.x - clip.bounds.origin.x) * scrollView.magnification,
                y: (clipPoint.y - clip.bounds.origin.y) * scrollView.magnification
            )
        )
    }

    private func restoreZoomAnchor(_ anchor: ZoomAnchor) {
        let pageFrame = scrollView.readingView.pageFrame(at: anchor.pageIndex)
        let documentPoint = CGPoint(
            x: pageFrame.minX + pageFrame.width * anchor.unitX,
            y: pageFrame.minY + pageFrame.height * anchor.unitY
        )
        let requestedOrigin = CGPoint(
            x: documentPoint.x - anchor.viewportOffset.x,
            y: documentPoint.y - anchor.viewportOffset.y
        )
        scroll(to: requestedOrigin)
    }

    @objc func zoomIn(_ sender: Any?) {
        setZoom(zoom * 1.25)
    }

    @objc func zoomOut(_ sender: Any?) {
        setZoom(zoom / 1.25)
    }

    @objc func actualSize(_ sender: Any?) {
        setZoom(1)
    }

    @objc func fitWidth(_ sender: Any?) {
        guard scrollView.readingView.pageViews.isEmpty == false else { return }
        let size = scrollView.readingView.pageSize(at: 0)
        let available = scrollView.contentView.bounds.width - scrollView.readingView.margin * 2
        guard available > 0, size.width > 0 else { return }
        setZoom(available / size.width)
        layoutDocument()
    }

    @objc func fitPage(_ sender: Any?) {
        guard scrollView.readingView.pageViews.isEmpty == false else { return }
        let size = scrollView.readingView.pageSize(at: 0)
        let viewport = scrollView.contentView.bounds.size
        let availableWidth = viewport.width - scrollView.readingView.margin * 2
        let availableHeight = viewport.height - scrollView.readingView.margin * 2
        guard availableWidth > 0, availableHeight > 0, size.width > 0, size.height > 0 else { return }
        setZoom(min(availableWidth / size.width, availableHeight / size.height))
        layoutDocument()
    }

    @objc func rotateLeft(_ sender: Any?) {
        let page = currentPageIndex()
        rotation = (rotation + 270) % 360
        reloadImages()
        scrollToPage(page)
    }

    @objc func rotateRight(_ sender: Any?) {
        let page = currentPageIndex()
        rotation = (rotation + 90) % 360
        reloadImages()
        scrollToPage(page)
    }

    private func currentPageIndex() -> Int {
        let visibleRect = scrollView.readingView.visibleRect
        return scrollView.readingView.pageViews.max { left, right in
            let leftIntersection = left.frame.intersection(visibleRect)
            let rightIntersection = right.frame.intersection(visibleRect)
            let leftArea = leftIntersection.isNull ? 0 : leftIntersection.width * leftIntersection.height
            let rightArea = rightIntersection.isNull ? 0 : rightIntersection.width * rightIntersection.height
            return leftArea < rightArea
        }?.pageIndex ?? 0
    }

    private func scroll(to y: CGFloat) {
        scroll(to: CGPoint(x: scrollView.contentView.bounds.origin.x, y: y))
    }

    private func scroll(to point: CGPoint) {
        let clip = scrollView.contentView
        let maxX = max(0, scrollView.readingView.frame.width - clip.bounds.width)
        let maxY = max(0, scrollView.readingView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(
            x: min(maxX, max(0, point.x)),
            y: min(maxY, max(0, point.y))
        ))
        scrollView.reflectScrolledClipView(clip)
    }

    func scrollByScreen(_ direction: Int) {
        let clip = scrollView.contentView
        scroll(to: clip.bounds.origin.y + CGFloat(direction) * clip.bounds.height * 0.85)
    }

    func scrollBySmall(_ direction: Int) {
        let clip = scrollView.contentView
        scroll(to: clip.bounds.origin.y + CGFloat(direction * 40))
    }

    func scrollToRelativePage(_ offset: Int) {
        scrollToPage(currentPageIndex() + offset)
    }

    func scrollToPage(_ index: Int) {
        let clamped = min(Int(coreDocument.pageCount) - 1, max(0, index))
        let frame = scrollView.readingView.pageFrame(at: clamped)
        scroll(to: frame.minY - scrollView.readingView.margin)
        scheduleVisiblePages(force: false)
        updateWindowTitle()
    }

    @objc func toggleOutline(_ sender: Any?) {
        if outlineItems == nil {
            do {
                outlineItems = try coreDocument.outline()
                outlineView.configure(items: outlineItems ?? [])
            } catch {
                outlineItems = []
                outlineView.configure(items: [])
                NSLog("Cove failed to load outline: %@", error.localizedDescription)
            }
        }
        let showing = outlineView.isHidden
        outlineView.isHidden = !showing
        if showing {
            splitView.setPosition(240, ofDividerAt: 0)
        }
        window?.layoutIfNeeded()
    }

    private func pageBounds(for pageIndex: Int) -> CGRect? {
        if let cached = pageBoundsByPage[pageIndex] { return cached }
        do {
            var error: NSError?
            let bounds = coreDocument.pageBounds(at: pageIndex, error: &error)
            if let error { throw error }
            pageBoundsByPage[pageIndex] = bounds
            return bounds
        } catch {
            NSLog("Cove failed to read page %ld bounds: %@", pageIndex + 1, error.localizedDescription)
            return nil
        }
    }

    private func loadLinksIfNeeded() {
        let visiblePages = scrollView.readingView.visiblePageIndices(in: scrollView.readingView.visibleRect)
        for pageIndex in visiblePages where linksByPage[pageIndex] == nil {
            do {
                linksByPage[pageIndex] = try coreDocument.linksOnPage(at: pageIndex)
            } catch {
                linksByPage[pageIndex] = []
                NSLog("Cove failed to load links on page %ld: %@", pageIndex + 1, error.localizedDescription)
            }
        }
    }

    private func link(at pageIndex: Int, displayPoint: CGPoint) -> CovePageLink? {
        guard let links = linksByPage[pageIndex] else { return nil }
        for link in links {
            let rect = CoveSearchGeometry.displayRect(
                forPageRect: link.bounds,
                pageBounds: link.pageBounds,
                rotation: rotation,
                scale: zoom
            ).insetBy(dx: -2, dy: -2)
            if rect.contains(displayPoint) { return link }
        }
        return nil
    }

    private func open(link: CovePageLink) {
        if link.isExternal {
            openExternal(uri: link.uri)
            return
        }
        navigate(to: link.uri)
    }

    private func openOutlineItem(_ item: CoveOutlineItem) {
        if let url = URL(string: item.uri),
           let scheme = url.scheme?.lowercased(),
           ["https", "http", "mailto"].contains(scheme) {
            openExternal(uri: item.uri)
        } else {
            navigate(to: item.uri)
        }
    }

    private func openExternal(uri: String) {
        guard let url = URL(string: uri),
              let scheme = url.scheme?.lowercased(),
              ["https", "http", "mailto"].contains(scheme) else {
            NSLog("Cove ignored unsupported external link: %@", uri)
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func navigate(to uri: String) {
        do {
            let destination = try coreDocument.resolveLinkDestination(uri)
            if destination.isExternal {
                openExternal(uri: uri)
                return
            }
            let pageIndex = destination.pageIndex
            guard pageIndex >= 0, pageIndex < coreDocument.pageCount else { return }
            clearTextSelection()
            guard destination.hasPosition, let bounds = pageBounds(for: pageIndex) else {
                scrollToPage(pageIndex)
                return
            }
            let point = CoveSearchGeometry.displayPoint(
                forPagePoint: destination.point,
                pageBounds: bounds,
                rotation: rotation,
                scale: zoom
            )
            let frame = scrollView.readingView.pageFrame(at: pageIndex)
            let viewport = scrollView.contentView.bounds.size
            scroll(to: CGPoint(
                x: frame.minX + point.x - viewport.width * 0.3,
                y: frame.minY + point.y - viewport.height * 0.25
            ))
            scheduleVisiblePages(force: false)
            updateWindowTitle()
        } catch {
            NSLog("Cove failed to navigate to %@: %@", uri, error.localizedDescription)
        }
    }

    private func selectText(
        on pageIndex: Int,
        displayStart: CGPoint,
        displayEnd: CGPoint,
        finished: Bool
    ) {
        guard let bounds = pageBounds(for: pageIndex) else { return }
        let start = CoveSearchGeometry.pagePoint(
            fromDisplayPoint: displayStart,
            pageBounds: bounds,
            rotation: rotation,
            scale: zoom
        )
        let end = CoveSearchGeometry.pagePoint(
            fromDisplayPoint: displayEnd,
            pageBounds: bounds,
            rotation: rotation,
            scale: zoom
        )
        do {
            let selection = try coreDocument.selectText(at: pageIndex, from: start, to: end)
            clearTextSelection()
            if !selection.quads.isEmpty {
                textSelection = selection
            }
            updateTextSelectionOverlay()
        } catch {
            if finished {
                NSLog("Cove text selection failed: %@", error.localizedDescription)
            }
        }
    }

    private func clearTextSelection() {
        guard let selection = textSelection else { return }
        textSelection = nil
        scrollView.readingView.setTextSelection(
            nil,
            at: selection.pageIndex,
            zoom: zoom,
            rotation: rotation
        )
    }

    private func updateTextSelectionOverlay() {
        guard let selection = textSelection else { return }
        scrollView.readingView.setTextSelection(
            selection,
            at: selection.pageIndex,
            zoom: zoom,
            rotation: rotation
        )
    }

    override func selectAll(_ sender: Any?) {
        let pageIndex = currentPageIndex()
        guard let bounds = pageBounds(for: pageIndex) else { return }
        do {
            let selection = try coreDocument.selectText(
                at: pageIndex,
                from: CGPoint(x: bounds.minX, y: bounds.minY),
                to: CGPoint(x: bounds.maxX, y: bounds.maxY)
            )
            clearTextSelection()
            textSelection = selection
            updateTextSelectionOverlay()
        } catch {
            NSLog("Cove could not select page text: %@", error.localizedDescription)
        }
    }

    @objc func copy(_ sender: Any?) {
        guard let text = textSelection?.text, !text.isEmpty else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    @objc func showSearch(_ sender: Any?) {
        searchBarHeightConstraint.constant = 44
        searchBar.isHidden = false
        window?.layoutIfNeeded()
        window?.makeFirstResponder(searchBar.searchField)
        searchBar.searchField.selectText(nil)
        updateSearchStatus()
    }

    @objc func hideSearch(_ sender: Any?) {
        searchDebounceWorkItem?.cancel()
        searchSession.cancel()
        activeSearchGeneration = 0
        lastSearchQuery = ""
        resetSearchResults()
        searchBar.statusLabel.stringValue = ""
        searchBarHeightConstraint.constant = 0
        searchBar.isHidden = true
        window?.makeFirstResponder(scrollView)
    }

    @objc private func searchFieldSubmitted(_ sender: Any?) {
        let query = searchBar.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if query == lastSearchQuery, !searchFinished {
            return
        }
        if query == lastSearchQuery, !searchResults.isEmpty {
            findNext(sender)
        } else {
            startSearch()
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard notification.object as? NSSearchField === searchBar.searchField else { return }
        searchDebounceWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.startSearch()
        }
        searchDebounceWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    }

    func control(
        _ control: NSControl,
        textView: NSTextView,
        doCommandBy commandSelector: Selector
    ) -> Bool {
        guard control === searchBar.searchField,
              commandSelector == #selector(NSResponder.cancelOperation(_:)) else {
            return false
        }
        hideSearch(nil)
        return true
    }

    @objc func findNext(_ sender: Any?) {
        guard !searchBar.isHidden else {
            showSearch(sender)
            return
        }
        guard !searchResults.isEmpty else {
            if lastSearchQuery.isEmpty || searchFinished {
                startSearch()
            }
            return
        }
        selectSearchResult(at: (selectedSearchIndex ?? -1) + 1, scrollIntoView: true)
    }

    @objc func findPrevious(_ sender: Any?) {
        guard !searchBar.isHidden else {
            showSearch(sender)
            return
        }
        guard !searchResults.isEmpty else {
            if lastSearchQuery.isEmpty || searchFinished {
                startSearch()
            }
            return
        }
        selectSearchResult(at: (selectedSearchIndex ?? 1) - 1, scrollIntoView: true)
    }

    @objc private func searchResultSelected(_ sender: NSPopUpButton) {
        guard let index = sender.selectedItem?.representedObject as? Int else { return }
        selectSearchResult(at: index, scrollIntoView: true)
    }

    private func startSearch() {
        searchDebounceWorkItem?.cancel()
        let query = searchBar.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            searchSession.cancel()
            activeSearchGeneration = 0
            lastSearchQuery = ""
            resetSearchResults()
            searchBar.statusLabel.stringValue = ""
            return
        }

        lastSearchQuery = query
        resetSearchResults()
        searchBar.statusLabel.stringValue = "Searching 0/\(coreDocument.pageCount)…"
        let generation = searchSession.search(for: query, pageProgress: {
            [weak self] generation, pageIndex, matches in
            self?.handleSearchProgress(generation: generation, pageIndex: pageIndex, matches: matches)
        }, completion: { [weak self] generation, scannedPages, matchCount, error in
            self?.handleSearchCompletion(
                generation: generation,
                scannedPages: scannedPages,
                matchCount: matchCount,
                error: error
            )
        })
        activeSearchGeneration = generation
    }

    private func handleSearchProgress(
        generation: UInt,
        pageIndex: Int,
        matches: [CoveSearchMatch]
    ) {
        guard generation == activeSearchGeneration else { return }
        searchScannedPages = max(searchScannedPages, pageIndex + 1)
        if !matches.isEmpty {
            let hadNoResults = searchResults.isEmpty
            searchResults.append(contentsOf: matches)
            searchMatchesByPage[pageIndex, default: []].append(contentsOf: matches)
            if hadNoResults || Date().timeIntervalSince(lastResultPopupUpdate) >= 0.2 {
                rebuildResultPopup()
            }
            if hadNoResults {
                selectSearchResult(at: 0, scrollIntoView: true)
            }
        }
        updateHighlightOverlays()
        updateSearchStatus()
    }

    private func handleSearchCompletion(
        generation: UInt,
        scannedPages: Int,
        matchCount: Int,
        error: Error?
    ) {
        guard generation == activeSearchGeneration else { return }
        searchScannedPages = scannedPages
        searchFinished = true
        rebuildResultPopup()
        updateSearchStatus()
        if let error {
            searchBar.statusLabel.stringValue = "Search failed"
            NSLog("Cove search failed: %@", error.localizedDescription)
        }
    }

    private func resetSearchResults() {
        searchResults.removeAll()
        searchMatchesByPage.removeAll()
        selectedSearchIndex = nil
        searchScannedPages = 0
        searchFinished = false
        rebuildResultPopup()
        updateHighlightOverlays()
    }

    private func rebuildResultPopup() {
        lastResultPopupUpdate = Date()
        searchBar.resultPopup.removeAllItems()
        for (index, match) in searchResults.enumerated() {
            searchBar.resultPopup.addItem(withTitle: "\(index + 1). Page \(match.pageIndex + 1)")
            searchBar.resultPopup.item(at: index)?.representedObject = index
        }
        if let selectedSearchIndex, searchResults.indices.contains(selectedSearchIndex) {
            searchBar.resultPopup.selectItem(at: selectedSearchIndex)
        }
        let enabled = !searchResults.isEmpty
        searchBar.resultPopup.isEnabled = enabled
        searchBar.previousButton.isEnabled = enabled
        searchBar.nextButton.isEnabled = enabled
    }

    private func updateSearchStatus() {
        guard activeSearchGeneration != 0 || !lastSearchQuery.isEmpty else {
            searchBar.statusLabel.stringValue = ""
            return
        }
        if searchFinished {
            searchBar.statusLabel.stringValue = searchResults.isEmpty
                ? "No matches"
                : "\(searchResults.count) match\(searchResults.count == 1 ? "" : "es")"
        } else {
            searchBar.statusLabel.stringValue = "Searching \(searchScannedPages)/\(coreDocument.pageCount) · \(searchResults.count)"
        }
    }

    private var selectedSearchMatch: CoveSearchMatch? {
        guard let selectedSearchIndex, searchResults.indices.contains(selectedSearchIndex) else {
            return nil
        }
        return searchResults[selectedSearchIndex]
    }

    private func selectSearchResult(at index: Int, scrollIntoView: Bool) {
        guard !searchResults.isEmpty else { return }
        selectedSearchIndex = (index % searchResults.count + searchResults.count) % searchResults.count
        rebuildResultPopup()
        updateHighlightOverlays()
        updateSearchStatus()

        guard scrollIntoView, let match = selectedSearchMatch else { return }
        let pageFrame = scrollView.readingView.pageFrame(at: match.pageIndex)
        let matchBounds = CoveSearchGeometry.displayBounds(for: match, rotation: rotation, scale: zoom)
        let viewportHeight = scrollView.contentView.bounds.height
        scroll(to: pageFrame.minY + matchBounds.minY - viewportHeight * 0.35)
        scheduleVisiblePages(force: false)
        updateHighlightOverlays()
    }

    private func updateHighlightOverlays() {
        loadLinksIfNeeded()
        updateTextSelectionOverlay()
        let visibleRect = scrollView.readingView.visibleRect
        for view in scrollView.readingView.pageViews {
            let matches = view.frame.intersects(visibleRect)
                ? searchMatchesByPage[view.pageIndex] ?? []
                : []
            scrollView.readingView.setHighlights(
                matches,
                at: view.pageIndex,
                selected: selectedSearchMatch,
                zoom: zoom,
                rotation: rotation
            )
        }
    }

    // Internal hooks used by the explicit reader regression tests.
    var zoomForTesting: CGFloat { zoom }
    var nativeMagnificationForTesting: CGFloat { scrollView.magnification }
    var renderGenerationForTesting: UInt { renderGeneration }
    var hasVisiblePageImageForTesting: Bool {
        scrollView.readingView.pageViews.contains {
            $0.frame.intersects(scrollView.readingView.visibleRect) && $0.hasImage
        }
    }

    func beginPinchPreviewForTesting() {
        beginPinchPreview()
    }

    func updatePinchPreviewForTesting(_ magnification: CGFloat) {
        scrollView.magnification = magnification
    }

    func endPinchPreviewForTesting() {
        let clip = scrollView.contentView
        finishPinchPreview(at: CGPoint(x: clip.bounds.midX, y: clip.bounds.midY))
    }

    func zoomAnchorForTesting() -> (pageIndex: Int, unitX: CGFloat, unitY: CGFloat) {
        let clip = scrollView.contentView
        let anchor = makeZoomAnchor(at: CGPoint(x: clip.bounds.midX, y: clip.bounds.midY))
        return (anchor.pageIndex, anchor.unitX, anchor.unitY)
    }

    func performSearchForTesting(_ query: String) {
        showSearch(nil)
        searchBar.searchField.stringValue = query
        startSearch()
    }

    var isSearchFinishedForTesting: Bool { searchFinished }
    var searchResultCountForTesting: Int { searchResults.count }
    var selectedSearchPageForTesting: Int? { selectedSearchMatch?.pageIndex }
    var currentPageForTesting: Int { currentPageIndex() }
    var outlineVisibleForTesting: Bool { !outlineView.isHidden }
    var selectedTextForTesting: String { textSelection?.text ?? "" }
    var selectionQuadCountForTesting: Int { textSelection?.quads.count ?? 0 }

    func openFirstOutlineDestinationForTesting() -> Bool {
        toggleOutline(nil)
        func firstDestination(in items: [CoveOutlineItem]) -> CoveOutlineItem? {
            for item in items {
                if item.pageIndex > 0 { return item }
                if let child = firstDestination(in: item.children) { return child }
            }
            return nil
        }
        guard let item = firstDestination(in: outlineItems ?? []) else { return false }
        openOutlineItem(item)
        return true
    }

    func openFirstInternalLinkForTesting() -> Bool {
        loadLinksIfNeeded()
        guard let link = linksByPage.values.flatMap({ $0 }).first(where: { !$0.isExternal }) else {
            return false
        }
        open(link: link)
        return true
    }

    func hitTestFirstInternalLinkForTesting() -> Bool {
        loadLinksIfNeeded()
        guard let link = linksByPage.values.flatMap({ $0 }).first(where: { !$0.isExternal }) else {
            return false
        }
        let rect = CoveSearchGeometry.displayRect(
            forPageRect: link.bounds,
            pageBounds: link.pageBounds,
            rotation: rotation,
            scale: zoom
        )
        return self.link(at: link.pageIndex, displayPoint: CGPoint(x: rect.midX, y: rect.midY))?.uri == link.uri
    }

    func selectTextForTesting(displayStart: CGPoint, displayEnd: CGPoint) {
        selectText(on: currentPageIndex(), displayStart: displayStart, displayEnd: displayEnd, finished: true)
    }

    func selectFirstMatchForTesting(_ query: String) -> Bool {
        let pageIndex = currentPageIndex()
        do {
            let matches = try coreDocument.searchPage(at: pageIndex, query: query)
            guard let match = matches.first, let quad = match.quads.first else { return false }
            let rawStart = CGPoint(
                x: (quad.upperLeft.x + quad.lowerLeft.x) / 2,
                y: (quad.upperLeft.y + quad.lowerLeft.y) / 2
            )
            let rawEnd = CGPoint(
                x: (quad.upperRight.x + quad.lowerRight.x) / 2,
                y: (quad.upperRight.y + quad.lowerRight.y) / 2
            )
            let start = CoveSearchGeometry.displayPoint(
                forPagePoint: rawStart,
                pageBounds: match.pageBounds,
                rotation: rotation,
                scale: zoom
            )
            let end = CoveSearchGeometry.displayPoint(
                forPagePoint: rawEnd,
                pageBounds: match.pageBounds,
                rotation: rotation,
                scale: zoom
            )
            selectText(on: pageIndex, displayStart: start, displayEnd: end, finished: true)
            return true
        } catch {
            return false
        }
    }

    func windowDidResize(_ notification: Notification) {
        layoutDocument()
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        reloadImages()
    }

    func windowWillClose(_ notification: Notification) {
        searchDebounceWorkItem?.cancel()
        searchSession.invalidate()
        scheduler.invalidate()
        onClose?(self)
    }
}
