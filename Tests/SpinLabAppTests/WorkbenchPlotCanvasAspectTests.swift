import CoreGraphics
import Testing
@testable import SpinLabApp

@Suite("Workbench Plot Canvas Aspect Ratio Tests")
struct WorkbenchPlotCanvasAspectTests {

    @Test("CoordinateContext with displayRect produces uniform scaleX and scaleY")
    func coordinateContextScaleUniformity() {
        let imageSize = CGSize(width: 800, height: 600)
        let containerSize = CGSize(width: 400, height: 360)
        let displayRect = WorkbenchPlotCanvas.displayRect(imageSize: imageSize, containerSize: containerSize)
        let context = CoordinateContext(rendererSize: imageSize, displayRect: displayRect)

        let scaleX = context.displayRect.width / context.rendererSize.width
        let scaleY = context.displayRect.height / context.rendererSize.height
        #expect(abs(scaleX - scaleY) < 0.0001)

        // Point mapping verification
        let centerPoint = CGPoint(x: 400, y: 300)
        let screenPoint = context.rendererToScreen(centerPoint)
        #expect(abs(screenPoint.x - 200) < 0.001)
        #expect(abs(screenPoint.y - (30 + 150)) < 0.001) // Y is inverted from bottom-left origin in renderer to top-left screen
    }
}
