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
    static let captionHeight = 32
    static let captionSize: CGFloat = 10
    /// The width a caption line may use inside its tile.
    static let captionWidth = CGFloat(tileWidth - 12)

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
        let style = WorkbenchChartStyle()
        for (index, tile) in tiles.enumerated() {
            let column = index % columns, row = index / columns
            let x = column * tileWidth
            let top = height - row * tileHeight
            if let source = CGImageSourceCreateWithData(tile.png as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                ctx.draw(image, in: CGRect(x: x + 2, y: top - imageHeight, width: tileWidth - 4, height: imageHeight - 2))
            }
            ctx.setStrokeColor(CGColor(red: 0.8, green: 0.8, blue: 0.8, alpha: 1))
            ctx.stroke(CGRect(x: x + 1, y: top - tileHeight + 1, width: tileWidth - 2, height: tileHeight - 2))
            // A caption is at most two lines, each inside its tile: a long name is wrapped, then cut with "…", never drawn over
            // its neighbour.
            let lines = captionLines(tile.caption) { text in
                CGFloat(CTLineGetTypographicBounds(style.makeTextLine(text, size: captionSize, color: PlotTextPolicy.black), nil, nil, nil))
            }
            for (number, text) in lines.enumerated() {
                let baseline: CGFloat = CGFloat(top) - CGFloat(imageHeight) - 12 - CGFloat(number) * 13
                ctx.textPosition = CGPoint(x: CGFloat(x + 6), y: baseline)
                CTLineDraw(style.makeTextLine(text, size: captionSize, color: PlotTextPolicy.black), ctx)
            }
        }
        guard let image = ctx.makeImage() else { return nil }
        let buffer = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(buffer as CFMutableData, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? buffer as Data : nil
    }

    /// The caption as at most two lines that each measure no more than `captionWidth`: words fill the first line, the rest the
    /// second, a word longer than a line is broken, and what still does not fit ends in "…". `measure` gives a text's width.
    static func captionLines(_ caption: String, measure: (String) -> CGFloat) -> [String] {
        func fits(_ text: String) -> Bool { measure(text) <= captionWidth }
        /// The longest start of `text` that fits.
        func head(_ text: String) -> String {
            var best = ""
            for end in text.indices.dropFirst() where fits(String(text[..<end])) { best = String(text[..<end]) }
            if fits(text) { return text }
            return best
        }
        var words = caption.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var lines: [String] = []
        while !words.isEmpty, lines.count < 2 {
            var line = ""
            while let word = words.first {
                let joined = line.isEmpty ? word : line + " " + word
                if fits(joined) { line = joined; words.removeFirst(); continue }
                if line.isEmpty {
                    // One word wider than the tile: take what fits and carry on with the rest of it.
                    let part = head(word)
                    line = part.isEmpty ? String(word.prefix(1)) : part
                    words[0] = String(word.dropFirst(line.count))
                    if words[0].isEmpty { words.removeFirst() }
                }
                break
            }
            lines.append(line)
        }
        if !words.isEmpty, var last = lines.popLast() {
            let rest = last + " " + words.joined(separator: " ")
            last = rest
            while !last.isEmpty, !fits(last + "…") { last.removeLast() }
            lines.append(last.trimmingCharacters(in: .whitespaces) + "…")
        }
        return lines
    }
}
