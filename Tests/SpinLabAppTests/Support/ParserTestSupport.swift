// Test-only parser shorthands: the file-level result without its row diagnostics. Product code always
// takes the diagnostics too, so it calls `parseWithDiagnostics` (unused-code rule 6a: code only
// tests call is not product code).
import Foundation
@testable import SpinLabApp
@testable import SpinLabDomain

extension XYRotationDATParser {
    func parse(fileURL: URL, temperatureOverride: Double? = nil) throws -> XYRotationAngleSweep {
        try parseWithDiagnostics(fileURL: fileURL, temperatureOverride: temperatureOverride).sweep
    }
}

extension XYRotationLVMParser {
    func parse(fileURL: URL, temperatureOverride: Double? = nil) throws -> XYRotationAngleSweep {
        try parseWithDiagnostics(fileURL: fileURL, temperatureOverride: temperatureOverride).sweep
    }
}

extension IVLVMParser {
    func parse(fileURL: URL,
               temperatureOverride: Double? = nil,
               fieldOverride: Double? = nil) throws -> IVSweep {
        try parseWithDiagnostics(
            fileURL: fileURL,
            temperatureOverride: temperatureOverride,
            fieldOverride: fieldOverride
        ).sweep
    }
}

extension ThreeOmegaLVMParser {
    func parse(fileURL: URL, temperatureOverride: Double? = nil, kindOverride: ThreeOmegaFileKind? = nil) throws -> ThreeOmegaLVMFile {
        try parseWithDiagnostics(
            fileURL: fileURL,
            temperatureOverride: temperatureOverride,
            kindOverride: kindOverride
        ).file
    }
}

extension RSMDataParser {
    /// Loads RSM text and reassembles it into points in one step.
    static func parse(
        text: String,
        title: String = "",
        sourceRef: String = ""
    ) throws -> CanonicalRSMDataset {
        let measurement = try RSMTextLoader.parseMeasurement(text: text, sourceFilePath: sourceRef)
        return interpret(measurement, title: title)
    }
}
