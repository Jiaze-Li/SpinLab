import CoreGraphics

/// Shared coordinate bridge between renderer space and screen space.
///
/// Renderer space uses the chart renderer's logical pixel grid with origin at bottom-left.
/// Screen space uses the displayed PNG rect inside the container with origin at top-left.
struct CoordinateContext: Sendable {
    let rendererSize: CGSize
    let displayRect: CGRect

    init(rendererSize: CGSize, displayRect: CGRect) {
        self.rendererSize = rendererSize
        self.displayRect = displayRect
    }

    func rendererToScreen(_ point: CGPoint) -> CGPoint {
        let scaleX = displayRect.width / rendererSize.width
        let scaleY = displayRect.height / rendererSize.height
        return CGPoint(
            x: displayRect.minX + point.x * scaleX,
            y: displayRect.minY + (rendererSize.height - point.y) * scaleY
        )
    }

    func rendererToScreen(_ rect: CGRect) -> CGRect {
        let scaleX = displayRect.width / rendererSize.width
        let scaleY = displayRect.height / rendererSize.height
        return CGRect(
            x: displayRect.minX + rect.minX * scaleX,
            y: displayRect.minY + (rendererSize.height - rect.maxY) * scaleY,
            width: rect.width * scaleX,
            height: rect.height * scaleY
        )
    }

    func screenToRenderer(_ point: CGPoint) -> CGPoint {
        let scaleX = displayRect.width / rendererSize.width
        let scaleY = displayRect.height / rendererSize.height
        return CGPoint(
            x: (point.x - displayRect.minX) / scaleX,
            y: rendererSize.height - (point.y - displayRect.minY) / scaleY
        )
    }

    func screenToRenderer(_ rect: CGRect) -> CGRect {
        let topLeft = screenToRenderer(CGPoint(x: rect.minX, y: rect.minY))
        let bottomRight = screenToRenderer(CGPoint(x: rect.maxX, y: rect.maxY))
        return CGRect(
            x: topLeft.x,
            y: bottomRight.y,
            width: bottomRight.x - topLeft.x,
            height: topLeft.y - bottomRight.y
        )
    }
}
