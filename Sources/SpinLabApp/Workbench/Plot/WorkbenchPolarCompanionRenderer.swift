import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// Renders a signed angle-dependence plot beside a polar |value| companion plot when at least 3 distinct angles exist.
enum WorkbenchPolarCompanionRenderer {

    static func render(
        payload: WorkbenchPlotPayload,
        options: WorkbenchChartRenderer.Options,
        style: WorkbenchChartStyle,
        layout: WorkbenchPlotLayout
    ) throws -> (imageData: Data, pdfData: Data, layout: WorkbenchPlotLayout) {
        let renderer = WorkbenchChartRenderer()
        let points: [(angleDeg: Double, value: Double)] = payload.series.flatMap { series in
            zip(series.x, series.y).compactMap { x, y in
                guard x.isFinite, y.isFinite else { return nil }
                return (angleDeg: x, value: y)
            }
        }
        let distinctAngles = Set(points.map { Int($0.angleDeg.rounded()) })
        guard distinctAngles.count >= 3 else {
            let png = try renderer.renderPNG(payload: payload, options: options, style: style, layout: layout)
            let pdf = try renderer.renderPDF(payload: payload, options: options, style: style, layout: layout)
            return (png, pdf, layout)
        }

        let leftW = options.width
        let height = options.height
        let gap = 20
        let polarW = min(320, max(240, Int(Double(height) * 0.45)))
        let totalW = leftW + gap + polarW
        let totalSize = CGSize(width: totalW, height: height)
        let scale = max(options.pixelScale, 1)

        let maxAbs = max(points.map { abs($0.value) }.max() ?? 0, 1e-12)
        let cx = CGFloat(leftW + gap) + CGFloat(polarW) * 0.5
        let cy = layout.plotRect.midY
        let rMax = min(CGFloat(polarW), layout.plotRect.height) * 0.36

        var leftStyle = style
        leftStyle.transparentBackground = true
        let fillWhite = !style.transparentBackground

        let plusColor = PlotColorPalette.cgColor(fromHex: "#B91C1C")
            ?? CGColor(red: 0.725, green: 0.110, blue: 0.110, alpha: 1)
        let minusColor = PlotColorPalette.cgColor(fromHex: "#2563EB")
            ?? CGColor(red: 0.145, green: 0.388, blue: 0.922, alpha: 1)
        let guideColor = CGColor(red: 0.65, green: 0.65, blue: 0.65, alpha: 1)

        func drawPolar(into ctx: CGContext) {
            ctx.saveGState()
            // Outer rim circle
            ctx.setStrokeColor(guideColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: CGRect(x: cx - rMax, y: cy - rMax, width: rMax * 2, height: rMax * 2))

            // Half-radius dashed circle
            let rHalf = rMax * 0.5
            ctx.setLineWidth(0.75)
            ctx.setLineDash(phase: 0, lengths: [3, 3])
            ctx.strokeEllipse(in: CGRect(x: cx - rHalf, y: cy - rHalf, width: rHalf * 2, height: rHalf * 2))

            // Crosshair axes
            ctx.move(to: CGPoint(x: cx - rMax, y: cy))
            ctx.addLine(to: CGPoint(x: cx + rMax, y: cy))
            ctx.move(to: CGPoint(x: cx, y: cy - rMax))
            ctx.addLine(to: CGPoint(x: cx, y: cy + rMax))
            ctx.strokePath()
            ctx.setLineDash(phase: 0, lengths: [])

            // Angle reference labels (0°, 90°) via PlotTextPolicy
            let labelSize = max(9.0, style.tickLabelFontSize * 0.85)
            let label0 = style.makeTextLine("0°", size: labelSize, color: PlotTextPolicy.black)
            ctx.textPosition = CGPoint(x: cx + rMax + 5, y: cy - labelSize * 0.32)
            CTLineDraw(label0, ctx)

            let label90 = style.makeTextLine("90°", size: labelSize, color: PlotTextPolicy.black)
            var asc: CGFloat = 0, desc: CGFloat = 0, lead: CGFloat = 0
            let w90 = CGFloat(CTLineGetTypographicBounds(label90, &asc, &desc, &lead))
            ctx.textPosition = CGPoint(x: cx - w90 * 0.5, y: cy + rMax + 6)
            CTLineDraw(label90, ctx)

            // Data markers: filled red for +, hollow blue for −
            let dotR = max(3.5, CGFloat(style.pointRadius ?? 4.0))
            for pt in points {
                let r = CGFloat(abs(pt.value) / maxAbs) * rMax
                let rad = pt.angleDeg * .pi / 180.0
                let px = cx + r * CGFloat(cos(rad))
                let py = cy + r * CGFloat(sin(rad))
                let rect = CGRect(x: px - dotR, y: py - dotR, width: dotR * 2, height: dotR * 2)
                if pt.value >= 0 {
                    ctx.setFillColor(plusColor)
                    ctx.setStrokeColor(plusColor)
                    ctx.setLineWidth(1.0)
                    ctx.fillEllipse(in: rect)
                    ctx.strokeEllipse(in: rect)
                } else {
                    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                    ctx.setStrokeColor(minusColor)
                    ctx.setLineWidth(1.5)
                    ctx.fillEllipse(in: rect)
                    ctx.strokeEllipse(in: rect)
                }
            }
            ctx.restoreGState()
        }

        func draw(into ctx: CGContext) {
            if fillWhite {
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(origin: .zero, size: totalSize))
            }
            ctx.saveGState()
            renderer.drawCanvas(in: ctx, payload: payload, options: options, style: leftStyle, externalLayout: layout)
            ctx.restoreGState()
            drawPolar(into: ctx)
        }

        // PNG
        let pixelW = Int((CGFloat(totalW) * scale).rounded())
        let pixelH = Int((CGFloat(height) * scale).rounded())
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

        var updatedLayout = layout
        updatedLayout.rendererSize = totalSize
        return (pngBuffer as Data, pdfBuffer as Data, updatedLayout)
    }
}
