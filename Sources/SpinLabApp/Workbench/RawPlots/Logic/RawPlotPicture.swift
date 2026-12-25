import CoreGraphics
import Foundation
import ImageIO
import SpinLabCore

/// Stores a rendered figure as a small PNG with a colour table. There are thousands of raw-value figures and each has
/// only a few colours, so this keeps the size a fifth of the full-colour file at the same number of pixels.
enum RawPlotPicture {
    static func compact(_ png: Data, maximumSide: Int? = nil) throws -> Data {
        let failure = AppError.state("a figure could not be stored as a small picture")
        var options: [CFString: Any] = [:]
        if let maximumSide {
            options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maximumSide]
        }
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = maximumSide == nil ? CGImageSourceCreateImageAtIndex(source, 0, nil) : CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw failure }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let isDrawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { throw failure }
        let table = indexed(pixels)
        guard let base = CGColorSpace(name: CGColorSpace.sRGB),
              let palette = CGColorSpace(indexedBaseSpace: base, last: table.colors.count / 3 - 1, colorTable: table.colors),
              let provider = CGDataProvider(data: Data(table.indices) as CFData),
              let small = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: palette,
                  bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ) else { throw failure }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw failure }
        CGImageDestinationAddImage(target, small, nil)
        guard CGImageDestinationFinalize(target) else { throw failure }
        return data as Data
    }

    /// Levels kept of each of red, green and blue. Black and white stay exact.
    private static let levels = 16

    /// Each pixel's place in a table of at most 256 colours; the rarest beyond that take the nearest one kept.
    private static func indexed(_ pixels: [UInt8]) -> (indices: [UInt8], colors: [UInt8]) {
        let count = pixels.count / 4
        var counts = [Int](repeating: 0, count: levels * levels * levels)
        var keys = [UInt16](repeating: 0, count: count)
        // Plain memory loops: every figure has half a million pixels.
        let level = (0...255).map { UInt16(($0 * (levels - 1) + 127) / 255) }
        pixels.withUnsafeBufferPointer { pixel in
            level.withUnsafeBufferPointer { level in
                keys.withUnsafeMutableBufferPointer { keys in
                    counts.withUnsafeMutableBufferPointer { counts in
                        var index = 0
                        while index < count {
                            let start = index &* 4
                            let key = level[Int(pixel[start])] &* 256 | level[Int(pixel[start &+ 1])] &* 16 | level[Int(pixel[start &+ 2])]
                            keys[index] = key
                            counts[Int(key)] &+= 1
                            index &+= 1
                        }
                    }
                }
            }
        }
        let used = counts.indices.filter { counts[$0] > 0 }.sorted { (counts[$0], $1) > (counts[$1], $0) }
        let kept = Array(used.prefix(256))
        func parts(_ key: Int) -> [Int] { [key / 256, key / 16 % 16, key % 16] }
        var place = [UInt8](repeating: 0, count: counts.count)
        for (index, key) in kept.enumerated() { place[key] = UInt8(index) }
        for key in used.dropFirst(256) {
            let wanted = parts(key)
            func distance(_ other: Int) -> Int { zip(parts(other), wanted).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) } }
            place[key] = kept.enumerated().min { distance($0.element) < distance($1.element) }.map { UInt8($0.offset) } ?? 0
        }
        var indices = [UInt8](repeating: 0, count: count)
        keys.withUnsafeBufferPointer { keys in
            place.withUnsafeBufferPointer { place in
                indices.withUnsafeMutableBufferPointer { indices in
                    var index = 0
                    while index < count {
                        indices[index] = place[Int(keys[index])]
                        index &+= 1
                    }
                }
            }
        }
        return (indices, kept.flatMap { parts($0).map { UInt8($0 * 17) } })
    }
}
