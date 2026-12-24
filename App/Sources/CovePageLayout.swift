import CoreGraphics
import Foundation

// A book remembers the sizing rule, never the last viewport's dimensions.
enum CoveEPUBPageSize: Equatable, Codable {
    case adaptiveWidth, adaptivePage, a4, a5, a6
    case custom(width: Int, height: Int)

    static let presets: [Self] = [.adaptiveWidth, .adaptivePage, .a4, .a5, .a6]
    static let range = 100...4096

    static func parse(width: String, height: String) -> Self? {
        guard let w = Int(width.trimmingCharacters(in: .whitespacesAndNewlines)),
              let h = Int(height.trimmingCharacters(in: .whitespacesAndNewlines)),
              range.contains(w), range.contains(h) else { return nil }
        return .custom(width: w, height: h)
    }

    var fixedSize: CGSize? {
        switch self {
        case .adaptiveWidth, .adaptivePage: return nil
        case .a4: return CGSize(width: 595, height: 842)
        case .a5: return CGSize(width: 420, height: 595)
        case .a6: return CGSize(width: 298, height: 420)
        case let .custom(w, h):
            guard Self.range.contains(w), Self.range.contains(h) else { return nil }
            return CGSize(width: w, height: h)
        }
    }

    var title: String {
        switch self {
        case .adaptiveWidth: return "Adaptive Width"
        case .adaptivePage: return "Adaptive Width & Height"
        case .a4: return "A4 (595 × 842 pt)"
        case .a5: return "A5 (420 × 595 pt)"
        case .a6: return "A6 (298 × 420 pt)"
        case let .custom(w, h): return "Custom (\(w) × \(h) pt)…"
        }
    }
}

enum CovePageLayout: String, CaseIterable, Codable {
    case continuous, single, facing, facingRTL

    var isSpread: Bool { self == .facing || self == .facingRTL }

    // Menu slots are relative to the book. Stored layouts are already physical.
    func menuLayout(bookRTL: Bool) -> Self {
        guard bookRTL, isSpread else { return self }
        return self == .facing ? .facingRTL : .facing
    }

    func progressionRTL(bookRTL: Bool) -> Bool {
        isSpread ? self == .facingRTL : bookRTL
    }

    var title: String {
        switch self {
        case .continuous: return "Continuous"
        case .single: return "Single Page"
        case .facing: return "Two Pages"
        case .facingRTL: return "Two Pages (RTL)"
        }
    }

    func pages(at page: Int, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let index = min(max(0, page), count - 1)
        switch self {
        case .continuous: return 0..<count
        case .single: return index..<(index + 1)
        case .facing, .facingRTL:
            let first = index - index % 2
            return first..<min(count, first + 2)
        }
    }

    func destination(from page: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        if !isSpread { return min(count - 1, max(0, page + delta)) }
        let start = page - page % 2
        let target = start + delta * 2
        return (0..<count).contains(target) ? target : page
    }

    // Page sizes are rotated and scaled before placement. Page gaps are
    // measured in screen points, independent of magnification.
    func place(_ sizes: [CGSize], viewport: CGSize, margin: CGFloat, gap: CGFloat)
        -> (canvas: CGSize, frames: [CGRect]) {
        let horizontal = isSpread
        let gaps = CGFloat(max(0, sizes.count - 1)) * gap
        let width = horizontal ? sizes.reduce(gaps) { $0 + $1.width } : sizes.map(\.width).max() ?? 0
        let height = horizontal ? sizes.map(\.height).max() ?? 0 : sizes.reduce(gaps) { $0 + $1.height }
        let canvas = CGSize(width: max(viewport.width, width + 2 * margin),
                            height: max(viewport.height, height + 2 * margin))
        var x = (canvas.width - width) / 2
        var y = self == .continuous ? margin : (canvas.height - height) / 2
        let frames = sizes.map { size in
            // Keep frames indexed by document page even when mirrored.
            let column = self == .facingRTL ? canvas.width - x - size.width : x
            let frame = CGRect(x: horizontal ? column : (canvas.width - size.width) / 2,
                               y: horizontal ? (canvas.height - size.height) / 2 : y,
                               width: size.width, height: size.height)
            if horizontal { x += size.width + gap } else { y += size.height + gap }
            return frame
        }
        return (canvas, frames)
    }
}

// Capture once per gesture. Repeatedly anchoring to rounded scroll positions
// accumulates drift. Points in a margin or gutter must not snap to a page edge.
struct CoveZoomAnchor {
    let pageIndex: Int
    let unitX: CGFloat
    let unitY: CGFloat
    let viewportOffset: CGPoint

    init(pageIndex: Int, frame: CGRect, point: CGPoint, viewportOffset: CGPoint) {
        self.pageIndex = pageIndex
        self.viewportOffset = viewportOffset
        unitX = frame.width > 0 ? (point.x - frame.minX) / frame.width : 0.5
        unitY = frame.height > 0 ? (point.y - frame.minY) / frame.height : 0.5
    }

    func origin(in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * unitX - viewportOffset.x,
                y: frame.minY + frame.height * unitY - viewportOffset.y)
    }
}

// Frames are in document coordinates and are independent of live AppKit views.
// Continuous rows are ordered and disjoint. A spread has at most two frames,
// which may have different heights and therefore cannot be binary searched.
struct CovePageIndex {
    let pages: Range<Int>
    let frames: [CGRect]

    init(pages: Range<Int> = 0..<0, frames: [CGRect] = []) {
        precondition(pages.count == frames.count)
        self.pages = pages
        self.frames = frames
    }

    func frame(at page: Int) -> CGRect {
        guard pages.contains(page) else { return .zero }
        return frames[page - pages.lowerBound]
    }

    func visible(in rect: CGRect) -> [Int] {
        guard !rect.isEmpty else { return [] }
        if frames.count <= 2 { return pages.filter { frame(at: $0).intersects(rect) } }
        var low = 0
        var high = frames.count
        while low < high {
            let mid = (low + high) / 2
            if frames[mid].maxY < rect.minY { low = mid + 1 }
            else { high = mid }
        }
        var result = [Int]()
        while low < frames.count && frames[low].minY <= rect.maxY {
            if rect.intersects(frames[low]) { result.append(pages.lowerBound + low) }
            low += 1
        }
        return result
    }

    func current(in rect: CGRect) -> Int? {
        visible(in: rect).max { lhs, rhs in
            let a = frame(at: lhs).intersection(rect)
            let b = frame(at: rhs).intersection(rect)
            return a.width * a.height < b.width * b.height
        }
    }

    static func prefetch(_ visible: [Int], count: Int) -> Set<Int> {
        var result = Set<Int>()
        for page in visible where (0..<count).contains(page) {
            result.formUnion(max(0, page - 2)...min(count - 1, page + 2))
        }
        return result
    }
}

// Symmetric trims are fractions of the rotated page dimensions. The render
// cache keeps the full bitmap so changing the trim never loses source pixels.
enum CovePageCrop: Int, CaseIterable, Codable {
    case off = 0, small = 5, medium = 10, large = 15

    var title: String { self == .off ? "Off" : "\(rawValue)% per edge" }
    private var fraction: CGFloat { CGFloat(rawValue) / 100 }

    var contentsRect: CGRect {
        CGRect(x: 0, y: 0, width: 1, height: 1).insetBy(dx: fraction, dy: fraction)
    }

    func visibleSize(_ full: CGSize) -> CGSize {
        CGSize(width: full.width * contentsRect.width, height: full.height * contentsRect.height)
    }

    func fullFrame(in visible: CGRect) -> CGRect {
        let ratio = fraction / (1 - 2 * fraction)
        return visible.insetBy(dx: -visible.width * ratio, dy: -visible.height * ratio)
    }
}
