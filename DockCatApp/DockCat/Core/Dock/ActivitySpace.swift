import CoreGraphics
import Foundation

enum ScreenPerimeterEdge: String, Codable, Equatable, CaseIterable {
    case bottom, right, top, left

    var isVertical: Bool { self == .left || self == .right }

    /// Clockwise around screen: bottom -> left -> top -> right -> bottom
    /// Counter-clockwise:       bottom -> right -> top -> left -> bottom
    func nextEdge(clockwise: Bool) -> ScreenPerimeterEdge {
        switch (self, clockwise) {
        case (.bottom, true):  return .left
        case (.left,   true):  return .top
        case (.top,    true):  return .right
        case (.right,  true):  return .bottom
        case (.bottom, false): return .right
        case (.right,  false): return .top
        case (.top,    false): return .left
        case (.left,   false): return .bottom
        }
    }

    /// Rotation in flipped CALayer coords (+Y down, +angle = visual clockwise).
    /// Places upright sprite's paws (local +Y) flush against the target screen edge.
    var surfaceRotationRadians: CGFloat {
        switch self {
        case .bottom: return 0
        case .left:   return .pi / 2
        case .top:    return .pi
        case .right:  return -.pi / 2
        }
    }

    /// Upright walk sprite faces +X (right). After `surfaceRotationRadians`,
    /// clockwise traversal is always opposite the un-mirrored facing vector.
    func spriteMirrored(clockwise: Bool) -> Bool { clockwise }
}

enum DockEdge: Equatable {
    case bottomVisible
    case bottomHidden
    case left
    case right
    case unknown
}

struct ActivitySpace: Equatable {
    var screenFrame: CGRect
    var visibleFrame: CGRect
    var dockEdge: DockEdge
    var walkRange: ClosedRange<CGFloat>
    var baselineY: CGFloat
    var entrancePoint: CGPoint

    static func make(screenFrame: CGRect, visibleFrame: CGRect, startPositionPercent: CGFloat = 75) -> ActivitySpace {
        let edge = inferredDockEdge(screenFrame: screenFrame, visibleFrame: visibleFrame)
        let dockHeight = max(0, visibleFrame.minY - screenFrame.minY)

        let baselineY: CGFloat
        let walkRange: ClosedRange<CGFloat>
        switch edge {
        case .bottomVisible:
            // Tuck 3pt into the top bevel of the Dock so Qiaoba's paws sit directly on top of the Dock.
            baselineY = visibleFrame.minY - 3
            walkRange = visibleFrame.minX ... visibleFrame.maxX
        case .bottomHidden, .left, .right, .unknown:
            baselineY = screenFrame.minY + max(0, min(4, dockHeight))
            walkRange = screenFrame.minX ... screenFrame.maxX
        }

        let normalizedPercent = GeometryUtils.clamped(startPositionPercent, to: 0 ... 100) / 100
        let projectedX = screenFrame.minX + screenFrame.width * normalizedPercent

        let clampedX = GeometryUtils.clamped(projectedX, to: walkRange)
        return ActivitySpace(
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            dockEdge: edge,
            walkRange: walkRange,
            baselineY: baselineY,
            entrancePoint: CGPoint(x: clampedX, y: baselineY)
        )
    }

    func clampedPoint(_ point: CGPoint, contentWidth: CGFloat = 0) -> CGPoint {
        dockEdgeClampedPoint(point, contentWidth: contentWidth)
    }

    func clampedPoint(_ point: CGPoint, contentSize: CGSize, scope: CatActivityScope) -> CGPoint {
        switch scope {
        case .dockEdge:
            return dockEdgeClampedPoint(point, contentWidth: contentSize.width)
        case .screenEdges:
            return nearestPerimeterEdge(for: point, catFrameSize: contentSize).point
        case .desktop:
            return desktopClampedPoint(point, contentSize: contentSize)
        }
    }

    func dockEdgeClampedPoint(_ point: CGPoint, contentWidth: CGFloat = 0) -> CGPoint {
        let range = dockEdgeWalkRangeForContent(width: contentWidth)
        return CGPoint(
            x: GeometryUtils.clamped(point.x, to: range),
            y: baselineY
        )
    }

    func walkRangeForContent(width: CGFloat) -> ClosedRange<CGFloat> {
        dockEdgeWalkRangeForContent(width: width)
    }

    func walkRangeForContent(width: CGFloat, scope: CatActivityScope) -> ClosedRange<CGFloat> {
        switch scope {
        case .dockEdge, .screenEdges:
            return dockEdgeWalkRangeForContent(width: width)
        case .desktop:
            return desktopWalkRangeForContent(width: width)
        }
    }

    /// Along-edge anchor travel range for `edge`, where `catFrameSize` is the
    /// ALREADY rotated on-screen `catView.frame.size` (width/height swapped on vertical edges).
    func perimeterTravelRange(on edge: ScreenPerimeterEdge, catFrameSize: CGSize) -> ClosedRange<CGFloat> {
        switch edge {
        case .bottom, .top:
            let upper = visibleFrame.maxX - max(0, catFrameSize.width)
            return visibleFrame.minX ... max(visibleFrame.minX, upper)
        case .left, .right:
            let upper = visibleFrame.maxY - max(0, catFrameSize.height)
            return visibleFrame.minY ... max(visibleFrame.minY, upper)
        }
    }

    /// Bottom-left `catView` anchor (macOS screen coords, +Y up) that plants
    /// the cat flush against `edge` of `visibleFrame`.
    func perimeterPoint(on edge: ScreenPerimeterEdge, coord: CGFloat, catFrameSize: CGSize) -> CGPoint {
        let range = perimeterTravelRange(on: edge, catFrameSize: catFrameSize)
        let clamped = GeometryUtils.clamped(coord, to: range)
        switch edge {
        case .bottom: return CGPoint(x: clamped, y: visibleFrame.minY)
        case .top:    return CGPoint(x: clamped, y: visibleFrame.maxY - catFrameSize.height)
        case .left:   return CGPoint(x: visibleFrame.minX, y: clamped)
        case .right:  return CGPoint(x: visibleFrame.maxX - catFrameSize.width, y: clamped)
        }
    }

    /// Snaps `point` to the nearest of the 4 `visibleFrame` edges using the
    /// destination orientation's size for accurate corner-drop resolution.
    func nearestPerimeterEdge(
        for point: CGPoint,
        catFrameSize: CGSize
    ) -> (edge: ScreenPerimeterEdge, point: CGPoint) {
        let distances: [(ScreenPerimeterEdge, CGFloat)] = [
            (.bottom, abs(point.y - visibleFrame.minY)),
            (.top,    abs((point.y + catFrameSize.height) - visibleFrame.maxY)),
            (.left,   abs(point.x - visibleFrame.minX)),
            (.right,  abs((point.x + catFrameSize.width) - visibleFrame.maxX))
        ]
        let edge = distances.min(by: { $0.1 < $1.1 })?.0 ?? .bottom
        let coord: CGFloat = edge.isVertical ? point.y : point.x
        return (edge, perimeterPoint(on: edge, coord: coord, catFrameSize: catFrameSize))
    }

    func dockEdgeWalkRangeForContent(width: CGFloat) -> ClosedRange<CGFloat> {
        let safeWidth = max(0, width)
        let upperBound = walkRange.upperBound - safeWidth
        if upperBound < walkRange.lowerBound {
            return walkRange.lowerBound ... walkRange.lowerBound
        }
        return walkRange.lowerBound ... upperBound
    }

    func desktopClampedPoint(_ point: CGPoint, contentSize: CGSize) -> CGPoint {
        let xRange = desktopWalkRangeForContent(width: contentSize.width)
        let yRange = desktopYRangeForContent(height: contentSize.height)
        return CGPoint(
            x: GeometryUtils.clamped(point.x, to: xRange),
            y: GeometryUtils.clamped(point.y, to: yRange)
        )
    }

    func desktopWalkRangeForContent(width: CGFloat) -> ClosedRange<CGFloat> {
        let safeWidth = max(0, width)
        let upperBound = screenFrame.maxX - safeWidth
        if upperBound < screenFrame.minX {
            return screenFrame.minX ... screenFrame.minX
        }
        return screenFrame.minX ... upperBound
    }

    func desktopYRangeForContent(height: CGFloat) -> ClosedRange<CGFloat> {
        let safeHeight = max(0, height)
        let upperBound = screenFrame.maxY - safeHeight
        if upperBound < screenFrame.minY {
            return screenFrame.minY ... screenFrame.minY
        }
        return screenFrame.minY ... upperBound
    }

    private static func inferredDockEdge(screenFrame: CGRect, visibleFrame: CGRect) -> DockEdge {
        let bottomInset = visibleFrame.minY - screenFrame.minY
        let leftInset = visibleFrame.minX - screenFrame.minX
        let rightInset = screenFrame.maxX - visibleFrame.maxX
        let threshold: CGFloat = 24

        if bottomInset > threshold { return .bottomVisible }
        if leftInset > threshold { return .left }
        if rightInset > threshold { return .right }
        return .bottomHidden
    }
}
