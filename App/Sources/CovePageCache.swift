import CoreGraphics

struct CoveRenderKey: Hashable {
    let pageIndex: Int
    let zoomBucket: Int
    let rotation: Int
    let contentsScale: CGFloat

    init(pageIndex: Int, zoom: CGFloat, rotation: Int, contentsScale: CGFloat) {
        self.pageIndex = pageIndex
        zoomBucket = Int((zoom / CoveZoom.step).rounded())
        self.rotation = ((rotation % 360) + 360) % 360
        self.contentsScale = contentsScale
    }
}

enum CoveZoom {
    static let step: CGFloat = 0.25
    static let minimum: CGFloat = step
    static let maximum: CGFloat = 8

    static func clamped(_ value: CGFloat) -> CGFloat {
        guard value.isFinite else { return 1 }
        return min(maximum, max(minimum, value))
    }

    static func quantized(_ value: CGFloat) -> CGFloat {
        (clamped(value) / step).rounded() * step
    }

    // NSEvent.magnification is a delta from the preceding event.
    static func pinched(_ current: CGFloat, delta: CGFloat) -> CGFloat {
        guard delta.isFinite else { return current }
        return clamped(current * (1 + delta))
    }
}

// Main-thread cache. A document window owns one instance, so document identity
// is implicit in the cache rather than repeated in every key.
final class CovePageCache {
    private final class Node {
        let key: CoveRenderKey
        let image: CGImage
        let cost: Int
        weak var previous: Node?
        var next: Node?

        init(key: CoveRenderKey, image: CGImage, cost: Int) {
            self.key = key
            self.image = image
            self.cost = cost
        }
    }

    let byteLimit: Int
    private(set) var totalCost = 0
    var count: Int { entries.count }

    private var entries: [CoveRenderKey: Node] = [:]
    private var head: Node? // Least recently used.
    private var tail: Node? // Most recently used.

    init(byteLimit: Int = 96 * 1024 * 1024) {
        self.byteLimit = max(0, byteLimit)
    }

    func image(for key: CoveRenderKey) -> CGImage? {
        guard let node = entries[key] else { return nil }
        detach(node)
        appendToTail(node)
        return node.image
    }

    func insert(_ image: CGImage, for key: CoveRenderKey) {
        if let existing = entries[key] {
            remove(existing)
        }
        guard byteLimit > 0,
              let cost = Self.cost(of: image),
              cost <= byteLimit else {
            return
        }

        let node = Node(key: key, image: image, cost: cost)
        entries[key] = node
        totalCost += cost
        appendToTail(node)

        while totalCost > byteLimit, let oldest = head {
            remove(oldest)
        }
    }

    func removeAll() {
        entries.removeAll()
        head = nil
        tail = nil
        totalCost = 0
    }

    private func detach(_ node: Node) {
        node.previous?.next = node.next
        node.next?.previous = node.previous
        if head === node { head = node.next }
        if tail === node { tail = node.previous }
        node.previous = nil
        node.next = nil
    }

    private func appendToTail(_ node: Node) {
        node.previous = tail
        node.next = nil
        tail?.next = node
        tail = node
        if head == nil { head = node }
    }

    private func remove(_ node: Node) {
        detach(node)
        entries.removeValue(forKey: node.key)
        totalCost -= node.cost
    }

    private static func cost(of image: CGImage) -> Int? {
        let (cost, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        return overflow ? nil : cost
    }
}
