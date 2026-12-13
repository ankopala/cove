import AppKit
import CoveCore
import QuartzCore

final class CovePageLayerView: NSView {
    let pageIndex: Int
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
    var hasImage: Bool { layer?.contents != nil }

    init(pageIndex: Int) {
        self.pageIndex = pageIndex
        super.init(frame: .zero)
        // Layer-hosting order: assign the layer before wantsLayer. These views
        // only display rendered CGImages and must not allocate an AppKit
        // backing store for every page in a thousand-page document.
        layer = CALayer()
        wantsLayer = true
        layer?.backgroundColor = NSColor.systemGray.withAlphaComponent(0.18).cgColor
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.borderWidth = 0.5
        // Keep the previous bitmap visible and fitted while a sharper render
        // is in flight. Correct-resolution images are unaffected.
        layer?.contentsGravity = .resize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("CovePageLayerView is created programmatically")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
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

    private func displayPoint(for event: NSEvent, clamped: Bool = false) -> CGPoint {
        let local = convert(event.locationInWindow, from: nil)
        let point = CGPoint(x: local.x, y: bounds.height - local.y)
        guard clamped else { return point }
        return CGPoint(
            x: min(bounds.width, max(0, point.x)),
            y: min(bounds.height, max(0, point.y))
        )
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
            path.move(to: CGPoint(x: first.x, y: bounds.height - first.y))
            for point in points.dropFirst() {
                path.addLine(to: CGPoint(x: point.x, y: bounds.height - point.y))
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
                path.move(to: CGPoint(x: first.x, y: bounds.height - first.y))
                for point in points.dropFirst() {
                    path.addLine(to: CGPoint(x: point.x, y: bounds.height - point.y))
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
        layer?.contents = image
        layer?.contentsScale = contentsScale
        layer?.backgroundColor = image == nil
            ? NSColor.systemGray.withAlphaComponent(0.18).cgColor
            : NSColor.white.cgColor
        pageNumberLayer?.isHidden = image != nil
        if image != nil {
            pageNumberLayer?.removeFromSuperlayer()
            pageNumberLayer = nil
        }
        CATransaction.commit()
    }

    func setPlaceholderVisible(_ visible: Bool) {
        guard visible, layer?.contents == nil else {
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
        pageNumberLayer?.contentsScale = contentsScale
        selectionLayers.forEach { $0.contentsScale = contentsScale }
        CATransaction.commit()
    }
}

final class CoveDocumentView: NSView {
    private(set) var pageViews: [CovePageLayerView] = []
    private var basePageSizes: [CGSize] = []
    private var zoom: CGFloat = 1
    private var rotation: Int = 0

    let margin: CGFloat = 16
    let gutter: CGFloat = 12

    override var isFlipped: Bool { true }

    func configure(basePageSizes: [CGSize]) {
        pageViews.forEach { $0.removeFromSuperview() }
        pageViews = basePageSizes.indices.map { index in
            let view = CovePageLayerView(pageIndex: index)
            addSubview(view)
            return view
        }
        self.basePageSizes = basePageSizes
    }

    func pageSize(at index: Int) -> CGSize {
        let base = basePageSizes[index]
        return rotation % 180 == 0 ? base : CGSize(width: base.height, height: base.width)
    }

    func updateLayout(viewport: CGSize, zoom: CGFloat, rotation: Int, contentsScale: CGFloat) {
        self.zoom = zoom
        self.rotation = rotation
        let sizes = basePageSizes.indices.map { index in
            let size = pageSize(at: index)
            return CGSize(width: size.width * zoom, height: size.height * zoom)
        }
        let contentWidth = (sizes.map(\.width).max() ?? 0) + margin * 2
        let contentHeight = sizes.reduce(margin) { $0 + $1.height + gutter } + margin - gutter
        frame = NSRect(
            x: 0,
            y: 0,
            width: max(contentWidth, viewport.width),
            height: max(contentHeight, viewport.height)
        )

        var y = margin
        for (index, view) in pageViews.enumerated() {
            let size = sizes[index]
            view.frame = NSRect(x: (frame.width - size.width) / 2, y: y, width: size.width, height: size.height)
            view.setContentsScale(contentsScale)
            y += size.height + gutter
        }
    }

    func visiblePageIndices(in rect: CGRect) -> [Int] {
        pageViews.compactMap { view in
            view.frame.intersects(rect) ? view.pageIndex : nil
        }
    }

    func pageFrame(at index: Int) -> CGRect {
        pageViews[index].frame
    }

    func setImage(_ image: CGImage?, at index: Int, contentsScale: CGFloat) {
        pageViews[index].setImage(image, contentsScale: contentsScale)
    }

    func setHighlights(
        _ matches: [CoveSearchMatch],
        at index: Int,
        selected: CoveSearchMatch?,
        zoom: CGFloat,
        rotation: Int
    ) {
        pageViews[index].setHighlights(matches, selected: selected, zoom: zoom, rotation: rotation)
    }

    func setTextSelection(
        _ selection: CoveTextSelection?,
        at index: Int,
        zoom: CGFloat,
        rotation: Int
    ) {
        pageViews[index].setTextSelection(selection, zoom: zoom, rotation: rotation)
    }

    func clearImages() {
        for view in pageViews {
            view.setImage(nil, contentsScale: view.layer?.contentsScale ?? 1)
        }
    }
}

final class CoveScrollView: NSScrollView {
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

    override func keyDown(with event: NSEvent) {
        if let owner = keyHandlerOwner, CoveKeyHandler.handle(event: event, owner: owner) {
            return
        }
        super.keyDown(with: event)
    }
}
