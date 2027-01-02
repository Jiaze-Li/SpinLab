import CoreGraphics
import Foundation
import ImageIO

/// Composes two Workbench plot panels vertically with an aligned shared horizontal axis into PNG and vector PDF.
enum WorkbenchMultiPanelRenderer {

    struct Panel: Sendable {
        var payload: WorkbenchPlotPayload
        var options: WorkbenchChartRenderer.Options
        var style: WorkbenchChartStyle
        var layout: WorkbenchPlotLayout
    }

    static func renderVertical(
        top: Panel,
        bottom: Panel?
    ) throws -> (imageData: Data, pdfData: Data, totalSize: CGSize) {
        let renderer = WorkbenchChartRenderer()
        guard let bottom else {
            let png = try renderer.renderPNG(
                payload: top.payload, options: top.options, style: top.style, layout: top.layout
            )
            let pdf = try renderer.renderPDF(
                payload: top.payload, options: top.options, style: top.style, layout: top.layout
            )
            return (png, pdf, CGSize(width: top.options.width, height: top.options.height))
        }

        let sharedWidth = max(top.options.width, bottom.options.width)
        let sharedLeft = max(top.layout.plotRect.minX, bottom.layout.plotRect.minX)
        let sharedRight = max(
            CGFloat(top.options.width) - top.layout.plotRect.maxX,
            CGFloat(bottom.options.width) - bottom.layout.plotRect.maxX
        )

        var topOpts = top.options
        topOpts.width = sharedWidth
        topOpts.paddingLeft = sharedLeft
        topOpts.paddingRight = sharedRight
        topOpts.paddingBottom = 16
        topOpts.hideXAxisLabels = true
        let topLayout = WorkbenchPlotLayout.compute(
            options: topOpts,
            payload: top.payload,
            legendPoint: nil,
            style: top.style,
            showTitle: top.layout.showTitle
        )

        var botOpts = bottom.options
        botOpts.width = sharedWidth
        botOpts.paddingLeft = sharedLeft
        botOpts.paddingRight = sharedRight
        botOpts.paddingTop = 16
        botOpts.hideXAxisLabels = false
        let botLayout = WorkbenchPlotLayout.compute(
            options: botOpts,
            payload: bottom.payload,
            legendPoint: nil,
            style: bottom.style,
            showTitle: false
        )

        let totalHeight = topOpts.height + botOpts.height
        let scale = max(topOpts.pixelScale, botOpts.pixelScale, 1)
        let totalSize = CGSize(width: sharedWidth, height: totalHeight)

        var topStyle = top.style
        topStyle.transparentBackground = true
        var botStyle = bottom.style
        botStyle.transparentBackground = true
        let fillWhite = !top.style.transparentBackground

        func draw(into ctx: CGContext) {
            if fillWhite {
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(origin: .zero, size: totalSize))
            }
            ctx.saveGState()
            renderer.drawCanvas(in: ctx, payload: bottom.payload, options: botOpts, style: botStyle, externalLayout: botLayout)
            ctx.restoreGState()

            ctx.saveGState()
            ctx.translateBy(x: 0, y: CGFloat(botOpts.height))
            renderer.drawCanvas(in: ctx, payload: top.payload, options: topOpts, style: topStyle, externalLayout: topLayout)
            ctx.restoreGState()
        }

        // PNG
        let pixelW = Int((CGFloat(sharedWidth) * scale).rounded())
        let pixelH = Int((CGFloat(totalHeight) * scale).rounded())
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        guard let pngCtx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo.rawValue
        ) else { throw WorkbenchChartRenderer.RendererError.contextCreationFailed }
        pngCtx.scaleBy(x: scale, y: scale)
        draw(into: pngCtx)
        guard let cgImage = pngCtx.makeImage() else {
            throw WorkbenchChartRenderer.RendererError.imageCreationFailed
        }
        let pngBuffer = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            pngBuffer as CFMutableData, "public.png" as CFString, 1, nil
        ) else { throw WorkbenchChartRenderer.RendererError.destinationCreationFailed }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw WorkbenchChartRenderer.RendererError.finalizeFailed
        }

        // Vector PDF
        let pdfBuffer = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfBuffer as CFMutableData) else {
            throw WorkbenchChartRenderer.RendererError.destinationCreationFailed
        }
        var mediaBox = CGRect(origin: .zero, size: totalSize)
        guard let pdfCtx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw WorkbenchChartRenderer.RendererError.contextCreationFailed
        }
        pdfCtx.beginPDFPage(nil)
        draw(into: pdfCtx)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()

        return (pngBuffer as Data, pdfBuffer as Data, totalSize)
    }
}
