import Foundation

/// Positions are absolute so rounding by NSClipView cannot discard slow movement.
struct CoveAutoScroll {
    enum Speed: Int, CaseIterable {
        case slow = 15, normal = 30, brisk = 60, fast = 90, fastest = 120

        func adjusted(by step: Int) -> Speed {
            let speeds = Self.allCases
            let index = speeds.firstIndex(of: self)!
            return speeds[min(speeds.count - 1, max(0, index + step))]
        }
    }

    enum Step: Equatable {
        case wait, move(CGFloat), advance, stop
    }

    var speed: Speed = .normal
    private var previous: TimeInterval?
    private var position: CGFloat = 0
    private var bottomDistance: CGFloat = 0
    private var waiting: TimeInterval = 0

    mutating func start(at y: CGFloat, now: TimeInterval) {
        previous = now
        position = y
        bottomDistance = 0
        waiting = 0
    }

    mutating func tick(now: TimeInterval, maxY: CGFloat, viewport: CGFloat,
                       ready: Bool, hasNext: Bool) -> Step {
        guard let last = previous, viewport > 0 else { return .stop }
        previous = now
        let elapsed = max(0, now - last)
        // Never jump past text after a delayed main-loop callback.
        let distance = min(elapsed, 0.1) * CGFloat(speed.rawValue)
        guard ready else {
            waiting += elapsed
            return waiting >= 15 ? .stop : .wait
        }
        waiting = 0
        if position < maxY {
            position = min(maxY, position + distance)
            return .move(position)
        }
        guard hasNext else { return .stop }
        // Leave the final screen in view for one viewport's reading time.
        bottomDistance += distance
        return bottomDistance >= viewport ? .advance : .wait
    }
}
