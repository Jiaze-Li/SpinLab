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
}
