import Foundation
import Testing
@testable import SpinLabApp

/// Validator tests for `plotAxisBoundCommitDecision`, the pure commit-decision
/// function shared by every Cartesian XY and Dual Axis `PlotAxisBoundField`
/// leaf (see `PlotAxisBoundField.swift`). Supersedes the old
/// `AxisBoundCommitDecision`/`axisCommitDecision` suite pinned to the deleted
/// Cartesian-only `AxisBoundField`.
@Suite("plotAxisBoundCommitDecision")
struct PlotAxisBoundCommitDecisionTests {

    // MARK: - Bug regression: focusLost must not clear when value == placeholder

    // "180" is the original bug: an override equal to the auto placeholder was cleared on focus loss.
    @Test("editText equal to the active override => noOp", arguments: [("180", 180.0), ("0", 0.0)])
    func textMatchingActiveOverrideIsNoOp(text: String, current: Double) {
        let result = plotAxisBoundCommitDecision(trimmed: text, currentValue: current, role: .upper, effectiveOppositeBound: nil)
        #expect(result == .noOp)
    }

    // MARK: - Explicit clear: empty field

    @Test("currentValue=180 editText empty => clear")
    func emptyFieldWithActiveOverrideClearsToAuto() {
        let result = plotAxisBoundCommitDecision(trimmed: "", currentValue: 180, role: .upper, effectiveOppositeBound: nil)
        #expect(result == .clear)
    }

    @Test("currentValue=nil editText empty => noOp (nil -> nil never fires a callback)")
    func emptyFieldWithNoOverrideIsNoOp() {
        let result = plotAxisBoundCommitDecision(trimmed: "", currentValue: nil, role: .upper, effectiveOppositeBound: nil)
        #expect(result == .noOp)
    }

    // MARK: - Setting a value

    @Test("currentValue=nil with finite text => setValue", arguments: [
        ("180", 180.0, PlotAxisBoundRole.upper),
        ("187.5", 187.5, .upper),
        ("0", 0.0, .upper),
        ("-50", -50.0, .lower),
        ("1.5e3", 1500.0, .upper),
    ] as [(String, Double, PlotAxisBoundRole)])
    func newValueWithNoCurrentOverrideSetsValue(input: (String, Double, PlotAxisBoundRole)) {
        let result = plotAxisBoundCommitDecision(trimmed: input.0, currentValue: nil, role: input.2, effectiveOppositeBound: nil)
        #expect(result == .setValue(input.1))
    }

    @Test("currentValue=180 editText=200 => setValue(200)")
    func differentValueUpdatesOverride() {
        let result = plotAxisBoundCommitDecision(trimmed: "200", currentValue: 180, role: .upper, effectiveOppositeBound: nil)
        #expect(result == .setValue(200))
    }

    @Test("invalid or non-finite text => noOp", arguments: [
        ("abc", 180.0, PlotAxisBoundRole.upper),
        ("abc", nil, .upper),
        ("nan", nil, .upper),
        ("inf", nil, .upper),
        ("-inf", nil, .lower),
    ] as [(String, Double?, PlotAxisBoundRole)])
    func invalidOrNonFiniteTextIsNoOp(input: (String, Double?, PlotAxisBoundRole)) {
        let result = plotAxisBoundCommitDecision(trimmed: input.0, currentValue: input.1, role: input.2, effectiveOppositeBound: nil)
        #expect(result == .noOp)
    }

    // MARK: - Effective-opposite-bound crossing

    @Test("value must stay strictly on its own side of the effective opposite bound", arguments: [
        (PlotAxisBoundRole.lower, "5", 10.0, true),
        (.lower, "10", 10.0, false),
        (.lower, "15", 10.0, false),
        (.lower, "-50", -10.0, true),
        (.upper, "15", 10.0, true),
        (.upper, "10", 10.0, false),
        (.upper, "5", 10.0, false),
    ] as [(PlotAxisBoundRole, String, Double, Bool)])
    func effectiveOppositeBoundCrossing(input: (PlotAxisBoundRole, String, Double, Bool)) {
        let result = plotAxisBoundCommitDecision(trimmed: input.1, currentValue: nil, role: input.0, effectiveOppositeBound: input.2)
        #expect(result == (input.3 ? .setValue(Double(input.1)!) : .noOp))
    }

    @Test("nil effective opposite bound skips the crossing check entirely")
    func nilEffectiveOppositeBoundSkipsCrossingCheck() {
        let result = plotAxisBoundCommitDecision(trimmed: "1000000", currentValue: nil, role: .lower, effectiveOppositeBound: nil)
        #expect(result == .setValue(1_000_000))
    }
}
