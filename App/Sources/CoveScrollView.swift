import AppKit
import CoveCore
import QuartzCore

struct CoveSelectionEndpoint {
    let page: Int
    let point: CGPoint
}

struct CoveTextRange {
    private(set) var parts: [Int: CoveTextSelection] = [:]

    var text: String {
        parts.keys.sorted().compactMap { parts[$0]?.text }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // Endpoints are in unrotated page coordinates. Reuse completed pages as
    // the moving endpoint advances, retreats or crosses the anchor.
    mutating func select(in book: CoveDocument, from anchor: CoveSelectionEndpoint,
                         to cursor: CoveSelectionEndpoint) throws {
        let (first, last) = anchor.page <= cursor.page ? (anchor, cursor) : (cursor, anchor)
        var next: [Int: CoveTextSelection] = [:]
        for page in first.page...last.page {
            let old = parts[page]
            var error: NSError?
            let bounds = old?.pageBounds ?? book.pageBounds(at: page, error: &error)
            if let error { throw error }
            let start = page == first.page ? first.point : bounds.origin
            let end = page == last.page ? last.point : CGPoint(x: bounds.maxX, y: bounds.maxY)
            if let old, old.startPoint == start, old.endPoint == end {
                next[page] = old
            } else {
                next[page] = try book.selectText(at: page, from: start, to: end)
            }
        }
        parts = next
    }
}

final class CovePageLayerView: NSView {
    let pageIndex: Int
    var crop: CovePageCrop = .off {
        didSet {
            guard oldValue != crop else { return }
            bitmap?.contentsRect = crop.contentsRect
            needsLayout = true
        }
    }
    private var pageNumberLayer: CATextLayer?
    private var highlightLayers: [CAShapeLayer] = []
    private var highlightMatches: [CoveSearchMatch] = []
    private var selectedMatch: CoveSearchMatch?
    private var highlightZoom: CGFloat = 1
    private var highlightRotation: Int = 0
    private var selectionLayer: CAShapeLayer?
    private var textSelection: CoveTextSelection?
    private var selectionRotation: Int = 0
    private var trackingArea: NSTrackingArea?
    private var selectionStart: CGPoint?
    fileprivate var isSelecting: Bool { selectionStart != nil }
    private var scrollTimer: Timer?
    private var lastSelectionUpdate = Date.distantPast

    var linkProvider: ((Int, CGPoint) -> CovePageLink?)?
    var linkHandler: ((CovePageLink) -> Void)?
    var selectionHandler: ((Int, CGPoint, CoveSelectionEndpoint, Bool) -> Void)?
    var copyHandler: (() -> Void)?
    var selectAllHandler: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    @objc func copy(_ sender: Any?) {
        copyHandler?()
    }

    override func selectAll(_ sender: Any?) {
        selectAllHandler?()
    }
    // Keep highlights and selection outside the filtered bitmap layer.
    private var bitmap: CALayer?
    var hasImage: Bool { bitmap?.contents != nil }
    var nightReading = false {
        didSet {
            guard nightReading != oldValue, let bitmap else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            applyPageColors(to: bitmap)
            CATransaction.commit()
        }
    }

    private func applyPageColors(to bitmap: CALayer) {
        bitmap.filters = nightReading ? CoveNightMode.filter().map { [$0] } : nil
        layer?.backgroundColor = nightReading ? NSColor.black.cgColor : NSColor.white.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.borderColor = NSColor.separatorColor.cgColor
        pageNumberLayer?.foregroundColor = NSColor.secondaryLabelColor.cgColor
        selectionLayer?.fillColor = NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor
    }

    init(pageIndex: Int) {
        self.pageIndex = pageIndex
        super.init(frame: .zero)
        // Layer-hosting order: assign the layer before wantsLayer. These views
        // only display rendered CGImages and must not allocate an AppKit
        // backing store for every page in a thousand-page document.
        layer = CALayer()
        layer?.masksToBounds = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemGray.withAlphaComponent(0.18).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CovePageLayerView is created programmatically")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updatePageGeometry()
        pageNumberLayer?.frame = CGRect(x: 0, y: bounds.midY - 8, width: bounds.width, height: 16)
        CATransaction.commit()
        rebuildHighlightLayers()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    // MuPDF uses the full page with a top-left origin. AppKit page layers
    // have a bottom-left origin and only cover the visible portion.
    func fullPagePoint(_ local: CGPoint) -> CGPoint {
        let full = crop.fullFrame(in: bounds)
        return CGPoint(x: local.x - full.minX, y: full.maxY - local.y)
    }

    func layerPoint(_ point: CGPoint) -> CGPoint {
        let full = crop.fullFrame(in: bounds)
        return CGPoint(x: full.minX + point.x, y: full.maxY - point.y)
    }

    private func displayPoint(for event: NSEvent, clamped: Bool = false) -> CGPoint {
        var local = convert(event.locationInWindow, from: nil)
        if clamped {
            local.x = min(bounds.maxX, max(bounds.minX, local.x))
            local.y = min(bounds.maxY, max(bounds.minY, local.y))
        }
        return fullPagePoint(local)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = displayPoint(for: event)
        if linkProvider?(pageIndex, point) != nil {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.iBeam.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        cancelDrag()
        window?.makeFirstResponder(self)
        let point = displayPoint(for: event, clamped: true)
        if let link = linkProvider?(pageIndex, point) {
            linkHandler?(link)
            return
        }
        selectionStart = point
        lastSelectionUpdate = Date.distantPast
        selectionHandler?(pageIndex, point, CoveSelectionEndpoint(page: pageIndex, point: point), false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard selectionStart != nil else { return }
        scrollTimer?.invalidate()
        let now = Date()
        if now.timeIntervalSince(lastSelectionUpdate) >= 0.03 {
            lastSelectionUpdate = now
            updateDrag(event, finished: false)
        }
        // Continue scrolling when the pointer rests beyond the viewport.
        if let reader = superview as? CoveDocumentView,
           !reader.visibleRect.contains(reader.convert(event.locationInWindow, from: nil)) {
            let timer = Timer(timeInterval: 0.04, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    guard let self else { timer.invalidate(); return }
                    guard self.window != nil, NSEvent.pressedMouseButtons & 1 != 0 else {
                        self.cancelDrag()
                        return
                    }
                    self.updateDrag(event, finished: false)
                }
            }
            scrollTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func updateDrag(_ event: NSEvent, finished: Bool) {
        guard let start = selectionStart, let reader = superview as? CoveDocumentView else { return }
        if !finished { reader.autoscroll(with: event) }
        let point = reader.convert(event.locationInWindow, from: nil)
        if let end = reader.selectionEndpoint(at: point) {
            selectionHandler?(pageIndex, start, end, finished)
        }
    }

    override func mouseUp(with event: NSEvent) {
        updateDrag(event, finished: true)
        cancelDrag()
    }

    fileprivate func cancelDrag() {
        scrollTimer?.invalidate()
        scrollTimer = nil
        selectionStart = nil
    }

    // The bitmap and the selection must move in the same transaction, even
    // between pinch events when AppKit has not run layout() yet.
    private func updatePageGeometry() {
        bitmap?.frame = bounds
        guard let overlay = selectionLayer, !overlay.bounds.isEmpty else { return }
        let full = crop.fullFrame(in: bounds)
        overlay.position = full.origin
        overlay.setAffineTransform(CGAffineTransform(scaleX: full.width / overlay.bounds.width,
                                                     y: full.height / overlay.bounds.height))
    }

    func setTextSelection(_ selection: CoveTextSelection?, rotation: Int) {
        guard textSelection !== selection || selectionRotation != rotation else { return }
        textSelection = selection
        selectionRotation = rotation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard let selection, let pageLayer = layer else {
            selectionLayer?.removeFromSuperlayer()
            selectionLayer = nil
            return
        }

        // Keep one path in unscaled page coordinates throughout a zoom gesture.
        let size = CoveSearchGeometry.rotatedPageBounds(selection.pageBounds, rotation: rotation).size
        let path = CGMutablePath()
        for quad in selection.quads {
            let points = CoveSearchGeometry.displayPoints(for: quad, pageBounds: selection.pageBounds,
                                                           rotation: rotation)
            path.addLines(between: points.map { CGPoint(x: $0.x, y: size.height - $0.y) })
            path.closeSubpath()
        }
        let overlay = selectionLayer ?? CAShapeLayer()
        overlay.anchorPoint = .zero
        overlay.bounds = CGRect(origin: .zero, size: size)
        overlay.path = path
        overlay.fillColor = NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor
        overlay.contentsScale = pageLayer.contentsScale
        overlay.zPosition = 1
        if selectionLayer == nil {
            pageLayer.addSublayer(overlay)
            selectionLayer = overlay
        }
        updatePageGeometry()
    }

    func setHighlights(
        _ matches: [CoveSearchMatch],
        selected: CoveSearchMatch?,
        zoom: CGFloat,
        rotation: Int
    ) {
        let selected = selected?.pageIndex == pageIndex ? selected : nil
        if highlightZoom == zoom, highlightRotation == rotation, selectedMatch === selected,
           highlightMatches.elementsEqual(matches, by: { $0 === $1 }) { return }
        highlightMatches = matches
        selectedMatch = selected
        highlightZoom = zoom
        highlightRotation = rotation
        rebuildHighlightLayers()
    }

    private func rebuildHighlightLayers() {
        highlightLayers.forEach { $0.removeFromSuperlayer() }
        highlightLayers.removeAll()
        guard let pageLayer = layer else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for match in highlightMatches {
            let selected = match === selectedMatch
            for quad in match.quads {
                let points = CoveSearchGeometry.displayPoints(
                    for: quad,
                    pageBounds: match.pageBounds,
                    rotation: highlightRotation,
                    scale: highlightZoom
                )
                guard let first = points.first else { continue }
                let path = CGMutablePath()
                path.move(to: layerPoint(first))
                for point in points.dropFirst() {
                    path.addLine(to: layerPoint(point))
                }
                path.closeSubpath()

                let highlight = CAShapeLayer()
                highlight.path = path
                highlight.fillColor = (selected ? NSColor.systemOrange : NSColor.systemYellow)
                    .withAlphaComponent(selected ? 0.55 : 0.35).cgColor
                highlight.strokeColor = selected ? NSColor.systemOrange.cgColor : nil
                highlight.lineWidth = selected ? 1.5 : 0
                highlight.contentsScale = layer?.contentsScale ?? 1
                pageLayer.addSublayer(highlight)
                highlightLayers.append(highlight)
            }
        }
        CATransaction.commit()
    }

    func setImage(_ image: CGImage?, contentsScale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = contentsScale
        if let image {
            if bitmap == nil {
                let page = CALayer()
                page.contentsGravity = .resize
                page.contentsRect = crop.contentsRect
                page.frame = bounds
                applyPageColors(to: page)
                layer?.insertSublayer(page, at: 0)
                bitmap = page
            }
            bitmap?.contentsScale = contentsScale
            bitmap?.contents = image
        } else {
            bitmap?.removeFromSuperlayer()
            bitmap = nil
            layer?.backgroundColor = NSColor.systemGray.withAlphaComponent(0.18).cgColor
        }
        pageNumberLayer?.isHidden = image != nil
        if image != nil {
            pageNumberLayer?.removeFromSuperlayer()
            pageNumberLayer = nil
        }
        CATransaction.commit()
    }

    func setPlaceholderVisible(_ visible: Bool) {
        guard visible, !hasImage else {
            pageNumberLayer?.removeFromSuperlayer()
            pageNumberLayer = nil
            return
        }
        guard pageNumberLayer == nil else { return }

        let pageNumberLayer = CATextLayer()
        pageNumberLayer.string = "\(pageIndex + 1)"
        pageNumberLayer.fontSize = 12
        pageNumberLayer.alignmentMode = .center
        pageNumberLayer.foregroundColor = NSColor.secondaryLabelColor.cgColor
        pageNumberLayer.contentsScale = layer?.contentsScale ?? 1
        pageNumberLayer.frame = CGRect(x: 0, y: bounds.midY - 8, width: bounds.width, height: 16)
        layer?.addSublayer(pageNumberLayer)
        self.pageNumberLayer = pageNumberLayer
    }

    func setContentsScale(_ contentsScale: CGFloat) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = contentsScale
        bitmap?.contentsScale = contentsScale
        pageNumberLayer?.contentsScale = contentsScale
        selectionLayer?.contentsScale = contentsScale
        updatePageGeometry()
        CATransaction.commit()
    }
}

final class CoveDocumentView: NSView {
    private var mounted: [Int: CovePageLayerView] = [:]
    var pageViews: Dictionary<Int, CovePageLayerView>.Values { mounted.values }
    var configurePage: ((CovePageLayerView) -> Void)?
    private(set) var index = CovePageIndex()
    var crop: CovePageCrop = .off
    private(set) var basePageSizes: [CGSize] = []
    private var isSpread = false
    private var rotation: Int = 0

    let margin: CGFloat = 16
    let gutter: CGFloat = 12

    override var isFlipped: Bool { true }

    func configure(basePageSizes: [CGSize]) {
        // Identical page indices may now refer to different text. Detach old
        // drag callbacks too, in case the mouse is still down during reflow.
        for view in mounted.values {
            view.cancelDrag()
            view.selectionHandler = nil
            view.linkHandler = nil
            view.linkProvider = nil
        }
        mount([], contentsScale: 1)
        index = CovePageIndex()
        self.basePageSizes = basePageSizes
    }

    // Only the current rendering neighborhood needs layers and tracking areas.
    func mount(_ retained: Set<Int>, contentsScale: CGFloat) {
        for (page, view) in mounted where !retained.contains(page) || !index.pages.contains(page) {
            // AppKit sends the whole drag to the original mouse-down view.
            if view.isSelecting && index.pages.contains(page) { continue }
            view.cancelDrag()
            if window?.firstResponder === view { window?.makeFirstResponder(enclosingScrollView) }
            view.removeFromSuperview()
            mounted.removeValue(forKey: page)
        }
        for page in retained where index.pages.contains(page) && mounted[page] == nil {
            let view = CovePageLayerView(pageIndex: page)
            view.crop = crop
            view.frame = index.frame(at: page)
            view.setContentsScale(contentsScale)
            view.setPlaceholderVisible(true)
            configurePage?(view)
            mounted[page] = view
            addSubview(view)
        }
    }

    func pageSize(at index: Int) -> CGSize {
        let base = basePageSizes[index]
        return rotation % 180 == 0 ? base : CGSize(width: base.height, height: base.width)
    }

    var displayedPages: Range<Int> { index.pages }

    func updateLayout(viewport: CGSize, zoom: CGFloat, rotation: Int, contentsScale: CGFloat,
                      mode: CovePageLayout, page: Int) {
        self.rotation = rotation
        isSpread = mode.isSpread
        let pages = mode.pages(at: page, count: basePageSizes.count)
        let sizes = pages.map { index in
            let size = crop.visibleSize(pageSize(at: index))
            return CGSize(width: size.width * zoom, height: size.height * zoom)
        }
        let placement = mode.place(sizes, viewport: viewport, margin: margin, gap: gutter)
        index = CovePageIndex(pages: pages, frames: placement.frames)
        frame = CGRect(origin: .zero, size: placement.canvas)
        for (page, view) in mounted {
            view.isHidden = !pages.contains(page)
            if !view.isHidden {
                view.crop = crop
                view.frame = index.frame(at: page)
                view.setContentsScale(contentsScale)
            }
        }
    }

    func selectionEndpoint(at point: CGPoint) -> CoveSelectionEndpoint? {
        guard !index.pages.isEmpty else { return nil }
        // Continuous pages are ordered vertically. Spreads may run right to left.
        var page = index.pages.lowerBound
        var high = index.pages.upperBound - 1
        if page != high && isSpread {
            let left = index.frames[0].minX < index.frames[1].minX ? page : high
            let right = left == page ? high : page
            page = point.x < (pageFrame(at: left).maxX + pageFrame(at: right).minX) / 2 ? left : right
        } else {
            while page < high {
                let mid = (page + high) / 2
                let split = (pageFrame(at: mid).maxY + pageFrame(at: mid + 1).minY) / 2
                if point.y < split { high = mid } else { page = mid + 1 }
            }
        }
        let frame = pageFrame(at: page)
        let full = crop.fullFrame(in: frame)
        let local = CGPoint(x: min(frame.maxX, max(frame.minX, point.x)) - full.minX,
                            y: min(frame.maxY, max(frame.minY, point.y)) - full.minY)
        return CoveSelectionEndpoint(page: page, point: local)
    }

    func visiblePageIndices(in rect: CGRect) -> [Int] {
        index.visible(in: rect)
    }

    func pageFrame(at page: Int) -> CGRect {
        index.frame(at: page)
    }

    func hasImage(at index: Int) -> Bool {
        guard let view = mounted[index] else { return false }
        return !view.isHidden && view.hasImage
    }

    func setImage(_ image: CGImage?, at index: Int, contentsScale: CGFloat) {
        mounted[index]?.setImage(image, contentsScale: contentsScale)
    }

    func setHighlights(
        _ matches: [CoveSearchMatch],
        at index: Int,
        selected: CoveSearchMatch?,
        zoom: CGFloat,
        rotation: Int
    ) {
        mounted[index]?.setHighlights(matches, selected: selected, zoom: zoom, rotation: rotation)
    }

    func setTextSelection(_ range: CoveTextRange) {
        for (page, view) in mounted {
            let part = range.parts[page]
            view.setTextSelection(part?.quads.isEmpty == false ? part : nil, rotation: rotation)
        }
    }
}

final class CoveScrollView: NSScrollView {
    override var acceptsFirstResponder: Bool { true }
    let readingView = CoveDocumentView(frame: .zero)
    var pinchHandler: ((NSEvent.Phase, CGFloat, CGPoint) -> Void)?
    var copyHandler: (() -> Void)?
    var selectAllHandler: (() -> Void)?

    @objc func copy(_ sender: Any?) {
        copyHandler?()
    }

    override func selectAll(_ sender: Any?) {
        selectAllHandler?()
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        documentView = readingView
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = .underPageBackgroundColor
        // The reader owns the display scale, including during a pinch.
        allowsMagnification = false
        contentView.postsBoundsChangedNotifications = true
        contentView.postsFrameChangedNotifications = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveScrollView is created programmatically")
    }

    var turnPage: ((Int) -> Bool)?
    private var turnedDuringGesture = false

    override func scrollWheel(with event: NSEvent) {
        if event.phase.contains(.began) { turnedDuringGesture = false }
        if turnedDuringGesture && (!event.momentumPhase.isEmpty || !event.phase.isEmpty) { return }
        let delta = event.scrollingDeltaY
        let bounds = contentView.bounds
        let atEdge = delta < 0 ? bounds.maxY >= readingView.frame.height - 0.5 : bounds.minY <= 0.5
        if atEdge, abs(delta) > abs(event.scrollingDeltaX), event.momentumPhase.isEmpty,
           !event.phase.contains(.ended), !event.phase.contains(.cancelled),
           turnPage?(delta < 0 ? 1 : -1) == true {
            turnedDuringGesture = !event.phase.isEmpty
            return
        }
        super.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        let point = contentView.convert(event.locationInWindow, from: nil)
        pinchHandler?(event.phase, event.magnification, point)
    }
}

final class CoveDropView: NSView {
    var openFile: ((URL) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // Only page views host layers. Backing the whole continuous document
        // would allocate window-sized surfaces for offscreen pages as well.
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveDropView is created programmatically")
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              let url = urls.first else {
            return false
        }
        openFile?(url)
        return true
    }
}

final class CoveWindow: NSWindow {
    weak var keyHandlerOwner: CoveWindowController?

    override init(
        contentRect: NSRect,
        styleMask: NSWindow.StyleMask,
        backing: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        // NSWindow defaults to YES, which adds another release in close().
        // ARC already owns every programmatically-created CoveWindow; an extra
        // release can leave _NSWindowTransformAnimation with a dead window.
        isReleasedWhenClosed = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CoveWindow is created programmatically")
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if keyHandlerOwner?.handleKey(event, equivalent: true) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .magnify:
            keyHandlerOwner?.stopAutoScroll()
        default: break
        }
        // Route page keys before NSScrollView consumes them as screen scrolls.
        if event.type == .keyDown, keyHandlerOwner?.handleKey(event, equivalent: false) == true {
            return
        }
        super.sendEvent(event)
    }
}
