import CoreGraphics
import Foundation
import ImageIO

/// Re-encodes a rendered figure as an indexed (palette) PNG. Figures of the standard set are line art on a white
/// ground, so a 256-colour palette keeps the lines and text crisp and is several times smaller than 32-bit RGBA. Only
/// this figure set uses it; saved Plots keep the renderer's own PNG.
enum ThreeOmegaStandardFigurePalettePNG {

    /// The palette PNG of `png`, or `png` itself when it cannot be decoded or re-encoded (never a lossy failure).
    static func compress(_ png: Data) -> Data {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return png }
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return png }

        // Palette: the 255 most used colours; every other pixel takes the nearest of them.
        var counts: [UInt32: Int] = [:]
        for i in 0..<(width * height) { counts[key(rgba, i * 4), default: 0] += 1 }
        let palette = counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(256).map(\.key)
        var index: [UInt32: UInt8] = [:]
        for (i, color) in palette.enumerated() { index[color] = UInt8(i) }
        func nearest(_ color: UInt32) -> UInt8 {
            let (r, g, b) = channels(color)
            var best = 0, bestDistance = Int.max
            for (i, candidate) in palette.enumerated() {
                let (pr, pg, pb) = channels(candidate)
                let d = (r - pr) * (r - pr) + (g - pg) * (g - pg) + (b - pb) * (b - pb)
                if d < bestDistance { best = i; bestDistance = d }
            }
            return UInt8(best)
        }
        var pixels = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            let color = key(rgba, i * 4)
            if let known = index[color] {
                pixels[i] = known
            } else {
                let found = nearest(color)
                index[color] = found
                pixels[i] = found
            }
        }
        var table = [UInt8]()
        table.reserveCapacity(palette.count * 3)
        for color in palette {
            let (r, g, b) = channels(color)
            table += [UInt8(r), UInt8(g), UInt8(b)]
        }
        guard let space = CGColorSpace(indexedBaseSpace: CGColorSpaceCreateDeviceRGB(), last: palette.count - 1, colorTable: table),
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let indexed = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil,
                shouldInterpolate: false, intent: .defaultIntent
              ) else { return png }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, "public.png" as CFString, 1, nil) else { return png }
        CGImageDestinationAddImage(destination, indexed, nil)
        guard CGImageDestinationFinalize(destination) else { return png }
        let result = buffer as Data
        return result.count < png.count ? result : png
    }

    private static func key(_ rgba: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(rgba[offset]) << 16 | UInt32(rgba[offset + 1]) << 8 | UInt32(rgba[offset + 2])
    }

    private static func channels(_ color: UInt32) -> (Int, Int, Int) {
        (Int(color >> 16 & 0xFF), Int(color >> 8 & 0xFF), Int(color & 0xFF))
    }
}
