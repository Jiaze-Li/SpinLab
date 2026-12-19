import CoreGraphics
import CoreText
import Foundation
import ImageIO

/// One picture that shows many figures at once, so that a person or an agent can look through a batch in a single view.
/// Plain values in (PNG data with a caption each), PNG pages out; it knows nothing about what the figures are.
enum ThreeOmegaContactSheet {
    struct Tile: Sendable {
        var png: Data
        var caption: String
    }

    static let columns = 5
    static let rows = 8
    static let tileWidth = 240
    static let imageHeight = 168
    static let captionHeight = 28

    /// The sheets of a batch: `columns × rows` tiles each, in the order given. Empty when there is nothing to show.
    static func pages(_ tiles: [Tile]) -> [Data] {
        let perPage = columns * rows
        return stride(from: 0, to: tiles.count, by: perPage).compactMap { start in
            page(Array(tiles[start..<min(start + perPage, tiles.count)]))
        }
    }

    private static func page(_ tiles: [Tile]) -> Data? {
        let rowCount = (tiles.count + columns - 1) / columns
        let tileHeight = imageHeight + captionHeight
        let width = columns * tileWidth, height = rowCount * tileHeight
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Arial" as CFString, 11, nil)
        for (index, tile) in tiles.enumerated() {
            let column = index % columns, row = index / columns
            let x = column * tileWidth
            let top = height - row * tileHeight
            if let source = CGImageSourceCreateWithData(tile.png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                ctx.draw(image, in: CGRect(x: x + 2, y: top - imageHeight, width: tileWidth - 4, height: imageHeight - 2))
            }
            ctx.setStrokeColor(CGColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1))
            ctx.stroke(CGRect(x: x + 1, y: top - tileHeight + 1, width: tileWidth - 2, height: tileHeight - 2))
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: tile.caption, attributes: attributes))
            ctx.textPosition = CGPoint(x: x + 6, y: top - imageHeight - 18)
            CTLineDraw(line, ctx)
        }
        guard let image = ctx.makeImage() else { return nil }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? buffer as Data : nil
    }
}
