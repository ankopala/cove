import Foundation

@main
enum LayoutTests {
    static func main() {
        let facing = CovePageLayout.facing
        for count in 1...101 {
            var visited = [Int]()
            var page = 0
            while true {
                let spread = facing.pages(at: page, count: count)
                visited += spread
                for member in spread {
                    precondition(facing.pages(at: member, count: count) == spread)
                }
                let next = facing.destination(from: page, by: 1, count: count)
                if next == page { break }
                precondition(facing.destination(from: next, by: -1, count: count) == page)
                page = next
            }
            precondition(visited == Array(0..<count))
        }
        precondition(CovePageLayout.single.pages(at: 5, count: 7) == 5..<6)
        precondition(CovePageLayout.continuous.pages(at: 5, count: 7) == 0..<7)
        let portrait = CGSize(width: 300, height: 500)
        let landscape = CGSize(width: 490, height: 220)
        let viewport = CGSize(width: 920, height: 620)
        for mode in CovePageLayout.allCases {
            let result = mode.place([portrait], viewport: viewport, margin: 16, gap: 12)
            precondition(result.frames[0].midX == viewport.width / 2)
            if mode != .continuous { precondition(result.frames[0].midY == viewport.height / 2) }
        }
        let pair = facing.place([portrait, landscape], viewport: viewport, margin: 16, gap: 12)
        precondition(pair.canvas == viewport)
        precondition(pair.frames[0].maxX + 12 == pair.frames[1].minX)
        precondition(pair.frames[0].midY == pair.frames[1].midY)
        precondition(pair.frames[0].minX == viewport.width - pair.frames[1].maxX)
        let rtl = CovePageLayout.facingRTL
        let reversed = rtl.place([portrait, landscape], viewport: viewport, margin: 16, gap: 12)
        precondition(reversed.frames[1].maxX + 12 == reversed.frames[0].minX)
        for i in 0..<2 {
            precondition(reversed.frames[i].size == pair.frames[i].size)
            precondition(reversed.frames[i].minX == viewport.width - pair.frames[i].maxX)
        }
        precondition(rtl.pages(at: 6, count: 7) == 6..<7)
        precondition(rtl.destination(from: 3, by: 1, count: 7) == 4)
        precondition(rtl.destination(from: 6, by: -1, count: 7) == 4)
        for crop in CovePageCrop.allCases {
            let visible = crop.visibleSize(portrait)
            let frame = crop.fullFrame(in: CGRect(origin: .zero, size: visible))
            precondition(abs(frame.width - portrait.width) < 1e-8)
            precondition(abs(frame.height - portrait.height) < 1e-8)
            precondition(abs(frame.midX - visible.width / 2) < 1e-8)
        }
        let enlarged = facing.place([portrait, landscape], viewport: .zero, margin: 16, gap: 12)
        precondition(enlarged.canvas == CGSize(width: 834, height: 532))
        let column = CovePageLayout.continuous.place([portrait, landscape], viewport: viewport, margin: 16, gap: 12)
        precondition(column.frames[1].minY == column.frames[0].maxY + 12)
        precondition(column.canvas.height == 764)
        print("Single pages, continuous layout, mixed-size spreads and navigation passed.")
    }
}
