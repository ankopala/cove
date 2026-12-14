import CoreGraphics
import Foundation

enum CovePageLayout: String, CaseIterable, Codable {
    case continuous, single, facing

    var title: String {
        switch self {
        case .continuous: return "Continuous"
        case .single: return "Single Page"
        case .facing: return "Two Pages"
        }
    }

    func pages(at page: Int, count: Int) -> Range<Int> {
        guard count > 0 else { return 0..<0 }
        let index = min(max(0, page), count - 1)
        switch self {
        case .continuous: return 0..<count
        case .single: return index..<(index + 1)
        case .facing:
            let first = index - index % 2
            return first..<min(count, first + 2)
        }
    }

    func destination(from page: Int, by delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        if self != .facing { return min(count - 1, max(0, page + delta)) }
        let start = page - page % 2
        let target = start + delta * 2
        return (0..<count).contains(target) ? target : page
    }

    // Page sizes are rotated and scaled before placement. Page gaps are
    // measured in screen points, independent of magnification.
    func place(_ sizes: [CGSize], viewport: CGSize, margin: CGFloat, gap: CGFloat)
        -> (canvas: CGSize, frames: [CGRect]) {
        let horizontal = self == .facing
        let gaps = CGFloat(max(0, sizes.count - 1)) * gap
        let width = horizontal ? sizes.reduce(gaps) { $0 + $1.width } : sizes.map(\.width).max() ?? 0
        let height = horizontal ? sizes.map(\.height).max() ?? 0 : sizes.reduce(gaps) { $0 + $1.height }
        let canvas = CGSize(width: max(viewport.width, width + 2 * margin),
                            height: max(viewport.height, height + 2 * margin))
        var x = (canvas.width - width) / 2
        var y = self == .continuous ? margin : (canvas.height - height) / 2
        let frames = sizes.map { size in
            let frame = CGRect(x: horizontal ? x : (canvas.width - size.width) / 2,
                               y: horizontal ? (canvas.height - size.height) / 2 : y,
                               width: size.width, height: size.height)
            if horizontal { x += size.width + gap } else { y += size.height + gap }
            return frame
        }
        return (canvas, frames)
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
