import Foundation
import Testing
@testable import SpinLabApp

@MainActor
@Suite("Controls layout comparison")
struct ControlsLayoutComparisonTests {
    private typealias Frames = ControlsLayoutComparison.Frames

    private func frames(_ entries: [(String, CGFloat, CGFloat)]) -> Frames {
        entries.map { (id: $0.0, frame: CGRect(x: $0.1, y: $0.2, width: 100, height: 23)) }
    }

    /// Two controls on one line, half a point apart: rounding put them in opposite orders and
    /// reported "ids differ: []" although every frame matched within the tolerance.
    @Test("Sub-point jitter that reorders a same-line pair is not a difference")
    func jitterIsNotADifference() {
        let a = frames([("ticks", 487, 32.25), ("ranges", 0, 32.75)])
        let b = frames([("ranges", 0, 32.25), ("ticks", 487, 32.75)])
        #expect(ControlsLayoutComparison.sameLayout(a, b) == nil)
        #expect(ControlsLayoutComparison.sameCommon(a, b) == nil)
    }

    @Test("A missing control, a real swap and a real move are still reported")
    func realDifferencesAreReported() throws {
        let a = frames([("first", 0, 0), ("second", 200, 0)])
        let missing = try #require(ControlsLayoutComparison.sameLayout(a, frames([("first", 0, 0)])))
        #expect(missing.hasPrefix("ids differ: [\"second\"]"))

        let swapped = frames([("second", 0, 0), ("first", 200, 0)])
        #expect(ControlsLayoutComparison.sameLayout(a, swapped)?.hasPrefix("order differs") == true)
        // Order is compared even where frames are ignored, and where Common checks only lines.
        #expect(ControlsLayoutComparison.sameLayout(a, swapped, ignoring: { _ in true }) != nil)
        #expect(ControlsLayoutComparison.sameCommon(a, swapped) != nil)

        let moved = frames([("first", 0, 0), ("second", 202, 0)])
        #expect(ControlsLayoutComparison.sameLayout(a, moved)?.hasPrefix("second frame") == true)
    }
}
