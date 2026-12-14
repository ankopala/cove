import Foundation

@main
enum AutoScrollTests {
    static func main() {
        var scroll = CoveAutoScroll()
        func tick(_ now: Double, bottom: CGFloat = 1000, ready: Bool = true,
                  next: Bool = false) -> CoveAutoScroll.Step {
            scroll.tick(now: now, maxY: bottom, viewport: 60, ready: ready, hasNext: next)
        }
        precondition(tick(0) == .stop)
        precondition(CoveAutoScroll.Speed.slow.adjusted(by: -1) == .slow)
        precondition(CoveAutoScroll.Speed.fastest.adjusted(by: 1) == .fastest)
        for speed in CoveAutoScroll.Speed.allCases {
            scroll.speed = speed
            for fps in [30, 60, 120] {
                scroll.start(at: 10, now: 0)
                for frame in 1...fps {
                    let time = Double(frame) / Double(fps)
                    guard case .move(let y) = tick(time) else { fatalError() }
                    precondition(abs(y - 10 - time * Double(speed.rawValue)) < 0.00001)
                }
            }
        }
        scroll.speed = .normal
        scroll.start(at: 2, now: 0)
        precondition(tick(5, ready: false) == .wait)
        precondition(tick(10) == .move(5)) // long callback delay capped at 100 ms
        scroll.speed = scroll.speed.adjusted(by: 1)
        precondition(tick(11) == .move(11))
        precondition(tick(12, bottom: 12) == .move(12))
        precondition(tick(13, bottom: 12) == .stop)
        scroll.start(at: 0, now: 0)
        precondition(tick(15, ready: false) == .stop)

        // Fit-page mode must wait a viewport before advancing, even at y = 0.
        for mode in [CovePageLayout.single, .facing, .facingRTL] {
            scroll.start(at: 0, now: 0)
            for i in 1...9 {
                precondition(tick(Double(i) * 0.1, bottom: 0, next: true) == .wait)
            }
            precondition(tick(1.01, bottom: 0, next: true) == .advance)
            let next = mode.destination(from: 0, by: 1, count: 3)
            precondition(next == (mode.isSpread ? 2 : 1))
            scroll.start(at: 0, now: 2)
            precondition(tick(2.1, bottom: 0, next: true) == .wait)
            precondition(tick(2.2, bottom: 0) == .stop)
        }
        print("Auto scroll timing, speed, render waits, end stops and page turns passed.")
    }
}
