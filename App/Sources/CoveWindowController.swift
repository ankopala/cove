import AppKit
import CoveCore

extension CoveReadingPosition {
    func anchored(in document: CoveDocument, pageHeight: CGFloat) -> Self {
        guard pageHeight > 0, isValid(pageCount: document.pageCount) else { return self }
        let rect = (crop ?? .off).contentsRect
        let fraction: CGFloat
        switch rotation {
        case 90: fraction = 1 - centerX
        case 180: fraction = 1 - topY
        case 270: fraction = centerX
        default: fraction = topY
        }
        let target = document.epubAnchor(page: page, y: (rect.minY + rect.height * fraction) * pageHeight)
        guard target.chapter >= 0 else { return self }
        var result = self
        result.epubAnchor = EPUBAnchor(chapter: target.chapter, offset: target.offset,
                                       baseline: target.baseline / pageHeight)
        return result
    }

    func resolved(in document: CoveDocument, pageHeight: (Int) -> CGFloat) -> Self {
        guard let anchor = epubAnchor else { return self }
        let target = document.resolveEPUB(chapter: anchor.chapter, offset: anchor.offset)
        guard target.chapter >= 0 else { return self }
        let height = pageHeight(target.page)
        guard height > 0 else { return self }
        return relocating(to: target.page, baseline: target.baseline / height)
    }
}

final class CoveWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate, NSMenuItemValidation {
    private(set) var coreDocument: CoveDocument

    let documentURL: URL
    private var navigation = CoveNavigationHistory()
    private let history: CoveReadingHistory?
    private(set) var bookmarks: [Int: [CoveBookmarkLocation]]?
    private var preferences = CovePreferences()
    private var scheduler: CoveRenderScheduler
    private var searchSession: CoveSearchSession
    private let pageCache = CovePageCache()
    private let scrollView = CoveScrollView(frame: .zero)
    private let dropView = CoveDropView(frame: .zero)
    private let statusBar = CoveStatusBar(frame: .zero)
    private lazy var statusHeight = statusBar.heightAnchor.constraint(equalToConstant: 26)
    private var started = false
    private let searchBar = CoveSearchBar(frame: .zero)
    private let sidebar = NSView(frame: .zero)
    private var thumbnails: CoveThumbnailView?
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
    private var scrollToFirstHit = true
    private var lastSearchQuery = ""
    private var lastResultPopupUpdate = Date.distantPast
    private var autoScroll = CoveAutoScroll()
    private var scrollTimer: Timer?
    private var pinchAnchor: CoveZoomAnchor?
    private var isPinchPreviewing: Bool { pinchAnchor != nil }
    private var isApplyingZoom = false
    private var renderGeneration: UInt = 0
    private var mode: CovePageLayout = .continuous
    private var focusedPage = 0
    private var presentation: CovePresentationView?
    private var zoom: CGFloat = 1
    private var rotation: Int = 0
    private var isLayingOut = false
    private var lastRequest: RequestSignature?

    var onNewTab: (() -> Void)?
    var onOpenFile: ((URL) -> Void)?
    var onClose: ((CoveWindowController) -> Void)?

    private struct RequestSignature: Equatable {
        let pages: [Int]
        let zoom: CGFloat
        let rotation: Int
        let contentsScale: CGFloat
    }

    private let reflow = CoveEPUBReflow()
    private var desiredLayout = CoveDefaultReflowLayout
    private var lastViewportSize: CGSize = .zero
    private var pageSizing = CoveEPUBPageSize.adaptiveWidth
    private var appliedSizing = CoveEPUBPageSize.adaptiveWidth

    init(documentURL: URL, history: CoveReadingHistory?) throws {
        self.history = history
        self.documentURL = documentURL
        let pagination = try CovePagination(url: documentURL)
        let openedDocument = pagination.document
        coreDocument = openedDocument
        let sizes = pagination.sizes
        scheduler = CoveRenderScheduler(documentURL: documentURL, workerCount: 2,
                                        reflowLayout: openedDocument.reflowLayout)
        searchSession = CoveSearchSession(documentURL: documentURL, reflowLayout: openedDocument.reflowLayout)

        let window = CoveWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingIdentifier = "CoveReader"
        window.tab.title = documentURL.lastPathComponent
        window.tab.toolTip = documentURL.path
        window.isRestorable = false
        window.minSize = NSSize(width: 480, height: 360)
        window.center()
        super.init(window: window)
        window.delegate = self
        window.keyHandlerOwner = self

        dropView.openFile = { [weak self] url in
            self?.onOpenFile?(url)
        }
        scrollView.pinchHandler = { [weak self] phase, delta, point in
            self?.handlePinch(phase: phase, delta: delta, at: point)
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
        dropView.addSubview(statusBar)
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            searchBar.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            searchBar.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            searchBar.topAnchor.constraint(equalTo: dropView.topAnchor),
            scrollView.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
            scrollView.bottomAnchor.constraint(equalTo: statusBar.topAnchor),
            statusBar.leadingAnchor.constraint(equalTo: dropView.leadingAnchor),
            statusBar.trailingAnchor.constraint(equalTo: dropView.trailingAnchor),
            statusBar.bottomAnchor.constraint(equalTo: dropView.bottomAnchor),
            statusHeight
        ])
        outlineView.onSelect = { [weak self] item in
            self?.openOutlineItem(item)
        }
        splitView.isVertical = true
        splitView.dividerStyle = .thin
        splitView.addSubview(sidebar)
        splitView.addSubview(dropView)
        sidebar.isHidden = true
        let contentBounds = window.contentLayoutRect
        window.contentView = splitView
        splitView.frame = contentBounds
        splitView.autoresizingMask = [.width, .height]

        scrollView.turnPage = { [weak self] direction in
            guard let self, self.mode != .continuous else { return false }
            let origin = self.focusedPage
            self.scrollByScreen(direction)
            return self.focusedPage != origin
        }
        scrollView.readingView.configure(basePageSizes: sizes)
        scrollView.readingView.configurePage = { [weak self] pageView in
            pageView.nightReading = self?.preferences.nightReading ?? false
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
        if isEPUB {
            reflow.activityChanged = { [weak self] in self?.updateWindowTitle() }
            scrollView.contentView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged(_:)),
                                                   name: NSView.frameDidChangeNotification, object: scrollView.contentView)
        }
        updateWindowTitle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveWindowController is created programmatically")
    }

    deinit {
        scrollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        searchDebounceWorkItem?.cancel()
        searchSession.invalidate()
        scheduler.invalidate()
        coreDocument.close()
    }

    override func newWindowForTab(_ sender: Any?) {
        onNewTab?()
    }

    func applyPreferences(_ value: CovePreferences) {
        let previous = preferences
        preferences = value
        scrollView.backgroundColor = value.nightReading ? NSColor(white: 0.09, alpha: 1) : value.background.color
        if previous.nightReading != value.nightReading {
            for page in scrollView.readingView.pageViews { page.nightReading = value.nightReading }
        }
        guard previous.showStatusBar != value.showStatusBar else { return }
        stopAutoScroll()
        let saved = started ? readingPosition : nil
        statusHeight.constant = value.showStatusBar ? 26 : 0
        statusBar.isHidden = !value.showStatusBar
        guard let saved else { return }
        restoreAfterResize(saved)
    }

    private func restoreAfterResize(_ saved: CoveReadingPosition) {
        isApplyingZoom = true
        layoutDocument(scheduleRender: false)
        let frame = scrollView.readingView.pageFrame(at: saved.page)
        scroll(to: saved.origin(in: frame, viewportWidth: scrollView.contentView.bounds.width))
        isApplyingZoom = false
        scheduleVisiblePages(force: false)
        updateWindowTitle()
    }

    func reloadBookmarks() {
        guard let history else { return }
        do {
            let marks = try history.bookmarks(for: documentURL, pageCount: coreDocument.pageCount,
                                              resolve: resolvePosition)
            bookmarks = Dictionary(grouping: marks, by: { $0.position.page })
        } catch {
            bookmarks = nil
            NSLog("Cove could not load bookmarks: %@", error.localizedDescription)
        }
        updateWindowTitle()
    }

    func start() {
        defer {
            started = true
            fitEPUBToViewport()
        }
        reloadBookmarks()
        mode = preferences.layout == .facing && coreDocument.epubProgressionRTL ? .facingRTL : preferences.layout
        window?.makeFirstResponder(scrollView)
        window?.layoutIfNeeded()
        guard preferences.rememberPositions,
              let saved = history?.position(for: documentURL, pageCount: Int(coreDocument.pageCount), resolve: resolvePosition) else {
            zoom = fitScale(preferences.zoom, page: 0)
            layoutDocument()
            return
        }
        if isEPUB {
            if let rule = saved.epubPageSize, rule.fixedSize != nil || rule == .adaptivePage {
                pageSizing = rule
            }
            desiredLayout = desiredLayout.restoringTypography(saved.epubTypography)
        }
        restorePosition(saved)
    }

    func jumpToBookmark(_ saved: CoveReadingPosition) {
        let source = readingPosition
        restorePosition(saved)
        navigation.record(from: source, to: readingPosition)
    }

    private func restorePosition(_ saved: CoveReadingPosition, focusReader: Bool = true) {
        guard saved.isValid(pageCount: Int(coreDocument.pageCount)) else { return }
        stopAutoScroll()
        clearTextSelection()
        if focusReader { window?.makeFirstResponder(scrollView) }
        lastRequest = nil
        isApplyingZoom = true
        mode = saved.layout ?? .continuous
        scrollView.readingView.crop = saved.crop ?? .off
        updateSearchStatus()
        focusedPage = saved.page
        rotation = saved.rotation
        zoom = saved.zoom
        layoutDocument(scheduleRender: false)
        let frame = scrollView.readingView.pageFrame(at: saved.page)
        scroll(to: saved.origin(in: frame, viewportWidth: scrollView.contentView.bounds.width))
        isApplyingZoom = false
        scheduleVisiblePages(force: true)
        if focusReader { fitEPUBToViewport() }
    }

    var readingPosition: CoveReadingPosition {
        // A background tab can have an empty visibleRect even though its
        // scroll view still knows exactly where the reader stopped.
        let viewport = scrollView.contentView.bounds
        let page = currentPageIndex(in: viewport)
        let frame = scrollView.readingView.pageFrame(at: page)
        return CoveReadingPosition(page: page, zoom: zoom, rotation: rotation,
                                   frame: frame, viewport: viewport, layout: mode, crop: scrollView.readingView.crop)
    }

    // Legacy bookmarks always describe A5 at 11 pt. Capture them before
    // leaving that layout, without rewriting the user's file on a size change.
    private var legacyAnchors: [(original: CoveReadingPosition, anchored: CoveReadingPosition)] = []

    private func resolvePosition(_ position: CoveReadingPosition) -> CoveReadingPosition {
        let source = legacyAnchors.first { $0.original == position }?.anchored ?? position
        return source.resolved(in: coreDocument) { scrollView.readingView.basePageSizes[$0].height }
    }

    // Keep chapter scans off the scroll and resize paths.
    var persistentPosition: CoveReadingPosition {
        var position = anchorCurrentLayout(readingPosition)
        if isEPUB {
            position.epubPageSize = pageSizing
            position.epubTypography = desiredLayout.savedTypography
        }
        return position
    }

    func upgradeLegacyBookmark(_ position: CoveReadingPosition) -> CoveReadingPosition {
        if let saved = legacyAnchors.first(where: { $0.original == position }) { return saved.anchored }
        return usesDefaultLayout ? anchorCurrentLayout(position) : position
    }

    private func anchorCurrentLayout(_ position: CoveReadingPosition) -> CoveReadingPosition {
        let sizes = scrollView.readingView.basePageSizes
        guard documentURL.pathExtension.lowercased() == "epub", position.epubAnchor == nil,
              sizes.indices.contains(position.page) else { return position }
        return position.anchored(in: coreDocument, pageHeight: sizes[position.page].height)
    }

    func saveReadingPosition() {
        guard preferences.rememberPositions else { return }
        do {
            try history?.save(persistentPosition, for: documentURL)
        } catch {
            NSLog("Cove could not save reading position: %@", error.localizedDescription)
        }
    }

    private var contentsScale: CGFloat {
        window?.backingScaleFactor ?? 1
    }

    private func updateWindowTitle() {
        let total = Int(coreDocument.pageCount)
        let range = mode.pages(at: focusedPage, count: total)
        let current = currentPageIndex()
        thumbnails?.follow(page: current, rotation: rotation)
        let pageNumber = mode.isSpread && range.count == 2
            ? "\(range.lowerBound + 1)–\(range.upperBound)" : String(current + 1)
        let page = bookmarks?[current] == nil ? pageNumber : "★ " + pageNumber
        let percent = Int((zoom * 100).rounded())
        let name = documentURL.lastPathComponent
        let speed = scrollTimer == nil ? nil : autoScroll.speed.rawValue
        let activity = reflow.isReflowing ? "Reflowing…" : nil
        let suffix = activity.map { " — " + $0 } ?? speed.map { " — Auto · \($0) pt/s" } ?? ""
        let title = preferences.showStatusBar ? name : "\(name) — \(page)/\(total) — \(percent)%" + suffix
        if window?.title != title { window?.title = title }
        if preferences.showStatusBar {
            statusBar.update(layout: mode, page: page, total: total, percent: percent, speed: speed,
                             notice: coreDocument.epubReadingNotice, activity: activity)
        }
    }

    private func layoutDocument(scheduleRender: Bool = true) {
        guard let window, !isLayingOut else { return }
        isLayingOut = true
        window.contentView?.layoutSubtreeIfNeeded()
        scrollView.readingView.updateLayout(
            viewport: scrollView.contentView.bounds.size,
            zoom: zoom,
            rotation: rotation,
            contentsScale: contentsScale, mode: mode, page: focusedPage
        )
        isLayingOut = false
        if scheduleRender, !isApplyingZoom {
            scheduleVisiblePages(force: false)
        }
    }

    @objc private func visibleRectChanged(_ notification: Notification) {
        guard !isApplyingZoom, !isLayingOut else { return }
        scheduleVisiblePages(force: false)
    }

    private func scheduleVisiblePages(force: Bool) {
        guard !isPinchPreviewing, presentation == nil else { return }
        guard scrollView.contentView.bounds.width > 0,
              scrollView.contentView.bounds.height > 0 else {
            return
        }

        let visibleRect = scrollView.readingView.visibleRect
        let visiblePages = scrollView.readingView.visiblePageIndices(in: visibleRect)
        guard !visiblePages.isEmpty else { return }

        // Only bitmap resolution is bucketed. Page geometry always uses the
        // exact display scale, including the first frame of the next gesture.
        let renderZoom = CoveZoom.quantized(zoom)
        let signature = RequestSignature(
            pages: visiblePages,
            zoom: renderZoom,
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

        let retainedPages = CovePageIndex.prefetch(visiblePages, count: pageCount)
        scrollView.readingView.mount(retainedPages, contentsScale: scale)
        linksByPage = linksByPage.filter { retainedPages.contains($0.key) }
        pageBoundsByPage = pageBoundsByPage.filter { retainedPages.contains($0.key) }
        updateHighlightOverlays()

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
                zoom: renderZoom,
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
                scale: renderZoom * scale,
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
        stopAutoScroll()
        let clip = scrollView.contentView
        let center = CGPoint(x: clip.bounds.midX, y: clip.bounds.midY)
        pinchAnchor = nil
        applyZoom(CoveZoom.quantized(newZoom), anchor: makeZoomAnchor(at: center))
        scheduleVisiblePages(force: false)
    }

    private func handlePinch(phase: NSEvent.Phase, delta: CGFloat, at point: CGPoint) {
        guard started, presentation == nil, !phase.contains(.mayBegin) else { return }
        let cancelled = phase.contains(.cancelled)
        let ending = cancelled || phase.contains(.ended) || phase.isEmpty
        if phase.contains(.began) || pinchAnchor == nil {
            guard !cancelled, !phase.contains(.ended) else { return }
            stopAutoScroll()
            reflow.cancel()
            pinchAnchor = makeZoomAnchor(at: point)
        }
        if !cancelled, let anchor = pinchAnchor {
            applyZoom(CoveZoom.pinched(zoom, delta: delta), anchor: anchor)
        }
        if ending { finishPinchPreview() }
    }

    private func finishPinchPreview() {
        guard pinchAnchor != nil else { return }
        pinchAnchor = nil
        scheduleVisiblePages(force: false)
        requestReflow()
    }

    private func applyZoom(_ target: CGFloat, anchor: CoveZoomAnchor) {
        guard target != zoom else { return }
        isApplyingZoom = true
        defer { isApplyingZoom = false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        zoom = target
        layoutDocument(scheduleRender: false)
        restoreZoomAnchor(anchor)
        if searchMatchesByPage.isEmpty { updateTextSelectionOverlay() }
        else { updateHighlightOverlays() }
        CATransaction.commit()
    }

    private func makeZoomAnchor(at clipPoint: CGPoint) -> CoveZoomAnchor {
        let clip = scrollView.contentView
        let documentPoint = scrollView.readingView.convert(clipPoint, from: clip)
        let pageViews = scrollView.readingView.pageViews
        let pageIndex = pageViews.first(where: { !$0.isHidden && $0.frame.contains(documentPoint) })?.pageIndex
            ?? currentPageIndex()
        let pageFrame = scrollView.readingView.pageFrame(at: pageIndex)
        return CoveZoomAnchor(pageIndex: pageIndex, frame: pageFrame, point: documentPoint,
                              viewportOffset: CGPoint(x: clipPoint.x - clip.bounds.minX,
                                                      y: clipPoint.y - clip.bounds.minY))
    }

    private func restoreZoomAnchor(_ anchor: CoveZoomAnchor) {
        scroll(to: anchor.origin(in: scrollView.readingView.pageFrame(at: anchor.pageIndex)))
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

    private func fitScale(_ mode: CovePreferences.Zoom, page: Int) -> CGFloat {
        let view = scrollView.readingView
        var size = view.crop.visibleSize(view.pageSize(at: page))
        var viewport = scrollView.contentView.bounds.size
        if self.mode.isSpread {
            let pages = self.mode.pages(at: page, count: Int(coreDocument.pageCount))
            if pages.count == 2 {
                let other = view.crop.visibleSize(view.pageSize(at: page == pages.lowerBound ? page + 1 : page - 1))
                size = CGSize(width: size.width + other.width, height: max(size.height, other.height))
                viewport.width -= view.gutter
            }
        }
        return mode.scale(page: size, viewport: viewport, margin: view.margin)
    }

    @objc func printReader(_ sender: Any?) {
        stopAutoScroll()
        guard NSPrintOperation.current == nil, let window, window.attachedSheet == nil else { return }
        let view = CovePrintView(document: coreDocument, rotation: rotation)
        let operation = NSPrintOperation(view: view)
        operation.jobTitle = documentURL.lastPathComponent
        // Use the reader's existing main-thread document throughout this modal operation.
        operation.canSpawnSeparateThread = false
        let info = operation.printInfo
        info.scalingFactor = 1
        info.leftMargin = 0
        info.rightMargin = 0
        info.topMargin = 0
        info.bottomMargin = 0
        info.horizontalPagination = .clip
        info.verticalPagination = .clip
        operation.printPanel.options.formUnion([.showsPageRange, .showsPaperSize, .showsOrientation, .showsPreview])
        operation.printPanel.options.remove(.showsScaling)
        operation.run()
        if let failure = view.failure {
            NSAlert(error: failure).beginSheetModal(for: window)
        }
    }

    @objc func presentSlides(_ sender: Any?) {
        stopAutoScroll()
        guard let screen = window?.screen, presentation == nil else { return }
        let surface = CovePresentationView(frame: screen.frame)
        surface.rtl = epubRTL ?? false
        guard surface.present(on: screen) else { return }
        reflow.cancel()
        presentation = surface
        var page = currentPageIndex()
        surface.move = { [weak self] delta in
            guard let self else { return }
            let next = page + delta
            guard (0..<Int(self.coreDocument.pageCount)).contains(next) else { return }
            page = next
            self.renderSlide(page)
        }
        surface.finish = { [weak self] in
            guard let self else { return }
            self.presentation?.exitFullScreenMode(options: nil)
            self.presentation = nil
            self.lastRequest = nil
            if page != self.currentPageIndex() { self.scrollToPage(page) }
            else { self.scheduleVisiblePages(force: true) }
            self.window?.makeKeyAndOrderFront(nil)
            self.fitEPUBToViewport()
        }
        renderSlide(page)
    }

    private func renderSlide(_ page: Int) {
        guard let surface = presentation else { return }
        let size = scrollView.readingView.pageSize(at: page)
        let fit = min(surface.bounds.width / size.width, surface.bounds.height / size.height)
        let scale = min(64, fit * (surface.window?.backingScaleFactor ?? 1))
        renderGeneration = scheduler.beginNewGeneration()
        scheduler.requestPage(at: page, scale: scale, rotation: rotation, generation: renderGeneration,
                              visiblePriority: true, distance: 0) { [weak surface] _, _, image, error in
            if let image { surface?.show(image) }
            else if let error {
                NSLog("Slide render failed: %@", error.localizedDescription)
                surface?.finish?()
            }
        }
    }

    private var canNavigate: Bool { presentation == nil && !isPinchPreviewing }

    @objc func goBack(_ sender: Any?) {
        guard canNavigate, let previous = navigation.goBack(from: readingPosition) else { return }
        restorePosition(previous)
    }

    @objc func goForward(_ sender: Any?) {
        guard canNavigate, let next = navigation.goForward(from: readingPosition) else { return }
        restorePosition(next)
    }

    private var isEPUB: Bool { documentURL.pathExtension.lowercased() == "epub" }
    private var usesDefaultLayout: Bool { coreDocument.reflowLayout.matches(CoveDefaultReflowLayout) }
    private var epubRTL: Bool? {
        isEPUB ? mode.progressionRTL(bookRTL: coreDocument.epubProgressionRTL) : nil
    }
    private var canReflow: Bool { started && isEPUB && canNavigate && window?.attachedSheet == nil }

    @objc private func viewportChanged(_ notification: Notification) {
        let viewport = scrollView.contentView.frame.size
        guard started, pageSizing.fixedSize == nil,
              viewport.width != lastViewportSize.width ||
              (pageSizing == .adaptivePage && viewport.height != lastViewportSize.height) else { return }
        fitEPUBToViewport()
    }

    private func fitEPUBToViewport(delay: TimeInterval = 0.18) {
        guard started, isEPUB, !isPinchPreviewing else { return }
        lastViewportSize = scrollView.contentView.frame.size
        let reader = scrollView.readingView
        if rotation % 180 != 0 && pageSizing.fixedSize == nil {
            desiredLayout.pageSize = coreDocument.reflowLayout.pageSize
        }
        desiredLayout = desiredLayout.sized(pageSizing, viewport: lastViewportSize, zoom: zoom,
                                            margin: reader.margin, gap: reader.gutter, spread: mode.isSpread,
                                            crop: reader.crop, rotation: rotation)
        requestReflow(delay: delay)
    }

    private func applyPageSize(_ rule: CoveEPUBPageSize) {
        stopAutoScroll()
        pageSizing = rule
        fitEPUBToViewport(delay: 0)
    }

    @objc func changeEPUBPageSize(_ sender: NSMenuItem) {
        guard canReflow, let rule = sender.representedObject as? CoveEPUBPageSize else { return }
        applyPageSize(rule)
    }

    @objc func customEPUBPageSize(_ sender: NSMenuItem) {
        guard canReflow, let window else { return }
        stopAutoScroll()
        let alert = NSAlert()
        alert.messageText = "Custom EPUB Page Size"
        alert.informativeText = "Enter whole numbers from 100 to 4096 pt. The page size stays fixed when you resize the window."
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 62))
        func field(_ name: String, value: CGFloat, y: CGFloat) -> NSTextField {
            let label = NSTextField(labelWithString: name)
            label.frame = NSRect(x: 0, y: y + 3, width: 90, height: 18)
            fields.addSubview(label)
            let input = NSTextField(string: String(Int(value.rounded())))
            input.frame = NSRect(x: 92, y: y, width: 164, height: 24)
            input.setAccessibilityLabel(name)
            fields.addSubview(input)
            return input
        }
        let width = field("Width (pt)", value: desiredLayout.pageSize.width, y: 36)
        let height = field("Height (pt)", value: desiredLayout.pageSize.height, y: 2)
        width.nextKeyView = height
        alert.accessoryView = fields
        let apply = alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = width
        let observers = [width, height].map { field in
            NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification,
                                                   object: field, queue: .main) { _ in
                apply.isEnabled = CoveEPUBPageSize.parse(width: width.stringValue, height: height.stringValue) != nil
            }
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            guard let self, self.started, response == .alertFirstButtonReturn,
                  let rule = CoveEPUBPageSize.parse(width: width.stringValue, height: height.stringValue) else { return }
            self.applyPageSize(rule)
        }
    }

    @objc func resetEPUBTypography(_ sender: Any?) {
        guard canReflow else { return }
        desiredLayout = desiredLayout.restoringTypography(nil)
        requestReflow(delay: 0)
    }

    @objc func changeEPUBStyle(_ sender: NSMenuItem) {
        guard canReflow, let style = sender.representedObject as? CoveEPUBStyle else { return }
        desiredLayout = style.applied(to: desiredLayout)
        requestReflow(delay: 0)
    }

    private func requestReflow(delay: TimeInterval = 0.18) {
        guard canReflow else {
            reflow.cancel()
            return
        }
        if desiredLayout.matches(coreDocument.reflowLayout) { appliedSizing = pageSizing }
        reflow.request(url: documentURL, current: coreDocument.reflowLayout, target: desiredLayout,
                       delay: delay) { [weak self] result in
            guard let self, self.canReflow else { return }
            switch result {
            case .success(let pagination):
                self.appliedSizing = self.pageSizing
                self.installPagination(pagination)
            case .failure(let error):
                let styleChanged = !self.desiredLayout.matchesStyle(self.coreDocument.reflowLayout)
                    || self.pageSizing != self.appliedSizing
                self.pageSizing = self.appliedSizing
                self.desiredLayout = self.coreDocument.reflowLayout
                if styleChanged { NSApp.presentError(error) }
                else { NSLog("Cove could not resize EPUB: %@", error.localizedDescription) }
            }
        }
    }

    private func installPagination(_ pagination: CovePagination) {
        let replacement = pagination.document
        let sizes = pagination.sizes
        let layout = replacement.reflowLayout
        // Capture the latest viewport after preparation, including intervening scrolls.
        func relocate(_ position: CoveReadingPosition) -> CoveReadingPosition {
            anchorCurrentLayout(position).resolved(in: replacement) { sizes[$0].height }
                .clamped(toPageCount: sizes.count)
        }
        let target = relocate(readingPosition)
        navigation = navigation.remapped(relocate)
        if usesDefaultLayout {
            legacyAnchors.removeAll()
            if let bookmarks {
                for mark in bookmarks.values.joined() where mark.saved.position.epubAnchor == nil {
                    let old = mark.saved.position
                    legacyAnchors.append((old, anchorCurrentLayout(old)))
                }
            }
        }

        stopAutoScroll()
        isApplyingZoom = true
        clearTextSelection()
        searchDebounceWorkItem?.cancel()
        searchSession.invalidate()
        scheduler.invalidate()
        activeSearchGeneration = 0
        lastSearchQuery = ""
        resetSearchResults()
        pageCache.removeAll()
        linksByPage.removeAll()
        pageBoundsByPage.removeAll()
        let hadThumbnails = thumbnails != nil
        thumbnails?.removeFromSuperview()
        thumbnails = nil
        coreDocument = replacement
        scheduler = CoveRenderScheduler(documentURL: documentURL, workerCount: 2, reflowLayout: layout)
        searchSession = CoveSearchSession(documentURL: documentURL, reflowLayout: layout)
        scrollView.readingView.configure(basePageSizes: sizes)
        restorePosition(target, focusReader: false)
        reloadBookmarks()
        if hadThumbnails {
            let view = makeThumbnails()
            thumbnails = view
            view.frame = sidebar.bounds
            view.autoresizingMask = [.width, .height]
            sidebar.addSubview(view)
            updateWindowTitle()
        }
        if !searchBar.isHidden { startSearch(scrollToFirst: false) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(changeEPUBPageSize(_:)) {
            guard let rule = menuItem.representedObject as? CoveEPUBPageSize else { return false }
            menuItem.state = isEPUB && rule == pageSizing ? .on : .off
            return canReflow
        }
        if menuItem.action == #selector(customEPUBPageSize(_:)) {
            let custom = isEPUB && !CoveEPUBPageSize.presets.contains(pageSizing)
            menuItem.title = custom ? pageSizing.title : "Custom…"
            menuItem.state = custom ? .on : .off
            return canReflow
        }
        if menuItem.action == #selector(resetEPUBTypography(_:)) {
            return canReflow && !desiredLayout.matchesStyle(CoveDefaultReflowLayout)
        }
        if menuItem.action == #selector(changeEPUBStyle(_:)) {
            guard let style = menuItem.representedObject as? CoveEPUBStyle else { return false }
            menuItem.state = canReflow && style.applied(to: desiredLayout).matches(desiredLayout) ? .on : .off
            return canReflow
        }
        if menuItem.action == #selector(goBack(_:)) { return canNavigate && navigation.canGoBack }
        if menuItem.action == #selector(goForward(_:)) { return canNavigate && navigation.canGoForward }
        if menuItem.action == #selector(toggleAutoScroll(_:)) {
            menuItem.title = scrollTimer == nil ? "Start Auto Scroll" : "Stop Auto Scroll"
            return presentation == nil && !isPinchPreviewing
        }
        if menuItem.action == #selector(chooseScrollSpeed(_:)) {
            menuItem.state = menuItem.tag == autoScroll.speed.rawValue ? .on : .off
        }
        if menuItem.action == #selector(changeCrop(_:)) {
            menuItem.state = menuItem.tag == scrollView.readingView.crop.rawValue ? .on : .off
        }
        if menuItem.action == #selector(changeLayout(_:)), let layout = menuLayout(menuItem) {
            menuItem.title = layout == .facing && coreDocument.epubProgressionRTL ? "Two Pages (LTR)" : layout.title
            menuItem.state = layout == mode ? .on : .off
        }
        return true
    }

    @objc func changeCrop(_ sender: NSMenuItem) {
        guard let crop = CovePageCrop(rawValue: sender.tag) else { return }
        setCrop(crop)
    }

    func setCrop(_ crop: CovePageCrop) {
        stopAutoScroll()
        let reader = scrollView.readingView
        guard crop != reader.crop else { return }
        let page = currentPageIndex()
        let viewport = scrollView.contentView.bounds
        let old = reader.crop.fullFrame(in: reader.pageFrame(at: page))
        guard old.width > 0, old.height > 0 else { return }
        let top = (viewport.minY - old.minY) / old.height
        reader.crop = crop
        defer { fitEPUBToViewport() }
        updateSearchStatus()
        zoom = fitScale(mode == .continuous ? .fitWidth : .fitPage, page: page)
        lastRequest = nil
        isApplyingZoom = true
        layoutDocument(scheduleRender: false)
        let frame = reader.pageFrame(at: page)
        let full = crop.fullFrame(in: frame)
        let y = max(frame.minY - reader.margin, full.minY + top * full.height)
        scroll(to: CGPoint(x: frame.minX - reader.margin, y: y))
        isApplyingZoom = false
        scheduleVisiblePages(force: true)
    }

    private func menuLayout(_ item: NSMenuItem) -> CovePageLayout? {
        guard let raw = item.representedObject as? String else { return nil }
        return CovePageLayout(rawValue: raw)?.menuLayout(bookRTL: coreDocument.epubProgressionRTL)
    }

    @objc func changeLayout(_ sender: NSMenuItem) {
        if let next = menuLayout(sender) { setLayout(next) }
    }

    func setLayout(_ next: CovePageLayout) {
        stopAutoScroll()
        guard next != mode else { return }
        let page = currentPageIndex()
        clearTextSelection()
        mode = next
        defer { fitEPUBToViewport() }
        focusedPage = page
        zoom = fitScale(next == .continuous ? .fitWidth : .fitPage, page: page)
        lastRequest = nil
        layoutDocument(scheduleRender: false)
        scrollToPage(page)
        window?.makeFirstResponder(scrollView)
    }

    private func revealPage(_ page: Int) {
        guard mode != .continuous else { return }
        focusedPage = page
        guard !scrollView.readingView.displayedPages.contains(page) else { return }
        clearTextSelection()
        if window?.firstResponder is CovePageLayerView { window?.makeFirstResponder(scrollView) }
        layoutDocument(scheduleRender: false)
    }

    @objc func fitWidth(_ sender: Any?) {
        setZoom(fitScale(.fitWidth, page: currentPageIndex()))
    }

    @objc func fitPage(_ sender: Any?) {
        setZoom(fitScale(.fitPage, page: currentPageIndex()))
    }

    @objc func rotateLeft(_ sender: Any?) {
        stopAutoScroll()
        let page = currentPageIndex()
        rotation = (rotation + 270) % 360
        reloadImages()
        scrollToPage(page)
        fitEPUBToViewport()
    }

    @objc func rotateRight(_ sender: Any?) {
        stopAutoScroll()
        let page = currentPageIndex()
        rotation = (rotation + 90) % 360
        reloadImages()
        scrollToPage(page)
        fitEPUBToViewport()
    }

    private func currentPageIndex() -> Int {
        currentPageIndex(in: scrollView.readingView.visibleRect)
    }

    private func currentPageIndex(in visibleRect: CGRect) -> Int {
        if mode != .continuous { return focusedPage }
        return scrollView.readingView.index.current(in: visibleRect) ?? 0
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

    func handleKey(_ event: NSEvent, equivalent: Bool) -> Bool {
        guard event.type == .keyDown, let window, window.attachedSheet == nil else { return false }
        let responder = window.firstResponder
        let reading = responder === window || responder === scrollView ||
            responder === scrollView.readingView || responder is CovePageLayerView
        guard let action = CoveKeyHandler.action(
            keyCode: event.keyCode, characters: event.charactersIgnoringModifiers,
            flags: event.modifierFlags, reading: reading && !equivalent,
            hasTabs: (window.tabbedWindows?.count ?? 0) > 1,
            searchVisible: !searchBar.isHidden, fullScreen: window.styleMask.contains(.fullScreen),
            scrolling: scrollTimer != nil, epubRTL: epubRTL
        ) else { return false }
        switch action {
        case .toggleScroll, .adjustScroll: break
        default: stopAutoScroll()
        }
        switch action {
        case .toggleScroll:
            if !event.isARepeat { toggleAutoScroll(nil) }
        case .stopScroll: break
        case .adjustScroll(let step):
            autoScroll.speed = autoScroll.speed.adjusted(by: step)
            updateWindowTitle()
        case .screen(let delta): scrollByScreen(delta)
        case .small(let delta): scrollBySmall(delta)
        case .page(let delta): scrollToRelativePage(delta)
        case .first: scrollToPage(0)
        case .last: scrollToPage(Int(coreDocument.pageCount) - 1)
        case .nextTab: window.selectNextTab(nil)
        case .previousTab: window.selectPreviousTab(nil)
        case .zoomIn: zoomIn(nil)
        case .closeSearch: hideSearch(nil)
        case .fullScreen:
            if !event.isARepeat { window.toggleFullScreen(nil) }
        }
        return true
    }

    @objc func chooseScrollSpeed(_ sender: NSMenuItem) {
        guard let speed = CoveAutoScroll.Speed(rawValue: sender.tag) else { return }
        autoScroll.speed = speed
        updateWindowTitle()
    }

    @objc func toggleAutoScroll(_ sender: Any?) {
        if scrollTimer != nil { stopAutoScroll(); return }
        guard let window, window.isKeyWindow, window.attachedSheet == nil,
              presentation == nil, !isPinchPreviewing else { return }
        window.makeFirstResponder(scrollView)
        autoScroll.start(at: scrollView.contentView.bounds.minY, now: ProcessInfo.processInfo.systemUptime)
        scrollTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            self?.advanceAutoScroll()
        }
        updateWindowTitle()
    }

    func stopAutoScroll() {
        guard let timer = scrollTimer else { return }
        timer.invalidate()
        scrollTimer = nil
        updateWindowTitle()
    }

    private func advanceAutoScroll() {
        guard let window, window.isKeyWindow, window.isVisible, !window.isMiniaturized,
              window.attachedSheet == nil, presentation == nil, !isPinchPreviewing else {
            stopAutoScroll()
            return
        }
        let height = scrollView.contentView.bounds.height
        let next = mode.destination(from: focusedPage, by: 1, count: Int(coreDocument.pageCount))
        let ready = visibleImagesReady
        let step = autoScroll.tick(now: ProcessInfo.processInfo.systemUptime,
                                   maxY: max(0, scrollView.readingView.frame.height - height),
                                   viewport: height, ready: ready,
                                   hasNext: mode != .continuous && next != focusedPage)
        switch step {
        case .wait: break
        case .move(let y): scroll(to: y)
        case .stop: stopAutoScroll()
        case .advance:
            scrollToPage(next)
            autoScroll.start(at: scrollView.contentView.bounds.minY, now: ProcessInfo.processInfo.systemUptime)
        }
    }

    @objc func goToPage(_ sender: Any?) {
        stopAutoScroll()
        guard let window, window.attachedSheet == nil else { return }
        let count = Int(coreDocument.pageCount)
        let alert = NSAlert()
        alert.messageText = "Go to Page"
        alert.informativeText = "Enter a page number from 1 to \(count)."
        let field = NSTextField(string: String(currentPageIndex() + 1))
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        field.setAccessibilityLabel("Page number")
        alert.accessoryView = field
        let go = alert.addButton(withTitle: "Go")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.window.initialFirstResponder = field
        let observer = NotificationCenter.default.addObserver(
            forName: NSControl.textDidChangeNotification, object: field, queue: .main
        ) { _ in
            go.isEnabled = CoveKeyHandler.pageIndex(field.stringValue, count: count) != nil
        }
        alert.beginSheetModal(for: window) { [weak self] response in
            NotificationCenter.default.removeObserver(observer)
            guard let self, response == .alertFirstButtonReturn,
                  let index = CoveKeyHandler.pageIndex(field.stringValue, count: count) else { return }
            self.stopAutoScroll()
            let source = self.readingPosition
            self.scrollToPage(index)
            self.navigation.record(from: source, to: self.readingPosition)
            self.window?.makeFirstResponder(self.scrollView)
        }
        field.selectText(nil)
    }

    func scrollByScreen(_ direction: Int) {
        let clip = scrollView.contentView
        let y = clip.bounds.minY
        scroll(to: y + CGFloat(direction) * clip.bounds.height * 0.85)
        if mode != .continuous && abs(clip.bounds.minY - y) < 0.5 {
            let previous = focusedPage
            scrollToRelativePage(direction)
            if direction < 0 && previous != focusedPage { scroll(to: scrollView.readingView.frame.height) }
        }
    }

    func scrollBySmall(_ direction: Int) {
        let clip = scrollView.contentView
        scroll(to: clip.bounds.origin.y + CGFloat(direction * 40))
    }

    func scrollToRelativePage(_ offset: Int) {
        let page = currentPageIndex()
        let next = mode.destination(from: page, by: offset, count: Int(coreDocument.pageCount))
        if next != page { scrollToPage(next) }
    }

    func scrollToPage(_ index: Int) {
        let clamped = min(Int(coreDocument.pageCount) - 1, max(0, index))
        revealPage(clamped)
        let frame = scrollView.readingView.pageFrame(at: clamped)
        if mode == .continuous {
            scroll(to: frame.minY - scrollView.readingView.margin)
        } else {
            scroll(to: CGPoint(x: frame.minX - scrollView.readingView.margin, y: 0))
            updateHighlightOverlays()
        }
        scheduleVisiblePages(force: false)
        updateWindowTitle()
    }

    @objc func toggleOutline(_ sender: Any?) {
        stopAutoScroll()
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
        showSidebar(outlineVisible ? nil : outlineView)
    }

    var thumbnailsVisible: Bool { thumbnails != nil }
    var outlineVisible: Bool { outlineView.superview === sidebar }

    func toggleThumbnails() {
        guard thumbnails == nil else {
            showSidebar(nil)
            return
        }
        showSidebar(makeThumbnails())
    }

    private func makeThumbnails() -> CoveThumbnailView {
        let view = CoveThumbnailView(url: documentURL, sizes: scrollView.readingView.basePageSizes,
                                     reflowLayout: coreDocument.reflowLayout)
        view.onSelect = { [weak self] page in
            self?.stopAutoScroll()
            self?.scrollToPage(page)
        }
        return view
    }

    private func showSidebar(_ content: NSView?) {
        stopAutoScroll()
        let saved = readingPosition
        isApplyingZoom = true
        let wasHidden = sidebar.isHidden
        window?.makeFirstResponder(scrollView)
        sidebar.subviews.forEach { $0.removeFromSuperview() }
        thumbnails = content as? CoveThumbnailView
        if let content {
            content.frame = sidebar.bounds
            content.autoresizingMask = [.width, .height]
            sidebar.addSubview(content)
        }
        sidebar.isHidden = content == nil
        if wasHidden && content != nil {
            splitView.setPosition(min(220, splitView.bounds.width * 0.4), ofDividerAt: 0)
        }
        splitView.adjustSubviews()
        window?.layoutIfNeeded()
        content?.frame = sidebar.bounds
        content?.layoutSubtreeIfNeeded()
        restoreAfterResize(saved)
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
            stopAutoScroll()
            let source = readingPosition
            defer { navigation.record(from: source, to: readingPosition) }
            revealPage(pageIndex)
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
            let reader = scrollView.readingView
            let frame = reader.crop.fullFrame(in: reader.pageFrame(at: pageIndex))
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
        if mode.isSpread { focusedPage = pageIndex }
        guard coreDocument.supportsTextSelection else { return }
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
        guard coreDocument.supportsTextSelection else { return }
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
        stopAutoScroll()
        guard coreDocument.supportsTextSelection else { return }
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
        guard control === searchBar.searchField, !textView.hasMarkedText(),
              commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        hideSearch(nil)
        return true
    }

    @objc func findNext(_ sender: Any?) {
        moveSearchResult(by: 1)
    }

    @objc func findPrevious(_ sender: Any?) {
        moveSearchResult(by: -1)
    }

    private func moveSearchResult(by delta: Int) {
        guard !searchBar.isHidden else {
            showSearch(nil)
            return
        }
        let query = searchBar.searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // A shortcut can arrive before the delayed search for new text starts.
        guard query == lastSearchQuery else {
            startSearch()
            return
        }
        guard !searchResults.isEmpty else {
            if lastSearchQuery.isEmpty || searchFinished { startSearch() }
            return
        }
        let current = selectedSearchIndex ?? (delta > 0 ? -1 : 0)
        selectSearchResult(at: current + delta, scrollIntoView: true)
    }

    @objc private func searchResultSelected(_ sender: NSPopUpButton) {
        guard let index = sender.selectedItem?.representedObject as? Int else { return }
        selectSearchResult(at: index, scrollIntoView: true)
    }

    private func startSearch(scrollToFirst: Bool = true) {
        scrollToFirstHit = scrollToFirst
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
                selectSearchResult(at: 0, scrollIntoView: scrollToFirstHit)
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
        searchBar.statusLabel.toolTip = nil
        guard activeSearchGeneration != 0 || !lastSearchQuery.isEmpty else {
            searchBar.statusLabel.stringValue = ""
            return
        }
        let crop = scrollView.readingView.crop
        if crop != .off, let match = selectedSearchMatch {
            let page = CGRect(origin: .zero, size: match.pageBounds.size)
            let area = page.insetBy(dx: page.width * crop.contentsRect.minX, dy: page.height * crop.contentsRect.minY)
            let hit = CoveSearchGeometry.displayBounds(for: match, rotation: 0, scale: 1)
            if !area.contains(hit) {
                searchBar.statusLabel.stringValue = "Cropped · \(searchResults.count)"
                searchBar.statusLabel.toolTip = "Use View → Crop Margins → Off to see the full match."
                return
            }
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
        stopAutoScroll()
        guard !searchResults.isEmpty else { return }
        selectedSearchIndex = (index % searchResults.count + searchResults.count) % searchResults.count
        rebuildResultPopup()
        updateHighlightOverlays()
        updateSearchStatus()

        guard scrollIntoView, let match = selectedSearchMatch else { return }
        revealPage(match.pageIndex)
        let reader = scrollView.readingView
        let visible = reader.pageFrame(at: match.pageIndex)
        let pageFrame = reader.crop.fullFrame(in: visible)
        let matchBounds = CoveSearchGeometry.displayBounds(for: match, rotation: rotation, scale: zoom)
        let viewportHeight = scrollView.contentView.bounds.height
        let x = min(visible.maxX, max(visible.minX, pageFrame.minX + matchBounds.midX))
        let y = min(visible.maxY, max(visible.minY, pageFrame.minY + matchBounds.minY))
        scroll(to: CGPoint(x: x - scrollView.contentView.bounds.width / 2, y: y - viewportHeight * 0.35))
        scheduleVisiblePages(force: false)
        updateHighlightOverlays()
    }

    private func updateHighlightOverlays() {
        if !isPinchPreviewing { loadLinksIfNeeded() }
        updateTextSelectionOverlay()
        let visibleRect = scrollView.readingView.visibleRect
        for view in scrollView.readingView.pageViews {
            let matches = !view.isHidden && view.frame.intersects(visibleRect)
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
    var mountedPagesForTesting: (count: Int, valid: Bool) {
        let reader = scrollView.readingView
        let visible = reader.visiblePageIndices(in: reader.visibleRect)
        let expected = CovePageIndex.prefetch(visible, count: Int(coreDocument.pageCount))
            .intersection(reader.displayedPages)
        let actual = reader.subviews.compactMap { ($0 as? CovePageLayerView)?.pageIndex }
        return (actual.count, !visible.isEmpty && actual.count == expected.count && Set(actual) == expected)
    }

    var zoomForTesting: CGFloat { zoom }
    var nativeMagnificationForTesting: CGFloat { scrollView.magnification }
    var renderGenerationForTesting: UInt { renderGeneration }
    var visibleImagesReady: Bool {
        let reader = scrollView.readingView
        let visible = reader.visiblePageIndices(in: reader.visibleRect)
        return !visible.isEmpty && visible.allSatisfy { reader.hasImage(at: $0) }
    }

    var hasVisiblePageImageForTesting: Bool {
        scrollView.readingView.pageViews.contains {
            !$0.isHidden && $0.frame.intersects(scrollView.readingView.visibleRect) && $0.hasImage
        }
    }

    func pinchForTesting(_ phase: NSEvent.Phase, delta: CGFloat = 0) {
        let clip = scrollView.contentView
        scrollView.pinchHandler?(phase, delta, CGPoint(x: clip.bounds.midX, y: clip.bounds.midY))
    }

    func zoomAnchorForTesting() -> (pageIndex: Int, unitX: CGFloat, unitY: CGFloat) {
        let clip = scrollView.contentView
        let anchor = makeZoomAnchor(at: CGPoint(x: clip.bounds.midX, y: clip.bounds.midY))
        return (anchor.pageIndex, anchor.unitX, anchor.unitY)
    }

    func verifySearchFocusForTesting() -> Bool {
        guard let window else { return false }
        showSearch(nil)
        let controls: [NSControl] = [searchBar.searchField, searchBar.previousButton,
                                     searchBar.nextButton, searchBar.resultPopup, searchBar.statusLabel]
        let focused = !searchBar.isHidden && searchBar.searchField.currentEditor() != nil &&
            window.firstResponder === searchBar.searchField.currentEditor()
        let labeled = controls.allSatisfy { $0.accessibilityLabel()?.isEmpty == false }
        hideSearch(nil)
        return focused && labeled && searchBar.isHidden && window.firstResponder === scrollView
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
    var visiblePagesForTesting: [Int] {
        scrollView.readingView.visiblePageIndices(in: scrollView.readingView.visibleRect)
    }
    var thumbnailSelectionForTesting: Int? { thumbnails?.selectedPage }

    func selectThumbnailForTesting(_ page: Int) {
        thumbnails?.selectPage(page)
    }

    var outlineVisibleForTesting: Bool { outlineVisible }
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

    func windowDidResignKey(_ notification: Notification) {
        finishPinchPreview()
        stopAutoScroll()
    }

    func windowDidResize(_ notification: Notification) {
        stopAutoScroll()
        layoutDocument()
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        reloadImages()
    }

    func windowDidEndSheet(_ notification: Notification) {
        requestReflow()
    }

    func windowWillClose(_ notification: Notification) {
        started = false
        reflow.cancel()
        stopAutoScroll()
        thumbnails?.removeFromSuperview()
        thumbnails = nil
        presentation?.exitFullScreenMode(options: nil)
        presentation = nil
        saveReadingPosition()
        searchDebounceWorkItem?.cancel()
        searchSession.invalidate()
        scheduler.invalidate()
        onClose?(self)
    }
}
