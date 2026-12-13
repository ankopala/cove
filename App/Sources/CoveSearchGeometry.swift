import CoreGraphics
import CoveCore

enum CoveSearchGeometry {
    static func normalizedRotation(_ rotation: Int) -> Int {
        let value = rotation % 360
        return value < 0 ? value + 360 : value
    }

    private static func rotate(_ point: CGPoint, rotation: Int) -> CGPoint {
        switch normalizedRotation(rotation) {
        case 90:
            return CGPoint(x: -point.y, y: point.x)
        case 180:
            return CGPoint(x: -point.x, y: -point.y)
        case 270:
            return CGPoint(x: point.y, y: -point.x)
        default:
            return point
        }
    }

    static func rotatedPageBounds(_ bounds: CGRect, rotation: Int) -> CGRect {
        let corners = [
            CGPoint(x: bounds.minX, y: bounds.minY),
            CGPoint(x: bounds.maxX, y: bounds.minY),
            CGPoint(x: bounds.minX, y: bounds.maxY),
            CGPoint(x: bounds.maxX, y: bounds.maxY)
        ].map { rotate($0, rotation: rotation) }
        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        let minX = xs.min() ?? 0
        let minY = ys.min() ?? 0
        return CGRect(
            x: minX,
            y: minY,
            width: (xs.max() ?? minX) - minX,
            height: (ys.max() ?? minY) - minY
        )
    }

    static func displayPoint(
        forPagePoint point: CGPoint,
        pageBounds: CGRect,
        rotation: Int,
        scale: CGFloat = 1
    ) -> CGPoint {
        let rotatedBounds = rotatedPageBounds(pageBounds, rotation: rotation)
        let rotated = rotate(point, rotation: rotation)
        return CGPoint(
            x: (rotated.x - rotatedBounds.minX) * scale,
            y: (rotated.y - rotatedBounds.minY) * scale
        )
    }

    static func pagePoint(
        fromDisplayPoint point: CGPoint,
        pageBounds: CGRect,
        rotation: Int,
        scale: CGFloat = 1
    ) -> CGPoint {
        guard scale > 0 else { return .zero }
        let rotatedBounds = rotatedPageBounds(pageBounds, rotation: rotation)
        let rotated = CGPoint(
            x: point.x / scale + rotatedBounds.minX,
            y: point.y / scale + rotatedBounds.minY
        )
        return rotate(rotated, rotation: 360 - normalizedRotation(rotation))
    }

    static func displayRect(
        forPageRect rect: CGRect,
        pageBounds: CGRect,
        rotation: Int,
        scale: CGFloat = 1
    ) -> CGRect {
        let points = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY),
            CGPoint(x: rect.minX, y: rect.maxY)
        ].map {
            displayPoint(forPagePoint: $0, pageBounds: pageBounds, rotation: rotation, scale: scale)
        }
        guard let first = points.first else { return .zero }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { result, point in
            result.union(CGRect(origin: point, size: .zero))
        }
    }

    // Returns points in the same top-left coordinate system as the rendered
    // page, normalized against the rotated page bounds and optionally scaled.
    static func displayPoints(
        for quad: CoveSearchQuad,
        pageBounds: CGRect,
        rotation: Int,
        scale: CGFloat = 1
    ) -> [CGPoint] {
        let rotatedBounds = rotatedPageBounds(pageBounds, rotation: rotation)
        return [quad.upperLeft, quad.upperRight, quad.lowerRight, quad.lowerLeft].map { point in
            let rotated = rotate(point, rotation: rotation)
            return CGPoint(
                x: (rotated.x - rotatedBounds.minX) * scale,
                y: (rotated.y - rotatedBounds.minY) * scale
            )
        }
    }

    static func displayBounds(
        for match: CoveSearchMatch,
        rotation: Int,
        scale: CGFloat = 1
    ) -> CGRect {
        let points = match.quads.flatMap {
            displayPoints(for: $0, pageBounds: match.pageBounds, rotation: rotation, scale: scale)
        }
        guard let first = points.first else { return .zero }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) { result, point in
            result.union(CGRect(origin: point, size: .zero))
        }
    }
}
