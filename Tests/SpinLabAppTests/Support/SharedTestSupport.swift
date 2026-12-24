import CoreGraphics
import Foundation
@testable import SpinLabApp
@testable import SpinLabCore

// Checks that only tests use (dead-code batch 6, #363).

extension AdaptiveSheetLayout {
    /// True when a sheet with this middle height keeps its bottom edge inside the visible area.
    static func fitsScreen(area: AdaptiveSheetScreenArea, chromeHeight: CGFloat, middleHeight: CGFloat) -> Bool {
        let top = min(area.windowTopY, area.visibleMaxY)
        return top - (chromeHeight + middleHeight) >= area.visibleMinY
    }
}

extension AuditLogger {
    func readLines(at url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            return []
        }
        return text.split(whereSeparator: \.isNewline).map(String.init)
    }
}
