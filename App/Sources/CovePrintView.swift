import AppKit
import CoveCore

// AppKit and the print panel use one-based document pages. The on-screen
// spread, zoom, overlays and bitmap cache have no role in print pagination.
struct CovePrintRenderer {
    let document: CoveDocument
    let rotation: Int

    enum Failure: LocalizedError {
        case invalidPage(Int)
        case invalidSize

        var errorDescription: String? {
            switch self {
            case .invalidPage(let page): return "Cannot print page \(page)."
            case .invalidSize: return "The page or printable area has no usable size."
            }
        }
    }

    static func printableArea(paper: CGSize, imageable: CGRect) -> CGRect {
        // Some borderless drivers report bleed outside the physical sheet.
        let sheet = CGRect(origin: .zero, size: paper)
        let area = sheet.intersection(imageable)
        return area.isEmpty ? sheet : area
    }

    static func placement(size: CGSize, in area: CGRect) throws -> (rect: CGRect, scale: CGFloat) {
        guard size.width > 0, size.height > 0, !area.isEmpty,
              size.width.isFinite, size.height.isFinite, !area.isInfinite else {
            throw Failure.invalidSize
        }
        let fit = min(area.width / size.width, area.height / size.height)
        let width = size.width * fit
        let height = size.height * fit
        let rect = CGRect(x: area.midX - width / 2, y: area.midY - height / 2,
                          width: width, height: height)
        // Target 300 dpi. Bound both total pixels and the length of a very
        // thin page. The core also caps MuPDF's scale at 64.
        let density = min(300.0 / 72, sqrt(16_000_000 / (width * height)),
                          8192 / max(width, height))
        return (rect, min(64, fit * density))
    }

    func draw(page: Int, in area: CGRect, context: CGContext) throws {
        guard page > 0, page <= document.pageCount else { throw Failure.invalidPage(page) }
        try autoreleasepool {
            var error: NSError?
            let size = document.pageSize(at: page - 1, rotation: rotation, error: &error)
            if let error { throw error }
            let layout = try Self.placement(size: size, in: area)
            let image = try document.renderPage(at: page - 1, scale: layout.scale, rotation: rotation)
            context.saveGState()
            context.interpolationQuality = .high
            context.draw(image, in: layout.rect)
            context.restoreGState()
        }
    }
}

final class CovePrintView: NSView {
    private let renderer: CovePrintRenderer
    private(set) var failure: Error?

    init(document: CoveDocument, rotation: Int) {
        renderer = CovePrintRenderer(document: document, rotation: rotation)
        super.init(frame: NSRect(origin: .zero, size: NSPrintInfo.shared.paperSize))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var printableArea: CGRect {
        let info = NSPrintOperation.current?.printInfo ?? NSPrintInfo.shared
        return CovePrintRenderer.printableArea(paper: info.paperSize, imageable: info.imageablePageBounds)
    }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: Int(renderer.document.pageCount))
        setFrameSize(printableArea.size)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        // Reuse one page-sized canvas even for very long documents.
        CGRect(origin: .zero, size: printableArea.size)
    }

    override func locationOfPrintRect(_ rect: NSRect) -> NSPoint {
        printableArea.origin
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let operation = NSPrintOperation.current, failure == nil,
              let context = NSGraphicsContext.current?.cgContext else { return }
        do {
            try renderer.draw(page: operation.currentPage, in: bounds, context: context)
        } catch {
            failure = error
            operation.printInfo.jobDisposition = .cancel
        }
    }
}
