import AppKit
import CoveCore
import QuartzCore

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
    private var selectionLayers: [CAShapeLayer] = []
    private var textSelection: CoveTextSelection?
    private var selectionZoom: CGFloat = 1
    private var selectionRotation: Int = 0
    private var trackingArea: NSTrackingArea?
    private var selectionStart: CGPoint?
    private var lastSelectionUpdate = Date.distantPast

    var linkProvider: ((Int, CGPoint) -> CovePageLink?)?
    var linkHandler: ((CovePageLink) -> Void)?
    var selectionHandler: ((Int, CGPoint, CGPoint, Bool) -> Void)?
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
        bitmap?.frame = bounds
        pageNumberLayer?.frame = CGRect(x: 0, y: bounds.midY - 8, width: bounds.width, height: 16)
        CATransaction.commit()
        rebuildHighlightLayers()
        rebuildTextSelectionLayers()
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
        window?.makeFirstResponder(self)
        let point = displayPoint(for: event, clamped: true)
        if let link = linkProvider?(pageIndex, point) {
            selectionStart = nil
            linkHandler?(link)
            return
        }
        selectionStart = point
        lastSelectionUpdate = Date.distantPast
        selectionHandler?(pageIndex, point, point, false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = selectionStart else { return }
        let now = Date()
        guard now.timeIntervalSince(lastSelectionUpdate) >= 0.03 else { return }
        lastSelectionUpdate = now
        selectionHandler?(pageIndex, start, displayPoint(for: event, clamped: true), false)
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = selectionStart else { return }
        selectionStart = nil
        selectionHandler?(pageIndex, start, displayPoint(for: event, clamped: true), true)
    }

    func setTextSelection(_ selection: CoveTextSelection?, zoom: CGFloat, rotation: Int) {
        guard textSelection !== selection || selectionZoom != zoom || selectionRotation != rotation else { return }
        textSelection = selection
        selectionZoom = zoom
        selectionRotation = rotation
        rebuildTextSelectionLayers()
    }

    private func rebuildTextSelectionLayers() {
        selectionLayers.forEach { $0.removeFromSuperlayer() }
        selectionLayers.removeAll()
        guard let textSelection, let pageLayer = layer else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for quad in textSelection.quads {
            let points = CoveSearchGeometry.displayPoints(
                for: quad,
                pageBounds: textSelection.pageBounds,
                rotation: selectionRotation,
                scale: selectionZoom
            )
            guard let first = points.first else { continue }
            let path = CGMutablePath()
            path.move(to: layerPoint(first))
            for point in points.dropFirst() {
                path.addLine(to: layerPoint(point))
            }
            path.closeSubpath()

            let selectionLayer = CAShapeLayer()
            selectionLayer.path = path
            selectionLayer.fillColor = NSColor.selectedContentBackgroundColor
                .withAlphaComponent(0.35).cgColor
            selectionLayer.contentsScale = layer?.contentsScale ?? 1
            selectionLayer.zPosition = 1
            pageLayer.addSublayer(selectionLayer)
            selectionLayers.append(selectionLayer)
        }
        CATransaction.commit()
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
        selectionLayers.forEach { $0.contentsScale = contentsScale }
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
    private var rotation: Int = 0

    let margin: CGFloat = 16
    let gutter: CGFloat = 12

    override var isFlipped: Bool { true }

    func configure(basePageSizes: [CGSize]) {
        self.basePageSizes = basePageSizes
    }

    // Only the current rendering neighborhood needs layers and tracking areas.
    func mount(_ retained: Set<Int>, contentsScale: CGFloat) {
        for (page, view) in mounted where !retained.contains(page) || !index.pages.contains(page) {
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

    func setTextSelection(
        _ selection: CoveTextSelection?,
        at index: Int,
        zoom: CGFloat,
        rotation: Int
    ) {
        mounted[index]?.setTextSelection(selection, zoom: zoom, rotation: rotation)
    }

}

final class CoveScrollView: NSScrollView {
    override var acceptsFirstResponder: Bool { true }
    let readingView = CoveDocumentView(frame: .zero)
    var magnificationBeganHandler: (() -> Void)?
    var magnificationEndedHandler: ((NSEvent) -> Void)?
    var copyHandler: (() -> Void)?
    var selectAllHandler: (() -> Void)?
    private var isMagnifyingGesture = false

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
        allowsMagnification = true
        minMagnification = 0.1
        maxMagnification = 8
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
        if !isMagnifyingGesture {
            isMagnifyingGesture = true
            magnificationBeganHandler?()
        }
        // AppKit provides continuous, gesture-centered bitmap magnification.
        // Cove commits a sharper MuPDF render only at the gesture end phase.
        super.magnify(with: event)

        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            magnificationEndedHandler?(event)
            isMagnifyingGesture = false
        }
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
