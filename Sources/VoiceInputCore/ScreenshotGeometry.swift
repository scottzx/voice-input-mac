import CoreGraphics
import Foundation

/// Edge/corner a selection drag is editing. `.top` is the visually upper edge, which
/// is the larger `y` in AppKit's bottom-up global coordinates.
public enum SelectionHandle: Equatable {
    case none
    case move
    case top
    case bottom
    case left
    case right
    case topLeft
    case topRight
    case bottomLeft
    case bottomRight
}

/// Pure math behind the ⌃A region screenshot: drag normalization, Retina pixel mapping,
/// selection editing and toolbar placement. No AppKit or window state, so every number
/// here is unit-testable.
public enum ScreenshotGeometry {
    /// Smallest side a finished selection may keep, in AppKit points.
    public static let minSelectionSide: CGFloat = 1
    /// Distance between the selection and its floating toolbar.
    public static let toolbarGap: CGFloat = 8
    /// Minimum distance kept between the toolbar and the screen edge.
    public static let screenMargin: CGFloat = 8
    /// How close a pointer must come to an edge before it counts as that handle.
    public static let handleTolerance: CGFloat = 8

    /// Two drag corners → a rect with positive size, so any drag direction works.
    public static func normalizedRect(from origin: CGPoint, to current: CGPoint) -> CGRect {
        CGRect(
            x: min(origin.x, current.x),
            y: min(origin.y, current.y),
            width: abs(current.x - origin.x),
            height: abs(current.y - origin.y)
        )
    }

    /// Keep a rect inside `bounds` without ever shrinking a rect that already fits.
    public static func clamp(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        let width = min(max(rect.width, 0), bounds.width)
        let height = min(max(rect.height, 0), bounds.height)
        let x = min(max(rect.minX, bounds.minX), bounds.maxX - width)
        let y = min(max(rect.minY, bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Slide a selection, keeping its size and staying on screen.
    public static func move(_ rect: CGRect, by delta: CGSize, in bounds: CGRect) -> CGRect {
        clamp(rect.offsetBy(dx: delta.width, dy: delta.height), in: bounds)
    }

    /// Which handle a pointer grabs. Returns `.move` for the interior, `.none` outside.
    public static func handle(
        for rect: CGRect,
        at point: CGPoint,
        tolerance: CGFloat = handleTolerance
    ) -> SelectionHandle {
        guard rect.width > 0, rect.height > 0 else { return .none }
        guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { return .none }
        let nearLeft = abs(point.x - rect.minX) <= tolerance
        let nearRight = abs(point.x - rect.maxX) <= tolerance
        let nearBottom = abs(point.y - rect.minY) <= tolerance
        let nearTop = abs(point.y - rect.maxY) <= tolerance

        if nearLeft || nearRight, nearBottom || nearTop {
            if nearLeft, nearTop { return .topLeft }
            if nearRight, nearTop { return .topRight }
            if nearLeft, nearBottom { return .bottomLeft }
            return .bottomRight
        }
        if nearLeft || nearRight { return nearLeft ? .left : .right }
        if nearBottom || nearTop { return nearTop ? .top : .bottom }
        return .move
    }

    /// Drag one edge/corner of a selection to a point.
    public static func resize(
        _ rect: CGRect,
        by handle: SelectionHandle,
        to point: CGPoint,
        in bounds: CGRect,
        minSide: CGFloat = minSelectionSide
    ) -> CGRect {
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY
        switch handle {
        case .none, .move:
            return rect
        case .left: minX = point.x
        case .right: maxX = point.x
        case .bottom: minY = point.y
        case .top: maxY = point.y
        case .topLeft: minX = point.x; maxY = point.y
        case .topRight: maxX = point.x; maxY = point.y
        case .bottomLeft: minX = point.x; minY = point.y
        case .bottomRight: maxX = point.x; minY = point.y
        }
        var low = min(minX, maxX)
        var high = max(minX, maxX)
        var bottom = min(minY, maxY)
        var top = max(minY, maxY)
        if high - low < minSide {
            let center = (low + high) / 2
            low = center - minSide / 2
            high = center + minSide / 2
        }
        if top - bottom < minSide {
            let center = (bottom + top) / 2
            bottom = center - minSide / 2
            top = center + minSide / 2
        }
        return clamp(CGRect(x: low, y: bottom, width: high - low, height: top - bottom), in: bounds)
    }

    /// AppKit global point (bottom-up) → point inside a flipped overlay view of one screen.
    public static func flippedLocalPoint(_ point: CGPoint, screenFrame: CGRect) -> CGPoint {
        CGPoint(x: point.x - screenFrame.minX, y: screenFrame.maxY - point.y)
    }

    /// Inverse of `flippedLocalPoint`.
    public static func globalPoint(fromFlippedLocal point: CGPoint, screenFrame: CGRect) -> CGPoint {
        CGPoint(x: screenFrame.minX + point.x, y: screenFrame.maxY - point.y)
    }

    /// Global rect → rect in a flipped (top-left origin) overlay view of one screen.
    public static func flippedLocalRect(_ rect: CGRect, screenFrame: CGRect) -> CGRect {
        CGRect(
            x: rect.minX - screenFrame.minX,
            y: screenFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Inverse of `flippedLocalRect`.
    public static func globalRect(fromFlippedLocal rect: CGRect, screenFrame: CGRect) -> CGRect {
        CGRect(
            x: screenFrame.minX + rect.minX,
            y: screenFrame.maxY - rect.maxY,
            width: rect.width,
            height: rect.height
        )
    }

    /// Points → captured pixels for one screen. Derived from the image size rather than
    /// `backingScaleFactor` so scaled resolutions ("looks like 1512×982" on a 3024×1964
    /// panel) still land on exact pixel borders.
    public static func pixelsPerPoint(screenFrame: CGRect, imageSize: CGSize) -> CGSize {
        guard screenFrame.width > 0, screenFrame.height > 0,
              imageSize.width > 0, imageSize.height > 0 else {
            return CGSize(width: 1, height: 1)
        }
        return CGSize(
            width: imageSize.width / screenFrame.width,
            height: imageSize.height / screenFrame.height
        )
    }

    /// A selection in global AppKit points → the integral pixel rect to crop out of the
    /// captured image (top-down). Nil when the selection holds no whole pixel.
    public static func pixelRect(
        selection: CGRect,
        screenFrame: CGRect,
        imageSize: CGSize
    ) -> CGRect? {
        let scale = pixelsPerPoint(screenFrame: screenFrame, imageSize: imageSize)
        let local = flippedLocalRect(selection, screenFrame: screenFrame)
        let raw = CGRect(
            x: local.minX * scale.width,
            y: local.minY * scale.height,
            width: local.width * scale.width,
            height: local.height * scale.height
        )
        return snappedToPixels(raw, limit: imageSize)
    }

    /// Floor the near edge and ceil the far edge so no pixel row is lost, then keep the
    /// rect inside the image.
    static func snappedToPixels(_ rect: CGRect, limit: CGSize) -> CGRect? {
        let x0 = max(0, rect.minX.rounded(.down))
        let y0 = max(0, rect.minY.rounded(.down))
        let x1 = min(limit.width, rect.maxX.rounded(.up))
        let y1 = min(limit.height, rect.maxY.rounded(.up))
        let width = x1 - x0
        let height = y1 - y0
        guard width >= 1, height >= 1 else { return nil }
        return CGRect(x: x0, y: y0, width: width, height: height)
    }

    /// Floating toolbar rect for a selection: prefer below it, flip above when the
    /// bottom edge runs out of screen, then clamp to the screen.
    public static func toolbarRect(
        selection: CGRect,
        size: CGSize,
        bounds: CGRect,
        gap: CGFloat = toolbarGap,
        margin: CGFloat = screenMargin
    ) -> CGRect {
        let lowest = bounds.minY + margin
        let rightmost = max(bounds.minX + margin, bounds.maxX - margin - size.width)
        var x = selection.midX - size.width / 2
        x = min(max(x, bounds.minX + margin), rightmost)
        var y = selection.minY - gap - size.height
        if y < lowest {
            y = max(selection.maxY + gap, lowest)
        }
        y = min(y, max(lowest, bounds.maxY - margin - size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// "宽 × 高" pixel readout shown next to the live selection.
    public static func sizeText(pixelRect rect: CGRect?) -> String {
        guard let rect else { return "" }
        return "\(Int(rect.width.rounded())) × \(Int(rect.height.rounded()))"
    }
}
