import Foundation

@main
enum PageIndexTests {
    static func main() {
        let portrait = CGSize(width: 300, height: 500)
        let landscape = CGSize(width: 490, height: 220)
        let viewport = CGSize(width: 920, height: 620)
        let spread = CovePageLayout.facing.place([landscape, portrait], viewport: viewport, margin: 16, gap: 12)
        let pair = CovePageIndex(pages: 8..<10, frames: spread.frames)
        precondition(pair.visible(in: CGRect(x: 0, y: 80, width: 920, height: 20)) == [9])
        precondition(pair.current(in: CGRect(origin: .zero, size: viewport)) == 9)
        let single = CovePageIndex(pages: 10..<11, frames: [spread.frames[0]])
        precondition(single.visible(in: spread.frames[0]) == [10] && single.frame(at: 9) == .zero)
        precondition(CovePageIndex().visible(in: spread.frames[0]).isEmpty)
        precondition(CovePageIndex.prefetch([0], count: 1000) == [0, 1, 2])
        precondition(CovePageIndex.prefetch([999], count: 1000) == [997, 998, 999])
        precondition(CovePageIndex.prefetch([0], count: 0).isEmpty)

        let sizes = (0..<1000).map { $0 % 3 == 0 ? landscape : portrait }
        let frames = CovePageLayout.continuous.place(sizes, viewport: viewport, margin: 16, gap: 12).frames
        let index = CovePageIndex(pages: sizes.indices, frames: frames)
        var rects = [CGRect]()
        for frame in frames {
            rects.append(CGRect(x: 0, y: frame.minY - 70, width: 920, height: 620))
            rects.append(CGRect(x: 230, y: frame.midY, width: 50, height: 900))
            rects.append(CGRect(x: 0, y: frame.maxY, width: 920, height: 12))
            rects.append(CGRect(x: 0, y: frame.maxY + 1, width: 920, height: 10))
        }
        func scan(_ rect: CGRect) -> [Int] {
            frames.indices.filter { frames[$0].intersects(rect) }
        }
        for rect in rects {
            let expected = scan(rect)
            precondition(index.visible(in: rect) == expected)
            let current = expected.max {
                let a = frames[$0].intersection(rect)
                let b = frames[$1].intersection(rect)
                return a.width * a.height < b.width * b.height
            }
            precondition(index.current(in: rect) == current)
            let retained = CovePageIndex.prefetch(expected, count: frames.count)
            precondition(retained.isSuperset(of: expected) && retained.count <= expected.count * 5)
        }
        func median(_ lookup: (CGRect) -> [Int]) -> Double {
            var samples = [Double]()
            for _ in 0..<3 {
                let start = DispatchTime.now().uptimeNanoseconds
                let total = rects.reduce(0) { $0 + lookup($1).count }
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                precondition(total > 0)
            }
            return samples.sorted()[1]
        }
        print("Page index passed for \(frames.count) pages and \(rects.count) viewports.")
        print(String(format: "Median visibility lookup (ms): scan %.3f, indexed %.3f",
                     median(scan), median(index.visible)))
    }
}
