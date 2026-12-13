import Foundation
import SpinLabDomain

/// Shared display-unit settings reused by 3ω; 3ω keeps only its Scaling Law fit conversion helper here.
typealias ThreeOmegaDisplayUnitSettings = WorkbenchDisplayUnitSettings

extension WorkbenchDisplayUnitSettings {
    /// Converts a Scaling Law fit segment's α and β from their stored SI units into the active
    /// plot display units (`scalingLawY / scalingLawX` for α, `scalingLawY` for β).
    func scalingFitDisplayValues(
        for segment: ThreeOmegaScalingSegment
    ) -> (alphaValue: Double, alphaUnit: String, betaValue: Double, betaUnit: String) {
        let xUnit = unit(for: .scalingLawX)
        let yUnit = unit(for: .scalingLawY)
        let xSpec = WorkbenchPlotDisplayVocabulary.unitSpec(for: .scalingLawX)!
        let ySpec = WorkbenchPlotDisplayVocabulary.unitSpec(for: .scalingLawY)!
        let alphaValue = UnitBook.convertSlope(
            segment.alpha,
            fromX: xSpec.storedUnit,
            fromY: ySpec.storedUnit,
            toX: xUnit,
            toY: yUnit
        ) ?? segment.alpha
        let betaValue = ySpec.convertFromStored(segment.beta, to: yUnit)
        return (
            alphaValue: alphaValue,
            alphaUnit: "(\(yUnit)) / (\(xUnit))",
            betaValue: betaValue,
            betaUnit: yUnit
        )
    }
}
