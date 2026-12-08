import AppKit
import CoveCore

final class CoveWindowController: NSWindowController, NSWindowDelegate {
    let coreDocument: CoveDocument

    private let documentURL: URL
    private let scheduler: CoveRenderScheduler
    private let scrollView = CoveScrollView(frame: .zero)
    private let dropView = CoveDropView(frame: .zero)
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
        scrollView.magnificationHandler = { [weak self] magnification in
            guard let self else { return }
            self.setZoom(self.zoom * (1 + magnification))
        }
        scrollView.frame = dropView.bounds
        scrollView.autoresizingMask = [.width, .height]
        dropView.addSubview(scrollView)
        window.contentView = dropView

        scrollView.readingView.configure(basePageSizes: sizes)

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

    private func layoutDocument() {
        guard let window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        scrollView.readingView.updateLayout(
            viewport: scrollView.contentView.bounds.size,
            zoom: zoom,
            rotation: rotation,
            contentsScale: contentsScale
        )
        scheduleVisiblePages(force: false)
    }

    @objc private func visibleRectChanged(_ notification: Notification) {
        scheduleVisiblePages(force: false)
    }

    private func scheduleVisiblePages(force: Bool) {
        guard scrollView.contentView.bounds.width > 0,
              scrollView.contentView.bounds.height > 0 else {
            return
        }

        let visibleRect = scrollView.readingView.visibleRect
        let pages = scrollView.readingView.visiblePageIndices(in: visibleRect)
        guard !pages.isEmpty else { return }

        let signature = RequestSignature(
            pages: pages,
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

        for page in pages {
            guard !scrollView.readingView.pageViews[page].hasImage else {
                continue
            }
            let frame = scrollView.readingView.pageFrame(at: page)
            let distance = Int(abs(frame.midY - visibleRect.midY))
            scheduler.requestPage(
                at: page,
                scale: zoom * contentsScale,
                rotation: rotation,
                generation: generation,
                visiblePriority: true,
                distance: distance
            ) { [weak self] pageIndex, completedGeneration, image, error in
                guard let self, completedGeneration == self.renderGeneration else {
                    return
                }
                if let image {
                    self.scrollView.readingView.setImage(
                        image,
                        at: pageIndex,
                        contentsScale: self.contentsScale
                    )
                } else if let error {
                    NSLog("Cove failed to render page %ld: %@", pageIndex + 1, error.localizedDescription)
                }
            }
        }
        updateWindowTitle()
    }

    private func reloadImages() {
        scrollView.readingView.clearImages()
        lastRequest = nil
        layoutDocument()
    }

    private func setZoom(_ newZoom: CGFloat) {
        let clamped = min(8, max(0.1, newZoom))
        guard abs(clamped - zoom) > 0.0001 else { return }
        zoom = clamped
        reloadImages()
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
        rotation = (rotation + 270) % 360
        reloadImages()
    }

    @objc func rotateRight(_ sender: Any?) {
        rotation = (rotation + 90) % 360
        reloadImages()
    }

    private func currentPageIndex() -> Int {
        scrollView.readingView.visiblePageIndices(in: scrollView.readingView.visibleRect).first ?? 0
    }

    private func scroll(to y: CGFloat) {
        let clip = scrollView.contentView
        let maxY = max(0, scrollView.readingView.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(maxY, max(0, y))))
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

    func windowDidResize(_ notification: Notification) {
        layoutDocument()
    }

    func windowDidChangeBackingProperties(_ notification: Notification) {
        reloadImages()
    }

    func windowWillClose(_ notification: Notification) {
        scheduler.invalidate()
        onClose?(self)
    }
}
